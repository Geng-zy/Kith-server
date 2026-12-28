// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import GRDB
import KithAI
import KithChannels
import KithContracts
import KithCore
import KithDaemon
import KithMemory
import Testing

private actor StubEqualChannelAdapter: ChannelAdapter {
    nonisolated let id: String
    nonisolated let caps: ChannelCaps
    private var sentMessages: [ChannelMessage] = []
    private let recallOutcome: DeliveryOutcome

    init(id: String, caps: ChannelCaps, recallOutcome: DeliveryOutcome = .sent(remoteMessageID: "recalled")) {
        self.id = id
        self.caps = caps
        self.recallOutcome = recallOutcome
    }

    func start(eventHandler _: @escaping @Sendable (ChannelEvent) async -> Void) async throws {}
    func stop() async {}
    func sendTyping(in _: ChannelEntityID) async throws {}

    func send(_ message: ChannelMessage) async -> DeliveryOutcome {
        sentMessages.append(message)
        return .sent(remoteMessageID: "remote-\(sentMessages.count)")
    }

    func recall(messageID _: String, in _: ChannelEntityID) async -> DeliveryOutcome { recallOutcome }
    func recordedSentMessages() -> [ChannelMessage] { sentMessages }
}

private actor CountingStubLLMProvider: LLMProvider {
    nonisolated let id = "stub-phase4-llm"
    nonisolated let capabilities = LLMCapabilities(
        supportsVision: false,
        maxContextTokens: 32000,
        maxOutputTokens: 2048,
    )
    private var callCount = 0
    func totalCalls() -> Int { callCount }

    nonisolated func streamCompletion(_ request: LLMRequest) -> AsyncThrowingStream<LLMChunk, Error> {
        let userText = request.messages.last?.parts.compactMap {
            if case let .text(t) = $0 { return t }; return nil
        }.joined() ?? ""
        return AsyncThrowingStream { cont in
            Task {
                await self.increment()
                cont.yield(.textDelta("收到啦：\(userText)"))
                cont.yield(.completed(finishReason: "stop", usage: nil))
                cont.finish()
            }
        }
    }

    private func increment() { callCount += 1 }
}

private struct StubReminderSpeech: ReminderSpeechGenerator {
    func generateSpokenReminder(for task: ScheduledTaskRecord) async throws -> String { task.fallbackText }
}

private struct StubReminderDeliverer: ScheduledTaskDeliverer {
    func deliver(task _: ScheduledTaskRecord, text _: String) async throws {}
}

private actor StubWebhookTransport: ChannelHTTPTransport {
    private var postBodies: [String] = []

    func data(for request: URLRequest, allowLoopback _: Bool) async throws -> (HTTPURLResponse, Data) {
        guard let url = request.url,
              let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
        else { throw URLError(.badURL) }
        postBodies.append(request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) } ?? "")
        return (resp, Data(#"{"ok":true}"#.utf8))
    }

    func downloadBounded(
        for req: URLRequest,
        allowLoopback: Bool,
        maxBytes _: Int,
    ) async throws -> (HTTPURLResponse, Data) {
        try await data(for: req, allowLoopback: allowLoopback)
    }

    func recordedBodies() -> [String] { postBodies }
}

private struct StubPublicResolver: HostResolver {
    func resolveIPAddresses(host _: String) async throws -> [String] { ["93.184.216.34"] }
}

private struct StubMemoryProbe: HardwareMemoryProbe {
    let bytes: UInt64
    func sample() -> HardwareMemoryProbeResult { HardwareMemoryProbeResult(physicalMemoryBytes: bytes) }
}

@Suite("Phase 4 Top-Layer Cross-Module Bridge & Regret Degradation Suite")
struct Phase4ChannelBridgeTests {
    private struct TestFixture {
        let paths: KithPaths
        let store: CharacterDatabaseStore
        let llm: CountingStubLLMProvider
        let coordinator: DaemonPhase3Coordinator
        let debouncer: TurnDebouncer
        let scheduler: FollowupScheduler
    }

    private static func makeFixture() async throws -> TestFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-p4-bridge-\(UUID().uuidString)", isDirectory: true)
        let paths = KithPaths(rootURL: root)
        try paths.ensureCoreDirectories()
        let store = try await CharacterDatabaseStore.open(characterID: "char-hana", paths: paths)
        let llm = CountingStubLLMProvider()
        let target = ModelRouteTarget(role: .primary, provider: llm, modelID: "stub-chat")
        let router = ModelRouter(primary: target)
        let pipeline = TurnPipeline(modelRouter: router, deliveryLock: DeliveryLockCoordinator())
        let budget = try BudgetGuard(
            config: BudgetGuardConfig(dailyMainLimitUSD: 10, dailyEvolutionReserveUSD: 1),
            ledgerFileURL: paths.dataDir.appendingPathComponent("budget-p4.json"),
        )
        let gov = HardwareMemoryGovernor(probe: StubMemoryProbe(bytes: 24 * 1024 * 1024 * 1024))
        let coordinator = DaemonPhase3Coordinator(
            characterID: "char-hana", incognitoController: IncognitoController(),
            budgetGuard: budget, memoryGovernor: gov, modelRouter: router, turnPipeline: pipeline,
        )
        return TestFixture(
            paths: paths, store: store, llm: llm, coordinator: coordinator,
            debouncer: TurnDebouncer(),
            scheduler: FollowupScheduler(speechGenerator: StubReminderSpeech(), deliverer: StubReminderDeliverer()),
        )
    }

    private static func makeTurnInput(for msg: ChannelMessage, canWriteOwner _: Bool) -> TurnPipelineInput {
        TurnPipelineInput(
            request: LLMRequest(
                requestID: "req-\(msg.id)",
                modelID: "stub-chat",
                messages: [.init(role: .user, parts: [.text(msg.text)])],
            ),
            routeContext: ModelRouteContext(
                sessionID: msg.channelID.canonicalString,
                isDesktopSession: false,
                isGroupChat: msg.channelID.kind == .group,
            ),
            channelKey: msg.channelID.canonicalString,
            sourceMessageIDs: [msg.id],
            firewallContext: OutboundFirewallContext(
                channelKey: msg.channelID.canonicalString,
                maxUTF16Length: 4000,
            ),
        )
    }

    private static func makeMsg(
        _ id: String, _ ch: ChannelEntityID, owner: Bool, _ text: String,
        mentions: [String] = [], at ts: Date,
    ) -> ChannelMessage {
        ChannelMessage(
            id: id, channelID: ch, senderID: owner ? "20002" : "stranger-7",
            senderDisplayName: owner ? "Owner" : "Guest", isFromOwner: owner,
            text: text, mentionedIDs: mentions, timestamp: ts,
        )
    }

    @Test
    func `Routes OneBot & Telegram equally, enforces 3 group rules, followup reset, and emergency commands`(
    ) async throws {
        let fix = try await Self.makeFixture()
        defer {
            try? fix.store.close() // try?-ok: test DB close before tempdir cleanup
            try? FileManager.default.removeItem(at: fix.paths.rootURL) // try?-ok: test tempdir cleanup
        }

        let obAdapter = StubEqualChannelAdapter(id: "ob-main", caps: OneBotChannelAdapter.defaultCaps)
        let tgAdapter = StubEqualChannelAdapter(id: "tg-main", caps: TelegramChannelAdapter.defaultCaps)
        let allowedTGParent = try ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100987654321")
        let tgTopic = try ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100987654321#42")
        let unallowedTG = try ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100555")
        let obDM = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002")

        let bridge = DaemonPhase4ChannelBridge()
        _ = try await bridge.registerAdapter(
            obAdapter,
            platform: "onebot",
            accountID: "10001",
            characterID: "char-hana",
        )
        _ = try await bridge.registerAdapter(
            tgAdapter,
            platform: "telegram",
            accountID: "999001",
            characterID: "char-hana",
        )
        await bridge.registerCharacterContext(
            CharacterChannelBindingContext(
                coordinator: fix.coordinator,
                groupPolicy: GroupPolicyConfig(allowlistedGroupIDs: [allowedTGParent], botMentionAliases: ["KithBot"]),
                debouncer: fix.debouncer, followupScheduler: fix.scheduler,
                memoryStore: fix.store, turnInputBuilder: Self.makeTurnInput,
            ),
            for: "char-hana",
        )

        let t0 = Date(timeIntervalSince1970: 1_767_030_000)
        _ = try await fix.scheduler.scheduleFollowupWithBackoff(
            in: fix.store, characterID: "char-hana", channelEntityID: obDM.canonicalString,
            promptOrText: "check in", fallbackText: "在忙吗", now: t0.addingTimeInterval(-60),
        )
        #expect(await fix.scheduler.currentBackoffLevel(for: obDM.canonicalString) == 1)

        // 1. OneBot owner DM routes back to ob-main with canWriteOwnerProfile == true and resets followup backoff.
        let dmOut = await bridge.handleEvent(
            .messageReceived(Self.makeMsg("ob-m1", obDM, owner: true, "早安小花", at: t0)),
            fromAdapterID: "ob-main", now: t0,
        )
        if case let .turnDelivered(cid, replyID, origin, bubbles, canWrite) = dmOut {
            #expect(cid == "char-hana" && replyID == "ob-main" && origin == obDM && canWrite && bubbles.count == 1)
        } else { Issue.record("Expected .turnDelivered for OneBot DM") }
        #expect(await fix.scheduler.currentBackoffLevel(for: obDM.canonicalString) == 0)
        let obSentCount = await obAdapter.recordedSentMessages().count
        let tgSentEmpty = await tgAdapter.recordedSentMessages().isEmpty
        #expect(obSentCount == 1 && tgSentEmpty)

        // 2. Non-allowlisted Telegram group drops with zero LLM calls.
        let callsBeforeDrop = await fix.llm.totalCalls()
        let dropOut = await bridge.handleEvent(
            .messageReceived(Self.makeMsg(
                "tg-m1",
                unallowedTG,
                owner: true,
                "@KithBot hi",
                mentions: ["KithBot"],
                at: t0,
            )),
            fromAdapterID: "tg-main", mentionsSelf: true, now: t0,
        )
        #expect(dropOut == .groupNotAllowlisted)
        #expect(await fix.llm.totalCalls() == callsBeforeDrop)

        // 3. Allowlisted Telegram topic non-owner @KithBot replies to tg-main topic #42 with canWriteOwnerProfile ==
        // false.
        let tgOut = await bridge.handleEvent(
            .messageReceived(Self.makeMsg(
                "tg-m2",
                tgTopic,
                owner: false,
                "@KithBot 你好呀",
                mentions: ["KithBot"],
                at: t0,
            )),
            fromAdapterID: "tg-main", mentionsSelf: true, now: t0,
        )
        if case let .turnDelivered(_, replyID, origin, _, canWrite) = tgOut {
            #expect(replyID == "tg-main" && origin == tgTopic && !canWrite)
        } else { Issue.record("Expected .turnDelivered for allowlisted TG topic") }
        #expect(await tgAdapter.recordedSentMessages().last?.channelID == tgTopic)

        // 4. Non-owner /暂停 10 rejected; owner DM /暂停 10 suppresses next message.
        let badCmdOut = await bridge.handleEvent(
            .messageReceived(Self.makeMsg("tg-m3", tgTopic, owner: false, "/暂停 10", mentions: ["KithBot"], at: t0)),
            fromAdapterID: "tg-main", mentionsSelf: true, now: t0,
        )
        #expect(badCmdOut == .emergencyCommandRejected(command: .pause))

        let pauseOut = await bridge.handleEvent(
            .messageReceived(Self.makeMsg("ob-m2", obDM, owner: true, "/暂停 10", at: t0)),
            fromAdapterID: "ob-main", now: t0,
        )
        if case let .emergencyCommandHandled(cmd, _) = pauseOut {
            #expect(cmd == .pause)
        } else { Issue.record("Expected .emergencyCommandHandled(.pause)") }

        let callsBeforePaused = await fix.llm.totalCalls()
        let pausedOut = await bridge.handleEvent(
            .messageReceived(Self.makeMsg("ob-m3", obDM, owner: true, "在吗", at: t0.addingTimeInterval(5))),
            fromAdapterID: "ob-main", now: t0.addingTimeInterval(5),
        )
        #expect(pausedOut == .suppressedWhilePaused)
        #expect(await fix.llm.totalCalls() == callsBeforePaused)
        try fix.store.close()
    }

    @Test
    func `Syncs inbound recall and executes regret on real SQLite for both remote-sent and 48h degraded paths`(
    ) async throws {
        let fix = try await Self.makeFixture()
        defer {
            try? fix.store.close() // try?-ok: test DB close before tempdir cleanup
            try? FileManager.default.removeItem(at: fix.paths.rootURL) // try?-ok: test tempdir cleanup
        }

        let obAdapter = StubEqualChannelAdapter(
            id: "ob-main", caps: OneBotChannelAdapter.defaultCaps,
            recallOutcome: .sent(remoteMessageID: "msg-ob-secret"),
        )
        let tgAdapter = StubEqualChannelAdapter(
            id: "tg-main", caps: TelegramChannelAdapter.defaultCaps,
            recallOutcome: .failed(retryable: false, reasonCode: "telegram_recall_failed_400"),
        )
        let obDM = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002")
        let tgDM = try ChannelEntityID(platform: "telegram", kind: .direct, rawID: "20002")

        let t0 = Date(timeIntervalSince1970: 1_767_040_000)
        try await fix.store.write { db in
            let ts = Int64(t0.timeIntervalSince1970)
            for (msgID, ch, factID, gist) in [
                ("msg-ob-secret", obDM.canonicalString, "fact-ob-1", "秘密计划内容"),
                ("msg-tg-old", tgDM.canonicalString, "fact-tg-1", "旧日悄悄话"),
            ] {
                try db.execute(
                    sql: """
                    INSERT INTO messages (
                        id, character_id, channel_entity_id, sender_id, is_from_owner, direction, body, created_at
                    ) VALUES (?, 'char-hana', ?, '20002', 1, 'in', ?, ?)
                    """,
                    arguments: [msgID, ch, gist, ts],
                )
                let seg = NLTokenizerSegmenter.segment(gist)
                let vec = try VectorEncoding.encodeFloat32LE(VectorEncoding.l2Normalize([1, 0, 0, 0]))
                try db.execute(
                    sql: """
                    INSERT INTO memory_facts (
                        id, character_id, layer, subject_kind, audience_scope, gist, segmented_text,
                        source_message_id, valid_from, embedding, embedding_space_hash, embedding_dim, updated_at
                    ) VALUES (?, 'char-hana', 'episodic', 'owner', 'private_owner', ?, ?, ?, ?, ?, 'space-1', 4, ?)
                    """,
                    arguments: [factID, gist, seg, msgID, ts, vec, ts],
                )
                try db.execute(
                    sql: "INSERT INTO memory_facts_fts (fact_id, character_id, segmented_text) VALUES (?, 'char-hana', ?)",
                    arguments: [factID, seg],
                )
            }
        }

        let bridge = DaemonPhase4ChannelBridge()
        _ = try await bridge.registerAdapter(
            obAdapter,
            platform: "onebot",
            accountID: "10001",
            characterID: "char-hana",
        )
        _ = try await bridge.registerAdapter(
            tgAdapter,
            platform: "telegram",
            accountID: "999001",
            characterID: "char-hana",
        )
        await bridge.registerCharacterContext(
            CharacterChannelBindingContext(
                coordinator: fix.coordinator, groupPolicy: GroupPolicyConfig(allowlistedGroupIDs: []),
                debouncer: fix.debouncer, memoryStore: fix.store, turnInputBuilder: Self.makeTurnInput,
            ),
            for: "char-hana",
        )

        // Remote success -> .remoteAndLocalCleared; Remote 48h failure -> .localOnlyDegraded; BOTH purge SQLite.
        let obR = try await bridge.triggerRegret(
            adapterID: "ob-main",
            channelID: obDM,
            messageID: "msg-ob-secret",
            now: t0,
        )
        #expect(obR.status == .remoteAndLocalCleared(remoteMessageID: "msg-ob-secret"))
        #expect(obR.cleanupReport.deletedFactIDs == ["fact-ob-1"] && obR.cleanupReport.tombstonesRecorded == 2)
        #expect(obR.userFacingReceipt.contains("已同步撤回远端消息"))

        let tgR = try await bridge.triggerRegret(
            adapterID: "tg-main",
            channelID: tgDM,
            messageID: "msg-tg-old",
            now: t0,
        )
        #expect(tgR.status == .localOnlyDegraded(remoteOutcome: .failed(
            retryable: false,
            reasonCode: "telegram_recall_failed_400",
        )))
        #expect(tgR.cleanupReport.deletedFactIDs == ["fact-tg-1"] && tgR.cleanupReport.tombstonesRecorded == 2)
        #expect(tgR.userFacingReceipt.contains("远端无法撤回，已本地彻底遗忘"))

        let counts: (Int, Int, Int, Int) = try await fix.store.read { db in
            try (
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts_fts") ?? -1,
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_deletions") ?? -1,
            )
        }
        #expect(counts == (0, 0, 0, 4))

        // Inbound recall clears TurnDebouncer and blocks TurnPipeline memory ingestion.
        _ = await fix.debouncer.enqueue(
            DebouncedInboundMessage(
                messageID: "in-rec-1",
                senderID: "20002",
                isFromOwner: true,
                text: "oops",
                receivedAt: t0,
            ),
            channelKey: obDM.canonicalString, now: t0,
        )
        let recEvent = ChannelEvent.messageRecalled(
            channelID: obDM,
            messageID: "in-rec-1",
            recalledAt: t0.addingTimeInterval(1),
        )
        #expect(await bridge.handleEvent(recEvent, fromAdapterID: "ob-main", now: t0.addingTimeInterval(1))
            == .recallProcessed(channelID: obDM, messageID: "in-rec-1"))
        #expect(await fix.debouncer.forceFlush(channelKey: obDM.canonicalString) == nil)
        let turnRes = await fix.coordinator.turnPipeline.executeTurn(
            Self.makeTurnInput(for: Self.makeMsg("in-rec-1", obDM, owner: true, "oops", at: t0), canWriteOwner: true),
            emitBubble: { _, _ in }, now: t0.addingTimeInterval(2),
        )
        #expect(turnRes.interrupted && turnRes.forbidMemoryIngestion)
        try fix.store.close()
    }

    @Test
    func `Forwards connectionStateChanged wrongAccount directly to ChannelHealthAlertMonitor`() async throws {
        let transport = StubWebhookTransport()
        let webhookURL = try #require(URL(string: "https://api.day.app/kith-p4-alert"))
        let monitor = ChannelHealthAlertMonitor(
            config: ChannelHealthAlertConfig(webhookURL: webhookURL, style: .bark, allowLoopback: false),
            httpTransport: transport, hostResolver: StubPublicResolver(),
        )
        let bridge = DaemonPhase4ChannelBridge(healthAlertMonitor: monitor)
        let t0 = Date(timeIntervalSince1970: 1_767_050_000)

        let outcome = await bridge.handleEvent(
            .connectionStateChanged(
                adapterID: "tg-main",
                state: .wrongAccount(expectedAccountID: "999001", actualAccountID: "777777"),
                timestamp: t0,
            ),
            fromAdapterID: "tg-main", now: t0,
        )
        #expect(outcome == .connectionHealthEvaluated(.dispatchedWrongAccountAlert(adapterID: "tg-main")))
        let bodies = await transport.recordedBodies()
        #expect(bodies.count == 1 && bodies[0].contains("tg-main"))
    }
}
