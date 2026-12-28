// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

struct SegmentParseState: Sendable {
    var textParts: [String] = []
    var mentionedIDs: [String] = []
    var mentionsSelf = false
    var quote: ChannelQuoteReference?
    var quoteCrossTalkRejected = false
    var pendingMedia: [OneBotPendingMedia] = []
    var pendingForwardIDs: [String] = []
    var inlineNodes: [OneBotRawForwardNode] = []
}

struct RawScalarID: Sendable, Decodable {
    let value: String

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        do { value = try container.decode(String.self); return } catch {
            // Fall through to reject Bool before Int64 decoding.
        }
        do {
            _ = try container.decode(Bool.self)
            throw DecodingError.typeMismatch(
                String.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected ID, got Bool."),
            )
        } catch let err as DecodingError where Self.isBoolRejection(err) {
            throw err
        } catch {
            // Not a Bool; decode Int64 below.
        }
        value = try String(container.decode(Int64.self))
    }

    private static func isBoolRejection(_ error: DecodingError) -> Bool {
        if case let .typeMismatch(_, ctx) = error { return ctx.debugDescription == "Expected ID, got Bool." }
        return false
    }
}

struct RawTimestamp: Sendable, Decodable {
    let seconds: TimeInterval

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw: Double
        do {
            raw = try container.decode(Double.self)
        } catch {
            let str = try container.decode(String.self)
            guard let parsed = Double(str) else {
                throw DecodingError.typeMismatch(
                    Double.self,
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Invalid timestamp."),
                )
            }
            raw = parsed
        }
        seconds = raw > 100_000_000_000 ? raw / 1000.0 : raw
    }
}

/// Decoded with `JSONDecoder.keyDecodingStrategy = .convertFromSnakeCase`.
struct RawEnvelope: Sendable, Decodable {
    let status: String?
    let retcode: Int?
    let echo: RawScalarID?
    let wording: String?
    let msg: String?
    let data: RawActionData?
    let postType: String?
    let eventType: String?
    let metaEventType: String?
    let noticeType: String?
    let subType: RawScalarID?
    let interval: Int?
    let selfId: RawScalarID?
    let time: RawTimestamp?
    let messageType: String?
    let messageScene: String?
    let messageId: RawScalarID?
    let messageSeq: RawScalarID?
    let userId: RawScalarID?
    let senderId: RawScalarID?
    let targetId: RawScalarID?
    let groupId: RawScalarID?
    let peerId: RawScalarID?
    let sender: RawSender?
    let message: RawMessageField?
    let segments: [RawSegment]?

    var messageText: String? {
        if case let .plainText(text) = message { return text }
        return nil
    }
}

struct RawSender: Sendable, Decodable {
    let userId: RawScalarID?
    let nickname: String?
    let card: String?
}

struct RawActionData: Sendable, Decodable {
    let messageId: RawScalarID?
    let userId: RawScalarID?
    let nickname: String?
    let messages: [RawContentItem]?
    let message: RawContentField?
    let nodes: [RawContentItem]?

    var allForwardNodes: [RawContentItem] {
        if let messages { return messages }
        if let nodes { return nodes }
        if case let .items(list) = message { return list }
        return []
    }
}

enum RawMessageField: Sendable, Decodable {
    case segments([RawSegment])
    case plainText(String)

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        do {
            self = try .segments(container.decode([RawSegment].self))
        } catch {
            do { self = try .plainText(container.decode(String.self)) } catch { self = .plainText("") }
        }
    }
}

struct RawSegment: Sendable, Decodable {
    let type: String
    let data: RawSegmentData?
}

struct RawSegmentData: Sendable, Decodable {
    let text: String?
    let id: RawScalarID?
    let summary: String?
    let qq: RawScalarID?
    let userId: RawScalarID?
    let nickname: String?
    let sender: RawSender?
    let time: RawTimestamp?
    let messageId: RawScalarID?
    let messageSeq: RawScalarID?
    let forwardId: RawScalarID?
    let url: String?
    let tempUrl: String?
    let file: String?
    let fileId: RawScalarID?
    let resourceId: RawScalarID?
    let name: String?
    let fileName: String?
    let duration: Double?
    let content: RawContentField?
    let message: RawContentField?
    let messages: [RawContentItem]?
    let nodes: [RawContentItem]?

    func inlineForwardNodes(timeZone: TimeZone) -> [OneBotRawForwardNode] {
        if let list = messages, !list.isEmpty { return list.map { $0.toPublicNode(timeZone: timeZone) } }
        if let list = nodes, !list.isEmpty { return list.map { $0.toPublicNode(timeZone: timeZone) } }
        if case let .items(list) = content, !list.isEmpty { return list.map { $0.toPublicNode(timeZone: timeZone) } }
        if case let .items(list) = message, !list.isEmpty { return list.map { $0.toPublicNode(timeZone: timeZone) } }
        return []
    }

    func asRawNode(timeZone: TimeZone) -> OneBotRawForwardNode {
        let senderName = [sender?.card, sender?.nickname, nickname, userId?.value, sender?.userId?.value]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "匿名"
        let ts = time.map { Date(timeIntervalSince1970: $0.seconds) }
        var textParts: [String] = []
        var nested: [OneBotRawForwardNode] = []
        RawContentExtractor.extract(from: content, timeZone: timeZone, textParts: &textParts, nested: &nested)
        RawContentExtractor.extract(from: message, timeZone: timeZone, textParts: &textParts, nested: &nested)
        for item in messages ?? [] { nested.append(item.toPublicNode(timeZone: timeZone)) }
        for item in nodes ?? [] { nested.append(item.toPublicNode(timeZone: timeZone)) }
        return OneBotRawForwardNode(
            senderDisplayName: senderName, timestamp: ts, text: textParts.joined(), nestedNodes: nested,
        )
    }
}

enum RawContentField: Sendable, Decodable {
    case text(String)
    case items([RawContentItem])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        do {
            self = try .items(container.decode([RawContentItem].self))
        } catch {
            do { self = try .text(container.decode(String.self)) } catch { self = .text("") }
        }
    }
}

struct RawContentItem: Sendable, Decodable {
    let type: String?
    let data: RawSegmentData?
    let sender: RawSender?
    let nickname: String?
    let userId: RawScalarID?
    let time: RawTimestamp?
    let content: RawContentField?
    let message: RawContentField?
    let segments: [RawSegment]?
    let nodes: [RawContentItem]?

    func toPublicNode(timeZone: TimeZone) -> OneBotRawForwardNode {
        if type == "node", let data { return data.asRawNode(timeZone: timeZone) }
        let senderName = [sender?.card, sender?.nickname, nickname, userId?.value, sender?.userId?.value]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "匿名"
        let ts = time.map { Date(timeIntervalSince1970: $0.seconds) }
        var textParts: [String] = []
        var nested: [OneBotRawForwardNode] = []
        RawContentExtractor.extract(from: content, timeZone: timeZone, textParts: &textParts, nested: &nested)
        RawContentExtractor.extract(from: message, timeZone: timeZone, textParts: &textParts, nested: &nested)
        for seg in segments ?? [] {
            RawContentExtractor.extractSegment(seg, timeZone: timeZone, textParts: &textParts, nested: &nested)
        }
        for child in nodes ?? [] { nested.append(child.toPublicNode(timeZone: timeZone)) }
        return OneBotRawForwardNode(
            senderDisplayName: senderName, timestamp: ts, text: textParts.joined(), nestedNodes: nested,
        )
    }
}

enum RawContentExtractor: Sendable {
    static func extract(
        from field: RawContentField?, timeZone: TimeZone,
        textParts: inout [String], nested: inout [OneBotRawForwardNode],
    ) {
        switch field {
        case let .text(str) where !str.isEmpty:
            textParts.append(str)
        case let .items(items):
            for item in items {
                if let segType = item.type {
                    extractSegment(
                        RawSegment(type: segType, data: item.data),
                        timeZone: timeZone,
                        textParts: &textParts,
                        nested: &nested,
                    )
                } else {
                    nested.append(item.toPublicNode(timeZone: timeZone))
                }
            }
        case .text, nil:
            break
        }
    }

    static func extractSegment(
        _ seg: RawSegment, timeZone: TimeZone,
        textParts: inout [String], nested: inout [OneBotRawForwardNode],
    ) {
        switch seg.type {
        case "text": if let text = seg.data?.text, !text.isEmpty { textParts.append(text) }
        case "face", "mface":
            textParts.append(OneBotFaceCatalog.render(
                id: seg.data?.id?.value ?? "",
                fallbackSummary: seg.data?.summary,
            ))
        case "image": textParts.append("[图片]")
        case "record", "audio": textParts.append("[语音]")
        case "video": textParts.append("[视频]")
        case "file": textParts.append("[文件]")
        case "node": if let raw = seg.data?.asRawNode(timeZone: timeZone) { nested.append(raw) }
        case "forward": nested.append(contentsOf: seg.data?.inlineForwardNodes(timeZone: timeZone) ?? [])
        default: break
        }
    }
}

struct WireID: Sendable, Encodable {
    let raw: String
    init(_ raw: String) { self.raw = raw }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        let isPureDigits = !raw.isEmpty && raw.allSatisfy(\.isASCII) && raw.allSatisfy(\.isNumber)
        if isPureDigits, let numeric = Int64(raw) { try container.encode(numeric) } else { try container.encode(raw) }
    }
}

struct WireSegment: Sendable, Encodable {
    let type: String
    let data: [String: String]

    init(_ segment: OneBotOutboundSegment) {
        switch segment {
        case let .text(text): type = "text"; data = ["text": text]
        case let .reply(messageID): type = "reply"; data = ["id": messageID]
        case let .at(userID): type = "at"; data = ["qq": userID]
        case let .image(fileOrURL): type = "image"; data = ["file": fileOrURL]
        case let .record(fileOrURL): type = "record"; data = ["file": fileOrURL]
        }
    }
}

enum OutboundWireParams: Sendable, Encodable {
    case sendPrivate(userID: WireID, message: [WireSegment])
    case sendGroup(groupID: WireID, message: [WireSegment])
    case deleteMessage(messageID: WireID)
    case getForward(id: String)
    case empty

    enum CodingKeys: String, CodingKey {
        case userID = "user_id", groupID = "group_id", messageID = "message_id", message, id
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .sendPrivate(userID, message):
            try container.encode(userID, forKey: .userID); try container.encode(message, forKey: .message)
        case let .sendGroup(groupID, message):
            try container.encode(groupID, forKey: .groupID); try container.encode(message, forKey: .message)
        case let .deleteMessage(messageID):
            try container.encode(messageID, forKey: .messageID)
        case let .getForward(id):
            try container.encode(id, forKey: .id)
        case .empty: break
        }
    }
}

struct OutboundWireAction: Sendable, Encodable {
    let action: String
    let params: OutboundWireParams
    let echo: String
}
