// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithChannels
import KithContracts
import KithCore
import Testing

private struct StubDNSResolver: HostResolver {
    let mapping: [String: [String]]

    func resolveIPAddresses(host: String) async throws -> [String] {
        mapping[host.lowercased()] ?? []
    }
}

@Suite("KithChannels Base Transport, Deduplicator & Reconnect Backlog Suite")
struct ChannelBasePipelineTests {
    private let baseNow = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeMessage(id: String, timestamp: Date) throws -> ChannelMessage {
        let channelID = try ChannelEntityID(platform: "telegram", kind: .direct, rawID: "owner-1")
        return ChannelMessage(
            id: id,
            channelID: channelID,
            senderID: "owner-1",
            senderDisplayName: "Owner",
            isFromOwner: true,
            text: "msg-\(id)",
            timestamp: timestamp,
        )
    }

    // MARK: - 1. InboundEventDeduplicator Bounded LRU & Dual-Key TTL

    @Test
    func `InboundEventDeduplicator enforces dual-key dedup, TTL expiry, and bounded LRU eviction`() async {
        let dedup = InboundEventDeduplicator(capacity: 3, ttlSeconds: 60)

        // First insert is unique; duplicate platformMessageID is rejected.
        #expect(await dedup
            .checkAndRecord(adapterID: "tg-1", platformMessageID: "m1", eventID: "e1", now: baseNow) == .unique)
        #expect(await dedup
            .checkAndRecord(adapterID: "tg-1", platformMessageID: "m1", eventID: nil, now: baseNow) == .duplicate)

        // Different platformMessageID carrying the same eventID still hits dual-key dedup.
        #expect(await dedup
            .checkAndRecord(adapterID: "tg-1", platformMessageID: "m1-alt", eventID: "e1", now: baseNow) == .duplicate)

        // Advance virtual clock beyond TTL (61s) -> expired key becomes unique again.
        let afterTTL = baseNow.addingTimeInterval(61)
        #expect(await dedup
            .checkAndRecord(adapterID: "tg-1", platformMessageID: "m1", eventID: nil, now: afterTTL) == .unique)

        // Bounded LRU capacity == 3: insert a, b, c; touch a (refreshing LRU); insert d -> b is evicted, not a.
        let smallLRU = InboundEventDeduplicator(capacity: 3, ttlSeconds: 3600)
        #expect(await smallLRU.checkAndRecord(adapterID: "ob", platformMessageID: "a", now: baseNow) == .unique)
        #expect(await smallLRU.checkAndRecord(adapterID: "ob", platformMessageID: "b", now: baseNow) == .unique)
        #expect(await smallLRU.checkAndRecord(adapterID: "ob", platformMessageID: "c", now: baseNow) == .unique)
        #expect(await smallLRU
            .checkAndRecord(adapterID: "ob", platformMessageID: "a", now: baseNow) == .duplicate) // refreshes 'a'
        #expect(await smallLRU
            .checkAndRecord(adapterID: "ob", platformMessageID: "d", now: baseNow) == .unique) // evicts 'b'
        #expect(await smallLRU.trackedKeyCount() <= 3)

        // 'a' and 'c' remain cached; 'b' was evicted so it is treated as unique again.
        #expect(await smallLRU.checkAndRecord(adapterID: "ob", platformMessageID: "a", now: baseNow) == .duplicate)
        #expect(await smallLRU.checkAndRecord(adapterID: "ob", platformMessageID: "b", now: baseNow) == .unique)
        #expect(await smallLRU.trackedKeyCount() <= 3)
    }

    // MARK: - 2. ReconnectBacklogGuard Stale Filtering, Burst Cap & Original Timestamp Preservation

    @Test
    func `ReconnectBacklogGuard drops stale >5min backlog, caps 10-msg reconnect burst, and preserves original timestamp`(
    ) async throws {
        let guardActor = ReconnectBacklogGuard(config: ReconnectBacklogConfig(
            staleAgeThresholdSeconds: 300,
            maxBurstMessagesPerReconnect: 10,
            reconnectBurstWindowSeconds: 30,
        ))
        let adapterID = "onebot-main"
        await guardActor.markReconnected(adapterID: adapterID, at: baseNow)

        // Stale message (> 300s old, 301s) -> dropped while preserving exact original timestamp.
        let staleTS = baseNow.addingTimeInterval(-301)
        let staleMsg = try makeMessage(id: "stale-1", timestamp: staleTS)
        let staleDecision = await guardActor.evaluate(adapterID: adapterID, message: staleMsg, now: baseNow)
        if case let .dropStaleBacklog(origTS, age) = staleDecision {
            #expect(origTS == staleTS)
            #expect(age == 301)
        } else {
            Issue.record("Expected dropStaleBacklog, got \(staleDecision)")
        }

        // 12 fresh messages during 30s reconnect burst window -> first 10 accept, #11 & #12 drop.
        for idx in 1 ... 12 {
            let msgTS = baseNow.addingTimeInterval(Double(-20 + idx))
            let msg = try makeMessage(id: "burst-\(idx)", timestamp: msgTS)
            let decision = await guardActor.evaluate(
                adapterID: adapterID,
                message: msg,
                now: baseNow.addingTimeInterval(5),
            )
            if idx <= 10 {
                #expect(decision == .accept(originalTimestamp: msgTS))
            } else {
                #expect(decision == .dropBurstCapExceeded(originalTimestamp: msgTS, burstCount: 10))
            }
        }

        // After burst window elapses (+31s), fresh messages resume normal acceptance.
        let postWindowNow = baseNow.addingTimeInterval(31)
        let freshMsg = try makeMessage(id: "post-1", timestamp: postWindowNow.addingTimeInterval(-1))
        let postDecision = await guardActor.evaluate(adapterID: adapterID, message: freshMsg, now: postWindowNow)
        #expect(postDecision == .accept(originalTimestamp: freshMsg.timestamp))
    }

    // MARK: - 3. ConnectionGenerationGuard & ChannelEndpointValidator SSRF Rules

    @Test
    func `ConnectionGenerationGuard tracks generations and sleep jumps while ChannelEndpointValidator enforces SSRF`(
    ) async throws {
        var genGuard = ConnectionGenerationGuard()
        let g1 = genGuard.beginNewGeneration()
        #expect(genGuard.isCurrent(g1) == true)
        let g2 = genGuard.beginNewGeneration()
        #expect(genGuard.isCurrent(g1) == false)
        #expect(genGuard.isCurrent(g2) == true)

        // macOS sleep/wake jump: wall clock jumps +600s while monotonic elapsed is only +1s -> true.
        #expect(ConnectionGenerationGuard.detectSleepWakeJump(
            previousWall: baseNow, currentWall: baseNow.addingTimeInterval(600), monotonicElapsed: 1.0,
        ) == true)
        // Normal progression: wall +5s, monotonic +5s -> false.
        #expect(ConnectionGenerationGuard.detectSleepWakeJump(
            previousWall: baseNow, currentWall: baseNow.addingTimeInterval(5), monotonicElapsed: 5.0,
        ) == false)

        let resolver = StubDNSResolver(mapping: ["api.telegram.org": ["149.154.167.220"]])

        // allowLoopback == true permits local loopback WS (OneBot) and public hosts, but blocks LAN 192.168.x.x.
        let localWS = try #require(URL(string: "ws://127.0.0.1:3001"))
        try await ChannelEndpointValidator.validate(localWS, allowLoopback: true, resolver: resolver)

        let lanWS = try #require(URL(string: "ws://192.168.1.50:3001"))
        do {
            try await ChannelEndpointValidator.validate(lanWS, allowLoopback: true, resolver: resolver)
            Issue.record("Expected LAN IP 192.168.1.50 to be blocked even with allowLoopback == true.")
        } catch let err as KithDomainError {
            #expect(err.code == .securitySSRFBlocked)
        }

        // allowLoopback == false blocks loopback 127.0.0.1 while allowing verified public Telegram API.
        let localHTTP = try #require(URL(string: "http://127.0.0.1:3001"))
        do {
            try await ChannelEndpointValidator.validate(localHTTP, allowLoopback: false, resolver: resolver)
            Issue.record("Expected loopback HTTP to be blocked when allowLoopback == false.")
        } catch let err as KithDomainError {
            #expect(err.code == .securitySSRFBlocked)
        }

        let telegramURL = try #require(URL(string: "https://api.telegram.org/bot123/getUpdates"))
        try await ChannelEndpointValidator.validate(telegramURL, allowLoopback: false, resolver: resolver)
    }
}
