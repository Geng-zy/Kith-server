// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import GRDB
import KithContracts
import KithCore

/// Summary returned by `FreshStartService.resetCharacterRuntimeState(...)`.
public struct FreshStartResult: Sendable, Equatable {
    public let safetySnapshot: SnapshotRecord
    public let clearedTables: [String]
    public let preservedTombstoneCount: Int

    public init(safetySnapshot: SnapshotRecord, clearedTables: [String], preservedTombstoneCount: Int) {
        self.safetySnapshot = safetySnapshot
        self.clearedTables = clearedTables
        self.preservedTombstoneCount = preservedTombstoneCount
    }
}

/// Resets a character's conversational history, memories, dynamic persona traits, evolution state,
/// and scheduled tasks while mandating a verified `pre-fresh-start` safety snapshot beforehand and
/// strictly preserving `memory_deletions` tombstones, core profile/IM binding files, and `owner_card.json`.
public enum FreshStartService: Sendable {
    public static let runtimeTablesToClear: [String] = [
        "scheduled_tasks",
        "memory_edges",
        "memory_facts",
        "memory_entities",
        "messages",
        "persona_dynamic_traits",
        "persona_snapshots",
        "evolution_state",
    ]

    public static func resetCharacterRuntimeState(
        store: CharacterDatabaseStore,
        characterID: String,
        paths: KithPaths,
        now: Date = Date(),
        fileManager: FileManager = .default,
    ) async throws -> FreshStartResult {
        // 1. Mandatory pre-fresh-start safety snapshot; abort immediately on failure before wiping anything.
        let snapshot = try await RollingSnapshotManager.createSnapshot(
            for: store,
            characterID: characterID,
            paths: paths,
            kind: .preFreshStart,
            now: now,
            fileManager: fileManager,
        )

        // 2. Atomically wipe the 8 runtime tables in one transaction while preserving memory_deletions tombstones.
        let preservedTombstones = try await store.write { db in
            try db.execute(sql: "DELETE FROM scheduled_tasks")
            try db.execute(sql: "DELETE FROM memory_edges")
            try db.execute(sql: "DELETE FROM memory_facts")
            try db.execute(sql: "DELETE FROM memory_entities")
            try db.execute(sql: "DELETE FROM messages")
            try db.execute(sql: "DELETE FROM persona_dynamic_traits")
            try db.execute(sql: "DELETE FROM persona_snapshots")
            try db.execute(sql: "DELETE FROM evolution_state")

            // Verify trigger trg_memory_facts_ad cleanly zeroed memory_facts_fts inside the same transaction.
            let remainingFTS = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts_fts") ?? 0
            guard remainingFTS == 0 else {
                throw KithDomainError(
                    code: .storagePersistenceFailure,
                    userFacingSummaryKey: "backup.error.fresh_start_fts_residual",
                    diagnosticDetail: "Expected memory_facts_fts to be empty after fresh start, found \(remainingFTS).",
                )
            }

            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_deletions") ?? 0
        }

        // 3. Truncate WAL so erased conversation and memory payloads do not linger in -wal files.
        try await store.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }

        return FreshStartResult(
            safetySnapshot: snapshot,
            clearedTables: runtimeTablesToClear,
            preservedTombstoneCount: preservedTombstones,
        )
    }
}
