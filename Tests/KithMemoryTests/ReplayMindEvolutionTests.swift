// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithCore
import KithMemory
import Testing

private actor ScriptedReviewProvider: PersonaReviewProvider {
    private var proposals: [PersonaEvolutionProposal]

    init(proposals: [PersonaEvolutionProposal]) { self.proposals = proposals }

    func reviewEvolution(context _: PersonaReviewContext) async throws -> PersonaEvolutionProposal {
        proposals.isEmpty
            ? PersonaEvolutionProposal(evolutionID: "evo-noop", changes: [], summary: "noop")
            : proposals.removeFirst()
    }
}

private actor MutableBudgetChecker: EvolutionBudgetChecker {
    private var available: Bool

    init(available: Bool) { self.available = available }
    func setAvailable(_ value: Bool) { available = value }
    func canSpendEvolutionBudget(characterID _: String) async -> Bool { available }
}

private actor OverlapProbe {
    private var activeCount = 0
    private(set) var maxConcurrent = 0
    private(set) var completedCount = 0

    func enter() { activeCount += 1; maxConcurrent = max(maxConcurrent, activeCount) }
    func leave() { activeCount -= 1; completedCount += 1 }
    func summary() -> (maxConcurrent: Int, completed: Int) { (maxConcurrent, completedCount) }
}

@Suite("PersonalityEvolutionEngine, MindMaintenanceActor & ReplayMind Multi-Day Regression")
struct ReplayMindEvolutionTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step14b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup failed: \(error)") }
    }

    @discardableResult
    private func feedTurns(
        range: ClosedRange<Int>, prefix: String, in store: CharacterDatabaseStore,
        engine: PersonalityEvolutionEngine, charID: String, isIncognito: Bool = false,
        pacing: EvolutionPacingPreset, at date: Date,
    ) async throws -> EvolutionStateRecord {
        let ts = Int64(date.timeIntervalSince1970.rounded(.down))
        var latest = EvolutionStateRecord(
            characterID: charID, turnsSinceEvolution: 0, lastEvolvedAt: nil,
            lastReviewedMessageID: nil, pendingReview: false, unreadGrowthDot: false, updatedAt: ts,
        )
        for idx in range {
            let msgID = "\(prefix)-\(idx)"
            try await store.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO messages (
                        id, character_id, channel_entity_id, sender_id,
                        is_from_owner, direction, body, is_recalled, is_incognito, created_at
                    ) VALUES (?, ?, 'telegram:dm:1', 'owner', 1, 'in', ?, 0, ?, ?)
                    """,
                    arguments: [msgID, charID, "对话 \(idx)", isIncognito ? 1 : 0, ts],
                )
            }
            latest = try await engine.recordConversationTurn(
                in: store, characterID: charID, messageID: msgID,
                isIncognito: isIncognito, pacing: pacing, now: date,
            )
        }
        return latest
    }

    // MARK: - 1. 40 Turns Across 24h + 4 Pacing Presets + Incognito Skip

    @Test
    func `Evolution respects off preset, skips incognito turns, triggers at 40 turns, and gates second cycle by 24h`(
    ) async throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-pace")
        let t0 = Date(timeIntervalSince1970: 1_780_500_000)
        let provider = ScriptedReviewProvider(proposals: [
            PersonaEvolutionProposal(
                evolutionID: "evo-1",
                changes: [.upsert(
                    traitID: "t-1",
                    dimension: .warmthTone,
                    content: "晚安时语气轻柔",
                    audienceScope: "private_owner",
                )],
                summary: "第 1 轮演化",
            ),
            PersonaEvolutionProposal(
                evolutionID: "evo-2",
                changes: [.upsert(
                    traitID: "t-2",
                    dimension: .speechQuirks,
                    content: "喜欢简短反问开玩笑",
                    audienceScope: "private_owner",
                )],
                summary: "第 2 轮演化",
            ),
        ])
        let engine = PersonalityEvolutionEngine(
            reviewProvider: provider,
            budgetChecker: MutableBudgetChecker(available: true),
        )

        #expect(EvolutionPacingPreset.off.minimumTurns == nil && EvolutionPacingPreset.slow.minimumTurns == 50)
        #expect(EvolutionPacingPreset.natural.minimumTurns == 40 && EvolutionPacingPreset.fast.minimumTurns == 30)

        _ = try await feedTurns(
            range: 1 ... 39,
            prefix: "m",
            in: store,
            engine: engine,
            charID: "char-pace",
            pacing: .natural,
            at: t0,
        )
        let afterInc = try await feedTurns(
            range: 1 ... 10, prefix: "inc", in: store, engine: engine, charID: "char-pace",
            isIncognito: true, pacing: .natural, at: t0,
        )
        #expect(afterInc.turnsSinceEvolution == 39)
        #expect(try await engine
            .runReviewIfDue(in: store, characterID: "char-pace", pacing: .natural, now: t0) == .notDue)
        #expect(try await engine
            .runReviewIfDue(in: store, characterID: "char-pace", pacing: .off, now: t0) == .disabled)

        let s40 = try await feedTurns(
            range: 40 ... 40,
            prefix: "m",
            in: store,
            engine: engine,
            charID: "char-pace",
            pacing: .natural,
            at: t0,
        )
        #expect(s40.pendingReview == true)
        guard case let .applied(c1) = try await engine.runReviewIfDue(
            in: store,
            characterID: "char-pace",
            pacing: .natural,
            now: t0,
        ) else {
            Issue.record("Expected first evolution to apply"); return
        }
        #expect(c1.appliedChangeCount == 1)

        // Within 24h, 40 more turns stay gated until 24h elapses.
        let t12h = t0.addingTimeInterval(12 * 3600)
        _ = try await feedTurns(
            range: 41 ... 80,
            prefix: "m",
            in: store,
            engine: engine,
            charID: "char-pace",
            pacing: .natural,
            at: t12h,
        )
        #expect(try await engine
            .runReviewIfDue(in: store, characterID: "char-pace", pacing: .natural, now: t12h) == .notDue)

        let t25h = t0.addingTimeInterval(25 * 3600)
        guard case let .applied(c2) = try await engine.runReviewIfDue(
            in: store,
            characterID: "char-pace",
            pacing: .natural,
            now: t25h,
        ) else {
            Issue.record("Expected second evolution after 24h"); return
        }
        #expect(c2.appliedChangeCount == 1)
    }

    // MARK: - 2. Offline Restart Catch-Up & Budget Exhaustion Preserves Watermark

    @Test
    func `Budget exhaustion preserves watermark and pending_review, then restart catches up seamlessly`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-restart", paths: paths)
        let t0 = Date(timeIntervalSince1970: 1_780_600_000)
        let budget = MutableBudgetChecker(available: false)
        let provider = ScriptedReviewProvider(proposals: [
            PersonaEvolutionProposal(
                evolutionID: "evo-catchup",
                changes: [.upsert(
                    traitID: "t-catch",
                    dimension: .addressing,
                    content: "重启补跑昵称",
                    audienceScope: "private_owner",
                )],
                summary: "重启后补跑",
            ),
        ])
        let engineBefore = PersonalityEvolutionEngine(reviewProvider: provider, budgetChecker: budget)
        _ = try await feedTurns(
            range: 1 ... 40,
            prefix: "msg",
            in: store,
            engine: engineBefore,
            charID: "char-restart",
            pacing: .natural,
            at: t0,
        )

        let deferred = try await engineBefore.runReviewIfDue(
            in: store,
            characterID: "char-restart",
            pacing: .natural,
            now: t0,
        )
        #expect(deferred == .deferredInsufficientBudget)

        let before = try #require(try await PersonaSnapshotStore.loadEvolutionState(
            in: store,
            characterID: "char-restart",
        ))
        #expect(before.pendingReview == true && before.turnsSinceEvolution == 40 && before.lastReviewedMessageID == nil)

        // Simulate daemon restart with fresh actor & engine against same WAL store + restored budget.
        await budget.setAvailable(true)
        let engineAfter = PersonalityEvolutionEngine(
            maintenanceActor: MindMaintenanceActor(),
            reviewProvider: provider,
            budgetChecker: budget,
        )
        guard case let .applied(commit) = try await engineAfter.runReviewIfDue(
            in: store, characterID: "char-restart", pacing: .natural, now: t0.addingTimeInterval(600),
        ) else {
            Issue.record("Expected catch-up apply after restart"); return
        }
        #expect(commit.appliedChangeCount == 1)

        let after = try #require(try await PersonaSnapshotStore.loadEvolutionState(
            in: store,
            characterID: "char-restart",
        ))
        #expect(after.turnsSinceEvolution == 0 && after.pendingReview == false)
        #expect(after.lastReviewedMessageID == "msg-40" && after.unreadGrowthDot == true)
    }

    // MARK: - 3. RequireApproval Workflow & MindMaintenanceActor Strict Serialization

    @Test
    func `RequireApproval stages proposals cleanly and MindMaintenanceActor serializes concurrent jobs without overlap`(
    ) async throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-approve")
        let t0 = Date(timeIntervalSince1970: 1_780_700_000)
        let prop1 = PersonaEvolutionProposal(
            evolutionID: "evo-app-1",
            changes: [.upsert(
                traitID: "t-app",
                dimension: .warmthTone,
                content: "审批后温度",
                audienceScope: "private_owner",
            )],
            summary: "待审批 1",
        )
        let prop2 = PersonaEvolutionProposal(
            evolutionID: "evo-app-2",
            changes: [.upsert(
                traitID: "t-rej",
                dimension: .speechQuirks,
                content: "将被拒绝",
                audienceScope: "private_owner",
            )],
            summary: "待审批 2",
        )
        let engine = PersonalityEvolutionEngine(
            reviewProvider: ScriptedReviewProvider(proposals: [prop1, prop2]),
            budgetChecker: MutableBudgetChecker(available: true), applyMode: .requireApproval,
        )

        _ = try await feedTurns(
            range: 1 ... 30,
            prefix: "a",
            in: store,
            engine: engine,
            charID: "char-approve",
            pacing: .fast,
            at: t0,
        )
        #expect(try await engine
            .runReviewIfDue(in: store, characterID: "char-approve", pacing: .fast, now: t0) ==
            .awaitingUserApproval(prop1))
        #expect(try await PersonaSnapshotStore.listTraits(in: store, characterID: "char-approve").isEmpty)

        #expect(try await engine.approveProposal(in: store, characterID: "char-approve", proposal: prop1, now: t0)
            .appliedChangeCount == 1)
        #expect(try await PersonaSnapshotStore.listTraits(in: store, characterID: "char-approve")
            .map(\.id) == ["t-app"])

        let t25h = t0.addingTimeInterval(25 * 3600)
        _ = try await feedTurns(
            range: 31 ... 60,
            prefix: "a",
            in: store,
            engine: engine,
            charID: "char-approve",
            pacing: .fast,
            at: t25h,
        )
        #expect(try await engine
            .runReviewIfDue(in: store, characterID: "char-approve", pacing: .fast, now: t25h) ==
            .awaitingUserApproval(prop2))
        try await engine.rejectProposal(in: store, characterID: "char-approve", now: t25h)
        #expect(try await PersonaSnapshotStore.listTraits(in: store, characterID: "char-approve")
            .map(\.id) == ["t-app"])
        #expect(try await engine
            .runReviewIfDue(in: store, characterID: "char-approve", pacing: .fast, now: t25h) == .notDue)

        let serializer = MindMaintenanceActor()
        let probe = OverlapProbe()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 1 ... 6 {
                group.addTask {
                    try await serializer.runSerialized(characterID: "char-lock") {
                        await probe.enter()
                        await Task.yield()
                        await probe.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        let probeSummary = await probe.summary()
        #expect(probeSummary.maxConcurrent == 1 && probeSummary.completed == 6)
    }

    // MARK: - 4. ReplayMind End-to-End Multi-Day Scenario

    @Test
    func `ReplayMind verifies pin protection, incognito skip, budget recovery, restart catch-up, and tombstone rollback`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-replay", paths: paths)
        let provider = ScriptedReviewProvider(proposals: [
            PersonaEvolutionProposal(
                evolutionID: "evo-replay-1",
                changes: [
                    .upsert(
                        traitID: "t-pin",
                        dimension: .addressing,
                        content: "企图覆盖钉选",
                        audienceScope: "private_owner",
                    ),
                    .upsert(
                        traitID: "t-del-later",
                        dimension: .boundaries,
                        content: "稍后删除条目",
                        audienceScope: "private_owner",
                    ),
                    .upsert(traitID: "t-keep", dimension: .warmthTone, content: "保留习惯", audienceScope: "private_owner"),
                    .upsert(
                        traitID: "t-cap3",
                        dimension: .speechQuirks,
                        content: "第3条有效变更",
                        audienceScope: "private_owner",
                    ),
                    .upsert(
                        traitID: "t-overcap",
                        dimension: .sharedLoreMoments,
                        content: "超上限截断",
                        audienceScope: "private_owner",
                    ),
                ],
                summary: "多日回放首轮演化",
            ),
        ])

        var events: [ReplayMindEvent] = [
            .pinManualTrait(id: "t-pin", dimension: .addressing, content: "主人钉选昵称"),
            .setBudgetAvailable(false),
        ]
        events.append(contentsOf: (1 ... 39).map { .turn(messageID: "r-\($0)", body: "对话 \($0)") })
        events.append(contentsOf: (1 ... 5).map { .turn(messageID: "ri-\($0)", body: "无痕 \($0)", isIncognito: true) })
        events.append(contentsOf: [
            .turn(messageID: "r-40", body: "第40轮"), .triggerMaintenanceCheck, .simulateRestart,
            .advanceClock(seconds: 3600), .setBudgetAvailable(true), .triggerMaintenanceCheck,
            .deleteTrait(id: "t-del-later"), .rollback(version: 1),
        ])

        let report = try await ReplayMindHarness.replayMind(
            in: store, characterID: "char-replay", startDate: Date(timeIntervalSince1970: 1_780_800_000),
            pacing: .natural, reviewProvider: provider, events: events,
        )

        #expect(report.outcomes.count == 2 && report.outcomes[0] == .deferredInsufficientBudget)
        guard case let .applied(commit) = report.outcomes[1] else {
            Issue.record("Expected applied commit on catch-up"); return
        }
        #expect(commit.skippedPinnedCount == 1 && commit.appliedChangeCount == 3 && commit.skippedOverCapCount == 1)
        #expect(report.rollbackResults.map(\.filteredTombstonedIDs) == [["t-del-later"]])
        #expect(report.snapshotVersions == [0, 1, 2])

        let byID = Dictionary(uniqueKeysWithValues: report.finalTraits.map { ($0.id, $0) })
        #expect(byID["t-pin"]?.content == "主人钉选昵称" && byID["t-keep"] != nil && byID["t-cap3"] != nil)
        #expect(byID["t-overcap"] == nil && byID["t-del-later"] == nil)
    }
}
