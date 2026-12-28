// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import KithDaemon
import KithMemory
import os
import Testing

private final class VirtualClock: Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    init(_ initial: Date) { lock = OSAllocatedUnfairLock(initialState: initial) }
    func now() -> Date { lock.withLock { $0 } }
    func advance(by seconds: TimeInterval) { lock.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private struct FixedProbe: HardwareMemoryProbe {
    let bytes: UInt64
    func sample() -> HardwareMemoryProbeResult { HardwareMemoryProbeResult(physicalMemoryBytes: bytes) }
}

private actor CountingLLMProvider: LLMProvider {
    nonisolated let id: String
    nonisolated let capabilities = LLMCapabilities(
        supportsVision: false,
        maxContextTokens: 32768,
        maxOutputTokens: 4096,
    )
    private(set) var callCount = 0

    init(id: String) { self.id = id }

    nonisolated func streamCompletion(_: LLMRequest) -> AsyncThrowingStream<LLMChunk, Error> {
        AsyncThrowingStream { continuation in
            Task {
                await self.increment()
                continuation.yield(.textDelta("收到啦，我一直在呢。"))
                continuation.yield(.completed(finishReason: "stop", usage: nil))
                continuation.finish()
            }
        }
    }

    private func increment() { callCount += 1 }
}

private actor SentRecorder {
    private(set) var bubbles: [String] = []
    func append(_ text: String) { bubbles.append(text) }
}

@Suite("KithDaemon Phase 3 Cross-Module Bridge Integration Suite")
struct Phase3BrainBridgeTests {
    @Test
    func `Bridge wires BudgetEvolutionAdapter, IncognitoController 2h auto-exit, pause suppression, and status card`(
    ) async throws {
        let clock = VirtualClock(Date(timeIntervalSince1970: 1_700_000_000))
        let charID = "char-xiaoqi"
        let channel = "telegram:dm:owner"

        let budgetGuard = try BudgetGuard(
            config: BudgetGuardConfig(dailyMainLimitUSD: 0.05, dailyEvolutionReserveUSD: 0.20),
            ledgerFileURL: nil, now: clock.now(),
        )
        // Trip main pool -> BudgetEvolutionAdapter MUST still report true via isolated evolution reserve.
        _ = try await budgetGuard.reserve(module: .mainChat, estimatedMicroUSD: 60000, now: clock.now())
        let evoAdapter = BudgetEvolutionAdapter(budgetGuard: budgetGuard, nowProvider: { clock.now() })
        #expect(await evoAdapter.canSpendEvolutionBudget(characterID: charID) == true)

        // Unlock main pool so normal turns execute cleanly.
        _ = try await budgetGuard.unlockForToday(additionalLimitUSD: 1.0, now: clock.now())

        let incognito = IncognitoController(nowProvider: { clock.now() })
        let governor = HardwareMemoryGovernor(probe: FixedProbe(bytes: 32 * 1024 * 1024 * 1024))
        let provider = CountingLLMProvider(id: "deepseek")
        let router = ModelRouter(primary: ModelRouteTarget(
            role: .primary,
            provider: provider,
            modelID: "deepseek-chat",
        ))
        let pipeline = TurnPipeline(
            modelRouter: router, deliveryLock: DeliveryLockCoordinator(), budgetGuard: budgetGuard,
        )
        let coordinator = DaemonPhase3Coordinator(
            characterID: charID,
            incognitoController: incognito,
            budgetGuard: budgetGuard,
            memoryGovernor: governor,
            modelRouter: router,
            turnPipeline: pipeline,
            fallbackModelDisplayName: "gemini-2.5-flash",
        )
        let recorder = SentRecorder()

        @Sendable func makeTurnInput(_ text: String) -> TurnPipelineInput {
            TurnPipelineInput(
                request: LLMRequest(
                    requestID: "req-\(UUID().uuidString)", modelID: "deepseek-chat",
                    messages: [LLMMessage(role: .user, parts: [.text(text)])],
                ),
                routeContext: ModelRouteContext(sessionID: channel, isDesktopSession: false, isGroupChat: false),
                channelKey: channel,
                firewallContext: OutboundFirewallContext(channelKey: channel),
            )
        }

        // 1. /无痕 activates real IncognitoController (zero LLM calls).
        let incCmd = await coordinator.handleInboundText(
            "/无痕", channelKey: channel, isGroupChat: false, isFromOwner: true, now: clock.now(),
            turnInputBuilder: { makeTurnInput("/无痕") }, emitBubble: { _, b in await recorder.append(b) },
        )
        if case .emergencyCommandHandled(.incognito, _) = incCmd {} else { Issue.record("Expected /无痕 handled") }
        #expect(await provider.callCount == 0)

        // Normal chat while incognito active -> executes TurnPipeline with isIncognitoActive == true.
        let incTurn = await coordinator.handleInboundText(
            "悄悄说件事", channelKey: channel, isGroupChat: false, isFromOwner: true, now: clock.now(),
            turnInputBuilder: { makeTurnInput("悄悄说件事") }, emitBubble: { _, b in await recorder.append(b) },
        )
        if case let .turnExecuted(_, isInc, autoExited) = incTurn {
            #expect(isInc == true && autoExited == false)
        } else { Issue.record("Expected incognito turn execution") }
        #expect(await provider.callCount == 1)

        // 2. /暂停 30 suppresses subsequent normal chat with ZERO LLM calls, then /恢复 restores.
        _ = await coordinator.handleInboundText(
            "/暂停 30", channelKey: channel, isGroupChat: false, isFromOwner: true, now: clock.now(),
            turnInputBuilder: { makeTurnInput("/暂停 30") }, emitBubble: { _, b in await recorder.append(b) },
        )
        let suppressed = await coordinator.handleInboundText(
            "暂停期间的消息", channelKey: channel, isGroupChat: false, isFromOwner: true, now: clock.now(),
            turnInputBuilder: { makeTurnInput("暂停期间的消息") }, emitBubble: { _, b in await recorder.append(b) },
        )
        #expect(suppressed == .suppressedWhilePaused)
        #expect(await provider.callCount == 1)

        _ = await coordinator.handleInboundText(
            "/恢复", channelKey: channel, isGroupChat: false, isFromOwner: true, now: clock.now(),
            turnInputBuilder: { makeTurnInput("/恢复") }, emitBubble: { _, b in await recorder.append(b) },
        )

        // 3. Advance virtual clock by 2 hours -> IncognitoController auto-exits on next turn.
        clock.advance(by: 7200)
        let afterIdle = await coordinator.handleInboundText(
            "我回来啦", channelKey: channel, isGroupChat: false, isFromOwner: true, now: clock.now(),
            turnInputBuilder: { makeTurnInput("我回来啦") }, emitBubble: { _, b in await recorder.append(b) },
        )
        if case let .turnExecuted(_, isInc, autoExited) = afterIdle {
            #expect(isInc == false && autoExited == true)
        } else { Issue.record("Expected auto-exit after 2h idle") }
        #expect(await provider.callCount == 2)

        // 4. /状态 emits live hardware tier, model name, budget & incognito state with ZERO LLM calls.
        let statusOut = await coordinator.handleInboundText(
            "/状态", channelKey: channel, isGroupChat: false, isFromOwner: true, now: clock.now(),
            turnInputBuilder: { makeTurnInput("/状态") }, emitBubble: { _, b in await recorder.append(b) },
        )
        if case let .emergencyCommandHandled(.status, card) = statusOut {
            #expect(card.contains("无痕模式：未开启"))
            #expect(card.contains("deepseek-chat"))
            #expect(card.contains("gemini-2.5-flash"))
            #expect(card.contains(HardwareMemoryTier.balanced24To36GB.rawValue))
        } else { Issue.record("Expected /状态 card") }
        #expect(await provider.callCount == 2)
    }
}
