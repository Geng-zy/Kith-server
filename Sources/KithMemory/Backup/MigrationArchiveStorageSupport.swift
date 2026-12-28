// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import GRDB
import KithContracts
import KithCore

/// Internal filesystem allowlist, atomic `0600` I/O, SQLite integrity checks,
/// and tombstone replay helpers shared by `EncryptedMigrationArchive`.
enum MigrationArchiveStorageSupport: Sendable {
    struct TombstoneRow: Sendable {
        let tombstoneID, characterID, targetKind, targetID: String
        let deletedAt: Int64
    }

    static func resolveAllowedDestination(relativePath: String, in paths: KithPaths) throws -> URL {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"),
              !relativePath.contains("\\"), !relativePath.contains("..") else {
            throw traversalError("Archive path '\(relativePath)' contains forbidden traversal syntax.")
        }
        let hasControl = relativePath.unicodeScalars.contains { s in
            s.value < 0x20 || s.value == 0x7F || (s.value >= 0x80 && s.value <= 0x9F)
        }
        guard !hasControl else { throw traversalError("Archive path contains forbidden control scalars.") }

        switch relativePath {
        case "shared/owner_card.json": return paths.ownerCardFile
        case "config/settings.json": return paths.settingsFile
        case "config/secrets.enc": return paths.secretsFile
        default:
            let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0] == "characters" else {
                throw traversalError("Archive path '\(relativePath)' is outside the strict restore allowlist.")
            }
            let charDir = try paths.characterDirectory(for: parts[1])
            let fileName = parts[2]
            let validFile = fileName == CharacterDatabaseStore.databaseFileName
                || (fileName.hasSuffix(".json") && !fileName.hasPrefix(".") && fileName.count > 5)
            guard validFile else {
                throw traversalError("Archive character file '\(fileName)' is not allowed.")
            }
            return charDir.appendingPathComponent(fileName, isDirectory: false)
        }
    }

    static func isRegularFile(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    static func atomicWriteMode0600(data: Data, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(".kith-mig-\(UUID().uuidString).tmp", isDirectory: false)
        let fd = Darwin.open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            throw persistenceError("Failed creating 0600 temp file (errno=\(errno)).")
        }
        var renamed = false
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !renamed { _ = Darwin.unlink(tempURL.path) }
        }
        guard Darwin.fchmod(fd, mode_t(0o600)) == 0 else {
            throw persistenceError("Failed to enforce 0600 permissions on temp file (errno=\(errno)).")
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 { written += n } else if n == -1, errno == EINTR { continue } else {
                    throw persistenceError("Write failed (errno=\(errno)).")
                }
            }
        }
        guard Darwin.fsync(fd) == 0 else {
            throw persistenceError("Failed to fsync temp file before rename (errno=\(errno)).")
        }
        guard Darwin.close(fd) == 0 else {
            closed = true
            throw persistenceError("Failed to close temp file before rename (errno=\(errno)).")
        }
        closed = true
        guard Darwin.rename(tempURL.path, destination.path) == 0 else {
            throw persistenceError("Atomic rename failed (errno=\(errno)).")
        }
        renamed = true
    }

    static func vacuumInto(store: CharacterDatabaseStore, targetURL: URL) async throws {
        try await store.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
            try db.execute(sql: "VACUUM INTO ?", arguments: [targetURL.path])
        }
    }

    static func verifySQLiteReadOnly(at url: URL) throws {
        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        let (check, userVer) = try queue.read { db in
            try (
                String.fetchOne(db, sql: "PRAGMA quick_check"),
                Int32.fetchOne(db, sql: "PRAGMA user_version") ?? 0,
            )
        }
        try queue.close()
        guard check == "ok" else {
            throw persistenceError("Staged SQLite PRAGMA quick_check failed: \(check ?? "nil").")
        }
        guard userVer <= DatabaseMigrations.currentSchemaVersion else {
            throw KithDomainError(
                code: .storagePersistenceFailure, userFacingSummaryKey: "error.memory.schema_downgrade_refused",
                diagnosticDetail: "Staged SQLite user_version=\(userVer) exceeds runtime=\(DatabaseMigrations.currentSchemaVersion).",
            )
        }
    }

    static func readTombstones(from store: CharacterDatabaseStore, characterID: String) async throws -> [TombstoneRow] {
        try await store.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT tombstone_id, character_id, target_kind, target_id, deleted_at
                FROM memory_deletions WHERE character_id = ?
                """,
                arguments: [characterID],
            ).map { row in
                TombstoneRow(
                    tombstoneID: row["tombstone_id"], characterID: row["character_id"],
                    targetKind: row["target_kind"], targetID: row["target_id"], deletedAt: row["deleted_at"],
                )
            }
        }
    }

    static func replayTombstones(
        in store: CharacterDatabaseStore,
        characterID: String,
        inherited: [TombstoneRow],
    ) async throws -> Int {
        try await store.write { db in
            for row in inherited {
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO memory_deletions (tombstone_id, character_id, target_kind, target_id, deleted_at)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [row.tombstoneID, row.characterID, row.targetKind, row.targetID, row.deletedAt],
                )
            }
            let allTombstones = try Row.fetchAll(
                db,
                sql: "SELECT target_kind, target_id FROM memory_deletions WHERE character_id = ?",
                arguments: [characterID],
            )
            for row in allTombstones {
                let kind: String = row["target_kind"]
                let targetID: String = row["target_id"]
                switch kind {
                case "fact":
                    try db.execute(
                        sql: "DELETE FROM memory_edges WHERE character_id = ? AND fact_id = ?",
                        arguments: [characterID, targetID],
                    )
                    try db.execute(
                        sql: "DELETE FROM memory_facts WHERE character_id = ? AND id = ?",
                        arguments: [characterID, targetID],
                    )
                case "trait":
                    try db.execute(
                        sql: "DELETE FROM persona_dynamic_traits WHERE character_id = ? AND id = ?",
                        arguments: [characterID, targetID],
                    )
                case "message":
                    try db.execute(
                        sql: "UPDATE messages SET is_recalled = 1 WHERE character_id = ? AND id = ?",
                        arguments: [characterID, targetID],
                    )
                    try db.execute(
                        sql: "DELETE FROM memory_edges WHERE character_id = ? AND source_message_id = ?",
                        arguments: [characterID, targetID],
                    )
                    try db.execute(
                        sql: "DELETE FROM memory_facts WHERE character_id = ? AND source_message_id = ?",
                        arguments: [characterID, targetID],
                    )
                default:
                    continue
                }
            }
            return allTombstones.count
        }
    }

    static func makeTempDir(prefix: String, fileManager: FileManager) throws -> URL {
        let dir = fileManager.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: dir.path)
        return dir
    }

    static func removeDirectoryBestEffort(_ dir: URL, fileManager: FileManager) {
        guard fileManager.fileExists(atPath: dir.path) else { return }
        do {
            try fileManager.removeItem(at: dir)
        } catch {
            // Best-effort cleanup of isolated temp staging directory; never masks primary outcome.
        }
    }

    private static func traversalError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .securityPathTraversal, userFacingSummaryKey: "error.security.path_traversal",
            diagnosticDetail: detail,
        )
    }

    private static func persistenceError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .storagePersistenceFailure, userFacingSummaryKey: "backup.error.write_failed",
            diagnosticDetail: detail,
        )
    }
}
