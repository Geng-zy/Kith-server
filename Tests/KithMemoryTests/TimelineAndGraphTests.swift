// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithMemory
import os
import Testing

private final class ControllableEmbeddingProvider: EmbeddingProvider, Sendable {
    enum Behavior: Sendable {
        case succeed([[Float]])
        case fail(EmbeddingProviderFailureKind)
        case hangUntilCancelled
    }

    struct State: Sendable {
        var behavior: Behavior
        var callCount = 0
        var cancellationCount = 0
    }

    let providerID: String
    let endpoint: String
    let modelName: String
    let isLocal: Bool
    private let lock: OSAllocatedUnfairLock<State>

    init(
        providerID: String = "remote-embed",
        endpoint: String = "https://api.example.com/v1",
        modelName: String = "embed-v1",
        isLocal: Bool = false,
        behavior: Behavior,
    ) {
        self.providerID = providerID
        self.endpoint = endpoint
        self.modelName = modelName
        self.isLocal = isLocal
        lock = OSAllocatedUnfairLock(initialState: State(behavior: behavior))
    }

    func setBehavior(_ behavior: Behavior) {
        lock.withLock { $0.behavior = behavior }
    }

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func embed(texts: [String]) async throws -> [[Float]] {
        let behavior = lock.withLock { state -> Behavior in
            state.callCount += 1
            return state.behavior
        }
        switch behavior {
        case let .succeed(vectors):
            return vectors
        case let .fail(kind):
            throw EmbeddingProviderError(kind)
        case .hangUntilCancelled:
            let pending = OSAllocatedUnfairLock<CheckedContinuation<[[Float]], Error>?>(initialState: nil)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if Task.isCancelled {
                        self.lock.withLock { $0.cancellationCount += 1 }
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    pending.withLock { $0 = continuation }
                }
            } onCancel: {
                self.lock.withLock { $0.cancellationCount += 1 }
                let popped = pending.withLock { current -> CheckedContinuation<[[Float]], Error>? in
                    let old = current
                    current = nil
                    return old
                }
                popped?.resume(throwing: CancellationError())
            }
        }
    }
}

@Suite("TimelineParser, EntityGraphTraverser & EmbeddingProviderGuard")
struct TimelineAndGraphTests {
    private func makeDate(
        year: Int, month: Int, day: Int, hour: Int, minute: Int = 0, timeZone: TimeZone,
    ) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return try #require(calendar.date(from: DateComponents(
            timeZone: timeZone, year: year, month: month, day: day, hour: hour, minute: minute, second: 0,
        )))
    }

    private func components(of timestamp: Int64, timeZone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: Date(timeIntervalSince1970: TimeInterval(timestamp)),
        )
    }

    // MARK: - 1. TimelineParser (04:00 Late-Night Logical Day & DST Spring/Fall Safety)

    @Test
    func `TimelineParser enforces 04:00 late-night logical day rollover in Asia/Shanghai and parses colloquial windows`(
    ) throws {
        let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
        // 2026-06-15 02:30 -> still logical 2026-06-14, so "昨天" MUST resolve to 2026-06-13 [04:00 .. 2026-06-14 04:00).
        let lateNight = try makeDate(year: 2026, month: 6, day: 15, hour: 2, minute: 30, timeZone: shanghai)
        let yesterday = try #require(TimelineParser.parse("昨天聊了啥", now: lateNight, timeZone: shanghai))
        #expect(yesterday.matchedExpression == "昨天")
        let yStart = components(of: yesterday.startTimestamp, timeZone: shanghai)
        let yEnd = components(of: yesterday.endTimestamp, timeZone: shanghai)
        #expect(yStart.year == 2026 && yStart.month == 6 && yStart.day == 13 && yStart.hour == 4)
        #expect(yEnd.year == 2026 && yEnd.month == 6 && yEnd.day == 14 && yEnd.hour == 4)

        // Daytime 2026-06-15 15:00 -> logical 2026-06-15.
        let afternoon = try makeDate(year: 2026, month: 6, day: 15, hour: 15, timeZone: shanghai)

        let dayBefore = try #require(TimelineParser.parse("前天去哪了", now: afternoon, timeZone: shanghai))
        #expect(components(of: dayBefore.startTimestamp, timeZone: shanghai).day == 13)
        #expect(components(of: dayBefore.endTimestamp, timeZone: shanghai).day == 14)

        let recent3 = try #require(TimelineParser.parse("最近3天发生了什么", now: afternoon, timeZone: shanghai))
        #expect(components(of: recent3.startTimestamp, timeZone: shanghai).day == 13)
        #expect(components(of: recent3.endTimestamp, timeZone: shanghai).day == 16)

        let lastMonth = try #require(TimelineParser.parse("上个月的计划", now: afternoon, timeZone: shanghai))
        let lmStart = components(of: lastMonth.startTimestamp, timeZone: shanghai)
        let lmEnd = components(of: lastMonth.endTimestamp, timeZone: shanghai)
        #expect(lmStart.month == 5 && lmStart.day == 1 && lmStart.hour == 4)
        #expect(lmEnd.month == 6 && lmEnd.day == 1 && lmEnd.hour == 4)

        let lastWinter = try #require(TimelineParser.parse("去年冬天我们聊过滑雪", now: afternoon, timeZone: shanghai))
        let lwStart = components(of: lastWinter.startTimestamp, timeZone: shanghai)
        let lwEnd = components(of: lastWinter.endTimestamp, timeZone: shanghai)
        #expect(lwStart.year == 2025 && lwStart.month == 12 && lwStart.day == 1 && lwStart.hour == 4)
        #expect(lwEnd.year == 2026 && lwEnd.month == 3 && lwEnd.day == 1 && lwEnd.hour == 4)

        #expect(TimelineParser.parse("今天天气怎么样吗没有？", now: afternoon, timeZone: shanghai)?.matchedExpression == "今天")
        #expect(TimelineParser.parse("你最喜欢喝什么咖啡", now: afternoon, timeZone: shanghai) == nil)
    }

    @Test
    func `TimelineParser stays aligned across America/New_York spring-forward (23h) and fall-back (25h) DST transitions`(
    ) throws {
        let ny = try #require(TimeZone(identifier: "America/New_York"))

        // Spring-forward 2026-03-08 (clocks jump 02:00 -> 03:00; 23-hour day).
        let springNoon = try makeDate(year: 2026, month: 3, day: 8, hour: 12, timeZone: ny)
        let springYesterday = try #require(TimelineParser.parse("昨天", now: springNoon, timeZone: ny))
        let syStart = components(of: springYesterday.startTimestamp, timeZone: ny)
        let syEnd = components(of: springYesterday.endTimestamp, timeZone: ny)
        #expect(syStart.month == 3 && syStart.day == 7 && syStart.hour == 4)
        #expect(syEnd.month == 3 && syEnd.day == 8 && syEnd.hour == 4)
        #expect(springYesterday.endTimestamp - springYesterday.startTimestamp == 23 * 3600)

        let springLastWeek = try #require(TimelineParser.parse("上周", now: springNoon, timeZone: ny))
        let slwStart = components(of: springLastWeek.startTimestamp, timeZone: ny)
        let slwEnd = components(of: springLastWeek.endTimestamp, timeZone: ny)
        #expect(slwStart.month == 2 && slwStart.day == 23 && slwStart.hour == 4)
        #expect(slwEnd.month == 3 && slwEnd.day == 2 && slwEnd.hour == 4)

        // Fall-back 2026-11-01 (clocks repeat 01:00-02:00; 25-hour day).
        let fallNoon = try makeDate(year: 2026, month: 11, day: 1, hour: 12, timeZone: ny)
        let fallYesterday = try #require(TimelineParser.parse("昨天", now: fallNoon, timeZone: ny))
        let fyStart = components(of: fallYesterday.startTimestamp, timeZone: ny)
        let fyEnd = components(of: fallYesterday.endTimestamp, timeZone: ny)
        #expect(fyStart.month == 10 && fyStart.day == 31 && fyStart.hour == 4)
        #expect(fyEnd.month == 11 && fyEnd.day == 1 && fyEnd.hour == 4)
        #expect(fallYesterday.endTimestamp - fallYesterday.startTimestamp == 25 * 3600)
    }

    // MARK: - 2. EntityGraphTraverser 1–2 Hop Anti-Privacy-Leakage Iron Gate

    @Test
    func `EntityGraphTraverser blocks cross-hop private_owner leakage from shared nodes while ranking 1-hop above 2-hop`(
    ) throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-graph")

        try store.writeSync { db in
            // Entities: Shared A (alias "小橘") -> Shared B -> Shared C (public) & Secret D (private).
            for (id, name, aliases) in [
                ("e-a", "橘猫", "小橘,orange"),
                ("e-b", "宠物医院", ""),
                ("e-c", "疫苗本", ""),
                ("e-d", "家庭住址", ""),
            ] {
                try db.execute(
                    sql: """
                    INSERT INTO memory_entities (id, character_id, canonical_name, entity_type, aliases_text, updated_at)
                    VALUES (?, 'char-graph', ?, 'thing', ?, 100)
                    """,
                    arguments: [id, name, aliases],
                )
            }

            // Facts: f-ab (hop 1 shared), f-public (hop 2 shared), f-secret (hop 2 private_owner).
            for (id, scope, gist) in [
                ("f-ab", "shared_group", "橘猫去了宠物医院"),
                ("f-public", "shared_group", "宠物医院发放了疫苗本"),
                ("f-secret", "private_owner", "宠物医院就在主人家楼下"),
            ] {
                try db.execute(
                    sql: """
                    INSERT INTO memory_facts (
                        id, character_id, layer, subject_kind, audience_scope,
                        gist, segmented_text, valid_from, updated_at
                    ) VALUES (?, 'char-graph', 'episodic', 'owner', ?, ?, ?, 100, 100)
                    """,
                    arguments: [id, scope, gist, gist],
                )
            }

            // Edges: A--B (shared), B--C (shared -> f-public), B--D (private_owner -> f-secret).
            for (id, fromID, toID, factID, scope) in [
                ("edge-1", "e-a", "e-b", "f-ab", "shared_group"),
                ("edge-2", "e-b", "e-c", "f-public", "shared_group"),
                ("edge-3", "e-b", "e-d", "f-secret", "private_owner"),
            ] {
                try db.execute(
                    sql: """
                    INSERT INTO memory_edges (
                        id, character_id, from_entity_id, to_entity_id,
                        relation, fact_id, audience_scope, weight
                    ) VALUES (?, 'char-graph', ?, ?, 'related', ?, ?, 1.0)
                    """,
                    arguments: [id, fromID, toID, factID, scope],
                )
            }
        }

        // Group chat query using alias "小橘" -> sees hop-1 f-ab & hop-2 f-public, ZERO leakage of f-secret.
        let groupMatches = try store.readSync { db in
            try EntityGraphTraverser.traverse(
                in: db, characterID: "char-graph", tokens: ["小橘"], allowedScopes: ["shared_group"], limit: 10,
            )
        }
        #expect(groupMatches.map(\.factID) == ["f-ab", "f-public"])
        #expect(!groupMatches.contains { $0.factID == "f-secret" })
        #expect(groupMatches[0].hopDistance == 1 && groupMatches[1].hopDistance == 2)

        // Owner DM query sees all three, with hop-1 strictly ranked above hop-2.
        let ownerMatches = try store.readSync { db in
            try EntityGraphTraverser.traverse(
                in: db, characterID: "char-graph", tokens: ["小橘"], allowedScopes: ["private_owner", "shared_group"],
                limit: 10,
            )
        }
        #expect(ownerMatches.first?.factID == "f-ab")
        #expect(ownerMatches.first?.hopDistance == 1)
        #expect(Set(ownerMatches.map(\.factID)) == ["f-ab", "f-public", "f-secret"])
    }

    // MARK: - 3. EmbeddingProviderGuard Timeout, 30min Cooldown, Key Reset & Reindex Query

    @Test
    func `EmbeddingProviderGuard cancels timed-out remote calls, enforces 30m 401/402/403 cooldown, resets on key change, and finds stale facts`(
    ) async throws {
        let baseNow = Date(timeIntervalSince1970: 1_798_000_000)
        let mockClock = OSAllocatedUnfairLock(initialState: baseNow)
        let guardActor = EmbeddingProviderGuard(
            remoteTimeoutNanoseconds: 25_000_000, // 25ms fast deterministic timeout
            authCooldownSeconds: 1800,
            nowProvider: { mockClock.withLock { $0 } },
        )

        // 1. Hanging remote call degrades on timeout and cancels the underlying task.
        let hangingProvider = ControllableEmbeddingProvider(providerID: "slow-remote", behavior: .hangUntilCancelled)
        let timeoutResult = await guardActor.embed(texts: ["hello"], using: hangingProvider)
        #expect(timeoutResult == .degraded(reason: .timeout))
        #expect(hangingProvider.snapshot().cancellationCount >= 1)

        // 2. HTTP 401/402/403 enters 30-minute cooldown (subsequent calls make 0 remote attempts).
        let authProvider = ControllableEmbeddingProvider(
            providerID: "cloud-embed",
            behavior: .fail(.authOrBillingHTTPStatus(401)),
        )
        let firstFail = await guardActor.embed(texts: ["hello"], using: authProvider)
        #expect(firstFail == .degraded(reason: .authOrBillingFailure(statusCode: 401)))
        #expect(await guardActor.isInCooldown(providerID: "cloud-embed") == true)
        #expect(authProvider.snapshot().callCount == 1)

        // During cooldown (t + 60s), guard short-circuits with 0 remote invocations.
        mockClock.withLock { $0 = baseNow.addingTimeInterval(60) }
        let cooledResult = await guardActor.embed(texts: ["again"], using: authProvider)
        if case let .degraded(.authCooldown(status, _)) = cooledResult {
            #expect(status == 401)
        } else {
            Issue.record("Expected .degraded(.authCooldown), got \(cooledResult)")
        }
        #expect(authProvider.snapshot().callCount == 1)

        // 3. Credential replacement immediately clears cooldown and restores remote calls.
        authProvider.setBehavior(.succeed([[0.5, 0.5]]))
        await guardActor.invalidateCooldownOnCredentialChange(providerID: "cloud-embed")
        #expect(await guardActor.isInCooldown(providerID: "cloud-embed") == false)
        let recovered = await guardActor.embed(texts: ["restored"], using: authProvider)
        #expect(recovered == .vectors([[0.5, 0.5]]))
        #expect(authProvider.snapshot().callCount == 2)

        // 4. Real SQLite factsNeedingReindex returns NULL-embedding and stale-spaceHash rows only.
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-reindex")
        let backend = SQLiteVecVectorBackend()
        let oldSpace = try VectorSpaceFingerprint.make(endpoint: "https://old.example", model: "old-m")
        let newSpace = try VectorSpaceFingerprint.make(endpoint: "local://mlx", model: "qwen3-embed")

        try store.writeSync { db in
            for id in ["f-null", "f-old", "f-fresh"] {
                try db.execute(
                    sql: """
                    INSERT INTO memory_facts (
                        id, character_id, layer, subject_kind, audience_scope,
                        gist, segmented_text, valid_from, updated_at
                    ) VALUES (?, 'char-reindex', 'episodic', 'owner', 'private_owner', ?, ?, 100, 100)
                    """,
                    arguments: [id, "gist-\(id)", "gist \(id)"],
                )
            }
            try backend.upsertEmbedding(in: db, factID: "f-old", vector: [1, 0], spaceHash: oldSpace)
            try backend.upsertEmbedding(in: db, factID: "f-fresh", vector: [0, 1], spaceHash: newSpace)
        }

        let candidates = try store.readSync { db in
            try EmbeddingProviderGuard.factsNeedingReindex(
                in: db, characterID: "char-reindex", targetSpaceHash: newSpace, limit: 50,
            )
        }
        #expect(Set(candidates.map(\.factID)) == ["f-null", "f-old"])
    }
}
