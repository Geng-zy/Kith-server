// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts

/// Four-layer memory classification stored in `memory_facts.layer`.
public enum MemoryFactLayer: String, Sendable, Equatable, Codable {
    case episodic
    case semantic
    case seed
    case relation
}

/// Candidate memory fact submitted to `MemoryIngestor` for privacy-checked, deduplicated persistence.
public struct MemoryFactCandidate: Sendable, Equatable {
    public let id: String
    public let characterID: String
    public let layer: MemoryFactLayer
    public let subjectKind: String
    public let audienceScope: String
    public let gist: String
    public let publicSummary: String?
    public let sourceMessageID: String?
    public let supersedesFactID: String?
    public let isGroupChat: Bool
    public let isFromOwner: Bool
    public let importance: Double
    public let embedding: [Float]?
    public let embeddingSpaceHash: String?
    public let observedAt: Date
    public let timeZone: TimeZone

    public init(
        id: String = UUID().uuidString,
        characterID: String,
        layer: MemoryFactLayer,
        subjectKind: String,
        audienceScope: String,
        gist: String,
        publicSummary: String? = nil,
        sourceMessageID: String? = nil,
        supersedesFactID: String? = nil,
        isGroupChat: Bool = false,
        isFromOwner: Bool = true,
        importance: Double = 0.5,
        embedding: [Float]? = nil,
        embeddingSpaceHash: String? = nil,
        observedAt: Date = Date(),
        timeZone: TimeZone = .current,
    ) {
        self.id = id
        self.characterID = characterID
        self.layer = layer
        self.subjectKind = subjectKind
        self.audienceScope = audienceScope
        self.gist = gist
        self.publicSummary = publicSummary
        self.sourceMessageID = sourceMessageID
        self.supersedesFactID = supersedesFactID
        self.isGroupChat = isGroupChat
        self.isFromOwner = isFromOwner
        self.importance = importance
        self.embedding = embedding
        self.embeddingSpaceHash = embeddingSpaceHash
        self.observedAt = observedAt
        self.timeZone = timeZone
    }
}

/// Outcome returned by `MemoryIngestor.ingest(_:into:)`.
public enum MemoryIngestionOutcome: Sendable, Equatable {
    case inserted(factID: String, effectiveLayer: MemoryFactLayer)
    case mergedDuplicate(factID: String, evidenceDays: Int, promotedToSemantic: Bool)
    case corrected(supersededFactID: String, newFactID: String)
    case rejectedSensitive(category: SensitiveContentCategory)
    case rejectedAuthority(decision: WriteAuthorityDecision)
    case abortedSourceRecalled
    case abortedEmptyAfterSanitization
}

/// Outcome returned by `MemoryIngestor.updateFactGist(...)`.
public enum FactUpdateOutcome: Sendable, Equatable {
    case updated(factID: String)
    case notFound
    case rejectedSensitive(category: SensitiveContentCategory)
    case abortedEmptyAfterSanitization
}

/// Transactional memory write governance engine enforcing privacy firewalls, recall/incognito `unchanged()`
/// guards, timeline-preserving corrections (`valid_until`), `sim >= 0.90` vector deduplication with
/// `04:00` logical-day dual-day anti-hallucination promotion, and automatic embedding invalidation on gist edits.
public struct MemoryIngestor: Sendable {
    public static let duplicateSimilarityThreshold: Double = 0.90
    public static let duplicateImportanceBoost: Double = 0.08

    public let vectorBackend: any VectorIndexBackend

    public init(vectorBackend: any VectorIndexBackend = SQLiteVecVectorBackend()) {
        self.vectorBackend = vectorBackend
    }

    /// Validates, sanitizes, and atomically ingests `candidate` into `store`.
    public func ingest(
        _ candidate: MemoryFactCandidate,
        into store: CharacterDatabaseStore,
    ) async throws -> MemoryIngestionOutcome {
        if let cat = MemoryPrivacyGuard.inspectSensitive(candidate.gist).category {
            return .rejectedSensitive(category: cat)
        }
        if let rawSummary = candidate.publicSummary,
           let cat = MemoryPrivacyGuard.inspectSensitive(rawSummary).category {
            return .rejectedSensitive(category: cat)
        }

        let authority = MemoryPrivacyGuard.validateWriteAuthority(
            isGroupChat: candidate.isGroupChat,
            isFromOwner: candidate.isFromOwner,
            subjectKind: candidate.subjectKind,
            text: candidate.gist,
        )
        guard authority == .allowed else { return .rejectedAuthority(decision: authority) }

        let cleanGist = MemoryPrivacyGuard.sanitizeMemoryGist(candidate.gist)
        guard !cleanGist.isEmpty else { return .abortedEmptyAfterSanitization }
        let cleanSummary: String? = candidate.publicSummary.flatMap { raw in
            let s = MemoryPrivacyGuard.sanitizeMemoryGist(raw)
            return s.isEmpty ? nil : s
        }

        let observedUnix = Int64(candidate.observedAt.timeIntervalSince1970.rounded(.down))
        let clampedImportance = min(1.0, max(0.0, candidate.importance))

        return try await store.write { db in
            // 1. Transactional unchanged() guard against recalled, incognito, or tombstoned source messages.
            if let sourceID = candidate.sourceMessageID,
               try !Self.isSourceMessageIntact(in: db, characterID: candidate.characterID, messageID: sourceID) {
                return .abortedSourceRecalled
            }

            // 2. Natural-language instant correction: expire old fact via valid_until (never hard-delete history).
            if let supersededID = candidate.supersedesFactID {
                let oldLayer: String? = try String.fetchOne(
                    db,
                    sql: "SELECT layer FROM memory_facts WHERE id = ? AND character_id = ? AND valid_until IS NULL",
                    arguments: [supersededID, candidate.characterID],
                )
                try db.execute(
                    sql: """
                    UPDATE memory_facts SET valid_until = ?, updated_at = ?
                    WHERE id = ? AND character_id = ? AND valid_until IS NULL
                    """,
                    arguments: [observedUnix, observedUnix, supersededID, candidate.characterID],
                )
                let effectiveLayer: MemoryFactLayer = (candidate.layer == .semantic && oldLayer != "semantic")
                    ? .episodic : candidate.layer
                try insertFactRow(
                    in: db, candidate: candidate, effectiveLayer: effectiveLayer,
                    cleanGist: cleanGist, cleanSummary: cleanSummary,
                    observedUnix: observedUnix, importance: clampedImportance,
                )
                return .corrected(supersededFactID: supersededID, newFactID: candidate.id)
            }

            // 3. Vector deduplication (sim >= 0.90) + 04:00 logical-day evidence counter + semantic promotion.
            if candidate.layer != .seed,
               let vector = candidate.embedding,
               let spaceHash = candidate.embeddingSpaceHash,
               let merged = try attemptDuplicateMerge(
                   in: db, candidate: candidate, vector: vector, spaceHash: spaceHash,
                   observedUnix: observedUnix, importance: clampedImportance,
               ) {
                return merged
            }

            // 4. Dual-day anti-hallucination gate: single-day semantic requests stage as episodic; seed is exempt.
            let effectiveLayer: MemoryFactLayer = (candidate.layer == .semantic) ? .episodic : candidate.layer
            try insertFactRow(
                in: db, candidate: candidate, effectiveLayer: effectiveLayer,
                cleanGist: cleanGist, cleanSummary: cleanSummary,
                observedUnix: observedUnix, importance: clampedImportance,
            )
            return .inserted(factID: candidate.id, effectiveLayer: effectiveLayer)
        }
    }

    /// Updates a fact's `gist` and `segmented_text` (triggering `trg_memory_facts_au` FTS5 sync)
    /// while unconditionally clearing its stale vector embedding so it is re-indexed cleanly.
    public func updateFactGist(
        in store: CharacterDatabaseStore,
        characterID: String,
        factID: String,
        newGist: String,
        now: Date = Date(),
    ) async throws -> FactUpdateOutcome {
        if let cat = MemoryPrivacyGuard.inspectSensitive(newGist).category {
            return .rejectedSensitive(category: cat)
        }
        let cleanGist = MemoryPrivacyGuard.sanitizeMemoryGist(newGist)
        guard !cleanGist.isEmpty else { return .abortedEmptyAfterSanitization }

        let segmented = NLTokenizerSegmenter.segment(cleanGist)
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))

        return try await store.write { db in
            try db.execute(
                sql: """
                UPDATE memory_facts
                SET gist = ?, segmented_text = ?,
                    embedding = NULL, embedding_space_hash = NULL, embedding_dim = NULL, updated_at = ?
                WHERE id = ? AND character_id = ?
                """,
                arguments: [cleanGist, segmented, nowUnix, factID, characterID],
            )
            return db.changesCount > 0 ? .updated(factID: factID) : .notFound
        }
    }

    // MARK: - Transactional Helpers

    private static func isSourceMessageIntact(in db: Database, characterID: String, messageID: String) throws -> Bool {
        guard let row = try Row.fetchOne(
            db,
            sql: """
            SELECT m.is_recalled, m.is_incognito,
                   EXISTS(
                       SELECT 1 FROM memory_deletions d
                       WHERE d.character_id = m.character_id AND d.target_kind = 'message' AND d.target_id = m.id
                   ) AS tombstoned
            FROM messages m
            WHERE m.id = ? AND m.character_id = ?
            """,
            arguments: [messageID, characterID],
        ) else {
            return false
        }
        return (row["is_recalled"] as Int) == 0
            && (row["is_incognito"] as Int) == 0
            && (row["tombstoned"] as Int) == 0
    }

    private func attemptDuplicateMerge(
        in db: Database,
        candidate: MemoryFactCandidate,
        vector: [Float],
        spaceHash: String,
        observedUnix: Int64,
        importance: Double,
    ) throws -> MemoryIngestionOutcome? {
        let neighbors = try vectorBackend.searchCosine(
            in: db, characterID: candidate.characterID, queryVector: vector,
            spaceHash: spaceHash, allowedScopes: [candidate.audienceScope], limit: 10,
        )

        for match in neighbors where match.similarity >= Self.duplicateSimilarityThreshold {
            guard let row = try Row.fetchOne(
                db,
                sql: """
                SELECT layer, importance, evidence_days, updated_at FROM memory_facts
                WHERE id = ? AND character_id = ? AND subject_kind = ?
                  AND valid_until IS NULL AND layer IN ('episodic', 'semantic')
                """,
                arguments: [match.factID, candidate.characterID, candidate.subjectKind],
            ) else {
                continue
            }

            let existingLayer: String = row["layer"]
            let existingImportance: Double = row["importance"]
            let existingDays: Int = row["evidence_days"]
            let existingUpdatedAt: Int64 = row["updated_at"]

            let existingDay = Self.logicalDayKey(
                for: Date(timeIntervalSince1970: TimeInterval(existingUpdatedAt)), timeZone: candidate.timeZone,
            )
            let observedDay = Self.logicalDayKey(for: candidate.observedAt, timeZone: candidate.timeZone)
            let nextDays = (existingDay != observedDay) ? (existingDays + 1) : existingDays
            let nextImportance = min(1.0, max(existingImportance, importance) + Self.duplicateImportanceBoost)
            let promoted = existingLayer == "episodic" && nextDays >= 2 && candidate.layer == .semantic
            let nextLayer = promoted ? MemoryFactLayer.semantic.rawValue : existingLayer
            let nextUpdatedAt = max(existingUpdatedAt, observedUnix)

            try db.execute(
                sql: """
                UPDATE memory_facts SET layer = ?, importance = ?, evidence_days = ?, updated_at = ?
                WHERE id = ? AND character_id = ?
                """,
                arguments: [nextLayer, nextImportance, nextDays, nextUpdatedAt, match.factID, candidate.characterID],
            )
            return .mergedDuplicate(factID: match.factID, evidenceDays: nextDays, promotedToSemantic: promoted)
        }
        return nil
    }

    private func insertFactRow(
        in db: Database,
        candidate: MemoryFactCandidate,
        effectiveLayer: MemoryFactLayer,
        cleanGist: String,
        cleanSummary: String?,
        observedUnix: Int64,
        importance: Double,
    ) throws {
        let segmented = try NLTokenizerSegmenter.indexFact(
            in: db, factID: candidate.id, characterID: candidate.characterID, rawText: cleanGist,
        )
        try db.execute(
            sql: """
            INSERT INTO memory_facts (
                id, character_id, layer, subject_kind, audience_scope,
                gist, public_summary, segmented_text, source_message_id,
                valid_from, valid_until, importance, evidence_days, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, 1, ?)
            """,
            arguments: [
                candidate.id, candidate.characterID, effectiveLayer.rawValue,
                candidate.subjectKind, candidate.audienceScope, cleanGist, cleanSummary,
                segmented, candidate.sourceMessageID, observedUnix, importance, observedUnix,
            ],
        )
        if let vector = candidate.embedding, let spaceHash = candidate.embeddingSpaceHash {
            try vectorBackend.upsertEmbedding(in: db, factID: candidate.id, vector: vector, spaceHash: spaceHash)
        }
    }

    private static func logicalDayKey(for date: Date, timeZone: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day, .hour], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day, let h = comps.hour,
              let noon = cal.date(from: DateComponents(timeZone: timeZone, year: y, month: m, day: d, hour: 12))
        else { return 0 }
        let target = h < TimelineParser
            .logicalDayStartHour ? (cal.date(byAdding: .day, value: -1, to: noon) ?? noon) : noon
        let lc = cal.dateComponents([.year, .month, .day], from: target)
        return (lc.year ?? 0) * 10000 + (lc.month ?? 0) * 100 + (lc.day ?? 0)
    }
}
