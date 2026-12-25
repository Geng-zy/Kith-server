// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts
import KithCore
import KithMemory
import Testing

@Suite("CharacterDatabaseStore, Migrations, OwnerCardStore & NLTokenizer FTS5")
struct CharacterDatabaseAndFTSTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step11a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Issue.record("Failed to clean up temporary directory: \(error)")
            }
        }
    }

    // MARK: - 1. Multi-Character Physical Isolation, 9 Tables + FTS5 & Foreign Keys

    @Test("CharacterDatabaseStore physically isolates char-alpha and char-beta with all 9 tables, FTS5, WAL, and FK enforcement")
    func multiCharacterIsolationAndSchemaIntegrity() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let alpha = try await CharacterDatabaseStore.open(characterID: "char-alpha", paths: paths)
        let beta = try await CharacterDatabaseStore.open(characterID: "char-beta", paths: paths)

        #expect(alpha.recoveredFromCorruption == false)
        #expect(beta.recoveredFromCorruption == false)
        #expect(alpha.databaseURL != beta.databaseURL)
        #expect(alpha.databaseURL?.path.contains("/characters/char-alpha/kith.sqlite") == true)
        #expect(beta.databaseURL?.path.contains("/characters/char-beta/kith.sqlite") == true)

        // Verify all 9 core tables + 1 FTS5 virtual table, WAL mode, user_version == 1, and foreign_keys == 1.
        let (tables, journalMode, userVersion, foreignKeysOn) = try await alpha.read { db in
            let names = try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table'"
            )
            let mode = try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? ""
            let ver = try Int32.fetchOne(db, sql: "PRAGMA user_version") ?? 0
            let fk = try Int.fetchOne(db, sql: "PRAGMA foreign_keys") ?? 0
            return (Set(names), mode.lowercased(), ver, fk)
        }

        for expected in DatabaseMigrations.coreTableNames {
            #expect(tables.contains(expected), "Missing core table: \(expected)")
        }
        #expect(tables.contains(DatabaseMigrations.ftsTableName))
        #expect(journalMode == "wal")
        #expect(userVersion == DatabaseMigrations.currentSchemaVersion)
        #expect(foreignKeysOn == 1)

        // Verify foreign key constraint rejects orphan memory_facts referencing nonexistent message.
        await #expect(throws: DatabaseError.self) {
            try await alpha.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO memory_facts (
                            id, character_id, layer, subject_kind, audience_scope,
                            gist, segmented_text, source_message_id, valid_from, updated_at
                        ) VALUES (?, ?, 'episodic', 'owner', 'private_owner', ?, ?, ?, 100, 100)
                        """,
                    arguments: ["fact-orphan", "char-alpha", "test", "test", "missing-msg-id"]
                )
            }
        }

        // Verify physical isolation: inserting into char-alpha does not appear in char-beta.
        try await alpha.write { db in
            try db.execute(
                sql: """
                    INSERT INTO messages (
                        id, character_id, channel_entity_id, sender_id,
                        is_from_owner, direction, body, created_at
                    ) VALUES (?, ?, 'telegram:dm:1', 'owner', 1, 'in', 'hello alpha', 1000)
                    """,
                arguments: ["msg-1", "char-alpha"]
            )
        }
        let betaCount = try await beta.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") ?? -1
        }
        #expect(betaCount == 0)
    }

    // MARK: - 2. Schema Downgrade Refusal (user_version > current)

    @Test("CharacterDatabaseStore refuses to open a newer schema (user_version = 999) without mutating the file")
    func refusesSchemaDowngradeWithoutMutation() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let initial = try await CharacterDatabaseStore.open(characterID: "char-future", paths: paths)
        let dbURL = try #require(initial.databaseURL)
        try await initial.write { db in
            try db.execute(sql: "PRAGMA user_version = 999")
        }

        do {
            _ = try await CharacterDatabaseStore.open(characterID: "char-future", paths: paths)
            Issue.record("Expected schema downgrade refusal error when user_version == 999.")
        } catch let error as KithDomainError {
            #expect(error.code == .storagePersistenceFailure)
            #expect(error.userFacingSummaryKey == "error.memory.schema_downgrade_refused")
        }

        // Confirm original user_version was untouched and no broken quarantine occurred.
        let verifyQueue = try DatabaseQueue(path: dbURL.path)
        let persistedVersion = try await verifyQueue.read { db in
            try Int32.fetchOne(db, sql: "PRAGMA user_version")
        }
        #expect(persistedVersion == 999)
    }

    // MARK: - 3. Corruption Self-Healing Quarantining Triplet (.sqlite + -wal + -shm)

    @Test("CharacterDatabaseStore quarantines corrupted kith.sqlite, -wal, and -shm triplet as .broken-* and rebuilds cleanly")
    func corruptionRecoveryQuarantinesTripletAndRebuilds() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let charDir = try paths.characterDirectory(for: "char-corrupt")
        try FileManager.default.createDirectory(at: charDir, withIntermediateDirectories: true)

        let dbURL = charDir.appendingPathComponent(CharacterDatabaseStore.databaseFileName)
        let walURL = URL(fileURLWithPath: "\(dbURL.path)-wal")
        let shmURL = URL(fileURLWithPath: "\(dbURL.path)-shm")

        // Write unmistakable garbage bytes to all three files to simulate disk/power corruption.
        try Data("CORRUPT-SQLITE-GARBAGE-HEADER-BYTES-00001111".utf8).write(to: dbURL)
        try Data("STALE-WAL-BYTES".utf8).write(to: walURL)
        try Data("STALE-SHM-BYTES".utf8).write(to: shmURL)

        let logger = KithLogger(logsDirectory: paths.logsDir, emitToOSLog: false)
        let recovered = try await CharacterDatabaseStore.open(
            characterID: "char-corrupt",
            paths: paths,
            logger: logger
        )

        #expect(recovered.recoveredFromCorruption == true)
        #expect(recovered.quarantinedEvidencePaths.count == 3)

        let dirContents = try FileManager.default.contentsOfDirectory(atPath: charDir.path)
        #expect(dirContents.contains { $0.hasPrefix("kith.sqlite.broken-") })
        #expect(dirContents.contains { $0.hasPrefix("kith.sqlite-wal.broken-") })
        #expect(dirContents.contains { $0.hasPrefix("kith.sqlite-shm.broken-") })

        // Rebuilt database must immediately support normal writes and reads.
        try await recovered.write { db in
            try db.execute(
                sql: """
                    INSERT INTO evolution_state (character_id, turns_since_evolution, updated_at)
                    VALUES (?, 12, 1798000000)
                    """,
                arguments: ["char-corrupt"]
            )
        }
        let turns = try await recovered.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT turns_since_evolution FROM evolution_state WHERE character_id = ?",
                arguments: ["char-corrupt"]
            )
        }
        #expect(turns == 12)
    }

    // MARK: - 4. NLTokenizer CJK & Mixed-Language FTS5 Search + Operator Injection Safety

    @Test("NLTokenizerSegmenter indexes and ranks CJK/mixed facts via bm25 and neutralizes hostile FTS5 operator queries")
    func nlTokenizerCJKAndMixedFTSSearch() throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-fts")

        try store.writeSync { db in
            let facts: [(id: String, text: String)] = [
                ("f-hangzhou", "我下周要去杭州出差顺便喝西湖龙井"),
                ("f-swift", "昨天调试 Swift 6 并发非常顺利"),
                ("f-coffee", "周末在家手冲了一杯耶加雪菲咖啡"),
            ]
            for fact in facts {
                let segmented = try NLTokenizerSegmenter.indexFact(
                    in: db,
                    factID: fact.id,
                    characterID: "char-fts",
                    rawText: fact.text
                )
                try db.execute(
                    sql: """
                        INSERT INTO memory_facts (
                            id, character_id, layer, subject_kind, audience_scope,
                            gist, segmented_text, valid_from, updated_at
                        ) VALUES (?, 'char-fts', 'episodic', 'owner', 'private_owner', ?, ?, 100, 100)
                        """,
                    arguments: [fact.id, fact.text, segmented]
                )
            }
        }

        let hangzhouMatches = try store.readSync { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: "char-fts", userQuery: "杭州出差")
        }
        #expect(hangzhouMatches.first?.factID == "f-hangzhou")

        let swiftMatches = try store.readSync { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: "char-fts", userQuery: "Swift 并发")
        }
        #expect(swiftMatches.first?.factID == "f-swift")

        // Hostile FTS5 syntax/operator payload must never throw a SQLite syntax error.
        let hostileQuery = #"NOT * "foo:bar" (test) NEAR/5 ^OR -AND"#
        let hostileMatches = try store.readSync { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: "char-fts", userQuery: hostileQuery)
        }
        #expect(hostileMatches.isEmpty)

        // Pure punctuation yields nil query and empty matches cleanly.
        #expect(NLTokenizerSegmenter.buildSafeFTSQuery(from: "!!! ??? *** \"\"\"") == nil)
    }

    // MARK: - 5. OwnerCardStore Atomic 0600 Persistence

    @Test("OwnerCardStore returns nil when missing, writes atomically with 0600 permissions, and reloads updated card")
    func ownerCardStoreLifecycleAndPermissions() throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = OwnerCardStore(paths: paths)
        #expect(try store.load() == nil)

        let fixedDate = Date(timeIntervalSince1970: 1_798_000_000)
        let card = OwnerCard(
            nickname: "阿宇",
            birthday: "06-15",
            occupation: "独立开发者",
            sleepScheduleNote: "通常凌晨一点睡",
            updatedAt: fixedDate
        )
        try store.save(card)

        let attrs = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        #expect(try store.load() == card)

        let updated = OwnerCard(
            nickname: "阿宇",
            birthday: "06-15",
            occupation: "系统架构师",
            sleepScheduleNote: "23:30 准备休息",
            updatedAt: fixedDate.addingTimeInterval(60)
        )
        try store.save(updated)
        #expect(try store.load() == updated)
    }

    // MARK: - 6. Regression: FTS5 Delete Cascade / Update Sync & Natural Long Query OR Recall

    @Test("Deleting message cascades to memory_facts and triggers FTS5 cleanup with zero orphans, and UPDATE syncs FTS5")
    func ftsTriggersKeepIndexSyncedOnUpdateAndCascadeDelete() throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-trig")

        try store.writeSync { db in
            try db.execute(
                sql: """
                    INSERT INTO messages (
                        id, character_id, channel_entity_id, sender_id,
                        is_from_owner, direction, body, created_at
                    ) VALUES ('m-secret', 'char-trig', 'telegram:dm:1', 'owner', 1, 'in', '隐私密码在抽屉里', 100)
                    """
            )
            let seg = try NLTokenizerSegmenter.indexFact(
                in: db,
                factID: "f-secret",
                characterID: "char-trig",
                rawText: "隐私密码在抽屉里"
            )
            try db.execute(
                sql: """
                    INSERT INTO memory_facts (
                        id, character_id, layer, subject_kind, audience_scope,
                        gist, segmented_text, source_message_id, valid_from, updated_at
                    ) VALUES ('f-secret', 'char-trig', 'episodic', 'owner', 'private_owner',
                              '隐私密码在抽屉里', ?, 'm-secret', 100, 100)
                    """,
                arguments: [seg]
            )
        }

        let beforeUpdate = try store.readSync { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: "char-trig", userQuery: "抽屉")
        }
        #expect(beforeUpdate.map(\.factID) == ["f-secret"])

        // UPDATE segmented_text fires trg_memory_facts_au to replace FTS5 content.
        let updatedSeg = NLTokenizerSegmenter.segment("重要文件放在保险箱")
        try store.writeSync { db in
            try db.execute(
                sql: "UPDATE memory_facts SET segmented_text = ? WHERE id = 'f-secret'",
                arguments: [updatedSeg]
            )
        }
        let afterUpdateOld = try store.readSync { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: "char-trig", userQuery: "抽屉")
        }
        let afterUpdateNew = try store.readSync { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: "char-trig", userQuery: "保险箱")
        }
        #expect(afterUpdateOld.isEmpty)
        #expect(afterUpdateNew.map(\.factID) == ["f-secret"])

        // DELETE message cascades to memory_facts and fires trg_memory_facts_ad leaving 0 FTS5 rows.
        try store.writeSync { db in
            try db.execute(sql: "DELETE FROM messages WHERE id = 'm-secret'")
        }
        let (remainingFacts, remainingFTS, searchAfterDelete) = try store.readSync { db in
            let facts = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts") ?? -1
            let fts = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts_fts") ?? -1
            let hits = try NLTokenizerSegmenter.searchFacts(in: db, characterID: "char-trig", userQuery: "保险箱")
            return (facts, fts, hits)
        }
        #expect(remainingFacts == 0)
        #expect(remainingFTS == 0)
        #expect(searchAfterDelete.isEmpty)
    }

    @Test("NLTokenizerSegmenter natural long conversational query recalls Hangzhou fact via default OR + bm25")
    func naturalLongQueryRecallsViaDefaultOR() throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-or")

        try store.writeSync { db in
            for (id, text) in [
                ("f-hangzhou", "我下周要去杭州出差"),
                ("f-coffee", "周末在家手冲耶加雪菲咖啡"),
            ] {
                let seg = try NLTokenizerSegmenter.indexFact(
                    in: db,
                    factID: id,
                    characterID: "char-or",
                    rawText: text
                )
                try db.execute(
                    sql: """
                        INSERT INTO memory_facts (
                            id, character_id, layer, subject_kind, audience_scope,
                            gist, segmented_text, valid_from, updated_at
                        ) VALUES (?, 'char-or', 'episodic', 'owner', 'private_owner', ?, ?, 100, 100)
                        """,
                    arguments: [id, text, seg]
                )
            }
        }

        let orExpr = try #require(NLTokenizerSegmenter.buildSafeFTSQuery(from: "杭州 出差"))
        let andExpr = try #require(NLTokenizerSegmenter.buildSafeFTSQuery(from: "杭州 出差", matchAll: true))
        #expect(orExpr.contains(" OR "))
        #expect(!andExpr.contains(" OR "))

        let longQuery = "下周去杭州出差要带什么雨伞和充电器吗"
        let hits = try store.readSync { db in
            try NLTokenizerSegmenter.searchFacts(in: db, characterID: "char-or", userQuery: longQuery)
        }
        #expect(hits.first?.factID == "f-hangzhou")
    }
}
