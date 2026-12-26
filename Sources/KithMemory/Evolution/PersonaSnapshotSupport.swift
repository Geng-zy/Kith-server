// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts

/// Internal SQL & JSON persistence primitives shared by `PersonaSnapshotStore` and evolution engines.
enum PersonaSnapshotSupport: Sendable {
    static let validScopes: Set<String> = ["private_owner", "shared_group"]

    static func validateManualInput(content: String, audienceScope: String) throws -> String {
        guard validScopes.contains(audienceScope) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "memory.error.invalid_scope",
                diagnosticDetail: "Invalid audience_scope for dynamic trait.",
            )
        }
        if let category = MemoryPrivacyGuard.inspectSensitive(content).category {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "memory.error.sensitive_content_blocked",
                diagnosticDetail: "Sensitive trait content blocked (\(category.rawValue)).",
            )
        }
        let clean = MemoryPrivacyGuard.sanitizeMemoryGist(content)
        guard !clean.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "memory.error.empty_content",
                diagnosticDetail: "Trait content is empty after sanitization.",
            )
        }
        return clean
    }

    static func encodeJSON(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard let text = String(bytes: data, encoding: .utf8) else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "memory.error.snapshot_encode_failed",
                diagnosticDetail: "UTF-8 JSON encoding failed.",
            )
        }
        return text
    }

    static func decodeTraits(from json: String) throws -> [PersonaDynamicTrait] {
        try JSONDecoder().decode([PersonaDynamicTrait].self, from: Data(json.utf8))
    }

    static func fetchTraits(
        in db: Database,
        characterID: String,
        allowedScopes: [String],
    ) throws -> [PersonaDynamicTrait] {
        let scopesJSON = try encodeJSON(allowedScopes)
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT id, character_id, dimension, content, audience_scope, is_pinned, source_evolution_id, updated_at
            FROM persona_dynamic_traits
            WHERE character_id = ? AND audience_scope IN (SELECT value FROM json_each(?))
            ORDER BY dimension ASC, updated_at DESC, id ASC
            """,
            arguments: [characterID, scopesJSON],
        )
        return rows.compactMap { row in
            guard let dim = PersonaTraitDimension(rawValue: row["dimension"] as String) else { return nil }
            return PersonaDynamicTrait(
                id: row["id"], characterID: row["character_id"], dimension: dim, content: row["content"],
                audienceScope: row["audience_scope"], isPinned: (row["is_pinned"] as Int) == 1,
                sourceEvolutionID: row["source_evolution_id"], updatedAt: row["updated_at"],
            )
        }
    }

    static func fetchTraitTombstones(in db: Database, characterID: String) throws -> Set<String> {
        let ids = try String.fetchAll(
            db,
            sql: "SELECT target_id FROM memory_deletions WHERE character_id = ? AND target_kind = 'trait'",
            arguments: [characterID],
        )
        return Set(ids)
    }

    static func maxSnapshotVersion(in db: Database, characterID: String) throws -> Int? {
        try Int.fetchOne(
            db,
            sql: "SELECT MAX(version_number) FROM persona_snapshots WHERE character_id = ?",
            arguments: [characterID],
        )
    }

    static func insertSnapshot(
        in db: Database,
        characterID: String,
        versionNumber: Int,
        traits: [PersonaDynamicTrait],
        summary: String,
        createdAt: Int64,
    ) throws {
        let json = try encodeJSON(traits)
        try db.execute(
            sql: """
            INSERT INTO persona_snapshots (id, character_id, version_number, traits_json, summary, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            arguments: [UUID().uuidString, characterID, versionNumber, json, summary, createdAt],
        )
    }

    static func applyAcceptedChange(
        _ change: TraitChangeProposal,
        in db: Database,
        characterID: String,
        evolutionID: String,
        nowUnix: Int64,
    ) throws {
        switch change {
        case let .upsert(traitID, dimension, content, scope):
            try db.execute(
                sql: """
                INSERT INTO persona_dynamic_traits (
                    id, character_id, dimension, content, audience_scope,
                    is_pinned, source_evolution_id, updated_at
                ) VALUES (?, ?, ?, ?, ?, 0, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    dimension = excluded.dimension, content = excluded.content,
                    audience_scope = excluded.audience_scope,
                    source_evolution_id = excluded.source_evolution_id, updated_at = excluded.updated_at
                WHERE persona_dynamic_traits.is_pinned = 0
                  AND persona_dynamic_traits.character_id = excluded.character_id
                """,
                arguments: [traitID, characterID, dimension.rawValue, content, scope, evolutionID, nowUnix],
            )
        case let .remove(traitID):
            try db.execute(
                sql: "DELETE FROM persona_dynamic_traits WHERE id = ? AND character_id = ? AND is_pinned = 0",
                arguments: [traitID, characterID],
            )
        }
    }

    struct FilteredProposal {
        var accepted: [TraitChangeProposal] = []
        var skippedPinned = 0
        var skippedUnsafe = 0
        var skippedOverCap = 0
    }

    static func filterChanges(
        _ changes: [TraitChangeProposal],
        existingByID: [String: PersonaDynamicTrait],
        tombstones: Set<String>,
        maxChanges: Int,
    ) -> FilteredProposal {
        var result = FilteredProposal()
        var touchedIDs = Set<String>()
        for change in changes {
            switch change {
            case let .upsert(traitID, dimension, rawContent, scope):
                guard touchedIDs.insert(traitID).inserted else { continue }
                if existingByID[traitID]?.isPinned == true { result.skippedPinned += 1; continue }
                guard validScopes.contains(scope), !tombstones.contains(traitID),
                      !MemoryPrivacyGuard.inspectSensitive(rawContent).isBlocked else {
                    result.skippedUnsafe += 1; continue
                }
                let clean = MemoryPrivacyGuard.sanitizeMemoryGist(rawContent)
                guard !clean.isEmpty else { result.skippedUnsafe += 1; continue }
                guard result.accepted.count < maxChanges else { result.skippedOverCap += 1; continue }
                result.accepted.append(.upsert(
                    traitID: traitID,
                    dimension: dimension,
                    content: clean,
                    audienceScope: scope,
                ))
            case let .remove(traitID):
                guard touchedIDs.insert(traitID).inserted, let existing = existingByID[traitID] else { continue }
                if existing.isPinned { result.skippedPinned += 1; continue }
                guard result.accepted.count < maxChanges else { result.skippedOverCap += 1; continue }
                result.accepted.append(.remove(traitID: traitID))
            }
        }
        return result
    }

    static func replaceAllTraits(in db: Database, characterID: String, with traits: [PersonaDynamicTrait]) throws {
        try db.execute(sql: "DELETE FROM persona_dynamic_traits WHERE character_id = ?", arguments: [characterID])
        for trait in traits {
            try db.execute(
                sql: """
                INSERT INTO persona_dynamic_traits (
                    id, character_id, dimension, content, audience_scope, is_pinned, source_evolution_id, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    trait.id, characterID, trait.dimension.rawValue, trait.content,
                    trait.audienceScope, trait.isPinned ? 1 : 0, trait.sourceEvolutionID, trait.updatedAt,
                ],
            )
        }
    }

    static func fetchEvolutionState(in db: Database, characterID: String) throws -> EvolutionStateRecord? {
        guard let row = try Row.fetchOne(
            db,
            sql: """
            SELECT character_id, turns_since_evolution, last_evolved_at, last_reviewed_message_id,
                   pending_review, unread_growth_dot, updated_at
            FROM evolution_state WHERE character_id = ?
            """,
            arguments: [characterID],
        ) else { return nil }
        return EvolutionStateRecord(
            characterID: row["character_id"], turnsSinceEvolution: row["turns_since_evolution"],
            lastEvolvedAt: row["last_evolved_at"], lastReviewedMessageID: row["last_reviewed_message_id"],
            pendingReview: (row["pending_review"] as Int) == 1,
            unreadGrowthDot: (row["unread_growth_dot"] as Int) == 1, updatedAt: row["updated_at"],
        )
    }
}
