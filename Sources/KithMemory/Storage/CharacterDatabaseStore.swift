// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import GRDB
import KithContracts
import KithCore

/// Physically isolated per-character GRDB v7 SQLite store (`<KITH_ROOT>/data/characters/<char_id>/kith.sqlite`).
/// Enforces WAL concurrency, foreign keys, downgrade refusal (`user_version > current`),
/// and atomic 3-file quarantine self-healing (`kith.sqlite` + `-wal` + `-shm`) on corruption.
public final class CharacterDatabaseStore: Sendable {
    public static let databaseFileName = "kith.sqlite"

    public let characterID: String
    public let databaseURL: URL?
    public let recoveredFromCorruption: Bool
    public let quarantinedEvidencePaths: [URL]
    public let dbWriter: any DatabaseWriter

    private init(
        characterID: String,
        databaseURL: URL?,
        recoveredFromCorruption: Bool,
        quarantinedEvidencePaths: [URL],
        dbWriter: any DatabaseWriter,
    ) {
        self.characterID = characterID
        self.databaseURL = databaseURL
        self.recoveredFromCorruption = recoveredFromCorruption
        self.quarantinedEvidencePaths = quarantinedEvidencePaths
        self.dbWriter = dbWriter
    }

    /// Opens an isolated in-memory SQLite store migrated to the current schema (for deterministic unit tests).
    public static func openInMemory(characterID: String = "in-memory-test") throws -> CharacterDatabaseStore {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            try SQLiteVecVectorBackend().prepareDatabase(db)
        }
        let queue = try DatabaseQueue(configuration: config)
        try DatabaseMigrations.makeMigrator().migrate(queue)
        return CharacterDatabaseStore(
            characterID: characterID,
            databaseURL: nil,
            recoveredFromCorruption: false,
            quarantinedEvidencePaths: [],
            dbWriter: queue,
        )
    }

    /// Opens or creates the character's isolated WAL `DatabasePool` with downgrade protection and corruption recovery.
    public static func open(
        characterID: String,
        paths: KithPaths,
        logger: KithLogger? = nil,
        fileManager: FileManager = .default,
    ) async throws -> CharacterDatabaseStore {
        try fileManager.createDirectory(at: paths.charactersDir, withIntermediateDirectories: true)
        let characterDir = try paths.characterDirectory(for: characterID)
        let validatedDir = try PathGuard.validateContainedURL(
            characterDir,
            within: paths.charactersDir,
            allowNonexistentLeaf: true,
        )
        try fileManager.createDirectory(at: validatedDir, withIntermediateDirectories: true)
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: validatedDir.path,
        )

        let rawDBURL = validatedDir.appendingPathComponent(databaseFileName, isDirectory: false)
        let validatedDBURL = try PathGuard.validateContainedURL(
            rawDBURL,
            within: validatedDir,
            allowNonexistentLeaf: true,
        )

        do {
            let pool = try openAndMigratePool(at: validatedDBURL)
            return CharacterDatabaseStore(
                characterID: characterID,
                databaseURL: validatedDBURL,
                recoveredFromCorruption: false,
                quarantinedEvidencePaths: [],
                dbWriter: pool,
            )
        } catch let domainError as KithDomainError {
            // Schema downgrade refusal and security errors must never be misclassified as corruption.
            throw domainError
        } catch let dbError as DatabaseError where isCorruptionError(dbError) {
            let quarantined = try quarantineCorruptedTriplet(
                databaseURL: validatedDBURL,
                fileManager: fileManager,
            )
            if let logger {
                do {
                    try await logger.log(
                        level: .warning,
                        category: "memory-storage",
                        message: "Quarantined corrupted character SQLite triplet and rebuilt clean database.",
                        metadata: [
                            "characterID": characterID,
                            "sqliteCode": "\(dbError.resultCode.rawValue)",
                            "quarantinedCount": "\(quarantined.count)",
                        ],
                    )
                } catch {
                    // Logging failure must never block database self-healing.
                }
            }

            let freshPool = try openAndMigratePool(at: validatedDBURL)
            return CharacterDatabaseStore(
                characterID: characterID,
                databaseURL: validatedDBURL,
                recoveredFromCorruption: true,
                quarantinedEvidencePaths: quarantined,
                dbWriter: freshPool,
            )
        } catch {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.memory.database_open_failed",
                diagnosticDetail: "Failed to open character database '\(characterID)': \(error).",
            )
        }
    }

    // MARK: - Typed Accessors

    public func read<T: Sendable>(_ block: @Sendable (Database) throws -> T) async throws -> T {
        try await dbWriter.read(block)
    }

    public func write<T: Sendable>(_ block: @Sendable (Database) throws -> T) async throws -> T {
        try await dbWriter.write(block)
    }

    public func readSync<T>(_ block: (Database) throws -> T) throws -> T {
        try dbWriter.read(block)
    }

    public func writeSync<T>(_ block: (Database) throws -> T) throws -> T {
        try dbWriter.write(block)
    }

    /// Executes non-transactional SQLite maintenance statements (such as `PRAGMA wal_checkpoint` and `VACUUM INTO`).
    public func writeWithoutTransaction<T: Sendable>(
        _ block: @Sendable (Database) throws -> T,
    ) async throws -> T {
        try await dbWriter.writeWithoutTransaction(block)
    }

    /// Releases underlying SQLite connections cleanly prior to restore or archive replacement.
    public func close() throws {
        try dbWriter.close()
    }

    // MARK: - Pool Bootstrap, Downgrade Guard & Quarantine Helpers

    private static func makePoolConfiguration() -> Configuration {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .timeout(5.0)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try SQLiteVecVectorBackend().prepareDatabase(db)
        }
        return config
    }

    private static func openAndMigratePool(at databaseURL: URL) throws -> DatabasePool {
        let pool = try DatabasePool(path: databaseURL.path, configuration: makePoolConfiguration())

        let existingVersion: Int32 = try pool.read { db in
            let checkResult = try String.fetchOne(db, sql: "PRAGMA quick_check")
            guard checkResult == "ok" else {
                throw DatabaseError(
                    resultCode: .SQLITE_CORRUPT,
                    message: "PRAGMA quick_check failed: \(checkResult ?? "nil")",
                )
            }
            return try Int32.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }

        if existingVersion > DatabaseMigrations.currentSchemaVersion {
            try pool.close()
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.memory.schema_downgrade_refused",
                diagnosticDetail: "Refused to open newer schema user_version=\(existingVersion) "
                    + "with runtime schema=\(DatabaseMigrations.currentSchemaVersion).",
            )
        }

        try DatabaseMigrations.makeMigrator().migrate(pool)
        return pool
    }

    private static func isCorruptionError(_ error: DatabaseError) -> Bool {
        let code = error.resultCode
        return code == .SQLITE_CORRUPT || code == .SQLITE_NOTADB
    }

    private static func quarantineCorruptedTriplet(
        databaseURL: URL,
        fileManager: FileManager,
    ) throws -> [URL] {
        let timestamp = Int(Date().timeIntervalSince1970)
        let suffix = ".broken-\(timestamp)-\(UUID().uuidString.prefix(6))"
        let basePath = databaseURL.path
        let tripletPaths = [
            basePath,
            "\(basePath)-wal",
            "\(basePath)-shm",
        ]

        var movedURLs: [URL] = []
        for path in tripletPaths where fileManager.fileExists(atPath: path) {
            let src = URL(fileURLWithPath: path)
            let dst = URL(fileURLWithPath: "\(path)\(suffix)")
            try fileManager.moveItem(at: src, to: dst)
            movedURLs.append(dst)
        }
        return movedURLs
    }
}
