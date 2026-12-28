// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithChannels
import KithContracts
import KithMemory

/// Per-character runtime components wired into `DaemonPhase4ChannelBridge`.
public struct CharacterChannelBindingContext: Sendable {
    public let coordinator: DaemonPhase3Coordinator
    public let groupPolicy: GroupPolicyConfig
    public let debouncer: TurnDebouncer?
    public let followupScheduler: FollowupScheduler?
    public let memoryStore: CharacterDatabaseStore?
    public let turnInputBuilder: @Sendable (ChannelMessage, Bool) -> TurnPipelineInput

    public init(
        coordinator: DaemonPhase3Coordinator,
        groupPolicy: GroupPolicyConfig,
        debouncer: TurnDebouncer? = nil,
        followupScheduler: FollowupScheduler? = nil,
        memoryStore: CharacterDatabaseStore? = nil,
        turnInputBuilder: @escaping @Sendable (ChannelMessage, Bool) -> TurnPipelineInput,
    ) {
        self.coordinator = coordinator
        self.groupPolicy = groupPolicy
        self.debouncer = debouncer
        self.followupScheduler = followupScheduler
        self.memoryStore = memoryStore
        self.turnInputBuilder = turnInputBuilder
    }
}

/// Deterministic outcome produced by `DaemonPhase4ChannelBridge.handleEvent(...)`.
public enum ChannelBridgeEventOutcome: Sendable, Equatable {
    case unroutedAdapter
    case duplicateDropped
    case backlogDropped
    case groupNotAllowlisted
    case groupNotTriggered
    case emergencyCommandHandled(command: EmergencyCommandKind, replyText: String)
    case emergencyCommandRejected(command: EmergencyCommandKind)
    case suppressedWhilePaused
    case turnDelivered(
        characterID: String,
        replyAdapterID: String,
        originChannelID: ChannelEntityID,
        bubbleOutcomes: [DeliveryOutcome],
        canWriteOwnerProfile: Bool,
    )
    case recallProcessed(channelID: ChannelEntityID, messageID: String)
    case pokeReceived(characterID: String, channelID: ChannelEntityID, actorID: String)
    case connectionHealthEvaluated(HealthAlertDispatchResult)
    case ignored
}

private actor BubbleDeliveryCollector {
    private var outcomes: [DeliveryOutcome] = []
    private var sequence = 0

    func nextBubbleID(prefix: String) -> String {
        sequence += 1
        return "\(prefix)-b\(sequence)"
    }

    func append(_ outcome: DeliveryOutcome) {
        outcomes.append(outcome)
    }

    func snapshot() -> [DeliveryOutcome] {
        outcomes
    }
}

/// Top-layer DAG bridge uniting `KithCore`, `KithMemory`, `KithAI`, and `KithChannels`:
/// enforces equal multi-IM 1:1 routing, dedup/backlog guards, 3-rule group policy,
/// original-timestamp followup reset, Phase 3 emergency/turn execution, health alerting, and regret sync.
public actor DaemonPhase4ChannelBridge {
    public let router: ChannelCharacterRouter
    public let deduplicator: InboundEventDeduplicator
    public let backlogGuard: ReconnectBacklogGuard
    public let healthAlertMonitor: ChannelHealthAlertMonitor?
    public let regretCoordinator: RegretRemoteSyncCoordinator

    private var adapters: [String: any ChannelAdapter] = [:]
    private var characterContexts: [String: CharacterChannelBindingContext] = [:]

    public init(
        router: ChannelCharacterRouter = ChannelCharacterRouter(),
        deduplicator: InboundEventDeduplicator = InboundEventDeduplicator(),
        backlogGuard: ReconnectBacklogGuard = ReconnectBacklogGuard(),
        healthAlertMonitor: ChannelHealthAlertMonitor? = nil,
        regretCoordinator: RegretRemoteSyncCoordinator = RegretRemoteSyncCoordinator(),
    ) {
        self.router = router
        self.deduplicator = deduplicator
        self.backlogGuard = backlogGuard
        self.healthAlertMonitor = healthAlertMonitor
        self.regretCoordinator = regretCoordinator
    }

    /// Binds and registers an equal `ChannelAdapter` 1:1 to a character.
    @discardableResult
    public func registerAdapter(
        _ adapter: any ChannelAdapter,
        platform: String,
        accountID: String,
        characterID: String,
        now: Date = Date(),
    ) async throws -> ChannelBinding {
        let binding = try await router.bind(
            adapterID: adapter.id,
            platform: platform,
            accountID: accountID,
            characterID: characterID,
            now: now,
        )
        adapters[adapter.id] = adapter
        return binding
    }

    /// Atomically unregisters an adapter and clears its router binding/session state (preserving memory).
    public func unregisterAdapter(adapterID: String) async
        -> (removedBinding: ChannelBinding?, clearedChannelCount: Int) {
        adapters.removeValue(forKey: adapterID)
        return await router.removeAdapter(adapterID: adapterID)
    }

    /// Mounts a character's Phase 2/3 runtime context for inbound channel dispatch.
    public func registerCharacterContext(_ context: CharacterChannelBindingContext, for characterID: String) {
        characterContexts[characterID] = context
    }

    /// Processes any normalized `ChannelEvent` arriving from `adapterID` across all 4 layers.
    public func handleEvent(
        _ event: ChannelEvent,
        fromAdapterID adapterID: String,
        mentionsSelf: Bool = false,
        repliesToSelf: Bool = false,
        batchAllFromOwner: Bool? = nil,
        now: Date = Date(),
    ) async -> ChannelBridgeEventOutcome {
        switch event {
        case let .connectionStateChanged(reportedAdapterID, state, timestamp):
            guard let monitor = healthAlertMonitor else {
                return .connectionHealthEvaluated(.none)
            }
            let result = await monitor.recordConnectionState(
                adapterID: reportedAdapterID,
                state: state,
                now: timestamp,
            )
            return .connectionHealthEvaluated(result)

        case let .messageRecalled(channelID, messageID, recalledAt):
            guard let binding = await router.binding(forAdapterID: adapterID),
                  let ctx = characterContexts[binding.characterID]
            else { return .unroutedAdapter }
            await regretCoordinator.handleInboundRecall(
                channelID: channelID,
                messageID: messageID,
                recalledAt: recalledAt,
                debouncer: ctx.debouncer,
                turnPipeline: ctx.coordinator.turnPipeline,
            )
            return .recallProcessed(channelID: channelID, messageID: messageID)

        case let .pokeReceived(channelID, actorID, _, _):
            guard let route = await router.resolveInbound(adapterID: adapterID, originChannelID: channelID) else {
                return .unroutedAdapter
            }
            return .pokeReceived(characterID: route.characterID, channelID: channelID, actorID: actorID)

        case let .typingChanged(channelID, _, isTyping, timestamp):
            if isTyping,
               let binding = await router.binding(forAdapterID: adapterID),
               let debouncer = characterContexts[binding.characterID]?.debouncer {
                await debouncer.extendForTyping(channelKey: channelID.canonicalString, now: timestamp)
            }
            return .ignored

        case let .messageReceived(message):
            return await handleInboundMessage(
                message,
                fromAdapterID: adapterID,
                mentionsSelf: mentionsSelf,
                repliesToSelf: repliesToSelf,
                batchAllFromOwner: batchAllFromOwner,
                now: now,
            )
        }
    }

    /// Triggers user-initiated regret: attempts remote recall via the bound adapter, then
    /// unconditionally runs `RegretCascadeCleaner` + tombstones on the character's SQLite store.
    public func triggerRegret(
        adapterID: String,
        channelID: ChannelEntityID,
        messageID: String,
        mode: MessageRegretMode = .physicalDelete,
        reason: String = "user_regret",
        now: Date = Date(),
    ) async throws -> RegretSyncReceipt {
        guard let adapter = adapters[adapterID],
              let binding = await router.binding(forAdapterID: adapterID),
              let ctx = characterContexts[binding.characterID],
              let store = ctx.memoryStore
        else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "channel.error.unrouted_regret",
                diagnosticDetail: "Adapter '\(adapterID)' is missing a bound character or memory store for regret.",
            )
        }
        return try await regretCoordinator.executeRegret(
            adapter: adapter,
            channelID: channelID,
            messageID: messageID,
            characterID: binding.characterID,
            store: store,
            mode: mode,
            reason: reason,
            now: now,
        )
    }

    // MARK: - Private Message Pipeline

    private func handleInboundMessage(
        _ message: ChannelMessage,
        fromAdapterID adapterID: String,
        mentionsSelf: Bool,
        repliesToSelf: Bool,
        batchAllFromOwner: Bool?,
        now: Date,
    ) async -> ChannelBridgeEventOutcome {
        guard let route = await router.resolveInbound(adapterID: adapterID, originChannelID: message.channelID),
              let ctx = characterContexts[route.characterID],
              let replyAdapter = adapters[route.replyAdapterID]
        else { return .unroutedAdapter }

        let dedup = await deduplicator.checkAndRecord(
            adapterID: adapterID,
            platformMessageID: message.id,
            now: now,
        )
        guard dedup == .unique else { return .duplicateDropped }

        let backlog = await backlogGuard.evaluate(adapterID: adapterID, message: message, now: now)
        guard case .accept = backlog else { return .backlogDropped }

        let policyDecision = GroupAccessPolicy.evaluate(
            GroupEvaluationContext(
                message: message,
                mentionsSelfExplicitly: mentionsSelf,
                repliesToSelf: repliesToSelf,
                batchAllFromOwner: batchAllFromOwner,
            ),
            config: ctx.groupPolicy,
        )
        let canWriteOwnerProfile: Bool
        switch policyDecision {
        case .dropNotAllowlisted:
            return .groupNotAllowlisted
        case .dropNotTriggered:
            return .groupNotTriggered
        case let .allowDirect(canWrite), let .allowGroup(_, canWrite):
            canWriteOwnerProfile = canWrite
        }

        // Preserve original platform timestamp so reconnected stale history never falsely resets misses.
        if canWriteOwnerProfile, let scheduler = ctx.followupScheduler, let store = ctx.memoryStore {
            do {
                _ = try await scheduler.resetMisses(
                    in: store,
                    characterID: route.characterID,
                    channelEntityID: message.channelID.canonicalString,
                    messageTimestamp: message.timestamp,
                    now: now,
                )
            } catch {
                // Non-fatal followup reset error must not block live companion conversation.
                _ = error
            }
        }

        let collector = BubbleDeliveryCollector()
        let originChannel = route.originChannelID
        let characterID = route.characterID
        let sourceID = message.id

        let outcome = await ctx.coordinator.handleInboundText(
            message.text,
            channelKey: originChannel.canonicalString,
            isGroupChat: originChannel.kind == .group,
            isFromOwner: message.isFromOwner,
            now: now,
            turnInputBuilder: {
                ctx.turnInputBuilder(message, canWriteOwnerProfile)
            },
            emitBubble: { _, bubbleText in
                let bubbleID = await collector.nextBubbleID(prefix: sourceID)
                let outbound = ChannelMessage(
                    id: bubbleID,
                    channelID: originChannel,
                    senderID: characterID,
                    senderDisplayName: characterID,
                    isFromOwner: false,
                    text: bubbleText,
                    timestamp: now,
                )
                let delivery = await replyAdapter.send(outbound)
                await collector.append(delivery)
            },
        )

        switch outcome {
        case let .emergencyCommandHandled(command, replyText):
            return .emergencyCommandHandled(command: command, replyText: replyText)
        case let .emergencyCommandRejected(command):
            return .emergencyCommandRejected(command: command)
        case .suppressedWhilePaused:
            return .suppressedWhilePaused
        case .turnExecuted:
            let bubbleOutcomes = await collector.snapshot()
            return .turnDelivered(
                characterID: route.characterID,
                replyAdapterID: route.replyAdapterID,
                originChannelID: route.originChannelID,
                bubbleOutcomes: bubbleOutcomes,
                canWriteOwnerProfile: canWriteOwnerProfile,
            )
        }
    }
}
