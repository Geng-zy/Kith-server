// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Bidirectional Telegram Bot API codec implementing Thread-as-Chat mapping,
/// UTF-16 entity parsing, bounded forward-origin rendering, 1024-char caption auto-splitting,
/// and header-injection-safe RFC 7578 multipart encoding.
public enum TelegramCodec: Sendable {
    public static let maxTextUTF16Length = 4096
    public static let maxCaptionUTF16Length = 1024

    // MARK: - Thread-as-Chat Mapping

    public static func makeChannelEntityID(for target: TelegramChatTarget) throws -> ChannelEntityID {
        switch target.kind {
        case .direct:
            guard target.messageThreadID == nil else {
                throw contractError("Telegram direct chats cannot include a messageThreadID.")
            }
            return try ChannelEntityID(platform: "telegram", kind: .direct, rawID: String(target.chatID))
        case .group:
            if let threadID = target.messageThreadID {
                guard threadID > 0 else {
                    throw contractError("Telegram messageThreadID must be positive.")
                }
                return try ChannelEntityID(
                    platform: "telegram",
                    kind: .group,
                    rawID: "\(target.chatID)#\(threadID)",
                )
            }
            return try ChannelEntityID(platform: "telegram", kind: .group, rawID: String(target.chatID))
        }
    }

    public static func parseChannelEntityID(_ channelID: ChannelEntityID) throws -> TelegramChatTarget {
        guard channelID.platform == "telegram" else {
            throw contractError("TelegramCodec requires platform 'telegram', got '\(channelID.platform)'.")
        }
        let parts = channelID.rawID.split(separator: "#", omittingEmptySubsequences: false)
        if parts.count == 1 {
            let chatID = try parseStrictInt64(String(parts[0]), fieldName: "chatID")
            return TelegramChatTarget(chatID: chatID, kind: channelID.kind, messageThreadID: nil)
        }
        guard parts.count == 2 else {
            throw contractError("Telegram rawID contains too many '#' delimiters.")
        }
        guard channelID.kind == .group else {
            throw contractError("Telegram direct chat rawID must not contain '#threadID'.")
        }
        let chatID = try parseStrictInt64(String(parts[0]), fieldName: "chatID")
        let threadID = try parseStrictInt64(String(parts[1]), fieldName: "messageThreadID")
        guard threadID > 0 else {
            throw contractError("Telegram messageThreadID must be positive.")
        }
        return TelegramChatTarget(chatID: chatID, kind: .group, messageThreadID: threadID)
    }

    // MARK: - Inbound Response Decoders

    public static func decodeUpdatesResponse(
        _ data: Data,
        botUsername: String? = nil,
        botUserID: Int64? = nil,
        ownerUserIDs: Set<String> = [],
        timeZone: TimeZone = .gmt,
    ) throws -> Result<[TelegramInboundUpdate], TelegramAPIErrorInfo> {
        let envelope = try decodeAPIEnvelope([TGRawUpdate].self, from: data)
        guard envelope.ok else {
            return .failure(makeAPIError(envelope))
        }
        let updates = envelope.result ?? []
        let normalizedBotUser = normalizeUsername(botUsername)
        let decoded = try updates.map { update in
            try decodeSingleUpdate(
                update,
                normalizedBotUsername: normalizedBotUser,
                botUserID: botUserID,
                ownerUserIDs: ownerUserIDs,
                timeZone: timeZone,
            )
        }
        return .success(decoded)
    }

    public static func decodeGetMe(_ data: Data) throws -> Result<TelegramBotProfile, TelegramAPIErrorInfo> {
        let envelope = try decodeAPIEnvelope(TGRawUser.self, from: data)
        guard envelope.ok, let user = envelope.result else {
            return .failure(makeAPIError(envelope))
        }
        return .success(TelegramBotProfile(
            userID: user.id,
            username: normalizeUsername(user.username),
            displayName: formatUserName(user),
        ))
    }

    public static func decodeSendMessageID(_ data: Data) throws -> Result<String, TelegramAPIErrorInfo> {
        let envelope = try decodeAPIEnvelope(TGRawSentMessage.self, from: data)
        guard envelope.ok, let sent = envelope.result else {
            return .failure(makeAPIError(envelope))
        }
        return .success(String(sent.messageId))
    }

    public static func decodeFileDescriptor(
        _ data: Data,
    ) throws -> Result<TelegramFileDescriptor, TelegramAPIErrorInfo> {
        let envelope = try decodeAPIEnvelope(TGRawFile.self, from: data)
        guard envelope.ok, let file = envelope.result else {
            return .failure(makeAPIError(envelope))
        }
        return .success(TelegramFileDescriptor(fileID: file.fileId, filePath: file.filePath, fileSize: file.fileSize))
    }

    public static func decodeBooleanResult(_ data: Data) throws -> Result<Bool, TelegramAPIErrorInfo> {
        let envelope = try decodeAPIEnvelope(Bool.self, from: data)
        guard envelope.ok, let value = envelope.result else {
            return .failure(makeAPIError(envelope))
        }
        return .success(value)
    }

    // MARK: - Outbound Planning & Encoding

    public static func planOutboundRequests(
        channelID: ChannelEntityID,
        text: String,
        quoteMessageID: String? = nil,
        media: TelegramOutboundMedia? = nil,
    ) throws -> [TelegramOutboundRequest] {
        let target = try parseChannelEntityID(channelID)
        let replyID = quoteMessageID.flatMap(parseOptionalStrictInt64)

        if let media {
            return planMediaRequests(target: target, text: text, replyID: replyID, media: media)
        }
        guard !text.isEmpty else {
            throw contractError("Telegram outbound text message must not be empty when no media is attached.")
        }
        let chunks = splitUTF16Safe(text, maxUTF16: maxTextUTF16Length)
        return chunks.enumerated().map { index, chunk in
            .sendMessage(TelegramSendMessagePayload(
                chatID: target.chatID,
                messageThreadID: target.messageThreadID,
                text: chunk,
                replyToMessageID: index == 0 ? replyID : nil,
            ))
        }
    }

    public static func encodeSendMessageJSON(_ payload: TelegramSendMessagePayload) throws -> Data {
        try encodeSortedJSON(payload)
    }

    public static func encodeSendChatActionJSON(
        target: TelegramChatTarget,
        action: String = "typing",
    ) throws -> Data {
        try encodeSortedJSON(TGSendChatActionWire(
            chatID: target.chatID,
            messageThreadID: target.messageThreadID,
            action: action,
        ))
    }

    public static func encodeDeleteMessageJSON(chatID: Int64, messageID: Int64) throws -> Data {
        try encodeSortedJSON(TGDeleteMessageWire(chatID: chatID, messageID: messageID))
    }

    public static func encodeGetFileJSON(fileID: String) throws -> Data {
        try encodeSortedJSON(TGGetFileWire(fileID: fileID))
    }

    public static func encodeGetUpdatesJSON(
        offset: Int64? = nil,
        limit: Int = 100,
        timeoutSeconds: Int = 25,
        allowedUpdates: [String] = ["message"],
    ) throws -> Data {
        try encodeSortedJSON(TGGetUpdatesWire(
            offset: offset,
            limit: max(1, min(100, limit)),
            timeout: max(0, timeoutSeconds),
            allowedUpdates: allowedUpdates,
        ))
    }

    public static func encodeMediaMultipart(
        _ payload: TelegramSendMediaPayload,
        boundary: String = "KithBoundary-\(UUID().uuidString)",
    ) -> (contentType: String, body: Data) {
        var fields: [(name: String, value: String)] = [("chat_id", String(payload.chatID))]
        if let threadID = payload.messageThreadID {
            fields.append(("message_thread_id", String(threadID)))
        }
        if let caption = payload.caption, !caption.isEmpty {
            fields.append(("caption", caption))
        }
        if let replyID = payload.replyToMessageID {
            fields.append(("reply_to_message_id", String(replyID)))
        }
        return TelegramMultipartBuilder.build(
            fields: fields,
            fileFieldName: payload.fileFieldName,
            fileName: payload.media.fileName,
            mimeType: payload.media.mimeType,
            fileData: payload.media.data,
            boundary: boundary,
        )
    }

    // MARK: - Internal Helpers

    private static func planMediaRequests(
        target: TelegramChatTarget,
        text: String,
        replyID: Int64?,
        media: TelegramOutboundMedia,
    ) -> [TelegramOutboundRequest] {
        let (method, fieldName) = mediaEndpoint(for: media.kind)
        if text.isEmpty {
            return [.sendMedia(TelegramSendMediaPayload(
                method: method, fileFieldName: fieldName, chatID: target.chatID,
                messageThreadID: target.messageThreadID, caption: nil,
                replyToMessageID: replyID, media: media,
            ))]
        }
        if text.utf16.count <= maxCaptionUTF16Length {
            return [.sendMedia(TelegramSendMediaPayload(
                method: method, fileFieldName: fieldName, chatID: target.chatID,
                messageThreadID: target.messageThreadID, caption: text,
                replyToMessageID: replyID, media: media,
            ))]
        }
        var requests: [TelegramOutboundRequest] = [
            .sendMedia(TelegramSendMediaPayload(
                method: method, fileFieldName: fieldName, chatID: target.chatID,
                messageThreadID: target.messageThreadID, caption: nil,
                replyToMessageID: replyID, media: media,
            )),
        ]
        for chunk in splitUTF16Safe(text, maxUTF16: maxTextUTF16Length) {
            requests.append(.sendMessage(TelegramSendMessagePayload(
                chatID: target.chatID, messageThreadID: target.messageThreadID,
                text: chunk, replyToMessageID: nil,
            )))
        }
        return requests
    }

    private static func mediaEndpoint(for kind: ChannelAttachmentKind) -> (method: String, field: String) {
        switch kind {
        case .image: ("sendPhoto", "photo")
        case .voice: ("sendVoice", "voice")
        case .video: ("sendVideo", "video")
        case .file: ("sendDocument", "document")
        }
    }

    private static func splitUTF16Safe(_ text: String, maxUTF16: Int) -> [String] {
        let cap = max(1, maxUTF16)
        guard text.utf16.count > cap else { return [text] }
        var chunks: [String] = []
        var current = ""
        var currentLen = 0
        for ch in text {
            let len = ch.utf16.count
            if currentLen > 0, currentLen + len > cap {
                chunks.append(current)
                current = ""
                currentLen = 0
            }
            current.append(ch)
            currentLen += len
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private static func decodeAPIEnvelope<T: Sendable & Decodable>(
        _: T.Type,
        from data: Data,
    ) throws -> TGRawAPIEnvelope<T> {
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(TGRawAPIEnvelope<T>.self, from: data)
        } catch {
            throw contractError("Failed to decode Telegram Bot API JSON: \(error.localizedDescription)")
        }
    }

    private static func encodeSortedJSON(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func makeAPIError(_ env: TGRawAPIEnvelope<some Any>) -> TelegramAPIErrorInfo {
        TelegramAPIErrorInfo(
            errorCode: env.errorCode ?? -1,
            description: env.description ?? "telegram_api_error",
            retryAfterSeconds: env.parameters?.retryAfter,
        )
    }

    private static func parseStrictInt64(_ raw: String, fieldName: String) throws -> Int64 {
        guard let value = parseOptionalStrictInt64(raw) else {
            throw contractError("Telegram \(fieldName) '\(raw)' is not a valid canonical Int64.")
        }
        return value
    }

    private static func parseOptionalStrictInt64(_ raw: String) -> Int64? {
        guard let value = Int64(raw), String(value) == raw else { return nil }
        return value
    }

    static func normalizeUsername(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("@") { trimmed.removeFirst() }
        return trimmed.isEmpty ? nil : trimmed
    }

    static func contractError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "channel.error.invalid_telegram_frame",
            diagnosticDetail: detail,
        )
    }
}
