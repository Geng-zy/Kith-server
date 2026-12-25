// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Conversation scope across all IM platforms and desktop chat.
public enum ConversationKind: String, Sendable, Hashable, Codable {
    case direct = "dm"
    case group = "group"
}

/// Platform-agnostic entity identifier formatted as "<platform>:<kind>:<rawID>".
public struct ChannelEntityID: Sendable, Hashable, Codable, CustomStringConvertible {
    public let platform: String
    public let kind: ConversationKind
    public let rawID: String

    public var canonicalString: String {
        "\(platform):\(kind.rawValue):\(rawID)"
    }

    public var description: String {
        canonicalString
    }

    public init(platform: String, kind: ConversationKind, rawID: String) throws {
        try Self.validateSegment(platform, fieldName: "platform", forbidColon: true, forbidWhitespace: true)
        try Self.validateSegment(rawID, fieldName: "rawID", forbidColon: true, forbidWhitespace: false)
        self.platform = platform
        self.kind = kind
        self.rawID = rawID
    }

    public static func parse(_ value: String) throws -> ChannelEntityID {
        guard !Self.containsControlScalar(value) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.channel_entity_id.invalid",
                diagnosticDetail: "ChannelEntityID must not contain ASCII or Unicode control characters."
            )
        }

        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.channel_entity_id.invalid",
                diagnosticDetail: "ChannelEntityID must contain exactly 3 colon-separated segments."
            )
        }

        let platform = String(parts[0])
        let kindToken = String(parts[1])
        let rawID = String(parts[2])

        guard let kind = ConversationKind(rawValue: kindToken) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.channel_entity_id.invalid",
                diagnosticDetail: "Unsupported ConversationKind segment: \(kindToken)"
            )
        }

        return try ChannelEntityID(platform: platform, kind: kind, rawID: rawID)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = try Self.parse(raw)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(canonicalString)
    }

    private static func validateSegment(
        _ segment: String,
        fieldName: String,
        forbidColon: Bool,
        forbidWhitespace: Bool
    ) throws {
        guard !segment.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.channel_entity_id.invalid",
                diagnosticDetail: "ChannelEntityID \(fieldName) segment must not be empty."
            )
        }
        guard !containsControlScalar(segment) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.channel_entity_id.invalid",
                diagnosticDetail: "ChannelEntityID \(fieldName) contains forbidden control characters."
            )
        }
        if forbidColon, segment.contains(":") {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.channel_entity_id.invalid",
                diagnosticDetail: "ChannelEntityID \(fieldName) must not contain ':'."
            )
        }
        if forbidWhitespace, segment.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.channel_entity_id.invalid",
                diagnosticDetail: "ChannelEntityID \(fieldName) must not contain whitespace."
            )
        }
    }

    private static func containsControlScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            return value < 0x20 || value == 0x7F || (value >= 0x80 && value <= 0x9F)
        }
    }
}

/// Capability matrix declared by each equal ChannelAdapter (zero single-platform core special-casing).
public struct ChannelCaps: Sendable, Equatable, Codable {
    public let supportsQuote: Bool
    public let supportsRecall: Bool
    public let supportsEdit: Bool
    public let supportsTypingIndicator: Bool
    public let supportsVoiceMessage: Bool
    public let supportsImage: Bool
    public let supportsVideo: Bool
    public let supportsFile: Bool
    public let supportsMergedForward: Bool
    public let supportsPoke: Bool
    public let supportsMention: Bool
    public let maxTextUTF16Length: Int

    public init(
        supportsQuote: Bool,
        supportsRecall: Bool,
        supportsEdit: Bool,
        supportsTypingIndicator: Bool,
        supportsVoiceMessage: Bool,
        supportsImage: Bool,
        supportsVideo: Bool,
        supportsFile: Bool,
        supportsMergedForward: Bool,
        supportsPoke: Bool,
        supportsMention: Bool,
        maxTextUTF16Length: Int
    ) {
        self.supportsQuote = supportsQuote
        self.supportsRecall = supportsRecall
        self.supportsEdit = supportsEdit
        self.supportsTypingIndicator = supportsTypingIndicator
        self.supportsVoiceMessage = supportsVoiceMessage
        self.supportsImage = supportsImage
        self.supportsVideo = supportsVideo
        self.supportsFile = supportsFile
        self.supportsMergedForward = supportsMergedForward
        self.supportsPoke = supportsPoke
        self.supportsMention = supportsMention
        self.maxTextUTF16Length = max(1, maxTextUTF16Length)
    }
}

public enum ChannelAttachmentKind: String, Sendable, Hashable, Codable {
    case image
    case voice
    case video
    case file
}

public struct ChannelAttachment: Sendable, Equatable, Codable {
    public let kind: ChannelAttachmentKind
    public let relativePath: String
    public let mimeType: String
    public let fileName: String
    public let byteSize: Int64?
    public let durationSeconds: Double?

    public init(
        kind: ChannelAttachmentKind,
        relativePath: String,
        mimeType: String,
        fileName: String,
        byteSize: Int64? = nil,
        durationSeconds: Double? = nil
    ) {
        self.kind = kind
        self.relativePath = relativePath
        self.mimeType = mimeType
        self.fileName = fileName
        self.byteSize = byteSize
        self.durationSeconds = durationSeconds
    }
}

public struct ChannelQuoteReference: Sendable, Equatable, Codable {
    public let referencedMessageID: String
    public let senderDisplayName: String?
    public let excerpt: String?

    public init(
        referencedMessageID: String,
        senderDisplayName: String? = nil,
        excerpt: String? = nil
    ) {
        self.referencedMessageID = referencedMessageID
        self.senderDisplayName = senderDisplayName
        self.excerpt = excerpt
    }
}

public struct ChannelMessage: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let channelID: ChannelEntityID
    public let senderID: String
    public let senderDisplayName: String
    public let isFromOwner: Bool
    public let text: String
    public let attachments: [ChannelAttachment]
    public let quote: ChannelQuoteReference?
    public let mentionedIDs: [String]
    public let timestamp: Date

    public init(
        id: String,
        channelID: ChannelEntityID,
        senderID: String,
        senderDisplayName: String,
        isFromOwner: Bool,
        text: String,
        attachments: [ChannelAttachment] = [],
        quote: ChannelQuoteReference? = nil,
        mentionedIDs: [String] = [],
        timestamp: Date = Date()
    ) {
        self.id = id
        self.channelID = channelID
        self.senderID = senderID
        self.senderDisplayName = senderDisplayName
        self.isFromOwner = isFromOwner
        self.text = text
        self.attachments = attachments
        self.quote = quote
        self.mentionedIDs = mentionedIDs
        self.timestamp = timestamp
    }
}

public enum ChannelConnectionState: Sendable, Equatable, Codable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case wrongAccount(expectedAccountID: String, actualAccountID: String)
}

public enum ChannelEvent: Sendable, Equatable, Codable {
    case messageReceived(ChannelMessage)
    case messageRecalled(channelID: ChannelEntityID, messageID: String, recalledAt: Date)
    case pokeReceived(channelID: ChannelEntityID, actorID: String, targetID: String, timestamp: Date)
    case typingChanged(channelID: ChannelEntityID, actorID: String, isTyping: Bool, timestamp: Date)
    case connectionStateChanged(adapterID: String, state: ChannelConnectionState, timestamp: Date)
}

/// Four-state outbound delivery receipt. `.uncertain` strictly forbids automatic retry to prevent duplicate sends.
public enum DeliveryOutcome: Sendable, Equatable, Codable {
    case sent(remoteMessageID: String)
    case failed(retryable: Bool, reasonCode: String)
    case uncertain(reasonCode: String)
    case cancelled

    public var canAutoRetry: Bool {
        switch self {
        case .failed(let retryable, _):
            return retryable
        case .sent, .uncertain, .cancelled:
            return false
        }
    }
}
