// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Bidirectional strongly-typed OneBot v11 / Milky protocol codec.
/// Enforces closed outbound action allowlists, original timestamp preservation,
/// `self_id`/`channelID` anti-crosstalk quote guards, and bounded merged-forward decoding.
public enum OneBotCodec: Sendable {
    public static func decodeInboundFrame(
        _ data: Data,
        ownerUserIDs: Set<String> = [],
        quoteLookup: ((String) -> OneBotQuotedMessageContext?)? = nil,
        timeZone: TimeZone = .gmt,
    ) throws -> OneBotInboundFrame {
        let envelope: RawEnvelope
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            envelope = try decoder.decode(RawEnvelope.self, from: data)
        } catch {
            throw contractError("Failed to decode OneBot/Milky JSON frame: \(error.localizedDescription)")
        }

        if envelope.status != nil || envelope.retcode != nil {
            return .actionResponse(decodeActionResponse(envelope, timeZone: timeZone))
        }

        let selfID = envelope.selfId?.value ?? ""
        let kind = envelope.postType ?? envelope.eventType ?? ""
        switch kind {
        case "meta_event":
            return .metaEvent(OneBotMetaEvent(
                selfID: selfID, metaEventType: envelope.metaEventType ?? "unknown",
                subType: envelope.subType?.value, intervalMilliseconds: envelope.interval,
                timestamp: resolveTimestamp(envelope.time),
            ))
        case "notice":
            return try decodeNotice(envelope, selfID: selfID)
        case "message", "message_receive":
            return try decodeMessage(
                envelope, selfID: selfID, ownerUserIDs: ownerUserIDs,
                quoteLookup: quoteLookup, timeZone: timeZone,
            )
        default:
            return .ignored(reason: kind.isEmpty ? "unknown_frame" : "ignored_post_type:\(kind)")
        }
    }

    public static func decodeForwardNodes(
        from rawNodes: [OneBotRawForwardNode],
        timeZone _: TimeZone = .gmt,
    ) -> [ForwardMessageNode] {
        rawNodes.map { node in
            ForwardMessageNode(
                senderDisplayName: node.senderDisplayName, timestamp: node.timestamp,
                text: node.text, nestedNodes: decodeForwardNodes(from: node.nestedNodes),
            )
        }
    }

    public static func flattenForwardNodes(
        _ nodes: [ForwardMessageNode],
        maxDepth: Int = 4,
        maxNodes: Int = 50,
        timeZone: TimeZone = .gmt,
    ) -> FlattenedForwardSummary {
        ForwardMessageFlattener.flatten(nodes, maxDepth: maxDepth, maxNodes: maxNodes, timeZone: timeZone)
    }

    public static func encodeOutboundMessage(
        channelID: ChannelEntityID,
        text: String,
        quoteMessageID: String? = nil,
        mentionUserIDs: [String] = [],
        imageURLs: [String] = [],
        recordURL: String? = nil,
        echo: String,
    ) throws -> OneBotOutboundAction {
        guard channelID.platform == "onebot" else {
            throw contractError("OneBotCodec requires platform 'onebot', got '\(channelID.platform)'.")
        }
        guard !echo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw contractError("OneBot outbound action requires a non-empty echo identifier.")
        }

        var segments: [OneBotOutboundSegment] = []
        if let quote = quoteMessageID, !quote.isEmpty { segments.append(.reply(messageID: quote)) }
        for userID in mentionUserIDs where !userID.isEmpty { segments.append(.at(userID: userID)) }
        if !text.isEmpty { segments.append(.text(text)) }
        for url in imageURLs where !url.isEmpty { segments.append(.image(fileOrURL: url)) }
        if let record = recordURL, !record.isEmpty { segments.append(.record(fileOrURL: record)) }
        guard !segments.isEmpty else { throw contractError("OneBot outbound message requires at least one segment.") }

        switch channelID.kind {
        case .direct: return .sendPrivateMessage(userID: channelID.rawID, segments: segments, echo: echo)
        case .group: return .sendGroupMessage(groupID: channelID.rawID, segments: segments, echo: echo)
        }
    }

    public static func encodeActionJSON(_ action: OneBotOutboundAction) throws -> Data {
        let wire = switch action {
        case let .sendPrivateMessage(userID, segments, echo):
            OutboundWireAction(
                action: "send_private_msg",
                params: .sendPrivate(userID: WireID(userID), message: segments.map(WireSegment.init)),
                echo: echo,
            )
        case let .sendGroupMessage(groupID, segments, echo):
            OutboundWireAction(
                action: "send_group_msg",
                params: .sendGroup(groupID: WireID(groupID), message: segments.map(WireSegment.init)),
                echo: echo,
            )
        case let .deleteMessage(messageID, echo):
            OutboundWireAction(action: "delete_msg", params: .deleteMessage(messageID: WireID(messageID)), echo: echo)
        case let .getForwardMessage(forwardID, echo):
            OutboundWireAction(action: "get_forward_msg", params: .getForward(id: forwardID), echo: echo)
        case let .getLoginInfo(echo):
            OutboundWireAction(action: "get_login_info", params: .empty, echo: echo)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(wire)
    }

    // MARK: - Private Inbound Helpers

    private static func decodeActionResponse(_ env: RawEnvelope, timeZone: TimeZone) -> OneBotActionResponse {
        let rawNodes = env.data?.allForwardNodes ?? []
        let converted = decodeForwardNodes(from: rawNodes.map { $0.toPublicNode(timeZone: timeZone) })
        let errText = [env.wording, env.messageText, env.msg]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return OneBotActionResponse(
            echo: env.echo?.value, status: env.status ?? "unknown", retcode: env.retcode ?? -1,
            messageID: env.data?.messageId?.value, loginUserID: env.data?.userId?.value,
            loginNickname: env.data?.nickname, forwardNodes: converted, rawErrorMessage: errText,
        )
    }

    private static func decodeNotice(_ env: RawEnvelope, selfID: String) throws -> OneBotInboundFrame {
        let noticeType = env.noticeType ?? ""
        let ts = resolveTimestamp(env.time)
        if noticeType == "notify", env.subType?.value == "poke" {
            let actor = env.userId?.value ?? env.senderId?.value ?? ""
            let target = env.targetId?.value ?? selfID
            let channelID: ChannelEntityID = if let gid = env.groupId?.value, !gid.isEmpty {
                try ChannelEntityID(platform: "onebot", kind: .group, rawID: gid)
            } else {
                try ChannelEntityID(
                    platform: "onebot",
                    kind: .direct,
                    rawID: (!actor.isEmpty && actor != selfID) ? actor : target,
                )
            }
            return .channelEvent(
                selfID: selfID,
                event: .pokeReceived(channelID: channelID, actorID: actor, targetID: target, timestamp: ts),
            )
        }
        if noticeType == "group_recall", let gid = env.groupId?.value, let mid = env.messageId?.value {
            let cid = try ChannelEntityID(platform: "onebot", kind: .group, rawID: gid)
            return .channelEvent(
                selfID: selfID,
                event: .messageRecalled(channelID: cid, messageID: mid, recalledAt: ts),
            )
        }
        if noticeType == "friend_recall", let uid = env.userId?.value, let mid = env.messageId?.value {
            let cid = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: uid)
            return .channelEvent(
                selfID: selfID,
                event: .messageRecalled(channelID: cid, messageID: mid, recalledAt: ts),
            )
        }
        return .ignored(reason: "ignored_notice:\(noticeType)")
    }

    private static func decodeMessage(
        _ env: RawEnvelope, selfID: String, ownerUserIDs: Set<String>,
        quoteLookup: ((String) -> OneBotQuotedMessageContext?)?, timeZone: TimeZone,
    ) throws -> OneBotInboundFrame {
        if env.subType?.value == "7" { return .ignored(reason: "filtered_non_message_subtype") }
        guard let channelID = try resolveMessageChannelID(env) else {
            return .ignored(reason: "filtered_non_message_subtype")
        }

        let senderID = env.userId?.value ?? env.senderId?.value ?? env.sender?.userId?.value ?? "unknown"
        let displayName = [env.sender?.card, env.sender?.nickname]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? senderID
        let messageID = env.messageId?.value ?? env.messageSeq?.value ?? UUID().uuidString
        let timestamp = resolveTimestamp(env.time)

        var state = SegmentParseState()
        if let segments = env.segments, !segments.isEmpty {
            for seg in segments {
                applySegment(
                    seg,
                    selfID: selfID,
                    channelID: channelID,
                    quoteLookup: quoteLookup,
                    timeZone: timeZone,
                    state: &state,
                )
            }
        } else if case let .segments(list) = env.message {
            for seg in list {
                applySegment(
                    seg,
                    selfID: selfID,
                    channelID: channelID,
                    quoteLookup: quoteLookup,
                    timeZone: timeZone,
                    state: &state,
                )
            }
        } else if case let .plainText(text) = env.message, !text.isEmpty {
            state.textParts.append(text)
        }
        if !state.inlineNodes.isEmpty {
            let flat = flattenForwardNodes(decodeForwardNodes(from: state.inlineNodes), timeZone: timeZone)
            if !flat.renderedText.isEmpty { state.textParts.append(flat.renderedText) }
        }

        let message = ChannelMessage(
            id: messageID, channelID: channelID, senderID: senderID, senderDisplayName: displayName,
            isFromOwner: ownerUserIDs.contains(senderID), text: state.textParts.joined(),
            attachments: [], quote: state.quote, mentionedIDs: state.mentionedIDs, timestamp: timestamp,
        )
        return .message(OneBotDecodedMessage(
            selfID: selfID, message: message, mentionsSelf: state.mentionsSelf, pendingMedia: state.pendingMedia,
            pendingForwardIDs: state.pendingForwardIDs, quoteCrossTalkRejected: state.quoteCrossTalkRejected,
        ))
    }

    private static func resolveMessageChannelID(_ env: RawEnvelope) throws -> ChannelEntityID? {
        switch (env.messageType ?? env.messageScene ?? "").lowercased() {
        case "private", "friend":
            let rawID = env.peerId?.value ?? env.userId?.value ?? env.senderId?.value ?? ""
            return rawID.isEmpty ? nil : try ChannelEntityID(platform: "onebot", kind: .direct, rawID: rawID)
        case "group":
            let rawID = env.groupId?.value ?? env.peerId?.value ?? ""
            return rawID.isEmpty ? nil : try ChannelEntityID(platform: "onebot", kind: .group, rawID: rawID)
        default: return nil
        }
    }

    private static func applySegment(
        _ seg: RawSegment, selfID: String, channelID: ChannelEntityID,
        quoteLookup: ((String) -> OneBotQuotedMessageContext?)?, timeZone: TimeZone, state: inout SegmentParseState,
    ) {
        let d = seg.data
        switch seg.type {
        case "text": if let text = d?.text, !text.isEmpty { state.textParts.append(text) }
        case "face", "mface":
            state.textParts.append(OneBotFaceCatalog.render(id: d?.id?.value ?? "", fallbackSummary: d?.summary))
        case "at", "mention":
            applyMention(target: d?.qq?.value ?? d?.userId?.value ?? "", selfID: selfID, state: &state)
        case "reply":
            let rid = d?.id?.value ?? d?.messageId?.value ?? d?.messageSeq?.value ?? ""
            applyReply(replyID: rid, selfID: selfID, channelID: channelID, lookup: quoteLookup, state: &state)
        case "image": state.pendingMedia.append(makePendingMedia(kind: .image, data: d))
        case "record", "audio": state.pendingMedia.append(makePendingMedia(kind: .voice, data: d))
        case "video": state.pendingMedia.append(makePendingMedia(kind: .video, data: d))
        case "file": state.pendingMedia.append(makePendingMedia(kind: .file, data: d))
        case "forward": applyForwardSegment(data: d, timeZone: timeZone, state: &state)
        case "node": if let rawNode = d?.asRawNode(timeZone: timeZone) { state.inlineNodes.append(rawNode) }
        default: break
        }
    }

    private static func applyMention(target: String, selfID: String, state: inout SegmentParseState) {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "all" else { return }
        if !state.mentionedIDs.contains(trimmed) { state.mentionedIDs.append(trimmed) }
        if !selfID.isEmpty, trimmed == selfID { state.mentionsSelf = true }
    }

    private static func applyReply(
        replyID: String, selfID: String, channelID: ChannelEntityID,
        lookup: ((String) -> OneBotQuotedMessageContext?)?, state: inout SegmentParseState,
    ) {
        guard !replyID.isEmpty, state.quote == nil else { return }
        if let ctx = lookup?(replyID) {
            if ctx.selfID == selfID, ctx.channelID == channelID {
                state.quote = ChannelQuoteReference(
                    referencedMessageID: replyID, senderDisplayName: ctx.senderDisplayName, excerpt: ctx.excerpt,
                )
            } else {
                state.quoteCrossTalkRejected = true
                state.quote = ChannelQuoteReference(referencedMessageID: replyID)
            }
        } else {
            state.quote = ChannelQuoteReference(referencedMessageID: replyID)
        }
    }

    private static func applyForwardSegment(data: RawSegmentData?, timeZone: TimeZone, state: inout SegmentParseState) {
        let inlineNodes = data?.inlineForwardNodes(timeZone: timeZone) ?? []
        if !inlineNodes.isEmpty {
            let flat = flattenForwardNodes(decodeForwardNodes(from: inlineNodes), timeZone: timeZone)
            if !flat.renderedText.isEmpty { state.textParts.append(flat.renderedText) }
        } else if let fid = data?.id?.value ?? data?.forwardId?.value, !fid.isEmpty {
            state.pendingForwardIDs.append(fid)
        }
    }

    private static func makePendingMedia(kind: ChannelAttachmentKind, data: RawSegmentData?) -> OneBotPendingMedia {
        let rawURL = data?.url ?? data?.tempUrl ?? (looksLikeHTTPURL(data?.file) ? data?.file : nil)
        let token = data?.fileId?.value ?? data?.resourceId?.value ?? data?.file
        let name = data?.name ?? data?.fileName ?? (looksLikeHTTPURL(data?.file) ? nil : data?.file)
        return OneBotPendingMedia(
            kind: kind, remoteURL: rawURL.flatMap(URL.init(string:)),
            fileToken: token, suggestedFileName: name, durationSeconds: data?.duration,
        )
    }

    private static func looksLikeHTTPURL(_ raw: String?) -> Bool {
        guard let lower = raw?.lowercased() else { return false }
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    private static func resolveTimestamp(_ raw: RawTimestamp?) -> Date {
        Date(timeIntervalSince1970: raw?.seconds ?? 0)
    }

    private static func contractError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat, userFacingSummaryKey: "channel.error.invalid_onebot_frame",
            diagnosticDetail: detail,
        )
    }
}
