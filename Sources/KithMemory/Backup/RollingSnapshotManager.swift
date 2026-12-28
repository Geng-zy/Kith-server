// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts
import KithCore

/// Classification for consistent single-file SQLite snapshots created via `VACUUM INTO`.
public enum SnapshotKind: String, Sendable, Equatable, Codable {
    case daily
    case preRestore = "pre-restore"
    case preFreshStart = "pre-fresh-start"
    case manual
}

/// Metadata describing one verified single-file snapshot on disk.
public struct SnapshotRecord: Sendable, Equatable, Codable {
    public let characterID: String
    public let kind: SnapshotKind
    public let fileURL: URL
    public let createdAt: Date
    public let byteCount: Int64

    public init(characterID: String, kind: SnapshotKind, fileURL: URL, createdAt: Date, byteCount: Int64) {
        self.characterID = characterID
        self.kind = kind
        self.fileURL = fileURL
        self.createdAt = createdAt
        self.byteCount = byteCount
    }
}

/// Manages consistent single-file `VACUUM INTO` snapshots and 7-day rolling retention for daily backups
/// while strictly protecting `pre-restore-*` and `pre-fresh-start-*` safety baselines.
public enum RollingSnapshotManager: Sendable {
    public static let defaultRetentionDays = 7

    /// Creates a self-contained, `PRAGMA quick_check`-verified, `0600` single-file snapshot via `VACUUM INTO`.
    public static func createSnapshot(
        for store: CharacterDatabaseStore,
        characterID: String,
        paths: KithPaths,
        kind: SnapshotKind,
        now: Date = Date(),
        fileManager: FileManager = .default,
    ) async throws -> SnapshotRecord {
        let charDir = try validatedCharacterSnapshotsDir(
            characterID: characterID, paths: paths, createIfNeeded: true, fileManager: fileManager,
        )
        let tempURL = try PathGuard.validateContainedURL(
            charDir.appendingPathComponent(".tmp-\(UUID().uuidString).sqlite", isDirectory: false),
            within: paths.backupsDir,
            allowNonexistentLeaf: true,
        )

        do {
            try await store.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
                try db.execute(sql: "VACUUM INTO ?", arguments: [tempURL.path])
            }
            try verifySnapshotIntegrity(at: tempURL)
            try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: tempURL.path)

            let fileName = makeFileName(kind: kind, now: now)
            let finalURL = try PathGuard.validateContainedURL(
                charDir.appendingPathComponent(fileName, isDirectory: false),
                within: paths.backupsDir,
                allowNonexistentLeaf: true,
            )
            try fileManager.moveItem(at: tempURL, to: finalURL)

            let attrs = try fileManager.attributesOfItem(atPath: finalURL.path)
            let byteCount = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let normalizedNow = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
            return SnapshotRecord(
                characterID: characterID, kind: kind, fileURL: finalURL,
                createdAt: normalizedNow, byteCount: byteCount,
            )
        } catch let domainError as KithDomainError {
            cleanupTemporarySnapshot(at: tempURL, fileManager: fileManager)
            throw domainError
        } catch {
            cleanupTemporarySnapshot(at: tempURL, fileManager: fileManager)
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "backup.error.snapshot_failed",
                diagnosticDetail: "Failed to create \(kind.rawValue) snapshot for '\(characterID)': \(error).",
            )
        }
    }

    /// Lists all snapshots for `characterID` sorted newest-first.
    public static func listSnapshots(
        characterID: String,
        paths: KithPaths,
        fileManager: FileManager = .default,
    ) throws -> [SnapshotRecord] {
        let charDir = try validatedCharacterSnapshotsDir(
            characterID: characterID, paths: paths, createIfNeeded: false, fileManager: fileManager,
        )
        guard fileManager.fileExists(atPath: charDir.path) else { return [] }

        let entries = try fileManager.contentsOfDirectory(
            at: charDir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles],
        )
        var records: [SnapshotRecord] = []
        for url in entries where url.pathExtension == "sqlite" {
            guard let (kind, createdAt) = parseFileName(url.lastPathComponent) else { continue }
            let byteCount = try Int64(url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            records.append(SnapshotRecord(
                characterID: characterID, kind: kind, fileURL: url, createdAt: createdAt, byteCount: byteCount,
            ))
        }
        return records
            .sorted {
                $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.fileURL.lastPathComponent > $1.fileURL
                    .lastPathComponent
            }
    }

    /// Prunes only `.daily` snapshots older than `retentionDays`, never deleting safety baselines.
    @discardableResult
    public static func pruneDailySnapshots(
        characterID: String,
        paths: KithPaths,
        retentionDays: Int = defaultRetentionDays,
        now: Date = Date(),
        fileManager: FileManager = .default,
    ) throws -> Int {
        let cutoff = now.addingTimeInterval(-TimeInterval(max(1, retentionDays)) * 86400)
        let snapshots = try listSnapshots(characterID: characterID, paths: paths, fileManager: fileManager)
        var removed = 0
        for record in snapshots where record.kind == .daily && record.createdAt < cutoff {
            let safeURL = try PathGuard.assertSafeForDeletion(
                record.fileURL, within: paths.backupsDir, fileManager: fileManager,
            )
            try fileManager.removeItem(at: safeURL)
            removed += 1
        }
        return removed
    }

    // MARK: - Internal Helpers

    private static func validatedCharacterSnapshotsDir(
        characterID: String, paths: KithPaths, createIfNeeded: Bool, fileManager: FileManager,
    ) throws -> URL {
        _ = try paths.characterDirectory(for: characterID)
        if createIfNeeded {
            try fileManager.createDirectory(at: paths.backupsDir, withIntermediateDirectories: true)
            try fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o700)],
                ofItemAtPath: paths.backupsDir.path,
            )
        }
        guard fileManager.fileExists(atPath: paths.backupsDir.path) else {
            return paths.backupsDir
                .appendingPathComponent("snapshots", isDirectory: true)
                .appendingPathComponent(characterID, isDirectory: true)
        }
        let rawDir = paths.backupsDir
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent(characterID, isDirectory: true)
        let validated = try PathGuard.validateContainedURL(
            rawDir, within: paths.backupsDir, allowNonexistentLeaf: true,
        )
        if createIfNeeded {
            try fileManager.createDirectory(at: validated, withIntermediateDirectories: true)
            try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: validated.path)
        }
        return validated
    }

    private static func verifySnapshotIntegrity(at url: URL) throws {
        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        let result = try queue.read { db in try String.fetchOne(db, sql: "PRAGMA quick_check") }
        try queue.close()
        guard result == "ok" else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "backup.error.snapshot_corrupt",
                diagnosticDetail: "Snapshot PRAGMA quick_check failed: \(result ?? "nil").",
            )
        }
    }

    private static func cleanupTemporarySnapshot(at tempURL: URL, fileManager: FileManager) {
        for suffix in ["", "-wal", "-shm"] {
            let path = tempURL.path + suffix
            guard fileManager.fileExists(atPath: path) else { continue }
            do {
                try fileManager.removeItem(atPath: path)
            } catch {
                // Best-effort cleanup after primary snapshot error; original error is rethrown by caller.
            }
        }
    }

    private static func makeFileName(kind: SnapshotKind, now: Date) -> String {
        let ts = Int64(now.timeIntervalSince1970.rounded(.down))
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        guard kind == .daily else { return "\(kind.rawValue)-\(ts)-\(shortID).sqlite" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let c = cal.dateComponents([.year, .month, .day], from: now)
        let ymd = String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        return "daily-\(ymd)-\(ts)-\(shortID).sqlite"
    }

    private static func parseFileName(_ name: String) -> (SnapshotKind, Date)? {
        if let m = name.wholeMatch(of: /daily-\d{8}-(\d+)-[0-9a-f]+\.sqlite/), let ts = Int64(m.1) {
            return (.daily, Date(timeIntervalSince1970: TimeInterval(ts)))
        }
        if let m = name.wholeMatch(of: /(pre-restore|pre-fresh-start|manual)-(\d+)-[0-9a-f]+\.sqlite/),
           let kind = SnapshotKind(rawValue: String(m.1)), let ts = Int64(m.2) {
            return (kind, Date(timeIntervalSince1970: TimeInterval(ts)))
        }
        return nil
    }
}
