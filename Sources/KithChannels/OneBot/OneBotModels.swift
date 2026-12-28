// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Deferred media descriptor extracted from an inbound OneBot/Milky segment.
/// Streamed and cached to disk by `ChannelMediaNormalizer` with zero Base64 memory retention.
public struct OneBotPendingMedia: Sendable, Equatable {
    public let kind: ChannelAttachmentKind
    public let remoteURL: URL?
    public let fileToken: String?
    public let suggestedFileName: String?
    public let durationSeconds: Double?

    public init(
        kind: ChannelAttachmentKind,
        remoteURL: URL? = nil,
        fileToken: String? = nil,
        suggestedFileName: String? = nil,
        durationSeconds: Double? = nil,
    ) {
        self.kind = kind
        self.remoteURL = remoteURL
        self.fileToken = fileToken
        self.suggestedFileName = suggestedFileName
        self.durationSeconds = durationSeconds
    }
}

/// Resolved reply target metadata carrying explicit `selfID` and `channelID` ownership
/// to prevent cross-account or cross-chat quote leakage.
public struct OneBotQuotedMessageContext: Sendable, Equatable {
    public let selfID: String
    public let channelID: ChannelEntityID
    public let senderDisplayName: String?
    public let excerpt: String?

    public init(
        selfID: String,
        channelID: ChannelEntityID,
        senderDisplayName: String? = nil,
        excerpt: String? = nil,
    ) {
        self.selfID = selfID
        self.channelID = channelID
        self.senderDisplayName = senderDisplayName
        self.excerpt = excerpt
    }
}

/// Decoded inbound OneBot/Milky message with deferred media/forward descriptors and mention flags.
public struct OneBotDecodedMessage: Sendable, Equatable {
    public let selfID: String
    public let message: ChannelMessage
    public let mentionsSelf: Bool
    public let pendingMedia: [OneBotPendingMedia]
    public let pendingForwardIDs: [String]
    public let quoteCrossTalkRejected: Bool

    public init(
        selfID: String,
        message: ChannelMessage,
        mentionsSelf: Bool,
        pendingMedia: [OneBotPendingMedia] = [],
        pendingForwardIDs: [String] = [],
        quoteCrossTalkRejected: Bool = false,
    ) {
        self.selfID = selfID
        self.message = message
        self.mentionsSelf = mentionsSelf
        self.pendingMedia = pendingMedia
        self.pendingForwardIDs = pendingForwardIDs
        self.quoteCrossTalkRejected = quoteCrossTalkRejected
    }
}

/// Decoded OneBot meta-event frame (lifecycle / heartbeat).
public struct OneBotMetaEvent: Sendable, Equatable {
    public let selfID: String
    public let metaEventType: String
    public let subType: String?
    public let intervalMilliseconds: Int?
    public let timestamp: Date

    public init(
        selfID: String,
        metaEventType: String,
        subType: String? = nil,
        intervalMilliseconds: Int? = nil,
        timestamp: Date,
    ) {
        self.selfID = selfID
        self.metaEventType = metaEventType
        self.subType = subType
        self.intervalMilliseconds = intervalMilliseconds
        self.timestamp = timestamp
    }
}

/// Typed action receipt returned by the OneBot/Milky gateway for a prior outbound request.
public struct OneBotActionResponse: Sendable, Equatable {
    public let echo: String?
    public let status: String
    public let retcode: Int
    public let messageID: String?
    public let loginUserID: String?
    public let loginNickname: String?
    public let forwardNodes: [ForwardMessageNode]
    public let rawErrorMessage: String?

    public init(
        echo: String? = nil,
        status: String,
        retcode: Int,
        messageID: String? = nil,
        loginUserID: String? = nil,
        loginNickname: String? = nil,
        forwardNodes: [ForwardMessageNode] = [],
        rawErrorMessage: String? = nil,
    ) {
        self.echo = echo
        self.status = status
        self.retcode = retcode
        self.messageID = messageID
        self.loginUserID = loginUserID
        self.loginNickname = loginNickname
        self.forwardNodes = forwardNodes
        self.rawErrorMessage = rawErrorMessage
    }
}

/// Raw decoded merged-forward node prior to platform-neutral `ForwardMessageNode` conversion.
public struct OneBotRawForwardNode: Sendable, Equatable {
    public let senderDisplayName: String
    public let timestamp: Date?
    public let text: String
    public let nestedNodes: [OneBotRawForwardNode]

    public init(
        senderDisplayName: String,
        timestamp: Date? = nil,
        text: String,
        nestedNodes: [OneBotRawForwardNode] = [],
    ) {
        self.senderDisplayName = senderDisplayName
        self.timestamp = timestamp
        self.text = text
        self.nestedNodes = nestedNodes
    }
}

/// Strongly typed inbound OneBot/Milky WebSocket frame variants.
public enum OneBotInboundFrame: Sendable, Equatable {
    case message(OneBotDecodedMessage)
    case channelEvent(selfID: String, event: ChannelEvent)
    case metaEvent(OneBotMetaEvent)
    case actionResponse(OneBotActionResponse)
    case ignored(reason: String)
}

/// Closed allowlist of outbound OneBot/Milky message segments (zero untyped escape hatches).
public enum OneBotOutboundSegment: Sendable, Equatable {
    case text(String)
    case reply(messageID: String)
    case at(userID: String)
    case image(fileOrURL: String)
    case record(fileOrURL: String)
}

/// Closed allowlist of outbound OneBot/Milky gateway actions (no raw `qq-api` or untyped `call`).
public enum OneBotOutboundAction: Sendable, Equatable {
    case sendPrivateMessage(userID: String, segments: [OneBotOutboundSegment], echo: String)
    case sendGroupMessage(groupID: String, segments: [OneBotOutboundSegment], echo: String)
    case deleteMessage(messageID: String, echo: String)
    case getForwardMessage(forwardID: String, echo: String)
    case getLoginInfo(echo: String)
}
