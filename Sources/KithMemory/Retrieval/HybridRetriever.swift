// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts

/// Four-channel parallel hybrid retriever (FTS5 + Float32 Vector + 1–2 Hop Graph + Colloquial Timeline)
/// fused via Reciprocal Rank Fusion (RRF), validity/importance anti-decay scaling, and optional reranking.
public struct HybridRetriever: Sendable {
    public static let rrfK: Double = 60.0
    public static let expiredValidityMultiplier: Double = 0.6
    public static let stopwordDownweight: Double = 0.25
    public static let hydrationChunkSize = 500

    static let stopWords: Set<String> = [
        "的", "了", "吗", "啊", "呢", "吧", "呀", "嘛", "哦", "嗯", "哈", "喔",
        "我", "你", "他", "她", "它", "这", "那", "在", "是", "有", "也", "都", "就", "和", "跟",
        "the", "a", "an", "is", "are", "was", "were", "to", "of", "in", "on", "for", "and", "or",
    ]

    private static let followUpCues: Set<String> = [
        "后来呢", "然后呢", "后来怎么样", "之后呢", "结果呢", "怎么样了", "还有呢", "那是谁", "怎么说",
    ]

    struct HydratedRow: Sendable {
        let factID: String
        let layer: String
        let subjectKind: String
        let audienceScope: String
        let gist: String
        let publicSummary: String?
        let segmentedText: String
        let validFrom: Int64
        let validUntil: Int64?
        let importance: Double
        let evidenceDays: Int
    }

    public let vectorBackend: any VectorIndexBackend
    public let embeddingProvider: (any EmbeddingProvider)?
    public let rerankerProvider: (any RerankerProvider)?
    public let providerGuard: EmbeddingProviderGuard

    public init(
        vectorBackend: any VectorIndexBackend = SQLiteVecVectorBackend(),
        embeddingProvider: (any EmbeddingProvider)? = nil,
        rerankerProvider: (any RerankerProvider)? = nil,
        providerGuard: EmbeddingProviderGuard = EmbeddingProviderGuard(),
    ) {
        self.vectorBackend = vectorBackend
        self.embeddingProvider = embeddingProvider
        self.rerankerProvider = rerankerProvider
        self.providerGuard = providerGuard
    }

    /// Executes four-channel parallel retrieval and RRF fusion strictly scoped to `query.characterID` and
    /// `query.allowedScopes`.
    public func retrieve(
        from store: CharacterDatabaseStore,
        query: RetrievalQuery,
    ) async throws -> HybridRetrievalResult {
        guard query.limit > 0, !query.characterID.isEmpty, !query.allowedScopes.isEmpty else {
            return HybridRetrievalResult(
                facts: [], temporalWindow: nil, vectorDegradedReason: nil,
                rerankerDegradedReason: nil, effectiveQueryText: query.queryText,
            )
        }

        let effectiveQuery = Self.buildEffectiveQuery(queryText: query.queryText, recentTurns: query.recentContextTurns)
        let tokens = NLTokenizerSegmenter.tokenize(effectiveQuery)
        let nonStopTokens = tokens.filter { !Self.stopWords.contains($0) }
        let temporalWindow = TimelineParser.parse(query.queryText, now: query.now, timeZone: query.timeZone)
            ?? TimelineParser.parse(effectiveQuery, now: query.now, timeZone: query.timeZone)
        let candidateLimit = max(query.limit * 4, 40)
        let scopesJSON = try Self.encodeScopesJSON(query.allowedScopes)

        async let ftsChannel = runFTSChannel(
            store: store, characterID: query.characterID,
            effectiveQuery: effectiveQuery, nonStopTokens: nonStopTokens, limit: candidateLimit,
        )
        async let graphChannel = runGraphChannel(
            store: store, characterID: query.characterID,
            tokens: tokens, allowedScopes: query.allowedScopes, limit: candidateLimit,
        )
        async let timelineChannel = runTimelineChannel(
            store: store, characterID: query.characterID,
            window: temporalWindow, scopesJSON: scopesJSON, limit: candidateLimit,
        )
        async let vectorChannel = runVectorChannel(
            store: store, characterID: query.characterID,
            effectiveQuery: effectiveQuery, allowedScopes: query.allowedScopes, limit: candidateLimit,
        )

        let ftsHits = try await ftsChannel
        let graphHits = try await graphChannel
        let timelineHits = try await timelineChannel
        let (vectorHits, vectorDegraded) = try await vectorChannel

        var candidateIDs = Set<String>(ftsHits.map(\.factID))
        candidateIDs.formUnion(vectorHits.map(\.factID))
        candidateIDs.formUnion(graphHits.map(\.factID))
        candidateIDs.formUnion(timelineHits)
        guard !candidateIDs.isEmpty else {
            return HybridRetrievalResult(
                facts: [], temporalWindow: temporalWindow, vectorDegradedReason: vectorDegraded,
                rerankerDegradedReason: nil, effectiveQueryText: effectiveQuery,
            )
        }

        let hydrated = try await Self.hydrateAuthorizedFacts(
            from: store, characterID: query.characterID, factIDs: candidateIDs, scopesJSON: scopesJSON,
        )
        var fused = Self.fuseChannels(
            ftsHits: ftsHits, vectorHits: vectorHits, graphHits: graphHits, timelineHits: timelineHits,
            hydrated: hydrated, queryTokens: Set(tokens), hasSubstantiveToken: !nonStopTokens.isEmpty,
            nowUnix: Int64(query.now.timeIntervalSince1970.rounded(.down)), temporalWindow: temporalWindow,
        )

        var rerankerDegraded: EmbeddingDegradeReason?
        if let reranker = rerankerProvider, !fused.isEmpty {
            let topCount = min(fused.count, max(query.limit * 2, 16))
            let topSlice = Array(fused.prefix(topCount))
            switch await providerGuard
                .rerank(query: effectiveQuery, candidates: topSlice.map(\.gist), using: reranker) {
            case let .scores(scores):
                var reranked: [RetrievedFact] = []
                reranked.reserveCapacity(topSlice.count)
                for (fact, score) in zip(topSlice, scores) {
                    let normRerank = 1.0 / (1.0 + exp(-score))
                    reranked.append(fact.withFusedScore(fact.fusedScore * 0.65 + normRerank * 0.35))
                }
                reranked.sort { $0.fusedScore != $1.fusedScore ? $0.fusedScore > $1.fusedScore : $0.factID < $1.factID }
                fused = reranked + Array(fused.dropFirst(topCount))
            case let .degraded(reason):
                rerankerDegraded = reason
            }
        }

        return HybridRetrievalResult(
            facts: Array(fused.prefix(query.limit)), temporalWindow: temporalWindow,
            vectorDegradedReason: vectorDegraded, rerankerDegradedReason: rerankerDegraded,
            effectiveQueryText: effectiveQuery,
        )
    }

    // MARK: - Fusion, Scaling & Shared Hydration

    private static func fuseChannels(
        ftsHits: [FTSFactMatch], vectorHits: [VectorSearchMatch], graphHits: [GraphFactMatch],
        timelineHits: [String], hydrated: [String: HydratedRow], queryTokens: Set<String>,
        hasSubstantiveToken: Bool, nowUnix: Int64, temporalWindow: TemporalWindow?,
    ) -> [RetrievedFact] {
        var scoreByID: [String: Double] = [:]
        var channelsByID: [String: Set<RetrievalChannel>] = [:]

        func add(_ id: String, rank: Int, weight: Double, channel: RetrievalChannel) {
            scoreByID[id, default: 0.0] += weight / (rrfK + Double(rank))
            channelsByID[id, default: []].insert(channel)
        }

        var r = 0
        for hit in ftsHits where hydrated[hit.factID] != nil {
            r += 1
            let stopOnly = !hasSubstantiveToken || overlapsOnlyStopwords(
                queryTokens: queryTokens, segmentedText: hydrated[hit.factID]?.segmentedText ?? "",
            )
            add(hit.factID, rank: r, weight: stopOnly ? stopwordDownweight : 1.0, channel: .fts)
        }
        r = 0
        for hit in vectorHits where hydrated[hit.factID] != nil {
            r += 1
            add(hit.factID, rank: r, weight: 1.2, channel: .vector)
        }
        r = 0
        for hit in graphHits where hydrated[hit.factID] != nil {
            r += 1
            add(hit.factID, rank: r, weight: 0.9, channel: .graph)
        }
        r = 0
        for id in timelineHits where hydrated[id] != nil {
            r += 1
            add(id, rank: r, weight: 1.0, channel: .timeline)
        }

        return scoreByID.compactMap { id, rrf in
            guard let row = hydrated[id] else { return nil }
            let adjusted = applyTemporalAndSalienceScaling(
                baseScore: rrf, row: row, nowUnix: nowUnix, temporalWindow: temporalWindow,
            )
            return RetrievedFact(
                factID: row.factID, layer: row.layer, subjectKind: row.subjectKind,
                audienceScope: row.audienceScope, gist: row.gist, publicSummary: row.publicSummary,
                validFrom: row.validFrom, validUntil: row.validUntil, importance: row.importance,
                evidenceDays: row.evidenceDays, fusedScore: adjusted, matchedChannels: channelsByID[id] ?? [],
            )
        }.sorted { $0.fusedScore != $1.fusedScore ? $0.fusedScore > $1.fusedScore : $0.factID < $1.factID }
    }

    static func buildEffectiveQuery(queryText: String, recentTurns: [String]) -> String {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isShort = trimmed.unicodeScalars.count <= 6 || followUpCues.contains(where: { trimmed.contains($0) })
        guard isShort else { return trimmed }
        let cues = recentTurns.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .suffix(2)
        guard !cues.isEmpty else { return trimmed }
        return (Array(cues) + [trimmed]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func applyTemporalAndSalienceScaling(
        baseScore: Double, row: HydratedRow, nowUnix: Int64, temporalWindow: TemporalWindow?,
    ) -> Double {
        var score = baseScore
        if let w = temporalWindow, row.validFrom >= w.startTimestamp, row.validFrom < w.endTimestamp { score *= 1.15 }
        if let validUntil = row.validUntil, validUntil <= nowUnix { score *= expiredValidityMultiplier }
        let clampedImp = min(1.0, max(0.0, row.importance))
        let evidenceBonus = min(0.35, log2(Double(max(1, row.evidenceDays))) * 0.12)
        return score * (0.75 + 0.50 * clampedImp) * (1.0 + evidenceBonus)
    }

    static func hydrateAuthorizedFacts(
        from store: CharacterDatabaseStore, characterID: String, factIDs: Set<String>, scopesJSON: String,
    ) async throws -> [String: HydratedRow] {
        let sortedIDs = factIDs.sorted()
        return try await store.read { db in
            var map: [String: HydratedRow] = [:]
            var idx = 0
            while idx < sortedIDs.count {
                let end = min(idx + hydrationChunkSize, sortedIDs.count)
                let idsJSON = try encodeScopesJSON(Array(sortedIDs[idx ..< end]))
                idx = end
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT id, layer, subject_kind, audience_scope, gist, public_summary,
                           segmented_text, valid_from, valid_until, importance, evidence_days
                    FROM memory_facts
                    WHERE character_id = ?
                      AND audience_scope IN (SELECT value FROM json_each(?))
                      AND id IN (SELECT value FROM json_each(?))
                    """,
                    arguments: [characterID, scopesJSON, idsJSON],
                )
                for row in rows {
                    guard let id: String = row["id"], let layer: String = row["layer"],
                          let subj: String = row["subject_kind"], let scope: String = row["audience_scope"],
                          let gist: String = row["gist"], let seg: String = row["segmented_text"],
                          let vFrom: Int64 = row["valid_from"], let imp: Double = row["importance"],
                          let days: Int = row["evidence_days"]
                    else { continue }
                    map[id] = HydratedRow(
                        factID: id, layer: layer, subjectKind: subj, audienceScope: scope,
                        gist: gist, publicSummary: row["public_summary"], segmentedText: seg,
                        validFrom: vFrom, validUntil: row["valid_until"], importance: imp, evidenceDays: days,
                    )
                }
            }
            return map
        }
    }

    static func encodeScopesJSON(_ values: [String]) throws -> String {
        let data = try JSONEncoder().encode(values)
        return String(bytes: data, encoding: .utf8) ?? "[]"
    }

    private static func overlapsOnlyStopwords(queryTokens: Set<String>, segmentedText: String) -> Bool {
        let overlap = queryTokens.intersection(Set(segmentedText.split(separator: " ").map(String.init)))
        return !overlap.isEmpty && overlap.allSatisfy { stopWords.contains($0) }
    }

    private func runFTSChannel(
        store: CharacterDatabaseStore, characterID: String,
        effectiveQuery: String, nonStopTokens: [String], limit: Int,
    ) async throws -> [FTSFactMatch] {
        let ftsInput = nonStopTokens.isEmpty ? effectiveQuery : nonStopTokens.joined(separator: " ")
        return try await store.read { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: characterID, userQuery: ftsInput, limit: limit)
        }
    }

    private func runGraphChannel(
        store: CharacterDatabaseStore, characterID: String,
        tokens: [String], allowedScopes: [String], limit: Int,
    ) async throws -> [GraphFactMatch] {
        try await store.read { db in
            try EntityGraphTraverser.traverse(
                in: db, characterID: characterID, tokens: tokens, allowedScopes: allowedScopes, limit: limit,
            )
        }
    }

    private func runTimelineChannel(
        store: CharacterDatabaseStore, characterID: String,
        window: TemporalWindow?, scopesJSON: String, limit: Int,
    ) async throws -> [String] {
        guard let window else { return [] }
        return try await store.read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT id FROM memory_facts
                WHERE character_id = ?
                  AND audience_scope IN (SELECT value FROM json_each(?))
                  AND valid_from < ? AND (valid_until IS NULL OR valid_until >= ?)
                ORDER BY CASE WHEN valid_from >= ? AND valid_from < ? THEN 0 ELSE 1 END ASC,
                         importance DESC, valid_from DESC, id ASC
                LIMIT ?
                """,
                arguments: [
                    characterID, scopesJSON, window.endTimestamp, window.startTimestamp,
                    window.startTimestamp, window.endTimestamp, limit,
                ],
            )
        }
    }

    private func runVectorChannel(
        store: CharacterDatabaseStore, characterID: String,
        effectiveQuery: String, allowedScopes: [String], limit: Int,
    ) async throws -> ([VectorSearchMatch], EmbeddingDegradeReason?) {
        guard let provider = embeddingProvider else { return ([], nil) }
        switch await providerGuard.embed(texts: [effectiveQuery], using: provider) {
        case let .degraded(reason):
            return ([], reason)
        case let .vectors(vectors):
            guard let queryVec = vectors.first else { return ([], nil) }
            let spaceHash = try VectorSpaceFingerprint.make(endpoint: provider.endpoint, model: provider.modelName)
            let matches = try await store.read { db in
                try vectorBackend.searchCosine(
                    in: db, characterID: characterID, queryVector: queryVec,
                    spaceHash: spaceHash, allowedScopes: allowedScopes, limit: limit,
                )
            }
            return (matches, nil)
        }
    }
}
