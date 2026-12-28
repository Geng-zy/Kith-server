// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CryptoKit
import Foundation
import GRDB
import KithContracts
import KithCore
@testable import KithMemory
import Testing

@Suite("EncryptedMigrationArchive Export, Security Gates & Anti-Resurrection Import Suite")
struct EncryptedMigrationArchiveTests {
    private func makeSandbox(tag: String) throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step16b-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup failed: \(error)") }
    }

    private func writeCustomArchive(
        manifest: MigrationArchiveManifest,
        payloads: [Data],
        encryption: MigrationArchiveEncryption = .unencrypted,
        to url: URL,
    ) throws {
        let frame = try MigrationArchiveCodec.packFrame(manifest: manifest, entryPayloads: payloads)
        let compressed = try MigrationArchiveCodec.compressZlib(frame)
        let envelope = try MigrationArchiveCodec.sealEnvelope(compressedPayload: compressed, encryption: encryption)
        try MigrationArchiveStorageSupport.atomicWriteMode0600(data: envelope, to: url)
    }

    // MARK: - 1. End-to-End PBKDF2 + AES-256-GCM Export -> Read-Only Verify -> Remote Import

    @Test
    func `Encrypted archive exports 0600 ciphertext, rejects bad keys/tampering, verifies read-only, and imports cleanly`(
    ) async throws {
        let (srcBase, srcPaths) = try makeSandbox(tag: "src")
        let (dstBase, dstPaths) = try makeSandbox(tag: "dst")
        defer { cleanup(srcBase); cleanup(dstBase) }

        let charID = "char-mig"
        let srcStore = try await CharacterDatabaseStore.open(characterID: charID, paths: srcPaths)
        let now = Date(timeIntervalSince1970: 1_786_000_000)

        try await srcStore.write { db in
            try db.execute(
                sql: """
                INSERT INTO messages (
                    id, character_id, channel_entity_id, sender_id,
                    is_from_owner, direction, body, is_recalled, is_incognito, created_at
                ) VALUES ('m-1', ?, 'telegram:dm:1', 'owner', 1, 'in', '绝密搬家测试原话', 0, 0, 100)
                """,
                arguments: [charID],
            )
        }
        _ = try await MemoryIngestor().ingest(
            MemoryFactCandidate(
                id: "f-1", characterID: charID, layer: .episodic, subjectKind: "owner",
                audienceScope: "private_owner", gist: "主人喜欢喝抹茶拿铁", sourceMessageID: "m-1", observedAt: now,
            ),
            into: srcStore,
        )

        let charDir = try srcPaths.characterDirectory(for: charID)
        try Data("{\"name\":\"小栖\"}".utf8).write(to: charDir.appendingPathComponent("profile.json"))
        try OwnerCardStore(paths: srcPaths).save(OwnerCard(nickname: "阿宇"))
        try Data("{\"theme\":\"liquid\"}".utf8).write(to: srcPaths.settingsFile)
        let secretStore = EncryptedFileSecretStore(
            fileURL: srcPaths.secretsFile, keySource: .symmetricKey(SymmetricKey(size: .bits256)),
        )
        try await secretStore.set("tok-xyz", forKey: "telegram.bot")

        let archiveURL = srcBase.appendingPathComponent("kith-backup.kma")
        let encryption = MigrationArchiveEncryption.passphrase("strong-pass-2026", iterations: 100_000)
        let exported = try await EncryptedMigrationArchive.exportArchive(
            from: srcPaths, characterIDs: [charID], openStores: [charID: srcStore],
            destinationURL: archiveURL, encryption: encryption, now: now,
        )
        #expect(exported.isEncrypted == true && exported.characterIDs == [charID] && exported.entryCount == 5)

        // Verify 0600 permissions and zero plaintext leakage in ciphertext.
        let perms = try (FileManager.default.attributesOfItem(atPath: archiveURL.path)[.posixPermissions] as? NSNumber)?
            .intValue
        #expect(perms == 0o600)
        let rawArchive = try Data(contentsOf: archiveURL)
        #expect(rawArchive.range(of: Data("绝密搬家测试原话".utf8)) == nil)
        #expect(rawArchive.range(of: Data("抹茶拿铁".utf8)) == nil)

        // Wrong passphrase, .unencrypted, and 1-byte tampered ciphertext MUST all fail closed.
        for badEnc in [
            MigrationArchiveEncryption.passphrase("wrong-pass", iterations: 100_000),
            MigrationArchiveEncryption.unencrypted,
        ] {
            do {
                _ = try EncryptedMigrationArchive.verifyArchive(at: archiveURL, encryption: badEnc)
                Issue.record("Expected auth failure for wrong encryption mode/passphrase")
            } catch let err as KithDomainError {
                #expect(err.code == .secretStoreFailure)
            }
        }
        var tampered = rawArchive
        tampered[tampered.count - 1] ^= 0xFF
        let tamperedURL = srcBase.appendingPathComponent("tampered.kma")
        try tampered.write(to: tamperedURL)
        do {
            _ = try EncryptedMigrationArchive.verifyArchive(at: tamperedURL, encryption: encryption)
            Issue.record("Expected tampered archive to fail GCM authentication")
        } catch let err as KithDomainError {
            #expect(err.code == .secretStoreFailure)
        }

        // Read-only verify leaves dstPaths untouched.
        let verified = try EncryptedMigrationArchive.verifyArchive(at: archiveURL, encryption: encryption)
        #expect(verified.entryCount == 5 && verified.characterIDs == [charID])
        #expect(!FileManager.default.fileExists(atPath: dstPaths.settingsFile.path))

        // Import into fresh dstPaths restores DB, FTS5, profile, owner card, settings, and secrets.enc.
        let imported = try await EncryptedMigrationArchive.importArchive(
            from: archiveURL, into: dstPaths, encryption: encryption, now: now,
        )
        #expect(imported.restoredCharacterIDs == [charID])

        let restoredStore = try await CharacterDatabaseStore.open(characterID: charID, paths: dstPaths)
        let ftsHits = try await restoredStore.read { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: charID, userQuery: "抹茶拿铁")
        }
        #expect(ftsHits.map(\.factID) == ["f-1"])
        #expect(try OwnerCardStore(paths: dstPaths).load()?.nickname == "阿宇")
        #expect(FileManager.default.fileExists(atPath: dstPaths.settingsFile.path))
        #expect(FileManager.default.fileExists(atPath: dstPaths.secretsFile.path))
        #expect(try FileManager.default
            .fileExists(atPath: dstPaths.characterDirectory(for: charID).appendingPathComponent("profile.json").path))
    }

    // MARK: - 2. Zip Slip Traversal, Zip Bomb Streaming Cap & Future Schema Refusal

    @Test
    func `VerifyArchive blocks Zip Slip paths, aborts Zip Bomb during streaming decode, and refuses newer schemaVersion`(
    ) throws {
        let (sandbox, _) = try makeSandbox(tag: "sec")
        defer { cleanup(sandbox) }
        let now = Date(timeIntervalSince1970: 1_786_100_000)

        // 2a. Zip Slip malicious relative paths.
        for evilPath in ["../escape.txt", "characters/../../evil.sqlite"] {
            let payload = Data("evil".utf8)
            let manifest = MigrationArchiveManifest(
                createdAt: now, schemaVersion: DatabaseMigrations.currentSchemaVersion, characterIDs: [],
                entries: [MigrationArchiveEntryDescriptor(
                    relativePath: evilPath, byteCount: payload.count,
                    sha256Hex: MigrationArchiveCodec.sha256Hex(payload),
                )],
            )
            let url = sandbox.appendingPathComponent("slip-\(UUID().uuidString).kma")
            try writeCustomArchive(manifest: manifest, payloads: [payload], to: url)
            do {
                _ = try EncryptedMigrationArchive.verifyArchive(at: url, encryption: .unencrypted)
                Issue.record("Expected Zip Slip rejection for \(evilPath)")
            } catch let err as KithDomainError {
                #expect(err.code == .securityPathTraversal)
            }
        }

        // 2b. Zip Bomb: 512 KB repeated zeros compress to < 2 KB, aborted immediately under 64 KB limit.
        let bombPayload = Data(repeating: 0x41, count: 512 * 1024)
        let bombManifest = MigrationArchiveManifest(
            createdAt: now, schemaVersion: DatabaseMigrations.currentSchemaVersion, characterIDs: [],
            entries: [MigrationArchiveEntryDescriptor(
                relativePath: "config/settings.json", byteCount: bombPayload.count,
                sha256Hex: MigrationArchiveCodec.sha256Hex(bombPayload),
            )],
        )
        let bombURL = sandbox.appendingPathComponent("bomb.kma")
        try writeCustomArchive(manifest: bombManifest, payloads: [bombPayload], to: bombURL)
        #expect(try (Data(contentsOf: bombURL).count) < 8192)
        do {
            _ = try EncryptedMigrationArchive.verifyArchive(
                at: bombURL, encryption: .unencrypted, limits: MigrationArchiveLimits(maxExpandedBytes: 64 * 1024),
            )
            Issue.record("Expected Zip Bomb streaming decompression cutoff")
        } catch let err as KithDomainError {
            #expect(err.code == .invalidContractFormat)
        }

        // 2c. Future schemaVersion = 999 refused cleanly.
        let futureManifest = MigrationArchiveManifest(
            createdAt: now, schemaVersion: 999, characterIDs: [], entries: [],
        )
        let futureURL = sandbox.appendingPathComponent("future.kma")
        try writeCustomArchive(manifest: futureManifest, payloads: [], to: futureURL)
        do {
            _ = try EncryptedMigrationArchive.verifyArchive(at: futureURL, encryption: .unencrypted)
            Issue.record("Expected future schemaVersion refusal")
        } catch let err as KithDomainError {
            #expect(err.code == .storagePersistenceFailure)
        }
    }

    // MARK: - 3. Pre-Restore Safety Snapshot & Post-Restore Tombstone Anti-Resurrection Replay

    @Test
    func `ImportArchive captures pre-restore snapshot and replays memory_deletions tombstones so erased privacy never resurrects`(
    ) async throws {
        let (sandbox, livePaths) = try makeSandbox(tag: "tomb")
        defer { cleanup(sandbox) }

        let charID = "char-privacy"
        let t1 = Date(timeIntervalSince1970: 1_786_200_000)
        let liveStore = try await CharacterDatabaseStore.open(characterID: charID, paths: livePaths)

        // Seed private fact & trait, then export old backup_v1 while they still exist.
        _ = try await MemoryIngestor().ingest(
            MemoryFactCandidate(
                id: "f-private", characterID: charID, layer: .episodic, subjectKind: "owner",
                audienceScope: "private_owner", gist: "曾经说过的私密心事", observedAt: t1,
            ),
            into: liveStore,
        )
        _ = try await PersonaSnapshotStore.upsertManualTrait(
            in: liveStore, id: "tr-private", characterID: charID, dimension: .boundaries,
            content: "已删除的私密边界", audienceScope: "private_owner", now: t1,
        )
        let backupV1 = sandbox.appendingPathComponent("backup_v1.kma")
        let key = MigrationArchiveEncryption.symmetricKey(SymmetricKey(size: .bits256))
        _ = try await EncryptedMigrationArchive.exportArchive(
            from: livePaths, characterIDs: [charID], openStores: [charID: liveStore],
            destinationURL: backupV1, encryption: key, now: t1,
        )

        // Later on live store: delete f-private & tr-private (recording tombstones) and add m-newer.
        let t2 = t1.addingTimeInterval(3600)
        _ = try await RegretCascadeCleaner.deleteFactWithTombstone(
            in: liveStore, characterID: charID, factID: "f-private", now: t2,
        )
        _ = try await PersonaSnapshotStore.deleteTraitWithTombstone(
            in: liveStore, characterID: charID, traitID: "tr-private", now: t2,
        )
        try await liveStore.write { db in
            try db.execute(
                sql: """
                INSERT INTO messages (
                    id, character_id, channel_entity_id, sender_id,
                    is_from_owner, direction, body, is_recalled, is_incognito, created_at
                ) VALUES ('m-newer', ?, 'telegram:dm:1', 'owner', 1, 'in', '恢复前最新消息', 0, 0, 200)
                """,
                arguments: [charID],
            )
        }
        try liveStore.close()

        // Restore older backup_v1 into livePaths.
        let importRes = try await EncryptedMigrationArchive.importArchive(
            from: backupV1, into: livePaths, encryption: key, now: t2.addingTimeInterval(60),
        )
        #expect(importRes.preRestoreSnapshots.count == 1)
        #expect(importRes.preRestoreSnapshots[0].kind == .preRestore)
        #expect(importRes.replayedTombstoneCounts[charID] == 2)

        // Pre-restore safety snapshot retains m-newer from right before restore.
        var roConfig = Configuration()
        roConfig.readonly = true
        let preSnapDB = try DatabaseQueue(path: importRes.preRestoreSnapshots[0].fileURL.path, configuration: roConfig)
        let newerBody = try await preSnapDB.read { db in
            try String.fetchOne(db, sql: "SELECT body FROM messages WHERE id = 'm-newer'")
        }
        try preSnapDB.close()
        #expect(newerBody == "恢复前最新消息")

        // Restored live store MUST NOT resurrect f-private (nor FTS5) or tr-private!
        let restoredStore = try await CharacterDatabaseStore.open(characterID: charID, paths: livePaths)
        let (factCount, ftsHits, traitCount) = try await restoredStore.read { db in
            try (
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts WHERE id = 'f-private'") ?? -1,
                NLTokenizerSegmenter.searchFacts(in: db, characterID: charID, userQuery: "私密心事").count,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM persona_dynamic_traits WHERE id = 'tr-private'") ?? -1,
            )
        }
        #expect(factCount == 0 && ftsHits == 0 && traitCount == 0)
    }

    // MARK: - 4. Undeclared Character Entry Cannot Bypass Tombstone Replay / WAL Cleanup

    @Test
    func `VerifyArchive and ImportArchive reject entries referencing a character omitted from manifest characterIDs`(
    ) async throws {
        let (sandbox, dstPaths) = try makeSandbox(tag: "undeclared")
        defer { cleanup(sandbox) }
        let now = Date(timeIntervalSince1970: 1_786_300_000)

        // Build a valid SQLite payload so the rejection MUST come from manifest consistency, not SQLite corruption.
        let donorStore = try await CharacterDatabaseStore.open(characterID: "donor", paths: dstPaths)
        let snapURL = sandbox.appendingPathComponent("donor.sqlite")
        try await MigrationArchiveStorageSupport.vacuumInto(store: donorStore, targetURL: snapURL)
        try donorStore.close()
        let sqliteBytes = try Data(contentsOf: snapURL)

        let sneakyManifest = MigrationArchiveManifest(
            createdAt: now, schemaVersion: DatabaseMigrations.currentSchemaVersion, characterIDs: [],
            entries: [MigrationArchiveEntryDescriptor(
                relativePath: "characters/char-undeclared/kith.sqlite",
                byteCount: sqliteBytes.count,
                sha256Hex: MigrationArchiveCodec.sha256Hex(sqliteBytes),
            )],
        )
        let archiveURL = sandbox.appendingPathComponent("undeclared.kma")
        try writeCustomArchive(manifest: sneakyManifest, payloads: [sqliteBytes], to: archiveURL)

        do {
            _ = try EncryptedMigrationArchive.verifyArchive(at: archiveURL, encryption: .unencrypted)
            Issue.record("Expected verifyArchive to reject undeclared character entry")
        } catch let err as KithDomainError {
            #expect(err.code == .invalidContractFormat)
        }

        do {
            _ = try await EncryptedMigrationArchive.importArchive(
                from: archiveURL, into: dstPaths, encryption: .unencrypted, now: now,
            )
            Issue.record("Expected importArchive to reject undeclared character entry")
        } catch let err as KithDomainError {
            #expect(err.code == .invalidContractFormat)
        }

        let targetDB = try dstPaths.characterDirectory(for: "char-undeclared")
            .appendingPathComponent(CharacterDatabaseStore.databaseFileName)
        #expect(!FileManager.default.fileExists(atPath: targetDB.path))
    }
}
