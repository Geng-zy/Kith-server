// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Kind of scheduled task stored in the unified `scheduled_tasks` table.
public enum ScheduledTaskKind: String, Sendable, Equatable, Codable {
    case alarm
    case followup
}

/// Four-state anti-double-send delivery lifecycle (`pending -> sending -> sent / uncertain`, plus `cancelled`).
public enum ScheduledTaskStatus: String, Sendable, Equatable, Codable {
    case pending
    case sending
    case sent
    case uncertain
    case cancelled
}

/// Persisted row in `scheduled_tasks`.
public struct ScheduledTaskRecord: Sendable, Equatable, Codable {
    public let id: String
    public let characterID: String
    public let channelEntityID: String
    public let promptOrText: String
    public let fallbackText: String
    public let kind: ScheduledTaskKind
    public let status: ScheduledTaskStatus
    public let fireAt: Int64
    public let updatedAt: Int64
    public let backoffLevel: Int
    public let createdByOwner: Bool

    public func withStatus(_ newStatus: ScheduledTaskStatus, updatedAt newUpdatedAt: Int64) -> ScheduledTaskRecord {
        ScheduledTaskRecord(
            id: id, characterID: characterID, channelEntityID: channelEntityID,
            promptOrText: promptOrText, fallbackText: fallbackText, kind: kind,
            status: newStatus, fireAt: fireAt, updatedAt: newUpdatedAt,
            backoffLevel: backoffLevel, createdByOwner: createdByOwner,
        )
    }
}

/// Validated input submitted to `ScheduledTaskStore.scheduleTask(...)`.
public struct CreateScheduledTaskInput: Sendable, Equatable {
    public let id: String
    public let characterID: String
    public let originChannelID: String
    public let targetChannelID: String
    public let promptOrText: String
    public let fallbackText: String
    public let kind: ScheduledTaskKind
    public let fireAt: Date
    public let backoffLevel: Int
    public let createdByOwner: Bool

    public init(
        id: String = UUID().uuidString,
        characterID: String,
        originChannelID: String,
        targetChannelID: String,
        kind: ScheduledTaskKind,
        promptOrText: String,
        fallbackText: String,
        fireAt: Date,
        backoffLevel: Int = 0,
        createdByOwner: Bool,
    ) {
        self.id = id
        self.characterID = characterID
        self.originChannelID = originChannelID
        self.targetChannelID = targetChannelID
        self.kind = kind
        self.promptOrText = promptOrText
        self.fallbackText = fallbackText
        self.fireAt = fireAt
        self.backoffLevel = backoffLevel
        self.createdByOwner = createdByOwner
    }
}

/// Outcome returned by `ScheduledTaskStore.closeReminderByKeyword(...)`.
public enum CloseReminderResult: Sendable, Equatable {
    case cancelled(ScheduledTaskRecord)
    case notFound
    case ambiguous([ScheduledTaskRecord])
}
