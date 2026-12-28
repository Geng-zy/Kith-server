// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import Testing

private actor ScriptedLLMProvider: LLMProvider {
    nonisolated let id: String
    nonisolated let capabilities: LLMCapabilities
    private var outcomes: [Result<[LLMChunk], Error>]
    private(set) var receivedRequests: [LLMRequest] = []

    init(id: String, maxOutputTokens: Int = 4096, outcomes: [Result<[LLMChunk], Error>]) {
        self.id = id
        capabilities = LLMCapabilities(
            supportsVision: false, supportsReasoningEffort: true,
            maxContextTokens: 32768, maxOutputTokens: maxOutputTokens,
        )
        self.outcomes = outcomes
    }

    nonisolated func streamCompletion(_ request: LLMRequest) -> AsyncThrowingStream<LLMChunk, Error> {
        AsyncThrowingStream { continuation in
            Task {
                let result = await self.nextOutcome(for: request)
                switch result {
                case let .success(chunks):
                    for chunk in chunks { continuation.yield(chunk) }
                    continuation.finish()
                case let .failure(error):
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func nextOutcome(for request: LLMRequest) -> Result<[LLMChunk], Error> {
        receivedRequests.append(request)
        if outcomes.isEmpty {
            return .success([.textDelta("默认回复"), .completed(finishReason: "stop", usage: nil)])
        }
        return outcomes.removeFirst()
    }
}

private actor StubAuxiliaryBackend: LocalTextInferenceBackend {
    nonisolated let backendKind: LocalAuxiliaryBackendKind
    private let availability: LocalBackendAvailability
    private let reply: String

    init(kind: LocalAuxiliaryBackendKind, availability: LocalBackendAvailability, reply: String = "端侧离线脑温柔回应") {
        backendKind = kind
        self.availability = availability
        self.reply = reply
    }

    func checkAvailability() async -> LocalBackendAvailability { availability }
    func generate(prompt _: String, systemPrompt _: String?, maxTokens _: Int) async throws -> String { reply }
    func unloadWeights(reason _: String) async {}
}

private actor BubbleCollector {
    private(set) var bubbles: [String] = []
    func append(_ text: String) { bubbles.append(text) }
}

@Suite("ThinkingGuard & TurnPipeline End-to-End Orchestration Suite")
struct TurnPipelineTests {
    private func makeInput(
        channelKey: String = "telegram:dm:owner",
        text: String = "今晚吃什么好？",
        sourceMessageIDs: [String] = ["msg-1"],
        reasoningEffort: LLMReasoningEffort? = .high,
        estimatedCostMicroUSD: Int64 = 10000,
    ) -> TurnPipelineInput {
        let req = LLMRequest(
            requestID: "req-\(UUID().uuidString)",
            modelID: "deepseek-reasoner",
            messages: [
                LLMMessage(role: .system, parts: [.text("你是温柔的长期伴侣小栖。")]),
                LLMMessage(role: .user, parts: [.text(text)]),
            ],
            maxOutputTokens: 1024,
            reasoningEffort: reasoningEffort,
        )
        return TurnPipelineInput(
            request: req,
            routeContext: ModelRouteContext(sessionID: channelKey, isDesktopSession: false, isGroupChat: false),
            channelKey: channelKey,
            sourceMessageIDs: sourceMessageIDs,
            segmentationOptions: ReplySegmentationOptions(propensity: .natural),
            firewallContext: OutboundFirewallContext(channelKey: channelKey, maxUTF16Length: 4096),
            estimatedCostMicroUSD: estimatedCostMicroUSD,
        )
    }

    // MARK: - 1. ThinkingGuard Pure-Thinking Empty-Text Rescue

    @Test
    func `TurnPipeline rescues pure-thinking empty completion by expanding tokens and down-shifting reasoningEffort`(
    ) async {
        let provider = ScriptedLLMProvider(id: "deepseek", maxOutputTokens: 4096, outcomes: [
            .success([.reasoningDelta("想了很久应该推荐火锅还是日料..."), .completed(finishReason: "length", usage: nil)]),
            .success([.textDelta("今晚天气有点凉，不如一起吃热乎乎的番茄锅吧！"), .completed(finishReason: "stop", usage: nil)]),
        ])
        let router = ModelRouter(primary: ModelRouteTarget(
            role: .primary,
            provider: provider,
            modelID: "deepseek-reasoner",
        ))
        let pipeline = TurnPipeline(modelRouter: router, deliveryLock: DeliveryLockCoordinator())
        let collector = BubbleCollector()

        let result = await pipeline.executeTurn(makeInput(reasoningEffort: .high)) { _, bubble in
            await collector.append(bubble)
        }

        #expect(result.interrupted == false)
        #expect(result.thinkingGuardRescued == true)
        #expect(result.healingTierUsed == .thinkingGuardRescue)
        #expect(result.deliveredBubbles == ["今晚天气有点凉，不如一起吃热乎乎的番茄锅吧！"])
        #expect(await collector.bubbles == result.deliveredBubbles)

        let reqs = await provider.receivedRequests
        #expect(reqs.count == 2)
        #expect(reqs[1].maxOutputTokens == 2048)
        #expect(reqs[1].reasoningEffort == .low)
    }

    // MARK: - 2. Three-Tier Deterministic Self-Healing, Refusal Isolation & Budget Hard Trip

    @Test
    func `TurnPipeline heals cloud outage via local brain or gentle copy, isolates refusal, and enforces budget trip`(
    ) async throws {
        let outageErr = KithDomainError(
            code: .providerUnavailable, userFacingSummaryKey: "ai.error.provider_unavailable",
            diagnosticDetail: "HTTP 503", isRetryable: true,
        )

        // 2a. Primary + fallback both 503 -> heals seamlessly via DualLocalAuxiliaryBrain.
        let pFail = ScriptedLLMProvider(id: "primary", outcomes: [.failure(outageErr)])
        let fbFail = ScriptedLLMProvider(id: "fallback", outcomes: [.failure(outageErr)])
        let routerOutage = ModelRouter(
            primary: ModelRouteTarget(role: .primary, provider: pFail, modelID: "m1"),
            fallback: ModelRouteTarget(role: .fallback, provider: fbFail, modelID: "m2"),
        )
        let localOK = DualLocalAuxiliaryBrain(
            primaryBackend: StubAuxiliaryBackend(
                kind: .appleFoundationModels,
                availability: .available,
                reply: "先用本地小脑陪你聊着～",
            ),
            fallbackBackend: StubAuxiliaryBackend(kind: .mlxSwiftLM, availability: .unavailable(reason: "none")),
        )
        let pipeLocal = TurnPipeline(
            modelRouter: routerOutage, deliveryLock: DeliveryLockCoordinator(), localOfflineBrain: localOK,
        )
        let localRes = await pipeLocal.executeTurn(makeInput()) { _, _ in }
        #expect(localRes.healingTierUsed == .onDeviceLocalBrain)
        #expect(localRes.deliveredBubbles == ["先用本地小脑陪你聊着～"])

        // 2b. Cloud + local both unavailable -> gentle offline copy, zero throw.
        let pFail2 = ScriptedLLMProvider(id: "primary2", outcomes: [.failure(outageErr)])
        let localDown = DualLocalAuxiliaryBrain(
            primaryBackend: StubAuxiliaryBackend(
                kind: .appleFoundationModels,
                availability: .unavailable(reason: "off"),
            ),
            fallbackBackend: StubAuxiliaryBackend(kind: .mlxSwiftLM, availability: .unavailable(reason: "off")),
        )
        let pipeOffline = TurnPipeline(
            modelRouter: ModelRouter(primary: ModelRouteTarget(role: .primary, provider: pFail2, modelID: "m1")),
            deliveryLock: DeliveryLockCoordinator(),
            localOfflineBrain: localDown,
        )
        let offlineRes = await pipeOffline.executeTurn(makeInput()) { _, _ in }
        #expect(offlineRes.healingTierUsed == .gentleOfflineCopy)
        #expect(offlineRes.deliveredBubbles == [ThinkingGuard.gentleOfflineReply(for: .gentleOfflineCopy)])

        // 2c. Text content refusal -> NEVER falls back to local brain, forbids memory ingestion.
        let refusalErr = KithDomainError(
            code: .providerUnavailable, userFacingSummaryKey: "ai.error.text_content_refused",
            diagnosticDetail: "Safety refusal", isRetryable: false,
        )
        let pRefuse = ScriptedLLMProvider(id: "refuse", outcomes: [.failure(refusalErr)])
        let pipeRefuse = TurnPipeline(
            modelRouter: ModelRouter(primary: ModelRouteTarget(role: .primary, provider: pRefuse, modelID: "m1")),
            deliveryLock: DeliveryLockCoordinator(),
            localOfflineBrain: localOK,
        )
        let refuseRes = await pipeRefuse.executeTurn(makeInput()) { _, _ in }
        #expect(refuseRes.forbidMemoryIngestion == true)
        #expect(refuseRes.healingTierUsed == .none)
        #expect(refuseRes.deliveredBubbles == [ThinkingGuard.gentleRefusalReply])

        // 2d. Tripped BudgetGuard -> zero cloud calls and returns .budgetCircuitTripped gentle copy.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let budget = try BudgetGuard(
            config: BudgetGuardConfig(dailyMainLimitUSD: 0.01, dailyEvolutionReserveUSD: 0.10),
            ledgerFileURL: nil, now: now,
        )
        _ = try await budget.reserve(module: .mainChat, estimatedMicroUSD: 20000, now: now) // trips main
        let pNeverCalled = ScriptedLLMProvider(id: "never", outcomes: [])
        let pipeBudget = TurnPipeline(
            modelRouter: ModelRouter(primary: ModelRouteTarget(role: .primary, provider: pNeverCalled, modelID: "m1")),
            deliveryLock: DeliveryLockCoordinator(),
            budgetGuard: budget,
        )
        let budgetRes = await pipeBudget.executeTurn(
            makeInput(estimatedCostMicroUSD: 5000),
            emitBubble: { _, _ in },
            now: now,
        )
        #expect(budgetRes.healingTierUsed == .budgetCircuitTripped)
        #expect(await pNeverCalled.receivedRequests.isEmpty)
        #expect(budgetRes.deliveredBubbles == [ThinkingGuard.gentleOfflineReply(for: .budgetCircuitTripped)])
    }

    // MARK: - 3. Recall Blocking, One-Shot Tease & Mandatory Outbound Firewall

    @Test
    func `TurnPipeline blocks recalled turns, consumes one-shot recall tease once, and scrubs outbound leaks`(
    ) async {
        let fakeSecret = ["sk", "live", "LeakTestKey9876543210AB"].joined(separator: "-")
        let provider = ScriptedLLMProvider(id: "main", outcomes: [
            .success([
                .textDelta("<think>秘密思考</think>刚刚是不是撤回了什么呀？密钥 \(fakeSecret)"),
                .completed(finishReason: "stop", usage: nil),
            ]),
            .success([.textDelta("这轮正常聊天气就好啦。"), .completed(finishReason: "stop", usage: nil)]),
        ])
        let pipeline = TurnPipeline(
            modelRouter: ModelRouter(primary: ModelRouteTarget(role: .primary, provider: provider, modelID: "chat")),
            deliveryLock: DeliveryLockCoordinator(),
        )

        // Recall message "msg-recalled" -> executing that turn aborts with forbidMemoryIngestion == true.
        await pipeline.handleUserRecall(channelKey: "onebot:dm:owner", messageID: "msg-recalled")
        let aborted = await pipeline.executeTurn(
            makeInput(channelKey: "onebot:dm:owner", sourceMessageIDs: ["msg-recalled"]),
        ) { _, _ in }
        #expect(aborted.interrupted == true && aborted.interruptionReason == .userRecall)
        #expect(aborted.forbidMemoryIngestion == true && aborted.deliveredBubbles.isEmpty)

        // Next turn consumes one-shot tease AND OutboundLeakFirewall strips <think> + secret.
        let turn1 = await pipeline.executeTurn(
            makeInput(channelKey: "onebot:dm:owner", text: "没啥哈哈", sourceMessageIDs: ["msg-2"]),
        ) { _, _ in }
        #expect(turn1.consumedRecallTease != nil)
        #expect(turn1.forbidMemoryIngestion == false)
        let joined1 = turn1.deliveredBubbles.joined(separator: "\n")
        #expect(!joined1.contains("秘密思考") && !joined1.contains(fakeSecret))
        #expect(joined1.contains("[REDACTED]") && joined1.contains("刚刚是不是撤回了什么呀"))

        // Following turn MUST have consumedRecallTease == nil (one-shot burn-after-read).
        let turn2 = await pipeline.executeTurn(
            makeInput(channelKey: "onebot:dm:owner", text: "明天见", sourceMessageIDs: ["msg-3"]),
        ) { _, _ in }
        #expect(turn2.consumedRecallTease == nil)
        #expect(turn2.deliveredBubbles == ["这轮正常聊天气就好啦。"])
    }
}
