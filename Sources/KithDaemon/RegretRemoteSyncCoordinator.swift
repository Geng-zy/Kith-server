// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithMemory

/// Remote synchronization status for a user-initiated regret/recall request.
public enum RegretRemoteSyncStatus: Sendable, Equatable {
    case remoteAndLocalCleared(remoteMessageID: String)
    case localOnlyDegraded(remoteOutcome: DeliveryOutcome)
}

/// Auditable receipt combining remote IM recall attempt with unconditional local cascade cleanup.
public struct RegretSyncReceipt: Sendable, Equatable {
    public let characterID: String
    public let channelID: ChannelEntityID
    public let messageID: String
    public let status: RegretRemoteSyncStatus
    public let cleanupReport: RegretCleanupReport
    public let userFacingReceipt: String

    public init(
        characterID: String,
        channelID: ChannelEntityID,
        messageID: String,
        status: RegretRemoteSyncStatus,
        cleanupReport: RegretCleanupReport,
        userFacingReceipt: String,
    ) {
        self.characterID = characterID
        self.channelID = channelID
        self.messageID = messageID
        self.status = status
        self.cleanupReport = cleanupReport
        self.userFacingReceipt = userFacingReceipt
    }
}

/// Top-layer daemon coordinator synchronizing remote IM recalls with unconditional local
/// `RegretCascadeCleaner` transactional purges + tombstones and inbound recall interruption.
public actor RegretRemoteSyncCoordinator {
    public init() {}

    /// Attempts remote IM message recall first, then unconditionally purges local message,
    /// derived facts, FTS5 entries, vectors, and graph edges while persisting tombstones.
    public func executeRegret(
        adapter: any ChannelAdapter,
        channelID: ChannelEntityID,
        messageID: String,
        characterID: String,
        store: CharacterDatabaseStore,
        mode: MessageRegretMode = .physicalDelete,
        reason: String = "user_regret",
        now: Date = Date(),
    ) async throws -> RegretSyncReceipt {
        let remoteOutcome = await adapter.recall(messageID: messageID, in: channelID)
        let cleanupReport = try await RegretCascadeCleaner.applyMessageRegret(
            in: store,
            characterID: characterID,
            messageID: messageID,
            mode: mode,
            now: now,
        )

        let status: RegretRemoteSyncStatus
        let receiptText: String
        if case let .sent(remoteMessageID) = remoteOutcome {
            status = .remoteAndLocalCleared(remoteMessageID: remoteMessageID)
            receiptText = "已同步撤回远端消息并彻底清理本地记忆（原因：\(reason)）。"
        } else {
            status = .localOnlyDegraded(remoteOutcome: remoteOutcome)
            receiptText = "远端无法撤回，已本地彻底遗忘（原因：\(reason)）。"
        }

        return RegretSyncReceipt(
            characterID: characterID,
            channelID: channelID,
            messageID: messageID,
            status: status,
            cleanupReport: cleanupReport,
            userFacingReceipt: receiptText,
        )
    }

    /// Propagates an inbound remote user recall into `TurnDebouncer` and `TurnPipeline`
    /// to drop buffered text, halt in-flight bubbles, block memory ingestion, and arm one-shot tease.
    public func handleInboundRecall(
        channelID: ChannelEntityID,
        messageID: String,
        recalledAt: Date,
        debouncer: TurnDebouncer?,
        turnPipeline: TurnPipeline,
    ) async {
        let channelKey = channelID.canonicalString
        if let debouncer {
            _ = await debouncer.removeRecalledMessage(messageID: messageID, channelKey: channelKey)
        }
        await turnPipeline.handleUserRecall(channelKey: channelKey, messageID: messageID, now: recalledAt)
    }
}
