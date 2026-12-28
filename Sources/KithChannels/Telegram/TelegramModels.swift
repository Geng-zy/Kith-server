// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Thread-as-Chat target parsed from or serialized to `ChannelEntityID`.
/// Private chats map to `telegram:dm:<chatID>`, groups to `telegram:group:<chatID>`,
/// and supergroup forum topics to `telegram:group:<chatID>#<messageThreadID>`.
public struct TelegramChatTarget: Sendable, Equatable, Hashable {
    public let chatID: Int64
    public let kind: ConversationKind
    public let messageThreadID: Int64?

    public init(chatID: Int64, kind: ConversationKind, messageThreadID: Int64? = nil) {
        self.chatID = chatID
        self.kind = kind
        self.messageThreadID = messageThreadID
    }
}

/// Deferred Telegram media descriptor resolved via `getFile` + `ChannelMediaNormalizer`
/// with zero Base64 retention in memory.
public struct TelegramPendingMedia: Sendable, Equatable {
    public let kind: ChannelAttachmentKind
    public let fileID: String
    public let fileUniqueID: String?
    public let suggestedFileName: String?
    public let mimeType: String?
    public let fileSize: Int64?
    public let durationSeconds: Double?

    public init(
        kind: ChannelAttachmentKind,
        fileID: String,
        fileUniqueID: String? = nil,
        suggestedFileName: String? = nil,
        mimeType: String? = nil,
        fileSize: Int64? = nil,
        durationSeconds: Double? = nil,
    ) {
        self.kind = kind
        self.fileID = fileID
        self.fileUniqueID = fileUniqueID
        self.suggestedFileName = suggestedFileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.durationSeconds = durationSeconds
    }
}

/// Decoded inbound Telegram message normalized to platform-neutral `ChannelMessage`.
public struct TelegramDecodedMessage: Sendable, Equatable {
    public let updateID: Int64
    public let target: TelegramChatTarget
    public let message: ChannelMessage
    public let mentionsSelf: Bool
    public let repliesToSelf: Bool
    public let pendingMedia: [TelegramPendingMedia]

    public init(
        updateID: Int64,
        target: TelegramChatTarget,
        message: ChannelMessage,
        mentionsSelf: Bool,
        repliesToSelf: Bool,
        pendingMedia: [TelegramPendingMedia] = [],
    ) {
        self.updateID = updateID
        self.target = target
        self.message = message
        self.mentionsSelf = mentionsSelf
        self.repliesToSelf = repliesToSelf
        self.pendingMedia = pendingMedia
    }
}

/// Strongly typed update decoded from Telegram Bot API `getUpdates`.
public enum TelegramInboundUpdate: Sendable, Equatable {
    case message(TelegramDecodedMessage)
    case ignored(updateID: Int64, reason: String)

    public var updateID: Int64 {
        switch self {
        case let .message(decoded): decoded.updateID
        case let .ignored(updateID, _): updateID
        }
    }
}

/// Decoded result of Telegram Bot API `getMe`.
public struct TelegramBotProfile: Sendable, Equatable {
    public let userID: Int64
    public let username: String?
    public let displayName: String?

    public init(userID: Int64, username: String? = nil, displayName: String? = nil) {
        self.userID = userID
        self.username = username
        self.displayName = displayName
    }
}

/// Decoded result of Telegram Bot API `getFile`.
public struct TelegramFileDescriptor: Sendable, Equatable {
    public let fileID: String
    public let filePath: String?
    public let fileSize: Int64?

    public init(fileID: String, filePath: String? = nil, fileSize: Int64? = nil) {
        self.fileID = fileID
        self.filePath = filePath
        self.fileSize = fileSize
    }
}

/// Structured error envelope returned when Telegram Bot API responds with `ok == false`.
public struct TelegramAPIErrorInfo: Sendable, Equatable, Error {
    public let errorCode: Int
    public let description: String
    public let retryAfterSeconds: Int?

    public init(errorCode: Int, description: String, retryAfterSeconds: Int? = nil) {
        self.errorCode = errorCode
        self.description = description
        self.retryAfterSeconds = retryAfterSeconds
    }
}

/// Outbound media bytes uploaded via RFC 7578 `multipart/form-data`.
public struct TelegramOutboundMedia: Sendable, Equatable {
    public let kind: ChannelAttachmentKind
    public let fileName: String
    public let mimeType: String
    public let data: Data

    public init(kind: ChannelAttachmentKind, fileName: String, mimeType: String, data: Data) {
        self.kind = kind
        self.fileName = fileName
        self.mimeType = mimeType
        self.data = data
    }
}

/// Typed `sendMessage` JSON request body using exact Telegram snake_case keys.
public struct TelegramSendMessagePayload: Sendable, Equatable, Encodable {
    public let chatID: Int64
    public let messageThreadID: Int64?
    public let text: String
    public let replyToMessageID: Int64?

    public init(chatID: Int64, messageThreadID: Int64? = nil, text: String, replyToMessageID: Int64? = nil) {
        self.chatID = chatID
        self.messageThreadID = messageThreadID
        self.text = text
        self.replyToMessageID = replyToMessageID
    }

    enum CodingKeys: String, CodingKey {
        case chatID = "chat_id"
        case messageThreadID = "message_thread_id"
        case text
        case replyToMessageID = "reply_to_message_id"
    }
}

/// Typed outbound media upload request targeting `sendPhoto`/`sendVoice`/`sendVideo`/`sendDocument`.
public struct TelegramSendMediaPayload: Sendable, Equatable {
    public let method: String
    public let fileFieldName: String
    public let chatID: Int64
    public let messageThreadID: Int64?
    public let caption: String?
    public let replyToMessageID: Int64?
    public let media: TelegramOutboundMedia

    public init(
        method: String,
        fileFieldName: String,
        chatID: Int64,
        messageThreadID: Int64? = nil,
        caption: String? = nil,
        replyToMessageID: Int64? = nil,
        media: TelegramOutboundMedia,
    ) {
        self.method = method
        self.fileFieldName = fileFieldName
        self.chatID = chatID
        self.messageThreadID = messageThreadID
        self.caption = caption
        self.replyToMessageID = replyToMessageID
        self.media = media
    }
}

/// Closed enum of planned outbound Telegram Bot API requests.
public enum TelegramOutboundRequest: Sendable, Equatable {
    case sendMessage(TelegramSendMessagePayload)
    case sendMedia(TelegramSendMediaPayload)
}
