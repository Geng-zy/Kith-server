// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

extension TelegramCodec {
    static func decodeSingleUpdate(
        _ update: TGRawUpdate,
        normalizedBotUsername: String?,
        botUserID: Int64?,
        ownerUserIDs: Set<String>,
        timeZone: TimeZone,
    ) throws -> TelegramInboundUpdate {
        guard let rawMsg = update.message else {
            let reason = update.channelPost != nil ? "ignored_channel_post" : "ignored_non_message_update"
            return .ignored(updateID: update.updateId, reason: reason)
        }
        let kind: ConversationKind
        switch rawMsg.chat.type.lowercased() {
        case "private": kind = .direct
        case "group", "supergroup": kind = .group
        default: return .ignored(updateID: update.updateId, reason: "unsupported_chat_type:\(rawMsg.chat.type)")
        }

        let threadID: Int64? = if kind == .group, let tid = rawMsg.messageThreadId, tid > 0 { tid } else { nil }
        let target = TelegramChatTarget(chatID: rawMsg.chat.id, kind: kind, messageThreadID: threadID)
        let channelID = try makeChannelEntityID(for: target)

        let senderID = rawMsg.from.map { String($0.id) } ?? String(rawMsg.chat.id)
        let senderName = formatUserName(rawMsg.from) ?? formatChatName(rawMsg.chat) ?? senderID
        let rawBody = rawMsg.text ?? rawMsg.caption ?? ""
        let entities = rawMsg.text != nil ? (rawMsg.entities ?? []) : (rawMsg.captionEntities ?? [])

        let (mentionedIDs, mentionsSelf) = extractMentions(
            in: rawBody,
            entities: entities,
            normalizedBotUsername: normalizedBotUsername,
            botUserID: botUserID,
        )
        let (quote, repliesToSelf) = extractReply(rawMsg.replyToMessage, botUserID: botUserID)
        let finalText = applyForwardOriginIfPresent(rawMsg, body: rawBody, timeZone: timeZone)
        let pendingMedia = extractPendingMedia(from: rawMsg)

        let message = ChannelMessage(
            id: String(rawMsg.messageId),
            channelID: channelID,
            senderID: senderID,
            senderDisplayName: senderName,
            isFromOwner: ownerUserIDs.contains(senderID),
            text: finalText,
            attachments: [],
            quote: quote,
            mentionedIDs: mentionedIDs,
            timestamp: Date(timeIntervalSince1970: TimeInterval(rawMsg.date)),
        )
        return .message(TelegramDecodedMessage(
            updateID: update.updateId,
            target: target,
            message: message,
            mentionsSelf: mentionsSelf,
            repliesToSelf: repliesToSelf,
            pendingMedia: pendingMedia,
        ))
    }

    private static func extractMentions(
        in text: String,
        entities: [TGRawEntity],
        normalizedBotUsername: String?,
        botUserID: Int64?,
    ) -> (mentionedIDs: [String], mentionsSelf: Bool) {
        var mentioned: [String] = []
        var mentionsSelf = false
        let utf16 = text.utf16

        for entity in entities {
            if entity.type == "mention", entity.offset >= 0, entity.length > 0,
               entity.offset + entity.length <= utf16.count {
                let start = utf16.index(utf16.startIndex, offsetBy: entity.offset)
                let end = utf16.index(start, offsetBy: entity.length)
                let slice = String(decoding: Array(utf16[start ..< end]), as: UTF16.self)
                if let handle = normalizeUsername(slice) {
                    if !mentioned.contains(handle) { mentioned.append(handle) }
                    if let bot = normalizedBotUsername, handle.lowercased() == bot.lowercased() {
                        mentionsSelf = true
                    }
                }
            } else if entity.type == "text_mention", let user = entity.user {
                let uid = String(user.id)
                if !mentioned.contains(uid) { mentioned.append(uid) }
                if let botID = botUserID, user.id == botID { mentionsSelf = true }
            }
        }
        return (mentioned, mentionsSelf)
    }

    private static func extractReply(
        _ reply: TGRawReplyMessage?,
        botUserID: Int64?,
    ) -> (quote: ChannelQuoteReference?, repliesToSelf: Bool) {
        guard let reply else { return (nil, false) }
        let repliesToSelf = botUserID != nil && reply.from?.id == botUserID
        let rawExcerpt = (reply.text ?? reply.caption)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = (rawExcerpt?.isEmpty == false) ? rawExcerpt.map { String($0.prefix(160)) } : nil
        let ref = ChannelQuoteReference(
            referencedMessageID: String(reply.messageId),
            senderDisplayName: formatUserName(reply.from),
            excerpt: excerpt,
        )
        return (ref, repliesToSelf)
    }

    private static func applyForwardOriginIfPresent(
        _ msg: TGRawMessage,
        body: String,
        timeZone: TimeZone,
    ) -> String {
        let originInfo: (sender: String, date: Date?)?
        if let origin = msg.forwardOrigin {
            let sender = switch origin.type {
            case "user": formatUserName(origin.senderUser) ?? "匿名"
            case "hidden_user": origin.senderUserName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "隐藏用户"
            case "chat": formatChatName(origin.senderChat) ?? origin.authorSignature ?? "群组"
            case "channel": formatChatName(origin.chat) ?? origin.authorSignature ?? "频道"
            default: origin.senderUserName ?? formatUserName(origin.senderUser) ?? "转发来源"
            }
            originInfo = (sender, origin.date.map { Date(timeIntervalSince1970: TimeInterval($0)) })
        } else if msg.forwardFrom != nil || msg.forwardSenderName != nil {
            let sender = formatUserName(msg.forwardFrom) ?? msg.forwardSenderName ?? "匿名"
            originInfo = (sender, msg.forwardDate.map { Date(timeIntervalSince1970: TimeInterval($0)) })
        } else {
            originInfo = nil
        }

        guard let info = originInfo else { return body }
        let node = ForwardMessageNode(senderDisplayName: info.sender, timestamp: info.date, text: body)
        return ForwardMessageFlattener.flatten([node], maxDepth: 4, maxNodes: 50, timeZone: timeZone).renderedText
    }

    private static func extractPendingMedia(from msg: TGRawMessage) -> [TelegramPendingMedia] {
        var list: [TelegramPendingMedia] = []
        if let photos = msg.photo, let largest = photos.max(by: { lhs, rhs in
            let lhsArea = (lhs.width ?? 0) * (lhs.height ?? 0)
            let rhsArea = (rhs.width ?? 0) * (rhs.height ?? 0)
            return lhsArea != rhsArea ? lhsArea < rhsArea : (lhs.fileSize ?? 0) < (rhs.fileSize ?? 0)
        }) {
            list.append(TelegramPendingMedia(
                kind: .image,
                fileID: largest.fileId,
                fileUniqueID: largest.fileUniqueId,
                suggestedFileName: "photo.jpg",
                mimeType: "image/jpeg",
                fileSize: largest.fileSize,
            ))
        }
        if let voice = msg.voice {
            list.append(TelegramPendingMedia(
                kind: .voice,
                fileID: voice.fileId,
                fileUniqueID: voice.fileUniqueId,
                suggestedFileName: "voice.ogg",
                mimeType: voice.mimeType ?? "audio/ogg",
                fileSize: voice.fileSize,
                durationSeconds: voice.duration.map(Double.init),
            ))
        }
        if let audio = msg.audio {
            list.append(TelegramPendingMedia(
                kind: .voice,
                fileID: audio.fileId,
                fileUniqueID: audio.fileUniqueId,
                suggestedFileName: audio.fileName ?? "audio.mp3",
                mimeType: audio.mimeType,
                fileSize: audio.fileSize,
                durationSeconds: audio.duration.map(Double.init),
            ))
        }
        if let video = msg.video {
            list.append(TelegramPendingMedia(
                kind: .video,
                fileID: video.fileId,
                fileUniqueID: video.fileUniqueId,
                suggestedFileName: video.fileName ?? "video.mp4",
                mimeType: video.mimeType ?? "video/mp4",
                fileSize: video.fileSize,
                durationSeconds: video.duration.map(Double.init),
            ))
        }
        if let doc = msg.document {
            list.append(TelegramPendingMedia(
                kind: .file,
                fileID: doc.fileId,
                fileUniqueID: doc.fileUniqueId,
                suggestedFileName: doc.fileName,
                mimeType: doc.mimeType,
                fileSize: doc.fileSize,
            ))
        }
        return list
    }

    private static func formatUserName(_ user: TGRawUser?) -> String? {
        guard let user else { return nil }
        let full = [user.firstName, user.lastName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !full.isEmpty { return full }
        return normalizeUsername(user.username)
    }

    private static func formatChatName(_ chat: TGRawChat?) -> String? {
        guard let chat else { return nil }
        if let title = chat.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        let full = [chat.firstName, chat.lastName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return full.isEmpty ? normalizeUsername(chat.username) : full
    }
}
