// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore

/// Pure-Swift encrypted migration archive engine using streaming Darwin ZLIB (`compression_stream`),
/// PBKDF2-HMAC-SHA256 + AAD-bound AES-256-GCM, strict allowlist anti-Zip-Slip staging, mandatory
/// `pre-restore` safety snapshots, and post-restore `memory_deletions` tombstone replay.
public enum EncryptedMigrationArchive: Sendable {
    private struct VerifiedStaging {
        let stagingDir: URL
        let summary: MigrationArchiveVerificationSummary
        let stagedFiles: [(relativePath: String, stagedURL: URL)]
    }

    // MARK: - Export

    /// Exports consistent `VACUUM INTO` snapshots for `characterIDs` plus allowed configs into an encrypted archive.
    public static func exportArchive(
        from paths: KithPaths,
        characterIDs: [String],
        openStores: [String: CharacterDatabaseStore] = [:],
        destinationURL: URL,
        encryption: MigrationArchiveEncryption,
        limits: MigrationArchiveLimits = .init(),
        now: Date = Date(),
        fileManager: FileManager = .default,
    ) async throws -> MigrationArchiveVerificationSummary {
        let stagingDir = try MigrationArchiveStorageSupport.makeTempDir(
            prefix: "kith-mig-exp",
            fileManager: fileManager,
        )
        defer { MigrationArchiveStorageSupport.removeDirectoryBestEffort(stagingDir, fileManager: fileManager) }

        let uniqueCharIDs = Array(Set(characterIDs)).sorted()
        var descriptors: [MigrationArchiveEntryDescriptor] = []
        var payloads: [Data] = []
        var totalBytes = 0

        func appendEntry(relativePath: String, data: Data) throws {
            guard descriptors.count < limits.maxEntryCount else {
                throw KithDomainError(
                    code: .invalidContractFormat, userFacingSummaryKey: "backup.error.entry_limit_exceeded",
                    diagnosticDetail: "Archive export exceeded maxEntryCount=\(limits.maxEntryCount).",
                )
            }
            totalBytes += data.count
            guard totalBytes <= limits.maxExpandedBytes else {
                throw KithDomainError(
                    code: .invalidContractFormat, userFacingSummaryKey: "backup.error.size_limit_exceeded",
                    diagnosticDetail: "Archive export exceeded maxExpandedBytes=\(limits.maxExpandedBytes).",
                )
            }
            descriptors.append(MigrationArchiveEntryDescriptor(
                relativePath: relativePath, byteCount: data.count, sha256Hex: MigrationArchiveCodec.sha256Hex(data),
            ))
            payloads.append(data)
        }

        for charID in uniqueCharIDs {
            let charDir = try paths.characterDirectory(for: charID)
            let snapURL = stagingDir.appendingPathComponent("\(charID)-kith.sqlite", isDirectory: false)
            if let openStore = openStores[charID] {
                try await MigrationArchiveStorageSupport.vacuumInto(store: openStore, targetURL: snapURL)
            } else {
                let dbPath = charDir.appendingPathComponent(CharacterDatabaseStore.databaseFileName)
                guard fileManager.fileExists(atPath: dbPath.path) else {
                    throw KithDomainError(
                        code: .storagePersistenceFailure, userFacingSummaryKey: "backup.error.character_missing",
                        diagnosticDetail: "Missing kith.sqlite for character '\(charID)'.",
                    )
                }
                let tempStore = try await CharacterDatabaseStore.open(
                    characterID: charID, paths: paths, fileManager: fileManager,
                )
                try await MigrationArchiveStorageSupport.vacuumInto(store: tempStore, targetURL: snapURL)
                try tempStore.close()
            }
            try MigrationArchiveStorageSupport.verifySQLiteReadOnly(at: snapURL)
            try appendEntry(
                relativePath: "characters/\(charID)/\(CharacterDatabaseStore.databaseFileName)",
                data: Data(contentsOf: snapURL),
            )

            if fileManager.fileExists(atPath: charDir.path) {
                let items = try fileManager.contentsOfDirectory(at: charDir, includingPropertiesForKeys: nil)
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for item in items {
                    let name = item.lastPathComponent
                    guard name.hasSuffix(".json"), !name.hasPrefix("."),
                          MigrationArchiveStorageSupport.isRegularFile(at: item) else { continue }
                    try appendEntry(relativePath: "characters/\(charID)/\(name)", data: Data(contentsOf: item))
                }
            }
        }

        let optionalFiles: [(String, URL)] = [
            ("shared/owner_card.json", paths.ownerCardFile),
            ("config/settings.json", paths.settingsFile),
            ("config/secrets.enc", paths.secretsFile),
        ]
        for (relPath, url) in optionalFiles where MigrationArchiveStorageSupport.isRegularFile(at: url) {
            try appendEntry(relativePath: relPath, data: Data(contentsOf: url))
        }

        let manifest = MigrationArchiveManifest(
            formatVersion: MigrationArchiveManifest.currentFormatVersion,
            createdAt: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
            schemaVersion: DatabaseMigrations.currentSchemaVersion,
            characterIDs: uniqueCharIDs,
            entries: descriptors,
        )
        let frame = try MigrationArchiveCodec.packFrame(manifest: manifest, entryPayloads: payloads)
        let compressed = try MigrationArchiveCodec.compressZlib(frame)
        let archiveBytes = try MigrationArchiveCodec.sealEnvelope(compressedPayload: compressed, encryption: encryption)
        guard archiveBytes.count <= limits.maxArchiveBytes else {
            throw KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "backup.error.archive_too_large",
                diagnosticDetail: "Encoded archive exceeds maxArchiveBytes=\(limits.maxArchiveBytes).",
            )
        }
        try MigrationArchiveStorageSupport.atomicWriteMode0600(data: archiveBytes, to: destinationURL)

        let isEncrypted = if case .unencrypted = encryption { false } else { true }
        return MigrationArchiveVerificationSummary(
            formatVersion: manifest.formatVersion, createdAt: manifest.createdAt,
            schemaVersion: manifest.schemaVersion, characterIDs: manifest.characterIDs,
            entryCount: descriptors.count, totalExpandedBytes: totalBytes, isEncrypted: isEncrypted,
        )
    }

    // MARK: - Read-Only Verification

    /// Strictly read-only verification against decryption, Zip Bomb, Zip Slip, SHA-256, and SQLite quick_check.
    public static func verifyArchive(
        at archiveURL: URL,
        encryption: MigrationArchiveEncryption,
        limits: MigrationArchiveLimits = .init(),
        fileManager: FileManager = .default,
    ) throws -> MigrationArchiveVerificationSummary {
        let staged = try stageAndVerify(
            archiveURL: archiveURL, encryption: encryption, limits: limits, fileManager: fileManager,
        )
        defer { MigrationArchiveStorageSupport.removeDirectoryBestEffort(staged.stagingDir, fileManager: fileManager) }
        return staged.summary
    }

    // MARK: - Safe Import with Pre-Restore Snapshots & Tombstone Replay

    /// Verifies, snapshots existing live stores (`pre-restore`), atomically restores, and replays tombstones.
    public static func importArchive(
        from archiveURL: URL,
        into paths: KithPaths,
        encryption: MigrationArchiveEncryption,
        limits: MigrationArchiveLimits = .init(),
        now: Date = Date(),
        fileManager: FileManager = .default,
    ) async throws -> MigrationImportResult {
        try paths.ensureCoreDirectories(fileManager: fileManager)
        let staged = try stageAndVerify(
            archiveURL: archiveURL, encryption: encryption, limits: limits, fileManager: fileManager,
        )
        defer { MigrationArchiveStorageSupport.removeDirectoryBestEffort(staged.stagingDir, fileManager: fileManager) }

        // 1. Mandatory pre-restore safety snapshots & tombstone harvesting for all existing live character stores.
        var preRestoreSnapshots: [SnapshotRecord] = []
        var cachedTombstones: [String: [MigrationArchiveStorageSupport.TombstoneRow]] = [:]

        if fileManager.fileExists(atPath: paths.charactersDir.path) {
            let existingDirs = try fileManager.contentsOfDirectory(
                at: paths.charactersDir,
                includingPropertiesForKeys: nil,
            )
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for dir in existingDirs {
                let charID = dir.lastPathComponent
                let dbURL = dir.appendingPathComponent(CharacterDatabaseStore.databaseFileName)
                guard MigrationArchiveStorageSupport.isRegularFile(at: dbURL) else { continue }
                let liveStore = try await CharacterDatabaseStore.open(
                    characterID: charID, paths: paths, fileManager: fileManager,
                )
                let snap = try await RollingSnapshotManager.createSnapshot(
                    for: liveStore, characterID: charID, paths: paths, kind: .preRestore, now: now,
                    fileManager: fileManager,
                )
                preRestoreSnapshots.append(snap)
                cachedTombstones[charID] = try await MigrationArchiveStorageSupport.readTombstones(
                    from: liveStore, characterID: charID,
                )
                try liveStore.close()
            }
        }

        // 2. Remove stale -wal/-shm sidecars and atomically place verified staged files into KithPaths.
        for charID in staged.summary.characterIDs {
            let charDir = try paths.characterDirectory(for: charID)
            let validatedCharDir = try PathGuard.validateContainedURL(
                charDir, within: paths.charactersDir, allowNonexistentLeaf: true,
            )
            try fileManager.createDirectory(at: validatedCharDir, withIntermediateDirectories: true)
            try fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o700)],
                ofItemAtPath: validatedCharDir.path,
            )
            for suffix in ["-wal", "-shm"] {
                let sidecar = validatedCharDir.appendingPathComponent(CharacterDatabaseStore.databaseFileName + suffix)
                guard fileManager.fileExists(atPath: sidecar.path) else { continue }
                try fileManager.removeItem(
                    at: PathGuard.assertSafeForDeletion(sidecar, within: paths.charactersDir, fileManager: fileManager),
                )
            }
        }

        for (relPath, stagedURL) in staged.stagedFiles {
            guard MigrationArchiveStorageSupport.isRegularFile(at: stagedURL) else {
                throw KithDomainError(
                    code: .securityPathTraversal, userFacingSummaryKey: "error.security.path_traversal",
                    diagnosticDetail: "Staged entry '\(relPath)' is not a regular file.",
                )
            }
            let dest = try MigrationArchiveStorageSupport.resolveAllowedDestination(relativePath: relPath, in: paths)
            let validatedDest = try PathGuard.validateContainedURL(
                dest, within: paths.rootURL, allowNonexistentLeaf: true,
            )
            try MigrationArchiveStorageSupport.atomicWriteMode0600(data: Data(contentsOf: stagedURL), to: validatedDest)
        }

        // 3. Post-restore tombstone merge & mandatory anti-resurrection replay across restored SQLite stores.
        var replayedCounts: [String: Int] = [:]
        for charID in staged.summary.characterIDs {
            let dbURL = try paths.characterDirectory(for: charID)
                .appendingPathComponent(CharacterDatabaseStore.databaseFileName)
            guard fileManager.fileExists(atPath: dbURL.path) else { continue }
            let restoredStore = try await CharacterDatabaseStore.open(
                characterID: charID, paths: paths, fileManager: fileManager,
            )
            let count = try await MigrationArchiveStorageSupport.replayTombstones(
                in: restoredStore, characterID: charID, inherited: cachedTombstones[charID] ?? [],
            )
            try await restoredStore.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
            }
            try restoredStore.close()
            replayedCounts[charID] = count
        }

        return MigrationImportResult(
            verification: staged.summary,
            preRestoreSnapshots: preRestoreSnapshots,
            restoredCharacterIDs: staged.summary.characterIDs,
            replayedTombstoneCounts: replayedCounts,
        )
    }

    // MARK: - Staging & Verification

    private static func stageAndVerify(
        archiveURL: URL,
        encryption: MigrationArchiveEncryption,
        limits: MigrationArchiveLimits,
        fileManager: FileManager,
    ) throws -> VerifiedStaging {
        guard MigrationArchiveStorageSupport.isRegularFile(at: archiveURL) else {
            throw KithDomainError(
                code: .securityPathTraversal, userFacingSummaryKey: "backup.error.invalid_archive",
                diagnosticDetail: "Archive URL does not point to a regular file.",
            )
        }
        let attrs = try fileManager.attributesOfItem(atPath: archiveURL.path)
        let archiveSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard archiveSize > 0, archiveSize <= limits.maxArchiveBytes else {
            throw KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "backup.error.archive_too_large",
                diagnosticDetail: "Archive size \(archiveSize) exceeds limit \(limits.maxArchiveBytes).",
            )
        }

        let (compressed, isEncrypted) = try MigrationArchiveCodec.openEnvelope(
            Data(contentsOf: archiveURL), encryption: encryption,
        )
        let expanded = try MigrationArchiveCodec.decompressZlib(compressed, maxExpandedBytes: limits.maxExpandedBytes)
        let (manifest, items) = try MigrationArchiveCodec.unpackFrame(expanded, limits: limits)

        guard manifest.schemaVersion <= DatabaseMigrations.currentSchemaVersion else {
            throw KithDomainError(
                code: .storagePersistenceFailure, userFacingSummaryKey: "error.memory.schema_downgrade_refused",
                diagnosticDetail: "Refused archive schemaVersion=\(manifest.schemaVersion) > runtime=\(DatabaseMigrations.currentSchemaVersion).",
            )
        }

        let stagingDir = try MigrationArchiveStorageSupport.makeTempDir(
            prefix: "kith-mig-stg",
            fileManager: fileManager,
        )
        let virtualPaths = KithPaths(rootURL: stagingDir)
        do {
            try virtualPaths.ensureCoreDirectories(fileManager: fileManager)
            var declaredCharacters = Set<String>()
            for charID in manifest.characterIDs {
                _ = try virtualPaths.characterDirectory(for: charID)
                guard declaredCharacters.insert(charID).inserted else {
                    throw KithDomainError(
                        code: .invalidContractFormat, userFacingSummaryKey: "backup.error.invalid_archive",
                        diagnosticDetail: "Duplicate characterID '\(charID)' in archive manifest.",
                    )
                }
            }
            var seenPaths = Set<String>()
            var stagedFiles: [(String, URL)] = []
            var totalExpanded = 0

            for (desc, data) in items {
                guard seenPaths.insert(desc.relativePath).inserted else {
                    throw KithDomainError(
                        code: .invalidContractFormat, userFacingSummaryKey: "backup.error.invalid_archive",
                        diagnosticDetail: "Duplicate archive entry '\(desc.relativePath)'.",
                    )
                }
                let rawDest = try MigrationArchiveStorageSupport.resolveAllowedDestination(
                    relativePath: desc.relativePath, in: virtualPaths,
                )
                let parts = desc.relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                if parts.count == 3, parts[0] == "characters", !declaredCharacters.contains(parts[1]) {
                    throw KithDomainError(
                        code: .invalidContractFormat, userFacingSummaryKey: "backup.error.invalid_archive",
                        diagnosticDetail: "Archive entry '\(desc.relativePath)' references undeclared character '\(parts[1])'.",
                    )
                }
                let validatedDest = try PathGuard.validateContainedURL(
                    rawDest, within: stagingDir, allowNonexistentLeaf: true,
                )
                try MigrationArchiveStorageSupport.atomicWriteMode0600(data: data, to: validatedDest)
                if desc.relativePath.hasSuffix(".sqlite") {
                    try MigrationArchiveStorageSupport.verifySQLiteReadOnly(at: validatedDest)
                }
                stagedFiles.append((desc.relativePath, validatedDest))
                totalExpanded += data.count
            }

            let summary = MigrationArchiveVerificationSummary(
                formatVersion: manifest.formatVersion, createdAt: manifest.createdAt,
                schemaVersion: manifest.schemaVersion, characterIDs: manifest.characterIDs,
                entryCount: items.count, totalExpandedBytes: totalExpanded, isEncrypted: isEncrypted,
            )
            return VerifiedStaging(stagingDir: stagingDir, summary: summary, stagedFiles: stagedFiles)
        } catch {
            MigrationArchiveStorageSupport.removeDirectoryBestEffort(stagingDir, fileManager: fileManager)
            throw error
        }
    }
}
