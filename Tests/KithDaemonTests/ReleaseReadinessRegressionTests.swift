// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CryptoKit
import Foundation
import GRDB
import KithContracts
import KithCore
@testable import KithDaemon
import KithMemory
import Testing

@Suite("Phase 9 Step 43b — Release Readiness Regression")
struct ReleaseReadinessRegressionTests {
    @Test
    func `60s cold-start unlocks via zero-restart UDS RuntimeConfigPatch and updates live status`() async throws {
        let shortID = String(UUID().uuidString.prefix(8))
        let rootDir = URL(fileURLWithPath: "/tmp/kith-rel-cs-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { E2EHelpers.cleanupDirectory(rootDir) }

        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()
        let secretStore = EncryptedFileSecretStore(
            fileURL: paths.secretsFile,
            keySource: .symmetricKey(SymmetricKey(size: .bits256)),
        )
        let secretManager = EndpointBoundSecretManager(store: secretStore)
        let syntheticKey = ["sk", "rel", "ColdStartHotUnlock998877"].joined(separator: "-")

        let daemonConfig = KithDaemonConfiguration(
            paths: paths,
            socketURL: rootDir.appendingPathComponent("rel.sock"),
            pidFileURL: rootDir.appendingPathComponent("rel.pid"),
            enableUnattendedKeepalive: false,
        )
        let runtime = KithDaemonRuntime(
            configuration: daemonConfig,
            memoryProbe: E2EFixedMemoryProbe(gigabytes: 16),
            sleepBackend: E2ENoopSleepBackend(),
            emitToOSLog: false,
            onRuntimeConfigApplied: { patch, _ in
                if let cred = patch.providerCredentialPatch, let endpoint = cred.endpointURL {
                    _ = try await secretManager.applyPatch(
                        secretKey: "provider.\(cred.providerID).api_key",
                        previous: nil,
                        next: EndpointDescriptor(provider: cred.providerID, baseURL: endpoint),
                        patch: cred.secretPatch.secretPatchValue,
                    )
                }
            },
        )
        try await runtime.start()
        let client = LocalUDSClient(socketURL: daemonConfig.socketURL)
        try client.connect()

        let beforeResp = try await client.send(DaemonRequest(id: "st-0", payload: .getStatus))
        guard case let .ok(.status(beforeStatus)) = beforeResp.result else {
            Issue.record("Expected initial status, got \(beforeResp.result)")
            return
        }
        #expect(beforeStatus.memoryTier == .compact16GB)

        let patch = RuntimeConfigPatch(
            expectedRevision: 0,
            providerCredentialPatch: ProviderCredentialPatch(
                providerID: "deepseek",
                endpointURL: "https://api.deepseek.com/v1",
                endpointDidChange: false,
                secretPatch: .replace(syntheticKey),
            ),
            memoryTierOverride: .balanced24To36GB,
        )
        let applyResp = try await client.send(DaemonRequest(id: "cfg-0", payload: .applyRuntimeConfig(patch)))
        guard case let .ok(.runtimeConfigApplied(applied)) = applyResp.result else {
            Issue.record("Expected runtimeConfigApplied, got \(applyResp.result)")
            return
        }
        #expect(applied.requiredRestart == false && applied.revision == 1)
        #expect(try await secretStore.get(forKey: "provider.deepseek.api_key") == syntheticKey)

        let afterResp = try await client.send(DaemonRequest(id: "st-1", payload: .getStatus))
        guard case let .ok(.status(afterStatus)) = afterResp.result else {
            Issue.record("Expected post-patch status, got \(afterResp.result)")
            return
        }
        #expect(afterStatus.pid == beforeStatus.pid && afterStatus.memoryTier == .balanced24To36GB)

        await client.disconnect()
        await runtime.stop(reason: "release_readiness_done")
        #expect(!FileManager.default.fileExists(atPath: daemonConfig.socketURL.path))
    }

    @Test
    func `Dual-character memory + owner card + tombstone survive encrypted migration wipe and restore`() async throws {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("kith-rel-mig-\(UUID().uuidString)")
        let sourceRoot = baseDir.appendingPathComponent("source-mac", isDirectory: true)
        let targetRoot = baseDir.appendingPathComponent("fresh-mac", isDirectory: true)
        let archiveURL = baseDir.appendingPathComponent("kith-backup.kma", isDirectory: false)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { E2EHelpers.cleanupDirectory(baseDir) }

        let sourcePaths = KithPaths(rootURL: sourceRoot)
        try sourcePaths.ensureCoreDirectories()
        let fixedNow = Date(timeIntervalSince1970: 1_767_600_000)
        let unixNow = Int64(fixedNow.timeIntervalSince1970)
        let channelID = try ChannelEntityID.parse("telegram:dm:owner-rel")
        let passphrase = ["kith", "release", "passphrase", "2026"].joined(separator: "-")

        let ownerCard = OwnerCard(
            nickname: "阿晴", birthday: "05-12", occupation: "独立插画师",
            sleepScheduleNote: "23:30 前休息", updatedAt: fixedNow,
        )
        try OwnerCardStore(paths: sourcePaths).save(ownerCard)

        let storeA = try await CharacterDatabaseStore.open(characterID: "char-alpha", paths: sourcePaths)
        let storeB = try await CharacterDatabaseStore.open(characterID: "char-beta", paths: sourcePaths)
        let ingestor = MemoryIngestor(vectorBackend: SQLiteVecVectorBackend())

        try await seedFact(
            storeA, ingestor, "char-alpha", channelID, "msg-a-keep", "fact-a-keep", "主人周末喜欢手冲耶加雪菲", fixedNow, unixNow,
        )
        try await seedFact(
            storeA, ingestor, "char-alpha", channelID, "msg-a-drop", "fact-a-drop", "主人想彻底抹掉的临时草稿", fixedNow, unixNow,
        )
        let regret = try await RegretCascadeCleaner.applyMessageRegret(
            in: storeA, characterID: "char-alpha", messageID: "msg-a-drop", mode: .physicalDelete, now: fixedNow,
        )
        #expect(regret.deletedFactIDs == ["fact-a-drop"] && regret.tombstonesRecorded >= 1)
        try await seedFact(
            storeB, ingestor, "char-beta", channelID, "msg-b-keep", "fact-b-keep", "主人晚饭后常去河畔散步", fixedNow, unixNow,
        )

        let exported = try await EncryptedMigrationArchive.exportArchive(
            from: sourcePaths, characterIDs: ["char-alpha", "char-beta"],
            openStores: ["char-alpha": storeA, "char-beta": storeB],
            destinationURL: archiveURL, encryption: .passphrase(passphrase), now: fixedNow,
        )
        #expect(exported.isEncrypted && exported.characterIDs == ["char-alpha", "char-beta"])
        try storeA.close()
        try storeB.close()

        try FileManager.default.removeItem(at: sourceRoot)
        #expect(!FileManager.default.fileExists(atPath: sourceRoot.path))

        do {
            _ = try EncryptedMigrationArchive.verifyArchive(at: archiveURL, encryption: .passphrase("wrong-passphrase"))
            Issue.record("Expected wrong passphrase verifyArchive to fail.")
        } catch let err as KithDomainError {
            #expect(err.code == .secretStoreFailure)
        }

        let verified = try EncryptedMigrationArchive.verifyArchive(at: archiveURL, encryption: .passphrase(passphrase))
        #expect(verified.isEncrypted && verified.characterIDs == ["char-alpha", "char-beta"])
        #expect(!FileManager.default.fileExists(atPath: targetRoot.path))

        let targetPaths = KithPaths(rootURL: targetRoot)
        _ = try await EncryptedMigrationArchive.importArchive(
            from: archiveURL, into: targetPaths, encryption: .passphrase(passphrase), now: fixedNow,
        )
        #expect(try OwnerCardStore(paths: targetPaths).load() == ownerCard)

        let restoredA = try await CharacterDatabaseStore.open(characterID: "char-alpha", paths: targetPaths)
        let restoredB = try await CharacterDatabaseStore.open(characterID: "char-beta", paths: targetPaths)
        defer {
            do { try restoredA.close() } catch { /* best-effort test cleanup */ }
            do { try restoredB.close() } catch { /* best-effort test cleanup */ }
        }

        let alphaCounts: (Int, Int, Int) = try await restoredA.read { db in
            let keep = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM memory_facts WHERE id = ?",
                arguments: ["fact-a-keep"],
            ) ?? -1
            let drop = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM memory_facts WHERE id = ?",
                arguments: ["fact-a-drop"],
            ) ?? -1
            let tomb = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM memory_deletions WHERE target_id = ?",
                arguments: ["fact-a-drop"],
            ) ?? -1
            return (keep, drop, tomb)
        }
        #expect(alphaCounts == (1, 0, 1))
        let betaKeep = try await restoredB.read { db in
            try String.fetchOne(db, sql: "SELECT gist FROM memory_facts WHERE id = ?", arguments: ["fact-b-keep"])
        }
        #expect(betaKeep == "主人晚饭后常去河畔散步")
    }

    private func seedFact(
        _ store: CharacterDatabaseStore, _ ingestor: MemoryIngestor, _ charID: String, _ channelID: ChannelEntityID,
        _ msgID: String, _ factID: String, _ gist: String, _ now: Date, _ unixNow: Int64,
    ) async throws {
        try await store.write { db in
            try db.execute(
                sql: """
                INSERT INTO messages (id, character_id, channel_entity_id, sender_id,
                    is_from_owner, direction, body, is_recalled, is_incognito, created_at)
                VALUES (?, ?, ?, ?, 1, 'in', ?, 0, 0, ?)
                """,
                arguments: [msgID, charID, channelID.canonicalString, "owner-rel", gist, unixNow],
            )
        }
        let outcome = try await ingestor.ingest(
            MemoryFactCandidate(
                id: factID, characterID: charID, layer: .semantic, subjectKind: "owner",
                audienceScope: "private_owner", gist: gist, sourceMessageID: msgID, importance: 0.85, observedAt: now,
            ),
            into: store,
        )
        guard case .inserted = outcome else { Issue.record("Expected inserted '\(factID)', got \(outcome)"); return }
    }
}
