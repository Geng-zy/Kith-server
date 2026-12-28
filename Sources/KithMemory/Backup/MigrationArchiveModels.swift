// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CryptoKit
import Foundation

/// Encryption mode for `EncryptedMigrationArchive` export, verification, and import.
public enum MigrationArchiveEncryption: Sendable {
    public static let defaultPBKDF2Iterations: UInt32 = 600_000
    public static let minimumPBKDF2Iterations: UInt32 = 100_000

    case passphrase(String, iterations: UInt32 = defaultPBKDF2Iterations)
    case symmetricKey(SymmetricKey)
    case unencrypted
}

/// Strict anti-DoS / anti-Zip-Bomb resource ceilings enforced during archive verification and import.
public struct MigrationArchiveLimits: Sendable, Equatable {
    public let maxArchiveBytes: Int
    public let maxExpandedBytes: Int
    public let maxEntryCount: Int

    public init(
        maxArchiveBytes: Int = 256 * 1024 * 1024,
        maxExpandedBytes: Int = 512 * 1024 * 1024,
        maxEntryCount: Int = 512,
    ) {
        self.maxArchiveBytes = max(1024, maxArchiveBytes)
        self.maxExpandedBytes = max(1024, maxExpandedBytes)
        self.maxEntryCount = max(1, maxEntryCount)
    }
}

/// Integrity metadata for a single whitelisted file stored inside a migration archive.
public struct MigrationArchiveEntryDescriptor: Sendable, Equatable, Codable {
    public let relativePath: String
    public let byteCount: Int
    public let sha256Hex: String

    public init(relativePath: String, byteCount: Int, sha256Hex: String) {
        self.relativePath = relativePath
        self.byteCount = byteCount
        self.sha256Hex = sha256Hex
    }
}

/// Manifest serialized at the front of the compressed inner binary frame.
public struct MigrationArchiveManifest: Sendable, Equatable, Codable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let createdAt: Date
    public let schemaVersion: Int32
    public let characterIDs: [String]
    public let entries: [MigrationArchiveEntryDescriptor]

    public init(
        formatVersion: Int = currentFormatVersion,
        createdAt: Date,
        schemaVersion: Int32,
        characterIDs: [String],
        entries: [MigrationArchiveEntryDescriptor],
    ) {
        self.formatVersion = formatVersion
        self.createdAt = createdAt
        self.schemaVersion = schemaVersion
        self.characterIDs = characterIDs
        self.entries = entries
    }
}

/// Read-only verification summary produced without mutating live `KithPaths`.
public struct MigrationArchiveVerificationSummary: Sendable, Equatable {
    public let formatVersion: Int
    public let createdAt: Date
    public let schemaVersion: Int32
    public let characterIDs: [String]
    public let entryCount: Int
    public let totalExpandedBytes: Int
    public let isEncrypted: Bool

    public init(
        formatVersion: Int,
        createdAt: Date,
        schemaVersion: Int32,
        characterIDs: [String],
        entryCount: Int,
        totalExpandedBytes: Int,
        isEncrypted: Bool,
    ) {
        self.formatVersion = formatVersion
        self.createdAt = createdAt
        self.schemaVersion = schemaVersion
        self.characterIDs = characterIDs
        self.entryCount = entryCount
        self.totalExpandedBytes = totalExpandedBytes
        self.isEncrypted = isEncrypted
    }
}

/// Outcome returned by `EncryptedMigrationArchive.importArchive(...)`.
public struct MigrationImportResult: Sendable, Equatable {
    public let verification: MigrationArchiveVerificationSummary
    public let preRestoreSnapshots: [SnapshotRecord]
    public let restoredCharacterIDs: [String]
    public let replayedTombstoneCounts: [String: Int]

    public init(
        verification: MigrationArchiveVerificationSummary,
        preRestoreSnapshots: [SnapshotRecord],
        restoredCharacterIDs: [String],
        replayedTombstoneCounts: [String: Int],
    ) {
        self.verification = verification
        self.preRestoreSnapshots = preRestoreSnapshots
        self.restoredCharacterIDs = restoredCharacterIDs
        self.replayedTombstoneCounts = replayedTombstoneCounts
    }
}
