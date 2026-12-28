// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Pure `Sendable` bubble emission callback decoupling `TurnPipeline` from IM channel adapters.
public typealias BubbleEmitter = @Sendable (_ channelKey: String, _ bubbleText: String) async throws -> Void

/// Input envelope describing a single debounced turn entering `TurnPipeline.executeTurn`.
public struct TurnPipelineInput: Sendable {
    public let request: LLMRequest
    public let routeContext: ModelRouteContext
    public let channelKey: String
    public let sourceMessageIDs: [String]
    public let segmentationOptions: ReplySegmentationOptions
    public let firewallContext: OutboundFirewallContext
    public let estimatedCostMicroUSD: Int64
    public let pricingRate: ModelPricingRate?
    public let isOffPeak: Bool

    public init(
        request: LLMRequest,
        routeContext: ModelRouteContext,
        channelKey: String,
        sourceMessageIDs: [String] = [],
        segmentationOptions: ReplySegmentationOptions = ReplySegmentationOptions(),
        firewallContext: OutboundFirewallContext,
        estimatedCostMicroUSD: Int64 = 0,
        pricingRate: ModelPricingRate? = nil,
        isOffPeak: Bool = false,
    ) {
        self.request = request
        self.routeContext = routeContext
        self.channelKey = channelKey
        self.sourceMessageIDs = sourceMessageIDs
        self.segmentationOptions = segmentationOptions
        self.firewallContext = firewallContext
        self.estimatedCostMicroUSD = max(0, estimatedCostMicroUSD)
        self.pricingRate = pricingRate
        self.isOffPeak = isOffPeak
    }
}

/// Complete audit outcome returned by `TurnPipeline.executeTurn`.
public struct TurnExecutionResult: Sendable, Equatable {
    public let deliveredBubbles: [String]
    public let interrupted: Bool
    public let interruptionReason: TurnInterruptionReason?
    public let healingTierUsed: TurnHealingTier
    public let thinkingGuardRescued: Bool
    public let forbidMemoryIngestion: Bool
    public let consumedRecallTease: String?
    public let sanitizationReport: OutboundSanitizationReport?
    public let selection: ModelRouteSelection?
}

/// End-to-end conversational turn orchestrator combining recall hooks, budget gating, routed LLM
/// inference, `ThinkingGuard` rescue, three-tier deterministic self-healing, `OutboundLeakFirewall`,
/// `ReplySegmenter`, and locked epoch-checked bubble delivery.
public actor TurnPipeline {
    private static let defaultRecallTease =
        "刚才对方撤回了一条消息，可以自然轻巧地调侃一句还没看清或好奇撤回了什么，但别刨根问底。"
    private static let maxTrackedRecalls = 512

    private struct StreamAggregation {
        var visibleText = ""
        var reasoningText = ""
        var toolCallCount = 0
        var usage: LLMTokenUsage?
    }

    private let modelRouter: ModelRouter
    private let deliveryLock: DeliveryLockCoordinator
    private let budgetGuard: BudgetGuard?
    private let localOfflineBrain: DualLocalAuxiliaryBrain?
    private let enableRecallTease: Bool

    private var recalledMessageIDs: Set<String> = []
    private var recalledOrder: [String] = []
    private var pendingRecallTease: [String: String] = [:]

    public init(
        modelRouter: ModelRouter,
        deliveryLock: DeliveryLockCoordinator,
        budgetGuard: BudgetGuard? = nil,
        localOfflineBrain: DualLocalAuxiliaryBrain? = nil,
        enableRecallTease: Bool = true,
    ) {
        self.modelRouter = modelRouter
        self.deliveryLock = deliveryLock
        self.budgetGuard = budgetGuard
        self.localOfflineBrain = localOfflineBrain
        self.enableRecallTease = enableRecallTease
    }

    /// Handles an inbound user recall: aborts active delivery, blocks memory ingestion for `messageID`,
    /// and stages an in-memory one-shot light tease note without storing any recalled plaintext.
    public func handleUserRecall(channelKey: String, messageID: String, now: Date = Date()) async {
        _ = await deliveryLock.interruptDelivery(channelKey: channelKey, reason: .userRecall, now: now)
        if !messageID.isEmpty, recalledMessageIDs.insert(messageID).inserted {
            recalledOrder.append(messageID)
            if recalledOrder.count > Self.maxTrackedRecalls {
                let oldest = recalledOrder.removeFirst()
                recalledMessageIDs.remove(oldest)
            }
        }
        if enableRecallTease {
            pendingRecallTease[channelKey] = Self.defaultRecallTease
        }
    }

    /// Executes a complete conversational turn with deterministic three-tier healing and firewall-guarded delivery.
    public func executeTurn(
        _ input: TurnPipelineInput,
        emitBubble: BubbleEmitter,
        now: Date = Date(),
    ) async -> TurnExecutionResult {
        if hasRecalledSource(input.sourceMessageIDs) {
            return TurnExecutionResult(
                deliveredBubbles: [], interrupted: true, interruptionReason: .userRecall,
                healingTierUsed: .none, thinkingGuardRescued: false, forbidMemoryIngestion: true,
                consumedRecallTease: nil, sanitizationReport: nil, selection: nil,
            )
        }

        let consumedTease = pendingRecallTease.removeValue(forKey: input.channelKey)
        let workingRequest = Self.appendingRecallTease(consumedTease, to: input.request)
        let token = await deliveryLock.beginTurnDelivery(channelKey: input.channelKey)

        // Pre-flight BudgetGuard hard circuit check.
        var reservation: BudgetReservation?
        if let guardActor = budgetGuard {
            do {
                let decision = try await guardActor.reserve(
                    module: .mainChat, estimatedMicroUSD: input.estimatedCostMicroUSD, now: now,
                )
                switch decision {
                case let .allowed(res):
                    reservation = res
                case .tripped:
                    return await deliverSafeReply(
                        ThinkingGuard.gentleOfflineReply(for: .budgetCircuitTripped),
                        input: input, token: token, emitBubble: emitBubble,
                        healingTier: .budgetCircuitTripped, thinkingGuardRescued: false,
                        forbidMemoryIngestion: false, consumedRecallTease: consumedTease, selection: nil,
                    )
                case .evolutionReserveExhausted:
                    break
                }
            } catch {
                // Budget persistence failure degrades gracefully without leaking errors to the user.
                _ = error
            }
        }

        // Routed cloud inference + Tier 1 self-healing (ThinkingGuard rescue & empty-reply retry).
        var rawReply = ""
        var healingTier: TurnHealingTier = .none
        var rescued = false
        var selection: ModelRouteSelection?

        do {
            var routed = try await modelRouter.executeWithRouting(request: workingRequest, context: input.routeContext)
            selection = routed.selection
            var agg = Self.aggregate(routed.chunks)

            if ThinkingGuard.needsThinkingRescue(
                visibleText: agg.visibleText, reasoningText: agg.reasoningText, toolCallCount: agg.toolCallCount,
            ), await deliveryLock.isEpochActive(token) {
                let maxOut = await modelRouter.resolveTarget(for: input.routeContext).provider.capabilities
                    .maxOutputTokens
                let rescueReq = ThinkingGuard.buildRescueRequest(from: workingRequest, maxSupportedOutputTokens: maxOut)
                if let rescueRouted = try await runOptionalRetry(request: rescueReq, context: input.routeContext) {
                    routed = rescueRouted
                    selection = rescueRouted.selection
                    agg = Self.aggregate(rescueRouted.chunks)
                    if !ThinkingGuard.stripThinkingTags(agg.visibleText).isEmpty {
                        rescued = true
                        healingTier = .thinkingGuardRescue
                    }
                }
            } else if ThinkingGuard.needsEmptyReplyRetry(
                visibleText: agg.visibleText, reasoningText: agg.reasoningText, toolCallCount: agg.toolCallCount,
            ), await deliveryLock.isEpochActive(token) {
                let retryReq = ThinkingGuard.buildEmptyReplyRetryRequest(from: workingRequest)
                if let retryRouted = try await runOptionalRetry(request: retryReq, context: input.routeContext) {
                    routed = retryRouted
                    selection = retryRouted.selection
                    agg = Self.aggregate(retryRouted.chunks)
                    if !ThinkingGuard.stripThinkingTags(agg.visibleText).isEmpty {
                        healingTier = .emptyReplyRetry
                    }
                }
            }

            rawReply = agg.visibleText
            await settleBudget(
                reservation: reservation, usage: agg.usage, modelID: routed.selection.modelID,
                rate: input.pricingRate, isOffPeak: input.isOffPeak, now: now,
            )
            reservation = nil
        } catch let refusal as ModelRouteRefusalError {
            await releaseReservationIfNeeded(reservation, now: now)
            return await deliverSafeReply(
                ThinkingGuard.gentleRefusalReply, input: input, token: token, emitBubble: emitBubble,
                healingTier: .none, thinkingGuardRescued: false,
                forbidMemoryIngestion: refusal.forbidMemoryIngestion,
                consumedRecallTease: consumedTease, selection: refusal.selection,
            )
        } catch {
            // Cloud primary + fallback failed; release budget reservation and proceed to Tier 2/3 healing.
            _ = error
            await releaseReservationIfNeeded(reservation, now: now)
        }

        // Abort before Tier 2/3 if user recalled or barged in mid-flight.
        let recalledMidFlight = hasRecalledSource(input.sourceMessageIDs)
        let epochActive = await deliveryLock.isEpochActive(token)
        if recalledMidFlight || !epochActive {
            await deliveryLock.finishTurnDelivery(token)
            let reason = recalledMidFlight ? .userRecall
                : await deliveryLock.lastInterruption(for: input.channelKey)?.reason
            return TurnExecutionResult(
                deliveredBubbles: [], interrupted: true, interruptionReason: reason,
                healingTierUsed: healingTier, thinkingGuardRescued: rescued,
                forbidMemoryIngestion: recalledMidFlight || reason == .userRecall,
                consumedRecallTease: consumedTease, sanitizationReport: nil, selection: selection,
            )
        }

        // Tier 2 (on-device DualLocalAuxiliaryBrain) & Tier 3 (gentle offline copy).
        if ThinkingGuard.stripThinkingTags(rawReply).isEmpty {
            if let localBrain = localOfflineBrain {
                let (sysPrompt, userPrompt) = Self.extractLocalPrompts(from: workingRequest)
                do {
                    let localRes = try await localBrain.generate(
                        prompt: userPrompt, systemPrompt: sysPrompt, maxTokens: 512,
                    )
                    if !ThinkingGuard.stripThinkingTags(localRes.text).isEmpty {
                        rawReply = localRes.text
                        healingTier = .onDeviceLocalBrain
                    }
                } catch {
                    // On-device fallback unavailable -> proceed smoothly to Tier 3 gentle copy.
                    _ = error
                }
            }
            if ThinkingGuard.stripThinkingTags(rawReply).isEmpty {
                rawReply = ThinkingGuard.gentleOfflineReply(for: .gentleOfflineCopy)
                healingTier = .gentleOfflineCopy
            }
        }

        return await deliverSafeReply(
            rawReply, input: input, token: token, emitBubble: emitBubble,
            healingTier: healingTier, thinkingGuardRescued: rescued,
            forbidMemoryIngestion: false, consumedRecallTease: consumedTease, selection: selection,
        )
    }

    // MARK: - Firewall, Segmenter & Locked Bubble Delivery

    private func deliverSafeReply(
        _ rawText: String, input: TurnPipelineInput, token: DeliveryEpochToken, emitBubble: BubbleEmitter,
        healingTier: TurnHealingTier, thinkingGuardRescued: Bool, forbidMemoryIngestion: Bool,
        consumedRecallTease: String?, selection: ModelRouteSelection?,
    ) async -> TurnExecutionResult {
        let report = await OutboundLeakFirewall.sanitize(rawText, context: input.firewallContext)
        let segmented = ReplySegmenter.segment(report.sanitizedText, options: input.segmentationOptions)

        var delivered: [String] = []
        var interrupted = false
        do {
            let outcome: (bubbles: [String], aborted: Bool) = try await deliveryLock.withChannelSendLock(
                channelKey: input.channelKey,
            ) {
                var sent: [String] = []
                var aborted = false
                for bubble in segmented.bubbles {
                    guard await self.deliveryLock.isEpochActive(token) else { aborted = true; break }
                    try await emitBubble(input.channelKey, bubble)
                    sent.append(bubble)
                }
                return (sent, aborted)
            }
            delivered = outcome.bubbles
            interrupted = outcome.aborted
        } catch {
            interrupted = true
        }

        await deliveryLock.finishTurnDelivery(token)
        let reason = interrupted ? await deliveryLock.lastInterruption(for: input.channelKey)?.reason : nil
        return TurnExecutionResult(
            deliveredBubbles: delivered, interrupted: interrupted, interruptionReason: reason,
            healingTierUsed: healingTier, thinkingGuardRescued: thinkingGuardRescued,
            forbidMemoryIngestion: forbidMemoryIngestion || reason == .userRecall,
            consumedRecallTease: consumedRecallTease, sanitizationReport: report, selection: selection,
        )
    }

    // MARK: - Private Helpers

    private func runOptionalRetry(
        request: LLMRequest,
        context: ModelRouteContext,
    ) async throws -> ModelRoutedTurnResult? {
        do {
            return try await modelRouter.executeWithRouting(request: request, context: context)
        } catch let refusal as ModelRouteRefusalError {
            throw refusal
        } catch {
            return nil
        }
    }

    private func hasRecalledSource(_ ids: [String]) -> Bool {
        ids.contains { recalledMessageIDs.contains($0) }
    }

    private func settleBudget(
        reservation: BudgetReservation?, usage: LLMTokenUsage?, modelID: String,
        rate: ModelPricingRate?, isOffPeak: Bool, now: Date,
    ) async {
        guard let res = reservation, let guardActor = budgetGuard else { return }
        if let usage, let rate {
            do {
                _ = try await guardActor.commit(
                    reservation: res, usage: usage, modelID: modelID, rate: rate, isOffPeak: isOffPeak, now: now,
                )
            } catch {
                await guardActor.release(reservation: res, now: now)
            }
        } else {
            await guardActor.release(reservation: res, now: now)
        }
    }

    private func releaseReservationIfNeeded(_ reservation: BudgetReservation?, now: Date) async {
        if let res = reservation, let guardActor = budgetGuard {
            await guardActor.release(reservation: res, now: now)
        }
    }

    private static func aggregate(_ chunks: [LLMChunk]) -> StreamAggregation {
        var agg = StreamAggregation()
        for chunk in chunks {
            switch chunk {
            case let .textDelta(text): agg.visibleText += text
            case let .reasoningDelta(thought): agg.reasoningText += thought
            case .toolCall: agg.toolCallCount += 1
            case let .completed(_, usage): if let usage { agg.usage = usage }
            }
        }
        return agg
    }

    private static func appendingRecallTease(_ tease: String?, to request: LLMRequest) -> LLMRequest {
        guard let tease, !tease.isEmpty else { return request }
        var msgs = request.messages
        let note = "\n\n[本轮轻吐槽提示]\n\(tease)"
        if let lastIdx = msgs.indices.last, msgs[lastIdx].role == .user {
            let last = msgs[lastIdx]
            msgs[lastIdx] = LLMMessage(
                role: last.role, parts: last.parts + [.text(note)], name: last.name, toolCallID: last.toolCallID,
            )
        } else {
            msgs.append(LLMMessage(role: .user, parts: [.text("[本轮轻吐槽提示]\n\(tease)")]))
        }
        return LLMRequest(
            requestID: request.requestID, modelID: request.modelID, messages: msgs,
            temperature: request.temperature, maxOutputTokens: request.maxOutputTokens,
            reasoningEffort: request.reasoningEffort, allowedToolNames: request.allowedToolNames,
        )
    }

    private static func extractLocalPrompts(from request: LLMRequest) -> (system: String?, user: String) {
        let system = request.messages.first(where: { $0.role == .system })?.parts.compactMap {
            if case let .text(t) = $0 { return t }; return nil
        }.joined(separator: "\n")
        let user = request.messages.last(where: { $0.role == .user })?.parts.compactMap {
            if case let .text(t) = $0 { return t }; return nil
        }.joined(separator: "\n") ?? "你好"
        return (system, user)
    }
}
