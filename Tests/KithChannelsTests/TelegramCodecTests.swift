// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithChannels
import KithContracts
import Testing

@Suite("Telegram Bot API Codec, Thread-as-Chat, Caption Split & Multipart Suite")
struct TelegramCodecTests {
    @Test
    func `Round-trips Thread-as-Chat ChannelEntityID and rejects invalid platforms or threads`() throws {
        let dmTarget = TelegramChatTarget(chatID: 1001, kind: .direct)
        let dmID = try TelegramCodec.makeChannelEntityID(for: dmTarget)
        #expect(dmID.canonicalString == "telegram:dm:1001")
        #expect(try TelegramCodec.parseChannelEntityID(dmID) == dmTarget)

        let groupTarget = TelegramChatTarget(chatID: -5001, kind: .group)
        let groupID = try TelegramCodec.makeChannelEntityID(for: groupTarget)
        #expect(groupID.canonicalString == "telegram:group:-5001")
        #expect(try TelegramCodec.parseChannelEntityID(groupID) == groupTarget)

        let topicTarget = TelegramChatTarget(chatID: -1_009_876_543_210, kind: .group, messageThreadID: 42)
        let topicID = try TelegramCodec.makeChannelEntityID(for: topicTarget)
        #expect(topicID.canonicalString == "telegram:group:-1009876543210#42")
        #expect(try TelegramCodec.parseChannelEntityID(topicID) == topicTarget)

        // Reject foreign platform, direct chat with thread, non-positive thread, non-integer chatID.
        let invalidIDs: [ChannelEntityID] = try [
            ChannelEntityID(platform: "onebot", kind: .direct, rawID: "1001"),
            ChannelEntityID(platform: "telegram", kind: .direct, rawID: "1001#42"),
            ChannelEntityID(platform: "telegram", kind: .group, rawID: "-1009876543210#0"),
            ChannelEntityID(platform: "telegram", kind: .group, rawID: "-1009876543210#-7"),
            ChannelEntityID(platform: "telegram", kind: .group, rawID: "not_an_int"),
            ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100#1#2"),
        ]
        for bad in invalidIDs {
            #expect {
                _ = try TelegramCodec.parseChannelEntityID(bad)
            } throws: { error in
                (error as? KithDomainError)?.code == .invalidContractFormat
            }
        }
    }

    @Test
    func `Decodes UTF-16 emoji mention, bot reply, forward_origin, largest photo, and original timestamp`() throws {
        // "😀😀 @KithBot 看图": 2 surrogate-pair emojis (4 UTF-16 units) + space (1) -> @KithBot starts at offset 5, len 8
        let json = """
        {
          "ok": true,
          "result": [
            {
              "update_id": 70001,
              "message": {
                "message_id": 321,
                "message_thread_id": 42,
                "date": 1767002222,
                "chat": { "id": -100987654321, "type": "supergroup", "title": "Companion Forum" },
                "from": { "id": 50005, "is_bot": false, "first_name": "Alex", "username": "alex_owner" },
                "reply_to_message": {
                  "message_id": 300,
                  "from": { "id": 999001, "is_bot": true, "first_name": "Kith", "username": "KithBot" },
                  "text": "上一条回复内容"
                },
                "forward_origin": {
                  "type": "hidden_user",
                  "date": 1767001000,
                  "sender_user_name": "神秘朋友"
                },
                "caption": "😀😀 @KithBot 看图",
                "caption_entities": [
                  { "type": "mention", "offset": 5, "length": 8 }
                ],
                "photo": [
                  { "file_id": "small_f", "width": 90, "height": 90, "file_size": 1024 },
                  { "file_id": "large_f", "width": 1280, "height": 960, "file_size": 98000 },
                  { "file_id": "mid_f", "width": 320, "height": 240, "file_size": 12000 }
                ]
              }
            },
            {
              "update_id": 70002,
              "channel_post": {
                "message_id": 99,
                "date": 1767002225,
                "chat": { "id": -1001, "type": "channel", "title": "News" },
                "text": "ignored"
              }
            }
          ]
        }
        """

        let result = try TelegramCodec.decodeUpdatesResponse(
            Data(json.utf8),
            botUsername: "@kithbot",
            botUserID: 999_001,
            ownerUserIDs: ["50005"],
            timeZone: .gmt,
        )
        guard case let .success(updates) = result else {
            Issue.record("Expected successful getUpdates decode")
            return
        }
        #expect(updates.count == 2)

        guard case let .message(decoded) = updates[0] else {
            Issue.record("Expected decoded message at index 0")
            return
        }
        #expect(decoded.updateID == 70001)
        #expect(decoded.message.channelID.canonicalString == "telegram:group:-100987654321#42")
        #expect(decoded.target == TelegramChatTarget(chatID: -100_987_654_321, kind: .group, messageThreadID: 42))
        #expect(decoded.message.isFromOwner == true)
        #expect(decoded.mentionsSelf == true)
        #expect(decoded.message.mentionedIDs == ["KithBot"])
        #expect(decoded.repliesToSelf == true)
        #expect(decoded.message.quote?.referencedMessageID == "300")
        #expect(decoded.message.quote?.excerpt == "上一条回复内容")
        #expect(decoded.message.timestamp == Date(timeIntervalSince1970: 1_767_002_222))
        #expect(decoded.message.text.contains("神秘朋友"))
        #expect(decoded.message.text.contains("😀😀 @KithBot 看图"))
        #expect(decoded.pendingMedia.count == 1)
        #expect(decoded.pendingMedia[0].kind == .image)
        #expect(decoded.pendingMedia[0].fileID == "large_f")

        #expect(updates[1] == .ignored(updateID: 70002, reason: "ignored_channel_post"))
    }

    @Test
    func `Auto-splits captions exceeding 1024 UTF-16 units and prevents RFC 7578 multipart header injection`() throws {
        let topicChannel = try ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100987654321#42")
        let media = TelegramOutboundMedia(
            kind: .image,
            fileName: "evil\"\r\nX-Inject: 1.png",
            mimeType: "image/png\r\nX-Bad: yes",
            data: Data([0x89, 0x50, 0x4E, 0x47]),
        )

        // Exact 1024 UTF-16 units stays as single sendMedia with caption.
        let caption1024 = String(repeating: "a", count: 1024)
        let singlePlan = try TelegramCodec.planOutboundRequests(
            channelID: topicChannel,
            text: caption1024,
            quoteMessageID: "321",
            media: media,
        )
        #expect(singlePlan.count == 1)
        guard case let .sendMedia(singlePayload) = singlePlan[0] else {
            Issue.record("Expected single .sendMedia for 1024-unit caption")
            return
        }
        #expect(singlePayload.method == "sendPhoto")
        #expect(singlePayload.fileFieldName == "photo")
        #expect(singlePayload.caption == caption1024)
        #expect(singlePayload.messageThreadID == 42)
        #expect(singlePayload.replyToMessageID == 321)

        // 1025 UTF-16 units splits into [sendMedia(caption: nil), sendMessage(full text, same thread)].
        let caption1025 = String(repeating: "b", count: 1025)
        let splitPlan = try TelegramCodec.planOutboundRequests(
            channelID: topicChannel,
            text: caption1025,
            quoteMessageID: "321",
            media: media,
        )
        #expect(splitPlan.count == 2)
        guard case let .sendMedia(mediaPart) = splitPlan[0],
              case let .sendMessage(textPart) = splitPlan[1]
        else {
            Issue.record("Expected [.sendMedia, .sendMessage] for 1025-unit caption")
            return
        }
        #expect(mediaPart.caption == nil)
        #expect(mediaPart.messageThreadID == 42)
        #expect(mediaPart.replyToMessageID == 321)
        #expect(textPart.text == caption1025)
        #expect(textPart.chatID == -100_987_654_321)
        #expect(textPart.messageThreadID == 42)

        // Multipart body sanitization: strips CRLF and quotes from filename and mimeType.
        let (contentType, body) = TelegramCodec.encodeMediaMultipart(mediaPart, boundary: "TestBound123")
        #expect(contentType == "multipart/form-data; boundary=TestBound123")
        let bodyText = String(bytes: body, encoding: .isoLatin1) ?? ""
        #expect(bodyText.contains("name=\"chat_id\"\r\n\r\n-100987654321\r\n"))
        #expect(bodyText.contains("name=\"message_thread_id\"\r\n\r\n42\r\n"))
        #expect(!bodyText.contains("\r\nX-Inject:"))
        #expect(!bodyText.contains("\r\nX-Bad:"))
        #expect(bodyText.contains("filename=\"evilX-Inject: 1.png\""))
        #expect(bodyText.contains("--TestBound123--\r\n"))

        // Verify sendMessage JSON preserves thread & reply keys cleanly.
        let msgJSON = try String(bytes: TelegramCodec.encodeSendMessageJSON(textPart), encoding: .utf8) ?? ""
        #expect(msgJSON.contains("\"chat_id\":-100987654321"))
        #expect(msgJSON.contains("\"message_thread_id\":42"))
    }
}
