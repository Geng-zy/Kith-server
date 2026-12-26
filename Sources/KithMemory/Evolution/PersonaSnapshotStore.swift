// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts

/// Transactional repository for the 5-dimensional dynamic persona layer, pin protection,
/// full-version snapshots, and tombstone-filtered one-click rollback.
public enum PersonaSnapshotStore: Sendable {
    public static let maxChangesPerEvolution = 3
    public static let defaultOwnerScopes: [String] = ["private_owner", "shared_group"]

    /// Lists traits visible to `allowedScopes` (defaults to both scopes for 1v1 owner DM).
    public static func listTraits(
        in store: CharacterDatabaseStore,
        characterID: String,
        allowedScopes: [String] = defaultOwnerScopes,
    ) async throws -> [PersonaDynamicTrait] {
        guard !allowedScopes.isEmpty else { return [] }
        return try await store.read { db in
            try PersonaSnapshotSupport.fetchTraits(in: db, characterID: characterID, allowedScopes: allowedScopes)
        }
    }

    /// Manually creates or edits a trait, enforcing privacy checks and pinning (`is_pinned = 1`).
    public static func upsertManualTrait(
        in store: CharacterDatabaseStore,
        id: String = UUID().uuidString,
        characterID: String,
        dimension: PersonaTraitDimension,
        content: String,
        audienceScope: String = "private_owner",
        now: Date = Date(),
    ) async throws -> PersonaDynamicTrait {
        let cleanContent = try PersonaSnapshotSupport.validateManualInput(
            content: content,
            audienceScope: audienceScope,
        )
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            try db.execute(
                sql: """
                INSERT INTO persona_dynamic_traits (
                    id, character_id, dimension, content, audience_scope,
                    is_pinned, source_evolution_id, updated_at
                ) VALUES (?, ?, ?, ?, ?, 1, NULL, ?)
                ON CONFLICT(id) DO UPDATE SET
                    dimension = excluded.dimension, content = excluded.content,
                    audience_scope = excluded.audience_scope, is_pinned = 1,
                    source_evolution_id = NULL, updated_at = excluded.updated_at
                WHERE persona_dynamic_traits.character_id = excluded.character_id
                """,
                arguments: [id, characterID, dimension.rawValue, cleanContent, audienceScope, nowUnix],
            )
            return PersonaDynamicTrait(
                id: id, characterID: characterID, dimension: dimension, content: cleanContent,
                audienceScope: audienceScope, isPinned: true, sourceEvolutionID: nil, updatedAt: nowUnix,
            )
        }
    }

    /// Explicitly locks or unlocks a trait against automatic evolution overwrites.
    public static func setPinned(
        in store: CharacterDatabaseStore, characterID: String, traitID: String, isPinned: Bool, now: Date = Date(),
    ) async throws -> Bool {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            try db.execute(
                sql: "UPDATE persona_dynamic_traits SET is_pinned = ?, updated_at = ? WHERE id = ? AND character_id = ?",
                arguments: [isPinned ? 1 : 0, nowUnix, traitID, characterID],
            )
            return db.changesCount > 0
        }
    }

    /// Deletes a trait and records an idempotent `'trait'` tombstone in `memory_deletions`.
    public static func deleteTraitWithTombstone(
        in store: CharacterDatabaseStore, characterID: String, traitID: String, now: Date = Date(),
    ) async throws -> Bool {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            try db.execute(
                sql: "DELETE FROM persona_dynamic_traits WHERE id = ? AND character_id = ?",
                arguments: [traitID, characterID],
            )
            let deleted = db.changesCount > 0
            try db.execute(
                sql: """
                INSERT OR IGNORE INTO memory_deletions (tombstone_id, character_id, target_kind, target_id, deleted_at)
                VALUES (?, ?, 'trait', ?, ?)
                """,
                arguments: [UUID().uuidString, characterID, traitID, nowUnix],
            )
            return deleted
        }
    }

    /// Atomically applies at most `maxChangesPerEvolution` safe, non-pinned changes with full-version snapshots.
    public static func commitEvolutionProposal(
        in store: CharacterDatabaseStore, characterID: String, proposal: PersonaEvolutionProposal, now: Date = Date(),
    ) async throws -> EvolutionCommitResult {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            let current = try PersonaSnapshotSupport.fetchTraits(
                in: db, characterID: characterID, allowedScopes: defaultOwnerScopes,
            )
            let existingByID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
            let tombstones = try PersonaSnapshotSupport.fetchTraitTombstones(in: db, characterID: characterID)

            let filtered = PersonaSnapshotSupport.filterChanges(
                proposal.changes, existingByID: existingByID, tombstones: tombstones,
                maxChanges: maxChangesPerEvolution,
            )
            guard !filtered.accepted.isEmpty else {
                return EvolutionCommitResult(
                    appliedChangeCount: 0, skippedOverCapCount: filtered.skippedOverCap,
                    skippedPinnedCount: filtered.skippedPinned, skippedUnsafeCount: filtered.skippedUnsafe,
                    baselineSnapshotVersion: nil, newSnapshotVersion: nil,
                )
            }

            let maxVer = try PersonaSnapshotSupport.maxSnapshotVersion(in: db, characterID: characterID)
            if maxVer == nil {
                try PersonaSnapshotSupport.insertSnapshot(
                    in: db, characterID: characterID, versionNumber: 0,
                    traits: current, summary: "baseline", createdAt: nowUnix,
                )
            }
            let nextVersion = (maxVer ?? 0) + 1
            for change in filtered.accepted {
                try PersonaSnapshotSupport.applyAcceptedChange(
                    change, in: db, characterID: characterID, evolutionID: proposal.evolutionID, nowUnix: nowUnix,
                )
            }

            let updated = try PersonaSnapshotSupport.fetchTraits(
                in: db, characterID: characterID, allowedScopes: defaultOwnerScopes,
            )
            try PersonaSnapshotSupport.insertSnapshot(
                in: db, characterID: characterID, versionNumber: nextVersion,
                traits: updated, summary: proposal.summary, createdAt: nowUnix,
            )
            try db.execute(
                sql: """
                INSERT INTO evolution_state (character_id, turns_since_evolution, pending_review, unread_growth_dot, updated_at)
                VALUES (?, 0, 0, 1, ?)
                ON CONFLICT(character_id) DO UPDATE SET unread_growth_dot = 1, updated_at = excluded.updated_at
                """,
                arguments: [characterID, nowUnix],
            )
            return EvolutionCommitResult(
                appliedChangeCount: filtered.accepted.count, skippedOverCapCount: filtered.skippedOverCap,
                skippedPinnedCount: filtered.skippedPinned, skippedUnsafeCount: filtered.skippedUnsafe,
                baselineSnapshotVersion: maxVer == nil ? 0 : nil, newSnapshotVersion: nextVersion,
            )
        }
    }

    /// Atomically rolls back to `versionNumber`, stripping any trait IDs present in `memory_deletions`.
    public static func rollbackToSnapshot(
        in store: CharacterDatabaseStore, characterID: String, versionNumber: Int, now: Date = Date(),
    ) async throws -> SnapshotRollbackResult {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            guard let json = try String.fetchOne(
                db,
                sql: "SELECT traits_json FROM persona_snapshots WHERE character_id = ? AND version_number = ?",
                arguments: [characterID, versionNumber],
            ) else {
                throw KithDomainError(
                    code: .storagePersistenceFailure,
                    userFacingSummaryKey: "memory.error.snapshot_not_found",
                    diagnosticDetail: "Snapshot version \(versionNumber) not found.",
                )
            }
            let snapshotTraits = try PersonaSnapshotSupport.decodeTraits(from: json)
            let tombstones = try PersonaSnapshotSupport.fetchTraitTombstones(in: db, characterID: characterID)
            let filteredIDs = snapshotTraits.filter { tombstones.contains($0.id) }.map(\.id)
            let restored = snapshotTraits.filter { !tombstones.contains($0.id) }

            try PersonaSnapshotSupport.replaceAllTraits(in: db, characterID: characterID, with: restored)

            let nextVersion = try (PersonaSnapshotSupport
                .maxSnapshotVersion(in: db, characterID: characterID) ?? versionNumber) + 1
            try PersonaSnapshotSupport.insertSnapshot(
                in: db, characterID: characterID, versionNumber: nextVersion,
                traits: restored, summary: "rollback:v\(versionNumber)", createdAt: nowUnix,
            )
            return SnapshotRollbackResult(
                targetVersionNumber: versionNumber, newSnapshotVersion: nextVersion,
                restoredTraitCount: restored.count, filteredTombstonedIDs: filteredIDs,
            )
        }
    }

    /// Lists all snapshots for `characterID` in ascending version order.
    public static func listSnapshots(
        in store: CharacterDatabaseStore, characterID: String,
    ) async throws -> [PersonaSnapshotRecord] {
        try await store.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, character_id, version_number, traits_json, summary, created_at
                FROM persona_snapshots WHERE character_id = ? ORDER BY version_number ASC
                """,
                arguments: [characterID],
            )
            return try rows.map { row in
                try PersonaSnapshotRecord(
                    id: row["id"], characterID: row["character_id"], versionNumber: row["version_number"],
                    traits: PersonaSnapshotSupport.decodeTraits(from: row["traits_json"]),
                    summary: row["summary"], createdAt: row["created_at"],
                )
            }
        }
    }

    /// Loads current `evolution_state` row for `characterID`, if initialized.
    public static func loadEvolutionState(
        in store: CharacterDatabaseStore, characterID: String,
    ) async throws -> EvolutionStateRecord? {
        try await store.read { db in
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

    /// Clears `evolution_state.unread_growth_dot` after the user reviews the evolution drawer.
    public static func clearUnreadGrowthDot(
        in store: CharacterDatabaseStore, characterID: String, now: Date = Date(),
    ) async throws {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        try await store.write { db in
            try db.execute(
                sql: "UPDATE evolution_state SET unread_growth_dot = 0, updated_at = ? WHERE character_id = ?",
                arguments: [nowUnix, characterID],
            )
        }
    }
}
