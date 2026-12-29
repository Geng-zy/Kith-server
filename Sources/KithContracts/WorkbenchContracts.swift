// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Configured communication channel badges surfaced for a character in the desktop sidebar.
public enum ChannelBadgeKind: String, CaseIterable, Sendable, Equatable, Codable, Hashable {
    case desktop
    case oneBot
    case telegram
}

/// Character-centric sidebar entry exposing only actually configured channel badges.
public struct CharacterSidebarItem: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let displayName: String
    public let avatarAccentHex: String?
    public let configuredChannels: [ChannelBadgeKind]
    public let lastMessagePreview: String
    public let lastActivityAt: Date
    public let unreadCount: Int
    public let hasUnreadGrowthDot: Bool

    public init(
        id: String,
        displayName: String,
        avatarAccentHex: String? = nil,
        configuredChannels: [ChannelBadgeKind],
        lastMessagePreview: String = "",
        lastActivityAt: Date = Date(),
        unreadCount: Int = 0,
        hasUnreadGrowthDot: Bool = false,
    ) {
        self.id = id
        self.displayName = displayName
        self.avatarAccentHex = avatarAccentHex
        var seen: Set<ChannelBadgeKind> = []
        self.configuredChannels = configuredChannels.filter { seen.insert($0).inserted }
        self.lastMessagePreview = lastMessagePreview
        self.lastActivityAt = lastActivityAt
        self.unreadCount = max(0, unreadCount)
        self.hasUnreadGrowthDot = hasUnreadGrowthDot
    }

    public func withGrowthDotCleared() -> CharacterSidebarItem {
        CharacterSidebarItem(
            id: id,
            displayName: displayName,
            avatarAccentHex: avatarAccentHex,
            configuredChannels: configuredChannels,
            lastMessagePreview: lastMessagePreview,
            lastActivityAt: lastActivityAt,
            unreadCount: unreadCount,
            hasUnreadGrowthDot: false,
        )
    }
}

/// Cursor-based pagination query for a character's aggregated or channel-filtered timeline.
public struct TimelineCursorPageRequest: Sendable, Equatable, Codable {
    public static let defaultLimit = 50
    public static let minLimit = 1
    public static let maxLimit = 200

    public let characterID: String
    public let channelFilter: ChannelBadgeKind?
    public let beforeCursor: String?
    public let limit: Int

    public init(
        characterID: String,
        channelFilter: ChannelBadgeKind? = nil,
        beforeCursor: String? = nil,
        limit: Int = TimelineCursorPageRequest.defaultLimit,
    ) {
        self.characterID = characterID
        self.channelFilter = channelFilter
        self.beforeCursor = beforeCursor
        self.limit = min(Self.maxLimit, max(Self.minLimit, limit))
    }
}

/// Delivery and lifecycle state of a single timeline message bubble.
public enum TimelineMessageStatus: String, Sendable, Equatable, Codable {
    case sending
    case streaming
    case delivered
    case interrupted
    case recalledLocally
    case recalledRemotely
    case failed
}

/// Immutable timeline message DTO shared between `KithDaemon` and `KithApp`.
public struct TimelineMessageItem: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let characterID: String
    public let channelKind: ChannelBadgeKind
    public let channelEntityID: String
    public let isFromOwner: Bool
    public let text: String
    public let timestamp: Date
    public let status: TimelineMessageStatus
    public let subtleHintKey: String?
    public let estimatedCostUSD: Double?
    public let attachmentPaths: [String]
    public let wasEdited: Bool

    public init(
        id: String,
        characterID: String,
        channelKind: ChannelBadgeKind,
        channelEntityID: String,
        isFromOwner: Bool,
        text: String,
        timestamp: Date,
        status: TimelineMessageStatus = .delivered,
        subtleHintKey: String? = nil,
        estimatedCostUSD: Double? = nil,
        attachmentPaths: [String] = [],
        wasEdited: Bool = false,
    ) {
        self.id = id
        self.characterID = characterID
        self.channelKind = channelKind
        self.channelEntityID = channelEntityID
        self.isFromOwner = isFromOwner
        self.text = text
        self.timestamp = timestamp
        self.status = status
        self.subtleHintKey = subtleHintKey
        self.estimatedCostUSD = estimatedCostUSD
        self.attachmentPaths = attachmentPaths
        self.wasEdited = wasEdited
    }

    public func updating(
        text: String? = nil,
        status: TimelineMessageStatus? = nil,
        estimatedCostUSD: Double? = nil,
        wasEdited: Bool? = nil,
    ) -> TimelineMessageItem {
        TimelineMessageItem(
            id: id,
            characterID: characterID,
            channelKind: channelKind,
            channelEntityID: channelEntityID,
            isFromOwner: isFromOwner,
            text: text ?? self.text,
            timestamp: timestamp,
            status: status ?? self.status,
            subtleHintKey: subtleHintKey,
            estimatedCostUSD: estimatedCostUSD ?? self.estimatedCostUSD,
            attachmentPaths: attachmentPaths,
            wasEdited: wasEdited ?? self.wasEdited,
        )
    }
}

/// Server-paginated timeline slice carrying explicit `hasMore` and opaque `nextCursor`.
public struct TimelineCursorPage: Sendable, Equatable, Codable {
    public let items: [TimelineMessageItem]
    public let hasMore: Bool
    public let nextCursor: String?

    public init(items: [TimelineMessageItem], hasMore: Bool, nextCursor: String?) {
        self.items = items
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }

    public static let empty = TimelineCursorPage(items: [], hasMore: false, nextCursor: nil)
}

/// Single-message "regret" operations synced with local dirty-memory cleanup and remote IM recall.
public enum RegretActionKind: Sendable, Equatable, Codable {
    case editAndResend(newText: String)
    case regenerate
    case deleteAndForget
}

/// Structured receipt confirming local memory cleanup, tombstone persistence, and remote IM recall outcome.
public struct RegretActionReceipt: Sendable, Equatable, Codable {
    public let messageID: String
    public let localDirtyMemoryCleaned: Bool
    public let tombstoneRecorded: Bool
    public let remoteRecallSucceeded: Bool
    public let degradedNoticeKey: String?

    public init(
        messageID: String, localDirtyMemoryCleaned: Bool, tombstoneRecorded: Bool,
        remoteRecallSucceeded: Bool, degradedNoticeKey: String? = nil,
    ) {
        self.messageID = messageID
        self.localDirtyMemoryCleaned = localDirtyMemoryCleaned
        self.tombstoneRecorded = tombstoneRecorded
        self.remoteRecallSucceeded = remoteRecallSucceeded
        self.degradedNoticeKey = degradedNoticeKey
    }
}

/// Deterministic USD cost formatter preserving 4 decimal places for micro-costs (`0 < amount < 0.01`).
public enum MicroCostFormatter: Sendable {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public static func formatUSD(_ amount: Double) -> String {
        guard amount.isFinite, amount > 0 else { return "$0.00" }
        let format = amount < 0.01 ? "$%.4f" : "$%.2f"
        return String(format: format, locale: posixLocale, amount)
    }
}
