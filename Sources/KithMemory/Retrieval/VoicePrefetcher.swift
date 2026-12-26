// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB

/// Strict zero-external-network memory prefetcher for real-time voice calls.
/// Combines in-memory hot cache, local SQLite FTS5, and strictly local (`isLocal == true`) vector search,
/// while deferring all memory write/encoding workloads to a bounded async post-turn queue.
public actor VoicePrefetcher {
    public let maxPendingWrites: Int
    private var hotCacheByCharacter: [String: [WarmMemoryEntry]] = [:]
    private var pendingWrites: [PostTurnMemoryRecord] = []
    private var isDraining = false

    public init(maxPendingWrites: Int = 256) {
        self.maxPendingWrites = max(1, maxPendingWrites)
    }

    /// Preloads top active high-importance / recent facts for `characterID` into bounded process memory.
    @discardableResult
    public func warmCache(
        characterID: String, from store: CharacterDatabaseStore, maxEntries: Int = 128,
    ) async throws -> Int {
        guard maxEntries > 0, !characterID.isEmpty else {
            hotCacheByCharacter[characterID] = []
            return 0
        }
        let loaded: [WarmMemoryEntry] = try await store.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, layer, subject_kind, audience_scope, gist, public_summary,
                       segmented_text, valid_from, valid_until, importance, evidence_days
                FROM memory_facts
                WHERE character_id = ?
                ORDER BY CASE WHEN valid_until IS NULL THEN 0 ELSE 1 END ASC,
                         importance DESC, updated_at DESC, id ASC
                LIMIT ?
                """,
                arguments: [characterID, maxEntries],
            )
            return rows.compactMap { row in
                guard let id: String = row["id"], let layer: String = row["layer"],
                      let subj: String = row["subject_kind"], let scope: String = row["audience_scope"],
                      let gist: String = row["gist"], let seg: String = row["segmented_text"],
                      let vFrom: Int64 = row["valid_from"], let imp: Double = row["importance"],
                      let days: Int = row["evidence_days"]
                else { return nil }
                return WarmMemoryEntry(
                    factID: id, layer: layer, subjectKind: subj, audienceScope: scope,
                    gist: gist, publicSummary: row["public_summary"],
                    segmentedTokens: Set(seg.split(separator: " ").map(String.init)),
                    validFrom: vFrom, validUntil: row["valid_until"], importance: imp, evidenceDays: days,
                )
            }
        }
        hotCacheByCharacter[characterID] = loaded
        return loaded.count
    }

    public func cachedEntryCount(for characterID: String) -> Int {
        hotCacheByCharacter[characterID]?.count ?? 0
    }

    /// Real-time zero-external-network voice prefetch hot path.
    /// Hard-blocks any provider with `isLocal == false` (0 network calls) and never writes synchronously to SQLite.
    public func prefetchForVoiceTurn(
        characterID: String,
        queryText: String,
        allowedScopes: [String] = ["private_owner", "shared_group"],
        from store: CharacterDatabaseStore,
        vectorBackend: any VectorIndexBackend = SQLiteVecVectorBackend(),
        embeddingProvider: (any EmbeddingProvider)? = nil,
        rerankerProvider: (any RerankerProvider)? = nil,
        now: Date = Date(),
        limit: Int = 8,
    ) async throws -> VoicePrefetchResult {
        let start = ContinuousClock.now
        var blockedRemote = false
        var localEmbedder: (any EmbeddingProvider)?
        if let provider = embeddingProvider {
            if provider.isLocal { localEmbedder = provider } else { blockedRemote = true }
        }
        if let reranker = rerankerProvider, !reranker.isLocal { blockedRemote = true }

        guard limit > 0, !characterID.isEmpty, !allowedScopes.isEmpty else {
            return VoicePrefetchResult(
                facts: [], blockedRemoteProviders: blockedRemote, usedHotCacheCount: 0,
                usedLocalFTSCount: 0, usedLocalVectorCount: 0, latencyMilliseconds: Self.elapsedMillis(since: start),
            )
        }

        let scopeSet = Set(allowedScopes)
        let queryTokens = Set(NLTokenizerSegmenter.tokenize(queryText))
        let candidateLimit = max(limit * 3, 24)

        let hotMatches: [(WarmMemoryEntry, Double)] = (hotCacheByCharacter[characterID] ?? [])
            .filter { scopeSet.contains($0.audienceScope) }
            .compactMap { entry in
                let overlap = queryTokens.intersection(entry.segmentedTokens).count
                guard overlap > 0 else { return nil }
                let ratio = Double(overlap) / Double(max(1, queryTokens.count))
                return (entry, ratio * (0.8 + 0.4 * min(1.0, max(0.0, entry.importance))))
            }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.factID < $1.0.factID }

        let ftsHits = try await store.read { db in
            try NLTokenizerSegmenter.searchFacts(
                in: db,
                characterID: characterID,
                userQuery: queryText,
                limit: candidateLimit,
            )
        }

        var localVectorHits: [VectorSearchMatch] = []
        if let localEmbedder, !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                let vectors = try await localEmbedder.embed(texts: [queryText])
                if let qVec = vectors.first, !qVec.isEmpty, qVec.allSatisfy(\.isFinite) {
                    let spaceHash = try VectorSpaceFingerprint.make(
                        endpoint: localEmbedder.endpoint, model: localEmbedder.modelName,
                    )
                    localVectorHits = try await store.read { db in
                        try vectorBackend.searchCosine(
                            in: db, characterID: characterID, queryVector: qVec,
                            spaceHash: spaceHash, allowedScopes: allowedScopes, limit: candidateLimit,
                        )
                    }
                }
            } catch {
                // Local embedding failure degrades smoothly to hot cache + local FTS5 on voice hot path.
            }
        }

        let scopesJSON = try HybridRetriever.encodeScopesJSON(allowedScopes)
        var needHydrate = Set<String>(ftsHits.map(\.factID))
        needHydrate.formUnion(localVectorHits.map(\.factID))
        let hydrated = needHydrate.isEmpty
            ? [:]
            : try await HybridRetriever.hydrateAuthorizedFacts(
                from: store, characterID: characterID, factIDs: needHydrate, scopesJSON: scopesJSON,
            )

        var hotByID: [String: WarmMemoryEntry] = [:]
        var scoreByID: [String: Double] = [:]
        var channelsByID: [String: Set<RetrievalChannel>] = [:]
        for (idx, item) in hotMatches.prefix(candidateLimit).enumerated() {
            hotByID[item.0.factID] = item.0
            scoreByID[item.0.factID, default: 0.0] += 1.0 / (HybridRetriever.rrfK + Double(idx + 1))
            channelsByID[item.0.factID, default: []].insert(.fts)
        }
        var ftsRank = 0
        for hit in ftsHits where hydrated[hit.factID] != nil {
            ftsRank += 1
            scoreByID[hit.factID, default: 0.0] += 1.0 / (HybridRetriever.rrfK + Double(ftsRank))
            channelsByID[hit.factID, default: []].insert(.fts)
        }
        var vecRank = 0
        for hit in localVectorHits where hydrated[hit.factID] != nil {
            vecRank += 1
            scoreByID[hit.factID, default: 0.0] += 1.2 / (HybridRetriever.rrfK + Double(vecRank))
            channelsByID[hit.factID, default: []].insert(.vector)
        }

        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        let ranked: [RetrievedFact] = scoreByID.compactMap { id, rrf in
            guard let row = hydrated[id] ?? hotByID[id].map(Self.toHydratedRow) else { return nil }
            let adjusted = HybridRetriever.applyTemporalAndSalienceScaling(
                baseScore: rrf, row: row, nowUnix: nowUnix, temporalWindow: nil,
            )
            return RetrievedFact(
                factID: row.factID, layer: row.layer, subjectKind: row.subjectKind,
                audienceScope: row.audienceScope, gist: row.gist, publicSummary: row.publicSummary,
                validFrom: row.validFrom, validUntil: row.validUntil, importance: row.importance,
                evidenceDays: row.evidenceDays, fusedScore: adjusted, matchedChannels: channelsByID[id] ?? [],
            )
        }.sorted { $0.fusedScore != $1.fusedScore ? $0.fusedScore > $1.fusedScore : $0.factID < $1.factID }

        return VoicePrefetchResult(
            facts: Array(ranked.prefix(limit)), blockedRemoteProviders: blockedRemote,
            usedHotCacheCount: min(hotMatches.count, candidateLimit),
            usedLocalFTSCount: ftsRank, usedLocalVectorCount: vecRank,
            latencyMilliseconds: Self.elapsedMillis(since: start),
        )
    }

    @discardableResult
    public func enqueuePostTurnRecord(_ record: PostTurnMemoryRecord) -> Bool {
        guard pendingWrites.count < maxPendingWrites else { return false }
        pendingWrites.append(record)
        return true
    }

    public func pendingWriteCount() -> Int { pendingWrites.count }

    @discardableResult
    public func drainPendingWrites(handler: @Sendable (PostTurnMemoryRecord) async throws -> Void) async throws -> Int {
        guard !isDraining else { return 0 }
        isDraining = true
        defer { isDraining = false }

        var processed = 0
        while let next = pendingWrites.first {
            try await handler(next)
            pendingWrites.removeFirst()
            processed += 1
        }
        return processed
    }

    private static func toHydratedRow(_ c: WarmMemoryEntry) -> HybridRetriever.HydratedRow {
        HybridRetriever.HydratedRow(
            factID: c.factID, layer: c.layer, subjectKind: c.subjectKind, audienceScope: c.audienceScope,
            gist: c.gist, publicSummary: c.publicSummary, segmentedText: "",
            validFrom: c.validFrom, validUntil: c.validUntil, importance: c.importance, evidenceDays: c.evidenceDays,
        )
    }

    private static func elapsedMillis(since start: ContinuousClock.Instant) -> Double {
        let dur = start.duration(to: ContinuousClock.now)
        return Double(dur.components.seconds) * 1000.0 + Double(dur.components.attoseconds) / 1e15
    }
}
