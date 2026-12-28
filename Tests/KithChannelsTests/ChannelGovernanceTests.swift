// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithChannels
import KithContracts
import KithCore
import Testing

private struct CapturedWebhookPost: Sendable {
    let url: URL
    let bodyText: String
}

private actor StubAlertHTTPTransport: ChannelHTTPTransport {
    private var posts: [CapturedWebhookPost] = []
    private var statusCode = 200

    func setStatusCode(_ code: Int) {
        statusCode = code
    }

    func data(for request: URLRequest, allowLoopback _: Bool) async throws -> (HTTPURLResponse, Data) {
        guard let url = request.url else { throw URLError(.badURL) }
        let bodyText = request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        posts.append(CapturedWebhookPost(url: url, bodyText: bodyText))
        guard let response = HTTPURLResponse(
            url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil,
        ) else { throw URLError(.badServerResponse) }
        return (response, Data(#"{"ok":true}"#.utf8))
    }

    func downloadBounded(
        for request: URLRequest, allowLoopback: Bool, maxBytes _: Int,
    ) async throws -> (HTTPURLResponse, Data) {
        try await data(for: request, allowLoopback: allowLoopback)
    }

    func recordedPosts() -> [CapturedWebhookPost] { posts }
}

private struct FixedPublicHostResolver: HostResolver {
    func resolveIPAddresses(host _: String) async throws -> [String] {
        ["93.184.216.34"]
    }
}

@Suite("Channel Governance: Router, GroupAccessPolicy & HealthAlertMonitor Suite")
struct ChannelGovernanceTests {
    @Test
    func `ChannelCharacterRouter enforces 1:1 account binding, multi-platform sharing, and atomic adapter removal`(
    ) async throws {
        let router = ChannelCharacterRouter()
        let t0 = Date(timeIntervalSince1970: 1_767_010_000)

        // Same character can bind both OneBot and Telegram adapters concurrently.
        let obBinding = try await router.bind(
            adapterID: "ob-main", platform: "OneBot", accountID: "10001", characterID: "char-hana", now: t0,
        )
        let tgBinding = try await router.bind(
            adapterID: "tg-main", platform: "telegram", accountID: "999001", characterID: "char-hana", now: t0,
        )
        #expect(obBinding.accountKey.platform == "onebot")
        #expect(tgBinding.characterID == "char-hana")
        #expect(await router.bindings(forCharacterID: "char-hana").count == 2)

        // Inbound resolves strictly back to origin adapter & channel.
        let obDM = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002")
        let tgTopic = try ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100999#42")
        let obRoute = await router.resolveInbound(adapterID: "ob-main", originChannelID: obDM)
        let tgRoute = await router.resolveInbound(adapterID: "tg-main", originChannelID: tgTopic)
        #expect(obRoute == InboundRouteDecision(
            characterID: "char-hana", replyAdapterID: "ob-main", originChannelID: obDM,
        ))
        #expect(tgRoute == InboundRouteDecision(
            characterID: "char-hana", replyAdapterID: "tg-main", originChannelID: tgTopic,
        ))
        #expect(await router.activeChannels(forAdapterID: "ob-main") == [obDM])

        // Rebinding the same (onebot, 10001) account to a second character is hard-rejected.
        do {
            _ = try await router.bind(
                adapterID: "ob-duplicate", platform: "onebot", accountID: "10001", characterID: "char-other", now: t0,
            )
            Issue.record("Expected duplicate account binding to another character to fail")
        } catch let err as KithDomainError {
            #expect(err.code == .invalidContractFormat)
        }

        // Removing adapter atomically clears binding and active session state without deleting other adapters.
        let removed = await router.removeAdapter(adapterID: "ob-main")
        #expect(removed.removedBinding == obBinding)
        #expect(removed.clearedChannelCount == 1)
        #expect(await router.binding(forAdapterID: "ob-main") == nil)
        #expect(await router.activeChannels(forAdapterID: "ob-main").isEmpty)
        #expect(await router.bindings(forCharacterID: "char-hana").count == 1)
    }

    @Test
    func `GroupAccessPolicy enforces all 3 hard rules: fail-closed allowlist, trigger gate, and owner purity`() throws {
        let allowedOBGroup = try ChannelEntityID(platform: "onebot", kind: .group, rawID: "888")
        let unallowedGroup = try ChannelEntityID(platform: "onebot", kind: .group, rawID: "999")
        let allowedTGParent = try ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100987654321")
        let tgTopicChild = try ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100987654321#42")

        let config = GroupPolicyConfig(
            allowlistedGroupIDs: [allowedOBGroup, allowedTGParent],
            botMentionAliases: ["10001", "@KithBot"],
            characterCallNames: ["小花", "Hana"],
        )

        // Rule 1: Non-allowlisted group drops silently even if owner explicitly @mentions bot.
        let unallowedMsg = ChannelMessage(
            id: "g1", channelID: unallowedGroup, senderID: "owner-1", senderDisplayName: "Owner",
            isFromOwner: true, text: "@KithBot 小花你好", mentionedIDs: ["10001"],
        )
        let d1 = GroupAccessPolicy.evaluate(
            GroupEvaluationContext(message: unallowedMsg, mentionsSelfExplicitly: true, repliesToSelf: true),
            config: config,
        )
        #expect(d1 == .dropNotAllowlisted)

        // Rule 2: Allowlisted Telegram topic child inherits parent group allowlist; without trigger -> dropped.
        let idleTopicMsg = ChannelMessage(
            id: "g2", channelID: tgTopicChild, senderID: "owner-1", senderDisplayName: "Owner",
            isFromOwner: true, text: "今天天气不错",
        )
        #expect(GroupAccessPolicy
            .evaluate(GroupEvaluationContext(message: idleTopicMsg), config: config) == .dropNotTriggered)

        // Rule 2 triggers: @mention, replyToBot, and character nameCall all allow.
        let mentionMsg = ChannelMessage(
            id: "g3", channelID: tgTopicChild, senderID: "owner-1", senderDisplayName: "Owner",
            isFromOwner: true, text: "看这里", mentionedIDs: ["kithbot"],
        )
        #expect(GroupAccessPolicy.evaluate(GroupEvaluationContext(message: mentionMsg), config: config)
            == .allowGroup(trigger: .mention, canWriteOwnerProfile: true))

        let replyMsg = ChannelMessage(
            id: "g4", channelID: allowedOBGroup, senderID: "owner-1", senderDisplayName: "Owner",
            isFromOwner: true, text: "继续说",
        )
        #expect(GroupAccessPolicy.evaluate(
            GroupEvaluationContext(message: replyMsg, repliesToSelf: true),
            config: config,
        ) == .allowGroup(trigger: .replyToBot, canWriteOwnerProfile: true))

        let callMsg = ChannelMessage(
            id: "g5", channelID: allowedOBGroup, senderID: "stranger-9", senderDisplayName: "Stranger",
            isFromOwner: false, text: "小花帮我查一下",
        )
        // Rule 3: Non-owner trigger strictly sets canWriteOwnerProfile == false.
        #expect(GroupAccessPolicy.evaluate(GroupEvaluationContext(message: callMsg), config: config)
            == .allowGroup(trigger: .nameCall, canWriteOwnerProfile: false))

        // Rule 3: Mixed batch (batchAllFromOwner == false) forces canWriteOwnerProfile == false even for owner message.
        #expect(GroupAccessPolicy.evaluate(
            GroupEvaluationContext(message: mentionMsg, batchAllFromOwner: false),
            config: config,
        ) == .allowGroup(trigger: .mention, canWriteOwnerProfile: false))
    }

    @Test
    func `ChannelHealthAlertMonitor enforces 180s outage threshold, 30m cooldown, recovery notice, and SSRF guard`(
    ) async throws {
        let transport = StubAlertHTTPTransport()
        let webhookURL = try #require(URL(string: "https://api.day.app/kith-health-push"))
        let monitor = ChannelHealthAlertMonitor(
            config: ChannelHealthAlertConfig(
                webhookURL: webhookURL,
                style: .bark,
                allowLoopback: false,
                disconnectThresholdSeconds: 180,
                cooldownSeconds: 1800,
            ),
            httpTransport: transport,
            hostResolver: FixedPublicHostResolver(),
        )

        let t0 = Date(timeIntervalSince1970: 1_767_020_000)
        #expect(await monitor.recordConnectionState(adapterID: "ob-main", state: .disconnected, now: t0) == .none)
        // At +120s (< 180s): still below threshold -> .none.
        let at120 = await monitor.evaluatePendingOutages(now: t0.addingTimeInterval(120))
        #expect(at120 == [.none])
        #expect(await transport.recordedPosts().isEmpty)

        // At +181s (>= 180s): dispatches Bark outage alert.
        let at181 = await monitor.evaluatePendingOutages(now: t0.addingTimeInterval(181))
        #expect(at181 == [.dispatchedOutageAlert(adapterID: "ob-main")])
        let postsAfterOutage = await transport.recordedPosts()
        #expect(postsAfterOutage.count == 1)
        #expect(postsAfterOutage[0].bodyText.contains("\"group\":\"Kith\""))
        #expect(postsAfterOutage[0].bodyText.contains("\"level\":\"timeSensitive\""))
        #expect(postsAfterOutage[0].bodyText.contains("ob-main"))

        // 5 minutes later (+481s, within 1800s cooldown): suppressed with zero extra HTTP posts.
        let at481 = await monitor.evaluatePendingOutages(now: t0.addingTimeInterval(481))
        #expect(at481 == [.suppressedByCooldown])
        #expect(await transport.recordedPosts().count == 1)

        // Reconnect emits exactly one recovery notice; subsequent .connected emits .none.
        let rec1 = await monitor.recordConnectionState(
            adapterID: "ob-main", state: .connected, now: t0.addingTimeInterval(600),
        )
        #expect(rec1 == .dispatchedRecoveryNotice(adapterID: "ob-main"))
        #expect(await transport.recordedPosts().count == 2)
        let rec2 = await monitor.recordConnectionState(
            adapterID: "ob-main", state: .connected, now: t0.addingTimeInterval(610),
        )
        #expect(rec2 == .none)
        #expect(await transport.recordedPosts().count == 2)

        // .wrongAccount dispatches immediately on another adapter.
        let wrongRes = await monitor.recordConnectionState(
            adapterID: "tg-main",
            state: .wrongAccount(expectedAccountID: "999001", actualAccountID: "888888"),
            now: t0.addingTimeInterval(700),
        )
        #expect(wrongRes == .dispatchedWrongAccountAlert(adapterID: "tg-main"))
        #expect(await transport.recordedPosts().count == 3)

        // Private LAN webhook URL is hard-blocked by SSRF guard with zero HTTP requests.
        let lanTransport = StubAlertHTTPTransport()
        let lanURL = try #require(URL(string: "http://192.168.1.10/hook"))
        let lanMonitor = ChannelHealthAlertMonitor(
            config: ChannelHealthAlertConfig(webhookURL: lanURL, style: .genericJSON, allowLoopback: false),
            httpTransport: lanTransport,
        )
        let blocked = await lanMonitor.recordConnectionState(
            adapterID: "ob-lan",
            state: .wrongAccount(expectedAccountID: "1", actualAccountID: "2"),
            now: t0,
        )
        #expect(blocked == .blockedBySSRF)
        #expect(await lanTransport.recordedPosts().isEmpty)
    }
}
