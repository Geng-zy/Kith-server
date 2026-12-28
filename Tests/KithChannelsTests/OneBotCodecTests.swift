// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithChannels
import KithContracts
import Testing

@Suite("OneBot v11 / Milky Codec, Face Catalog & Forward Tree Suite")
struct OneBotCodecTests {
    @Test
    func `Decodes full group message segments, private face catalog, original timestamp, and anti-crosstalk quote`(
    ) throws {
        let fixedTimestamp: TimeInterval = 1_767_000_123
        let json = """
        {
          "post_type": "message",
          "message_type": "group",
          "sub_type": "normal",
          "self_id": 10001,
          "group_id": 888999,
          "user_id": 20002,
          "message_id": 555666,
          "time": 1767000123,
          "sender": { "user_id": 20002, "nickname": "OwnerNick", "card": "主人群名片" },
          "message": [
            { "type": "reply", "data": { "id": "444" } },
            { "type": "at", "data": { "qq": "all" } },
            { "type": "at", "data": { "qq": "10001" } },
            { "type": "text", "data": { "text": "早安 " } },
            { "type": "face", "data": { "id": "178" } },
            { "type": "face", "data": { "id": "99999", "summary": "[自定义贴贴]" } },
            { "type": "face", "data": { "id": "88888" } },
            { "type": "image", "data": { "url": "https://cdn.example.com/pic.png", "file": "pic.png" } },
            { "type": "record", "data": { "file": "voice_abc.silk", "duration": 4.5 } }
          ]
        }
        """
        let data = Data(json.utf8)
        let expectedChannel = try ChannelEntityID(platform: "onebot", kind: .group, rawID: "888999")

        // Case A: Matching self_id & channelID injects quote excerpt safely.
        let matchedFrame = try OneBotCodec.decodeInboundFrame(
            data,
            ownerUserIDs: ["20002"],
            quoteLookup: { refID in
                guard refID == "444" else { return nil }
                return OneBotQuotedMessageContext(
                    selfID: "10001",
                    channelID: expectedChannel,
                    senderDisplayName: "Kith",
                    excerpt: "昨晚睡得好吗",
                )
            },
        )
        guard case let .message(decoded) = matchedFrame else {
            Issue.record("Expected .message frame")
            return
        }
        #expect(decoded.selfID == "10001")
        #expect(decoded.message.channelID.canonicalString == "onebot:group:888999")
        #expect(decoded.message.id == "555666")
        #expect(decoded.message.senderID == "20002")
        #expect(decoded.message.senderDisplayName == "主人群名片")
        #expect(decoded.message.isFromOwner == true)
        #expect(decoded.mentionsSelf == true)
        #expect(decoded.message.mentionedIDs == ["10001"])
        #expect(decoded.message.timestamp == Date(timeIntervalSince1970: fixedTimestamp))
        #expect(decoded.message.text == "早安 [斜眼笑][自定义贴贴][表情]")
        #expect(decoded.quoteCrossTalkRejected == false)
        #expect(decoded.message.quote?.referencedMessageID == "444")
        #expect(decoded.message.quote?.excerpt == "昨晚睡得好吗")
        #expect(decoded.pendingMedia.count == 2)
        #expect(decoded.pendingMedia[0].kind == .image)
        #expect(decoded.pendingMedia[0].remoteURL?.absoluteString == "https://cdn.example.com/pic.png")
        #expect(decoded.pendingMedia[1].kind == .voice)
        #expect(decoded.pendingMedia[1].fileToken == "voice_abc.silk")
        #expect(decoded.pendingMedia[1].durationSeconds == 4.5)

        // Case B: Cross-account (different selfID) quote lookup MUST be rejected with nil excerpt.
        let wrongAccountFrame = try OneBotCodec.decodeInboundFrame(
            data,
            quoteLookup: { _ in
                OneBotQuotedMessageContext(
                    selfID: "99999",
                    channelID: expectedChannel,
                    senderDisplayName: "SecretOtherBot",
                    excerpt: "绝密私聊内容",
                )
            },
        )
        guard case let .message(wrongAccountDecoded) = wrongAccountFrame else {
            Issue.record("Expected .message frame")
            return
        }
        #expect(wrongAccountDecoded.quoteCrossTalkRejected == true)
        #expect(wrongAccountDecoded.message.quote?.referencedMessageID == "444")
        #expect(wrongAccountDecoded.message.quote?.excerpt == nil)
        #expect(wrongAccountDecoded.message.quote?.senderDisplayName == nil)

        // Case C: Cross-channel (different chat) quote lookup MUST be rejected with nil excerpt.
        let otherChannel = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002")
        let wrongChatFrame = try OneBotCodec.decodeInboundFrame(
            data,
            quoteLookup: { _ in
                OneBotQuotedMessageContext(
                    selfID: "10001",
                    channelID: otherChannel,
                    senderDisplayName: "OwnerDM",
                    excerpt: "主人私聊秘密",
                )
            },
        )
        guard case let .message(wrongChatDecoded) = wrongChatFrame else {
            Issue.record("Expected .message frame")
            return
        }
        #expect(wrongChatDecoded.quoteCrossTalkRejected == true)
        #expect(wrongChatDecoded.message.quote?.excerpt == nil)
    }

    @Test
    func `Handles all three forward shapes with depth cap, filters sub_type 7, and maps poke/recall events`() throws {
        // Shape 1: Remote forward ID only -> pendingForwardIDs
        let shape1JSON = """
        {
          "post_type": "message",
          "message_type": "private",
          "self_id": "10001",
          "user_id": "20002",
          "message_id": "m1",
          "time": 1767000200,
          "message": [{ "type": "forward", "data": { "id": "fwd-42" } }]
        }
        """
        let f1 = try OneBotCodec.decodeInboundFrame(Data(shape1JSON.utf8))
        guard case let .message(m1) = f1 else {
            Issue.record("Expected shape 1 message")
            return
        }
        #expect(m1.pendingForwardIDs == ["fwd-42"])
        #expect(m1.message.channelID.canonicalString == "onebot:dm:20002")

        // Shape 2: Inline forward.content nested nodes
        let shape2JSON = """
        {
          "post_type": "message",
          "message_type": "private",
          "self_id": "10001",
          "user_id": "20002",
          "message_id": "m2",
          "time": 1767000201,
          "message": [{
            "type": "forward",
            "data": {
              "content": [{
                "sender": { "nickname": "Alice" },
                "time": 1767000000,
                "message": [{ "type": "text", "data": { "text": "第一层消息" } }],
                "nodes": [{
                  "sender": { "nickname": "Bob" },
                  "message": "第二层回复"
                }]
              }]
            }
          }]
        }
        """
        let f2 = try OneBotCodec.decodeInboundFrame(Data(shape2JSON.utf8))
        guard case let .message(m2) = f2 else {
            Issue.record("Expected shape 2 message")
            return
        }
        #expect(m2.pendingForwardIDs.isEmpty)
        #expect(m2.message.text.contains("Alice"))
        #expect(m2.message.text.contains("第一层消息"))
        #expect(m2.message.text.contains("Bob"))
        #expect(m2.message.text.contains("第二层回复"))

        // Shape 3: get_forward_msg action response containing depth-6 nested `node` segments -> truncated at depth 4
        let n6 = #"{"type":"node","data":{"nickname":"L6","content":"d6"}}"#
        let n5 = #"{"type":"node","data":{"nickname":"L5","content":[\#(n6)]}}"#
        let n4 = #"{"type":"node","data":{"nickname":"L4","content":[{"type":"text","data":{"text":"d4"}},\#(n5)]}}"#
        let n3 = #"{"type":"node","data":{"nickname":"L3","content":[{"type":"text","data":{"text":"d3"}},\#(n4)]}}"#
        let n2 = #"{"type":"node","data":{"nickname":"L2","content":[{"type":"text","data":{"text":"d2"}},\#(n3)]}}"#
        let n1 = #"{"type":"node","data":{"nickname":"L1","content":[{"type":"text","data":{"text":"d1"}},\#(n2)]}}"#
        let depth6ResponseJSON = #"{"status":"ok","retcode":0,"echo":"fwd-req-1","data":{"messages":[\#(n1)]}}"#
        let f3 = try OneBotCodec.decodeInboundFrame(Data(depth6ResponseJSON.utf8))
        guard case let .actionResponse(resp) = f3 else {
            Issue.record("Expected actionResponse for get_forward_msg")
            return
        }
        #expect(resp.echo == "fwd-req-1")
        let summary = OneBotCodec.flattenForwardNodes(resp.forwardNodes, maxDepth: 4, maxNodes: 50)
        #expect(summary.maxDepthReached == 4)
        #expect(summary.wasTruncated == true)
        #expect(summary.renderedText.contains("[L4] d4"))
        #expect(!summary.renderedText.contains("L5"))

        // sub_type == 7 non-message interference filtered
        let subType7JSON = """
        {
          "post_type": "message", "message_type": "group", "sub_type": 7,
          "self_id": 10001, "group_id": 1, "user_id": 2, "time": 1767000202, "message": "noise"
        }
        """
        let ignoredFrame = try OneBotCodec.decodeInboundFrame(Data(subType7JSON.utf8))
        #expect(ignoredFrame == .ignored(reason: "filtered_non_message_subtype"))

        // notify/poke -> .pokeReceived
        let pokeJSON = """
        {
          "post_type": "notice", "notice_type": "notify", "sub_type": "poke",
          "self_id": 10001, "group_id": 888, "user_id": 20002, "target_id": 10001, "time": 1767000300
        }
        """
        let pokeFrame = try OneBotCodec.decodeInboundFrame(Data(pokeJSON.utf8))
        let group888 = try ChannelEntityID(platform: "onebot", kind: .group, rawID: "888")
        #expect(pokeFrame == .channelEvent(
            selfID: "10001",
            event: .pokeReceived(
                channelID: group888,
                actorID: "20002",
                targetID: "10001",
                timestamp: Date(timeIntervalSince1970: 1_767_000_300),
            ),
        ))

        // group_recall & friend_recall -> .messageRecalled
        let groupRecallJSON = """
        { "post_type": "notice", "notice_type": "group_recall", "self_id": 10001, "group_id": 888, "message_id": 777, "time": 1767000301 }
        """
        let friendRecallJSON = """
        { "post_type": "notice", "notice_type": "friend_recall", "self_id": 10001, "user_id": 20002, "message_id": 778, "time": 1767000302 }
        """
        let dm20002 = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002")
        #expect(try OneBotCodec.decodeInboundFrame(Data(groupRecallJSON.utf8)) == .channelEvent(
            selfID: "10001",
            event: .messageRecalled(
                channelID: group888,
                messageID: "777",
                recalledAt: Date(timeIntervalSince1970: 1_767_000_301),
            ),
        ))
        #expect(try OneBotCodec.decodeInboundFrame(Data(friendRecallJSON.utf8)) == .channelEvent(
            selfID: "10001",
            event: .messageRecalled(
                channelID: dm20002,
                messageID: "778",
                recalledAt: Date(timeIntervalSince1970: 1_767_000_302),
            ),
        ))
    }

    @Test
    func `Encodes strongly-typed outbound actions with deterministic JSON and rejects non-OneBot channels`() throws {
        let groupChannel = try ChannelEntityID(platform: "onebot", kind: .group, rawID: "888999")
        let groupAction = try OneBotCodec.encodeOutboundMessage(
            channelID: groupChannel,
            text: "收到啦",
            quoteMessageID: "555",
            mentionUserIDs: ["20002"],
            imageURLs: ["file:///tmp/a.png"],
            recordURL: "file:///tmp/v.silk",
            echo: "echo-group-1",
        )
        let groupJSON = try String(bytes: OneBotCodec.encodeActionJSON(groupAction), encoding: .utf8) ?? ""
        #expect(groupJSON.contains("\"action\":\"send_group_msg\""))
        #expect(groupJSON.contains("\"echo\":\"echo-group-1\""))
        #expect(groupJSON.contains("\"group_id\":888999"))
        let replyIdx = try #require(groupJSON.range(of: "\"type\":\"reply\"")?.lowerBound)
        let atIdx = try #require(groupJSON.range(of: "\"type\":\"at\"")?.lowerBound)
        let textIdx = try #require(groupJSON.range(of: "\"type\":\"text\"")?.lowerBound)
        let imgIdx = try #require(groupJSON.range(of: "\"type\":\"image\"")?.lowerBound)
        let recIdx = try #require(groupJSON.range(of: "\"type\":\"record\"")?.lowerBound)
        #expect(replyIdx < atIdx && atIdx < textIdx && textIdx < imgIdx && imgIdx < recIdx)

        let dmChannel = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002")
        let dmAction = try OneBotCodec.encodeOutboundMessage(channelID: dmChannel, text: "私聊测试", echo: "e-dm")
        let dmJSON = try String(bytes: OneBotCodec.encodeActionJSON(dmAction), encoding: .utf8) ?? ""
        #expect(dmJSON.contains("\"action\":\"send_private_msg\""))
        #expect(dmJSON.contains("\"user_id\":20002"))

        let delJSON = try String(
            bytes: OneBotCodec.encodeActionJSON(.deleteMessage(messageID: "9001", echo: "e-del")),
            encoding: .utf8,
        ) ?? ""
        #expect(delJSON == "{\"action\":\"delete_msg\",\"echo\":\"e-del\",\"params\":{\"message_id\":9001}}")

        let fwdJSON = try String(
            bytes: OneBotCodec.encodeActionJSON(.getForwardMessage(forwardID: "fwd-9", echo: "e-fwd")),
            encoding: .utf8,
        ) ?? ""
        #expect(fwdJSON == "{\"action\":\"get_forward_msg\",\"echo\":\"e-fwd\",\"params\":{\"id\":\"fwd-9\"}}")

        let loginJSON = try String(
            bytes: OneBotCodec.encodeActionJSON(.getLoginInfo(echo: "e-login")),
            encoding: .utf8,
        ) ?? ""
        #expect(loginJSON == "{\"action\":\"get_login_info\",\"echo\":\"e-login\",\"params\":{}}")

        // Reject foreign platform strictly with .invalidContractFormat
        let telegramChannel = try ChannelEntityID(platform: "telegram", kind: .direct, rawID: "1")
        #expect {
            _ = try OneBotCodec.encodeOutboundMessage(channelID: telegramChannel, text: "hi", echo: "e-bad")
        } throws: { error in
            (error as? KithDomainError)?.code == .invalidContractFormat
        }
    }
}
