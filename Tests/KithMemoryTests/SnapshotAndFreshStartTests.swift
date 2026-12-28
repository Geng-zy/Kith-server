// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import GRDB
import KithCore
import KithMemory
import Testing

@Suite("RollingSnapshotManager (VACUUM INTO) & FreshStartService Suite")
struct SnapshotAndFreshStartTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step16a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup failed: \(error)") }
    }

    // MARK: - 1. Active WAL VACUUM INTO Self-Contained Single-File Snapshot

    @Test
    func `RollingSnapshotManager creates 0600 self-contained VACUUM INTO snapshot readable in isolation`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-snap", paths: paths)
        let now = Date(timeIntervalSince1970: 1_783_000_000)

        // Write live WAL transactions while keeping store open.
        try await store.write { db in
            try db.execute(
                sql: """
                INSERT INTO messages (
                    id, character_id, channel_entity_id, sender_id,
                    is_from_owner, direction, body, is_recalled, is_incognito, created_at
                ) VALUES ('m-live-1', 'char-snap', 'telegram:dm:1', 'owner', 1, 'in', '今天去看了日落', 0, 0, 100)
                """,
            )
        }
        _ = try await MemoryIngestor().ingest(
            MemoryFactCandidate(
                id: "f-live-1", characterID: "char-snap", layer: .episodic, subjectKind: "owner",
                audienceScope: "private_owner", gist: "主人喜欢傍晚看海边日落", sourceMessageID: "m-live-1",
                observedAt: now,
            ),
            into: store,
        )

        let snap = try await RollingSnapshotManager.createSnapshot(
            for: store, characterID: "char-snap", paths: paths, kind: .daily, now: now,
        )
        #expect(snap.kind == .daily && snap.byteCount > 0)
        #expect(!FileManager.default.fileExists(atPath: snap.fileURL.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: snap.fileURL.path + "-shm"))

        let attrs = try FileManager.default.attributesOfItem(atPath: snap.fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Copy single snapshot file alone to a fresh isolated directory and verify full readability.
        let isolatedCopy = sandbox.appendingPathComponent("isolated-copy.sqlite")
        try FileManager.default.copyItem(at: snap.fileURL, to: isolatedCopy)
        var roConfig = Configuration()
        roConfig.readonly = true
        let roQueue = try DatabaseQueue(path: isolatedCopy.path, configuration: roConfig)
        let (quickCheck, msgBody, factGist) = try await roQueue.read { db in
            try (
                String.fetchOne(db, sql: "PRAGMA quick_check"),
                String.fetchOne(db, sql: "SELECT body FROM messages WHERE id = 'm-live-1'"),
                String.fetchOne(db, sql: "SELECT gist FROM memory_facts WHERE id = 'f-live-1'"),
            )
        }
        try roQueue.close()
        #expect(quickCheck == "ok")
        #expect(msgBody == "今天去看了日落")
        #expect(factGist == "主人喜欢傍晚看海边日落")
    }

    // MARK: - 2. 7-Day Rolling Retention & Safety Baseline Exemption

    @Test
    func `PruneDailySnapshots removes only daily snapshots older than 7 days and preserves pre-restore baselines`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-prune", paths: paths)
        let now = Date(timeIntervalSince1970: 1_784_000_000)

        // Create daily snapshots across 10 days (10d, 8d -> expired; 5d, 1d -> retained) + 15d preRestore safety
        // baseline.
        let oldDaily10 = try await RollingSnapshotManager.createSnapshot(
            for: store, characterID: "char-prune", paths: paths, kind: .daily, now: now.addingTimeInterval(-10 * 86400),
        )
        let oldDaily8 = try await RollingSnapshotManager.createSnapshot(
            for: store, characterID: "char-prune", paths: paths, kind: .daily, now: now.addingTimeInterval(-8 * 86400),
        )
        let keepDaily5 = try await RollingSnapshotManager.createSnapshot(
            for: store, characterID: "char-prune", paths: paths, kind: .daily, now: now.addingTimeInterval(-5 * 86400),
        )
        let keepDaily1 = try await RollingSnapshotManager.createSnapshot(
            for: store, characterID: "char-prune", paths: paths, kind: .daily, now: now.addingTimeInterval(-1 * 86400),
        )
        let oldSafety = try await RollingSnapshotManager.createSnapshot(
            for: store, characterID: "char-prune", paths: paths, kind: .preRestore,
            now: now.addingTimeInterval(-15 * 86400),
        )

        let prunedCount = try RollingSnapshotManager.pruneDailySnapshots(
            characterID: "char-prune", paths: paths, retentionDays: 7, now: now,
        )
        #expect(prunedCount == 2)

        let remainingURLs = try Set(
            RollingSnapshotManager.listSnapshots(characterID: "char-prune", paths: paths).map(\.fileURL),
        )
        #expect(!remainingURLs.contains(oldDaily10.fileURL))
        #expect(!remainingURLs.contains(oldDaily8.fileURL))
        #expect(remainingURLs.contains(keepDaily5.fileURL))
        #expect(remainingURLs.contains(keepDaily1.fileURL))
        #expect(remainingURLs.contains(oldSafety.fileURL))
    }

    // MARK: - 3. FreshStartService Mandatory Snapshot, 8-Table Wipe & Tombstone/Profile Preservation

    @Test
    func `FreshStartService creates safety snapshot, wipes all 8 runtime tables and FTS5, and preserves tombstones and configs`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let charID = "char-fresh"
        let store = try await CharacterDatabaseStore.open(characterID: charID, paths: paths)
        let now = Date(timeIntervalSince1970: 1_785_000_000)

        // Seed character profile, IM binding files, and shared owner_card.json.
        let charDir = try paths.characterDirectory(for: charID)
        let profileFile = charDir.appendingPathComponent("profile.json")
        let bindingsFile = charDir.appendingPathComponent("im_bindings.json")
        try Data("{\"name\":\"小栖\"}".utf8).write(to: profileFile)
        try Data("{\"telegram\":\"bot-1\"}".utf8).write(to: bindingsFile)
        let ownerStore = OwnerCardStore(paths: paths)
        try ownerStore.save(OwnerCard(nickname: "阿宇"))

        // Populate all 8 runtime tables + FTS5 + 1 privacy tombstone in memory_deletions.
        try await store.write { db in
            try db.execute(
                sql: """
                INSERT INTO messages (
                    id, character_id, channel_entity_id, sender_id,
                    is_from_owner, direction, body, is_recalled, is_incognito, created_at
                ) VALUES ('m-1', ?, 'telegram:dm:1', 'owner', 1, 'in', '旧聊天记录', 0, 0, 100)
                """,
                arguments: [charID],
            )
            try db.execute(
                sql: "INSERT INTO memory_entities (id, character_id, canonical_name, entity_type, updated_at) VALUES ('e-1', ?, '猫咪', 'pet', 100)",
                arguments: [charID],
            )
            try db.execute(
                sql: "INSERT INTO memory_entities (id, character_id, canonical_name, entity_type, updated_at) VALUES ('e-2', ?, '猫粮', 'item', 100)",
                arguments: [charID],
            )
            try db.execute(
                sql: """
                INSERT INTO memory_deletions (tombstone_id, character_id, target_kind, target_id, deleted_at)
                VALUES ('tomb-keep', ?, 'fact', 'f-deleted-long-ago', 90)
                """,
                arguments: [charID],
            )
        }
        _ = try await MemoryIngestor().ingest(
            MemoryFactCandidate(
                id: "f-1", characterID: charID, layer: .episodic, subjectKind: "owner",
                audienceScope: "private_owner", gist: "家里有一只布偶猫", sourceMessageID: "m-1", observedAt: now,
            ),
            into: store,
        )
        try await store.write { db in
            try db.execute(
                sql: """
                INSERT INTO memory_edges (id, character_id, from_entity_id, to_entity_id, relation, fact_id, source_message_id, audience_scope)
                VALUES ('edge-1', ?, 'e-1', 'e-2', 'likes', 'f-1', 'm-1', 'private_owner')
                """,
                arguments: [charID],
            )
        }
        _ = try await PersonaSnapshotStore.commitEvolutionProposal(
            in: store, characterID: charID,
            proposal: PersonaEvolutionProposal(
                evolutionID: "evo-1",
                changes: [.upsert(
                    traitID: "tr-1",
                    dimension: .warmthTone,
                    content: "温柔口吻",
                    audienceScope: "private_owner",
                )],
                summary: "旧演化",
            ),
            now: now,
        )
        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "task-1", characterID: charID, originChannelID: "telegram:dm:1", targetChannelID: "telegram:dm:1",
                kind: .alarm, promptOrText: "旧闹钟", fallbackText: "旧闹钟",
                fireAt: now.addingTimeInterval(3600), createdByOwner: true,
            ),
            now: now,
        )

        let result = try await FreshStartService.resetCharacterRuntimeState(
            store: store, characterID: charID, paths: paths, now: now,
        )
        #expect(result.safetySnapshot.kind == .preFreshStart)
        #expect(result.clearedTables.count == 8)
        #expect(result.preservedTombstoneCount == 1)

        // Verify all 8 runtime tables + FTS5 are zeroed, while memory_deletions retains its tombstone.
        let counts = try await store.read { db in
            let runtime = try [
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM scheduled_tasks") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_edges") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts_fts") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_entities") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM persona_dynamic_traits") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM persona_snapshots") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM evolution_state") ?? -1,
            ]
            let tombstones = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_deletions") ?? -1
            return (runtime, tombstones)
        }
        #expect(counts.0.allSatisfy { $0 == 0 })
        #expect(counts.1 == 1)

        // Verify safety snapshot still holds pre-reset history for regret recovery.
        var roConfig = Configuration()
        roConfig.readonly = true
        let snapDB = try DatabaseQueue(path: result.safetySnapshot.fileURL.path, configuration: roConfig)
        let snapMsgCount = try await snapDB
            .read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") ?? -1 }
        try snapDB.close()
        #expect(snapMsgCount == 1)

        // Verify profile, IM bindings, and owner card remain 100% intact.
        #expect(FileManager.default.fileExists(atPath: profileFile.path))
        #expect(FileManager.default.fileExists(atPath: bindingsFile.path))
        #expect(try ownerStore.load()?.nickname == "阿宇")
    }
}
