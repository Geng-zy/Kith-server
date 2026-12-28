// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import KithMemory

/// Top-level DAG adapter bridging Phase 2 `KithMemory.EvolutionBudgetChecker` to Phase 3 `BudgetGuard`
/// without creating any reverse dependency between `KithAI` and `KithMemory`.
public struct BudgetEvolutionAdapter: EvolutionBudgetChecker, Sendable {
    public let budgetGuard: BudgetGuard
    public let minimumEstimatedMicroUSD: Int64
    public let nowProvider: @Sendable () -> Date

    public init(
        budgetGuard: BudgetGuard,
        minimumEstimatedMicroUSD: Int64 = 1,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.budgetGuard = budgetGuard
        self.minimumEstimatedMicroUSD = max(1, minimumEstimatedMicroUSD)
        self.nowProvider = nowProvider
    }

    public func canSpendEvolutionBudget(characterID _: String) async -> Bool {
        await budgetGuard.canSpendEvolutionBudget(
            minimumEstimatedMicroUSD: minimumEstimatedMicroUSD,
            now: nowProvider(),
        )
    }
}

/// Unified outcome produced by `DaemonPhase3Coordinator.handleInboundText(...)`.
public enum DaemonInboundOutcome: Sendable, Equatable {
    case emergencyCommandHandled(command: EmergencyCommandKind, replyText: String)
    case emergencyCommandRejected(command: EmergencyCommandKind)
    case suppressedWhilePaused
    case turnExecuted(result: TurnExecutionResult, isIncognitoActive: Bool, incognitoAutoExited: Bool)
}

/// Top-layer daemon coordinator wiring `KithCore`, `KithMemory`, and `KithAI` into a cohesive
/// emergency-command, pause-suppression, incognito-tracking, and turn-orchestration flow.
public actor DaemonPhase3Coordinator {
    public let characterID: String
    public let incognitoController: IncognitoController
    public let budgetGuard: BudgetGuard
    public let memoryGovernor: HardwareMemoryGovernor
    public let modelRouter: ModelRouter
    public let turnPipeline: TurnPipeline
    public let commandRouter: EmergencyCommandRouter

    public init(
        characterID: String,
        incognitoController: IncognitoController,
        budgetGuard: BudgetGuard,
        memoryGovernor: HardwareMemoryGovernor,
        modelRouter: ModelRouter,
        turnPipeline: TurnPipeline,
        fallbackModelDisplayName: String? = nil,
    ) {
        self.characterID = characterID
        self.incognitoController = incognitoController
        self.budgetGuard = budgetGuard
        self.memoryGovernor = memoryGovernor
        self.modelRouter = modelRouter
        self.turnPipeline = turnPipeline

        let hooks = EmergencyCommandHooks(
            toggleIncognito: { _, action in
                switch action {
                case .enable:
                    _ = await incognitoController.enter(characterID: characterID)
                    return true
                case .disable:
                    await incognitoController.exit(characterID: characterID)
                    return false
                case .toggle:
                    if case .active = await incognitoController.peekStatus(characterID: characterID) {
                        await incognitoController.exit(characterID: characterID)
                        return false
                    }
                    _ = await incognitoController.enter(characterID: characterID)
                    return true
                }
            },
            statusProvider: { channelKey, pauseState, now in
                let incStatus = await incognitoController.peekStatus(characterID: characterID)
                let incActive = if case .active = incStatus { true } else { false }
                let budgetSnap = await budgetGuard.snapshot(now: now)
                let memSnap = await memoryGovernor.snapshot()
                let resolvedTarget = await modelRouter.resolveTarget(
                    for: ModelRouteContext(sessionID: channelKey, isDesktopSession: false, isGroupChat: false),
                )
                let pausedUntil: Date? = if case let .pausedUntil(date) = pauseState { date } else { nil }
                return EmergencyStatusSnapshot(
                    incognitoActive: incActive,
                    pausedUntil: pausedUntil,
                    isIndefinitelyPaused: pauseState == .pausedIndefinitely,
                    primaryModelName: resolvedTarget.modelID,
                    fallbackModelName: fallbackModelDisplayName,
                    dailyMainSpentUSD: BudgetCurrency.microUSDToUSD(budgetSnap.mainSpentMicroUSD),
                    dailyMainLimitUSD: BudgetCurrency.microUSDToUSD(budgetSnap.effectiveMainLimitMicroUSD),
                    isBudgetTripped: budgetSnap.isMainTripped,
                    hardwareTier: memSnap.effectiveTier,
                )
            },
        )
        commandRouter = EmergencyCommandRouter(hooks: hooks)
    }

    /// Processes inbound text with strict precedence:
    /// 1) 4 emergency commands (zero LLM tokens) -> 2) pause suppression -> 3) incognito touch + `TurnPipeline`.
    public func handleInboundText(
        _ text: String,
        channelKey: String,
        isGroupChat: Bool,
        isFromOwner: Bool,
        now: Date = Date(),
        turnInputBuilder: @Sendable () -> TurnPipelineInput,
        emitBubble: BubbleEmitter,
    ) async -> DaemonInboundOutcome {
        let cmdResult = await commandRouter.handle(
            text: text,
            channelKey: channelKey,
            isGroupChat: isGroupChat,
            isFromOwner: isFromOwner,
            now: now,
        )

        switch cmdResult {
        case let .handled(command, replyText):
            do {
                try await emitBubble(channelKey, replyText)
            } catch {
                // Best-effort status/command bubble emission must preserve deterministic command outcome.
                _ = error
            }
            return .emergencyCommandHandled(command: command, replyText: replyText)
        case let .rejectedUnauthorized(command):
            return .emergencyCommandRejected(command: command)
        case .notEmergencyCommand:
            break
        }

        if await commandRouter.isChannelPaused(channelKey: channelKey, now: now) {
            return .suppressedWhilePaused
        }

        let incStatus = await incognitoController.evaluateAndTouch(characterID: characterID)
        let isIncognitoActive: Bool
        let incognitoAutoExited: Bool
        switch incStatus {
        case .active:
            isIncognitoActive = true
            incognitoAutoExited = false
        case .autoExitedAfterIdle:
            isIncognitoActive = false
            incognitoAutoExited = true
        case .inactive:
            isIncognitoActive = false
            incognitoAutoExited = false
        }

        let turnResult = await turnPipeline.executeTurn(turnInputBuilder(), emitBubble: emitBubble, now: now)
        return .turnExecuted(
            result: turnResult,
            isIncognitoActive: isIncognitoActive,
            incognitoAutoExited: incognitoAutoExited,
        )
    }
}
