// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithChannels
import KithContracts
import KithCore
import Testing

// MARK: - Deterministic In-Memory Stub WebSocket Transport (Zero Network, Zero Blind Waits)

private actor StubOneBotWebSocketSession: ChannelWebSocketSession {
    private var sentFrames: [ChannelWebSocketFrame] = []
    private var closeCodes: [Int] = []
    private var pingCount = 0
    private var onSend: (@Sendable (String, StubOneBotWebSocketSession) async -> Void)?
    private var continuation: AsyncThrowingStream<ChannelWebSocketFrame, Error>.Continuation?
    private var buffered: [ChannelWebSocketFrame] = []
    private var finished = false

    func configureOnSend(_ handler: @escaping @Sendable (String, StubOneBotWebSocketSession) async -> Void) {
        onSend = handler
    }

    func send(_ frame: ChannelWebSocketFrame) async throws {
        guard !finished else { throw URLError(.networkConnectionLost) }
        sentFrames.append(frame)
        if case let .text(text) = frame, let handler = onSend {
            await handler(text, self)
        }
    }

    nonisolated func receiveStream() -> AsyncThrowingStream<ChannelWebSocketFrame, Error> {
        AsyncThrowingStream { cont in
            Task { await self.attachStreamContinuation(cont) }
        }
    }

    func sendPing() async throws {
        pingCount += 1
    }

    func close(code: Int, reason _: String?) async {
        closeCodes.append(code)
        finished = true
        continuation?.finish()
        continuation = nil
    }

    func pushText(_ json: String) {
        guard !finished else { return }
        let frame = ChannelWebSocketFrame.text(json)
        if let cont = continuation {
            cont.yield(frame)
        } else {
            buffered.append(frame)
        }
    }

    func disconnectAbruptly() {
        finished = true
        continuation?.finish(throwing: URLError(.networkConnectionLost))
        continuation = nil
    }

    func recordedSentTexts() -> [String] {
        sentFrames.compactMap { frame in
            if case let .text(text) = frame { return text }
            return nil
        }
    }

    func recordedCloseCodes() -> [Int] { closeCodes }

    private func attachStreamContinuation(_ cont: AsyncThrowingStream<ChannelWebSocketFrame, Error>.Continuation) {
        if finished {
            cont.finish()
            return
        }
        continuation = cont
        for frame in buffered {
            cont.yield(frame)
        }
        buffered.removeAll()
    }
}

private actor StubOneBotWebSocketTransport: ChannelWebSocketTransport {
    private var requests: [URLRequest] = []
    private var sessions: [StubOneBotWebSocketSession] = []
    private var onSessionCreated: (@Sendable (StubOneBotWebSocketSession) async -> Void)?

    func configureOnSessionCreated(_ handler: @escaping @Sendable (StubOneBotWebSocketSession) async -> Void) {
        onSessionCreated = handler
    }

    func connect(request: URLRequest, allowLoopback _: Bool) async throws -> any ChannelWebSocketSession {
        requests.append(request)
        let session = StubOneBotWebSocketSession()
        sessions.append(session)
        if let hook = onSessionCreated {
            await hook(session)
        }
        return session
    }

    func connectCount() -> Int { requests.count }
    func lastRequest() -> URLRequest? { requests.last }
    func latestSession() -> StubOneBotWebSocketSession? { sessions.last }
}

private actor DeterministicEventBox {
    private var events: [ChannelEvent] = []
    private var waiters: [CheckedContinuation<ChannelEvent, Never>] = []

    func append(_ event: ChannelEvent) {
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.resume(returning: event)
        } else {
            events.append(event)
        }
    }

    func nextEvent() async -> ChannelEvent {
        if !events.isEmpty {
            return events.removeFirst()
        }
        return await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }
}

private struct StubOutboundEnvelope: Decodable, Sendable {
    let action: String
    let echo: String
}

private actor CancellableWaiter {
    private var continuation: CheckedContinuation<Void, Error>?
    private var cancelled = false

    func wait() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            if cancelled {
                cont.resume(throwing: CancellationError())
            } else {
                continuation = cont
            }
        }
    }

    func cancel() {
        cancelled = true
        if let cont = continuation {
            continuation = nil
            cont.resume(throwing: CancellationError())
        }
    }
}

private func deterministicSleep(_ seconds: TimeInterval) async throws {
    guard seconds > 0 else { return }
    let waiter = CancellableWaiter()
    try await withTaskCancellationHandler {
        try await waiter.wait()
    } onCancel: {
        Task { await waiter.cancel() }
    }
}

@Suite("OneBotChannelAdapter Lifecycle, Auth, WrongAccount & Degradation Suite")
struct OneBotChannelAdapterTests {
    @Test
    func `Enforces Bearer-only auth header, blocks query tokens, allows loopback, and blocks LAN SSRF`() async throws {
        let transport = StubOneBotWebSocketTransport()
        let runtimeToken = ["kith", "onebot", "auth", "9876"].joined(separator: "-")

        // 1. Loopback ws://127.0.0.1:3001 allowed with Authorization: Bearer header and zero query token.
        let okURL = try #require(URL(string: "ws://127.0.0.1:3001/onebot"))
        let adapter = OneBotChannelAdapter(
            config: OneBotAdapterConfig(
                adapterID: "ob-main",
                mode: .forward(endpointURL: okURL, allowLoopback: true),
                expectedAccountID: "10001",
                accessTokenProvider: { runtimeToken },
                backoff: OneBotBackoffPolicy(initialDelaySeconds: 0, maxDelaySeconds: 0, maxReconnectAttempts: 0),
            ),
            wsTransport: transport,
            sleepHandler: deterministicSleep,
        )
        try await adapter.start { _ in }
        let req = try #require(await transport.lastRequest())
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer \(runtimeToken)")
        #expect(req.url?.query == nil)
        #expect(adapter.caps.supportsQuote && adapter.caps.supportsRecall && adapter.caps.supportsPoke)
        #expect(adapter.caps.maxTextUTF16Length == 4500)
        try await adapter.sendTyping(in: ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002"))
        await adapter.stop()

        // 2. Query ?access_token=... strictly rejected with .invalidContractFormat.
        let queryTokenURL = try #require(URL(string: "ws://127.0.0.1:3001/?access_token=bad"))
        let queryAdapter = OneBotChannelAdapter(
            config: OneBotAdapterConfig(
                adapterID: "ob-query",
                mode: .forward(endpointURL: queryTokenURL, allowLoopback: true),
                expectedAccountID: "10001",
            ),
            wsTransport: transport,
        )
        do {
            try await queryAdapter.start { _ in }
            Issue.record("Expected query token URL to be rejected")
        } catch let err as KithDomainError {
            #expect(err.code == .invalidContractFormat)
        }

        // 3. Private LAN ws://192.168.1.50:3001 strictly rejected by SSRF guard.
        let lanURL = try #require(URL(string: "ws://192.168.1.50:3001"))
        let lanAdapter = OneBotChannelAdapter(
            config: OneBotAdapterConfig(
                adapterID: "ob-lan",
                mode: .forward(endpointURL: lanURL, allowLoopback: true),
                expectedAccountID: "10001",
            ),
            wsTransport: transport,
        )
        do {
            try await lanAdapter.start { _ in }
            Issue.record("Expected LAN endpoint to be blocked by SSRF guard")
        } catch let err as KithDomainError {
            #expect(err.code == .securitySSRFBlocked)
        }
    }

    @Test
    func `Freezes reconnect permanently on wrongAccount mismatch and blocks outbound send/recall`() async throws {
        let transport = StubOneBotWebSocketTransport()
        let eventBox = DeterministicEventBox()
        let okURL = try #require(URL(string: "ws://127.0.0.1:3001"))

        let adapter = OneBotChannelAdapter(
            config: OneBotAdapterConfig(
                adapterID: "ob-guard",
                mode: .forward(endpointURL: okURL, allowLoopback: true),
                expectedAccountID: "10001",
                backoff: OneBotBackoffPolicy(initialDelaySeconds: 0, maxDelaySeconds: 0, maxReconnectAttempts: 5),
            ),
            wsTransport: transport,
            sleepHandler: deterministicSleep,
        )
        try await adapter.start { event in await eventBox.append(event) }

        // Drain .connecting and .connected events.
        _ = await eventBox.nextEvent()
        _ = await eventBox.nextEvent()

        let session = try #require(await transport.latestSession())
        await session
            .pushText(#"{"post_type":"meta_event","meta_event_type":"heartbeat","self_id":99999,"time":1767000000}"#)

        let mismatchEvent = await eventBox.nextEvent()
        if case let .connectionStateChanged(adapterID, state, _) = mismatchEvent {
            #expect(adapterID == "ob-guard")
            #expect(state == .wrongAccount(expectedAccountID: "10001", actualAccountID: "99999"))
        } else {
            Issue.record("Expected .wrongAccount connection state event")
        }

        let closeCodes = await session.recordedCloseCodes()
        #expect(closeCodes.contains(4001))
        let totalConnects = await transport.connectCount()
        #expect(totalConnects == 1)

        let dmChannel = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002")
        let sendOutcome = await adapter.send(ChannelMessage(
            id: "msg-blocked-1", channelID: dmChannel, senderID: "10001",
            senderDisplayName: "Kith", isFromOwner: false, text: "hello",
        ))
        #expect(sendOutcome == .failed(retryable: false, reasonCode: "wrong_account_frozen"))
        let recallOutcome = await adapter.recall(messageID: "555", in: dmChannel)
        #expect(recallOutcome == .failed(retryable: false, reasonCode: "wrong_account_frozen"))
        await adapter.stop()
    }

    @Test
    func `Handles get_forward_msg enrichment, At-most-once uncertain disconnect, and negative-ID delete_msg degradation`(
    ) async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_767_001_000)
        let transport = StubOneBotWebSocketTransport()
        let eventBox = DeterministicEventBox()
        let okURL = try #require(URL(string: "ws://127.0.0.1:3001"))

        await transport.configureOnSessionCreated { session in
            await session.configureOnSend { text, sess in
                let envelope: StubOutboundEnvelope
                do {
                    envelope = try JSONDecoder().decode(StubOutboundEnvelope.self, from: Data(text.utf8))
                } catch {
                    return
                }
                let action = envelope.action
                let echo = envelope.echo

                if action == "get_forward_msg" {
                    let reply = """
                    {"status":"ok","retcode":0,"echo":"\(echo)","data":{"messages":[
                      {"type":"node","data":{"nickname":"Alice","content":"转发内容第一条"}}
                    ]}}
                    """
                    await sess.pushText(reply)
                } else if action == "send_private_msg" {
                    if text.contains("trigger-disconnect") {
                        await sess.disconnectAbruptly()
                    } else {
                        await sess
                            .pushText(#"{"status":"ok","retcode":0,"echo":"\#(echo)","data":{"message_id":9001}}"#)
                    }
                } else if action == "delete_msg" {
                    if text.contains("-2147483001") {
                        await sess
                            .pushText(#"{"status":"failed","retcode":100,"echo":"\#(echo)","wording":"no_permission"}"#)
                    } else {
                        await sess.pushText(#"{"status":"ok","retcode":0,"echo":"\#(echo)","data":null}"#)
                    }
                }
            }
        }

        let adapter = OneBotChannelAdapter(
            config: OneBotAdapterConfig(
                adapterID: "ob-full",
                mode: .forward(endpointURL: okURL, allowLoopback: true),
                expectedAccountID: "10001",
                ownerUserIDs: ["20002"],
                backoff: OneBotBackoffPolicy(initialDelaySeconds: 0, maxDelaySeconds: 0, maxReconnectAttempts: 0),
            ),
            wsTransport: transport,
            clock: { fixedNow },
            sleepHandler: deterministicSleep,
        )
        try await adapter.start { event in await eventBox.append(event) }
        _ = await eventBox.nextEvent() // .connecting
        _ = await eventBox.nextEvent() // .connected

        // 1. Shape-1 forward message triggers get_forward_msg and emits enriched ChannelMessage.
        let session = try #require(await transport.latestSession())
        let inboundFwd = """
        {"post_type":"message","message_type":"private","self_id":10001,"user_id":20002,"message_id":701,
         "time":1767000990,"sender":{"nickname":"Owner"},"message":[{"type":"forward","data":{"id":"fwd-99"}}]}
        """
        await session.pushText(inboundFwd)
        let received = await eventBox.nextEvent()
        guard case let .messageReceived(msg) = received else {
            Issue.record("Expected enriched .messageReceived event")
            return
        }
        #expect(msg.text.contains("Alice"))
        #expect(msg.text.contains("转发内容第一条"))
        #expect(msg.timestamp == Date(timeIntervalSince1970: 1_767_000_990))

        // 2. Outbound send succeeds -> .sent; recall succeeds -> .sent; negative ID recall degrades cleanly.
        let dmChannel = try ChannelEntityID(platform: "onebot", kind: .direct, rawID: "20002")
        let okSend = await adapter.send(ChannelMessage(
            id: "out-ok-1", channelID: dmChannel, senderID: "10001",
            senderDisplayName: "Kith", isFromOwner: false, text: "早安",
        ))
        #expect(okSend == .sent(remoteMessageID: "9001"))

        let okRecall = await adapter.recall(messageID: "9001", in: dmChannel)
        #expect(okRecall == .sent(remoteMessageID: "9001"))

        let negRecall = await adapter.recall(messageID: "-2147483001", in: dmChannel)
        #expect(negRecall == .failed(retryable: false, reasonCode: "onebot_recall_failed_100"))
        let sentTextsBeforeDrop = await session.recordedSentTexts()
        let hasNegativeIntID = sentTextsBeforeDrop.contains { $0.contains(#""message_id":-2147483001"#) }
        #expect(hasNegativeIntID)

        // 3. Mid-flight disconnect returns .uncertain (canAutoRetry == false) and blocks duplicate Outbox retry.
        let dropMsg = ChannelMessage(
            id: "out-drop-1", channelID: dmChannel, senderID: "10001",
            senderDisplayName: "Kith", isFromOwner: false, text: "trigger-disconnect",
        )
        let uncertainOutcome = await adapter.send(dropMsg)
        #expect(uncertainOutcome == .uncertain(reasonCode: "onebot_send_uncertain"))
        #expect(uncertainOutcome.canAutoRetry == false)

        let sentCountAfterDrop = await session.recordedSentTexts().count
        let secondAttempt = await adapter.send(dropMsg)
        #expect(secondAttempt.canAutoRetry == false)
        let sentCountAfterDuplicate = await session.recordedSentTexts().count
        #expect(sentCountAfterDuplicate == sentCountAfterDrop)

        await adapter.stop()
    }
}
