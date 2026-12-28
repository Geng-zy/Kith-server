// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts

/// Deletion strategy for message-level regret cleanup.
public enum MessageRegretMode: String, Sendable, Equatable, Codable {
    /// Physically removes the message row so foreign keys (`ON DELETE CASCADE`) and triggers
    /// atomically remove derived `memory_facts`, `memory_facts_fts`, `memory_edges`, and vectors.
    case physicalDelete
    /// Keeps the message row marked `is_recalled = 1` with `body = ""` while explicitly purging
    /// all derived `memory_facts`, `memory_facts_fts`, `memory_edges`, and vectors.
    case softRecall
}

/// Summary of an atomic regret cascade cleanup and tombstone recording transaction.
public struct RegretCleanupReport: Sendable, Equatable {
    public let messageID: String
    public let mode: MessageRegretMode
    public let messageAffected: Bool
    public let deletedFactIDs: [String]
    public let tombstonesRecorded: Int

    public init(
        messageID: String,
        mode: MessageRegretMode,
        messageAffected: Bool,
        deletedFactIDs: [String],
        tombstonesRecorded: Int,
    ) {
        self.messageID = messageID
        self.mode = mode
        self.messageAffected = messageAffected
        self.deletedFactIDs = deletedFactIDs
        self.tombstonesRecorded = tombstonesRecorded
    }
}

/// Atomic GRDB transactional cleaner for message regret (delete/recall) and single-fact undo,
/// recording idempotent `memory_deletions` tombstones to prevent backup/snapshot resurrection.
public enum RegretCascadeCleaner: Sendable {
    /// Atomically deletes or soft-recalls `messageID`, cascades/purges all derived facts, FTS5 entries,
    /// vectors, and graph edges, and writes idempotent `memory_deletions` tombstones in one transaction.
    public static func applyMessageRegret(
        in store: CharacterDatabaseStore,
        characterID: String,
        messageID: String,
        mode: MessageRegretMode,
        now: Date = Date(),
    ) async throws -> RegretCleanupReport {
        guard !characterID.isEmpty, !messageID.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.memory.invalid_regret_target",
                diagnosticDetail: "characterID and messageID must be non-empty for regret cleanup.",
            )
        }

        let deletedAt = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            let derivedFactIDs = try String.fetchAll(
                db,
                sql: """
                SELECT id FROM memory_facts
                WHERE character_id = ? AND source_message_id = ?
                ORDER BY id ASC
                """,
                arguments: [characterID, messageID],
            )

            let messageAffected: Bool
            switch mode {
            case .physicalDelete:
                try db.execute(
                    sql: "DELETE FROM messages WHERE id = ? AND character_id = ?",
                    arguments: [messageID, characterID],
                )
                messageAffected = db.changesCount > 0

            case .softRecall:
                try db.execute(
                    sql: "UPDATE messages SET is_recalled = 1, body = '' WHERE id = ? AND character_id = ?",
                    arguments: [messageID, characterID],
                )
                messageAffected = db.changesCount > 0
                try db.execute(
                    sql: "DELETE FROM memory_edges WHERE character_id = ? AND source_message_id = ?",
                    arguments: [characterID, messageID],
                )
                // Deleting memory_facts cascades edges via fact_id, fires trg_memory_facts_ad (FTS5), and drops
                // embeddings.
                try db.execute(
                    sql: "DELETE FROM memory_facts WHERE character_id = ? AND source_message_id = ?",
                    arguments: [characterID, messageID],
                )
            }

            var tombstones = 0
            if try insertTombstone(
                in: db, characterID: characterID, targetKind: "message", targetID: messageID, deletedAt: deletedAt,
            ) {
                tombstones += 1
            }
            for factID in derivedFactIDs {
                let inserted = try insertTombstone(
                    in: db, characterID: characterID, targetKind: "fact", targetID: factID, deletedAt: deletedAt,
                )
                if inserted {
                    tombstones += 1
                }
            }

            return RegretCleanupReport(
                messageID: messageID,
                mode: mode,
                messageAffected: messageAffected,
                deletedFactIDs: derivedFactIDs,
                tombstonesRecorded: tombstones,
            )
        }
    }

    /// Atomically removes a single memory fact (cascading FTS5, edges, and embedding) and records its tombstone.
    @discardableResult
    public static func deleteFactWithTombstone(
        in store: CharacterDatabaseStore,
        characterID: String,
        factID: String,
        now: Date = Date(),
    ) async throws -> Bool {
        guard !characterID.isEmpty, !factID.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.memory.invalid_regret_target",
                diagnosticDetail: "characterID and factID must be non-empty for fact deletion.",
            )
        }

        let deletedAt = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            try db.execute(
                sql: "DELETE FROM memory_facts WHERE id = ? AND character_id = ?",
                arguments: [factID, characterID],
            )
            let deleted = db.changesCount > 0
            _ = try insertTombstone(
                in: db, characterID: characterID, targetKind: "fact", targetID: factID, deletedAt: deletedAt,
            )
            return deleted
        }
    }

    private static func insertTombstone(
        in db: Database,
        characterID: String,
        targetKind: String,
        targetID: String,
        deletedAt: Int64,
    ) throws -> Bool {
        try db.execute(
            sql: """
            INSERT OR IGNORE INTO memory_deletions (
                tombstone_id, character_id, target_kind, target_id, deleted_at
            ) VALUES (?, ?, ?, ?, ?)
            """,
            arguments: [UUID().uuidString, characterID, targetKind, targetID, deletedAt],
        )
        return db.changesCount > 0
    }
}
