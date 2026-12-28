// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithChannels
import KithContracts
import KithCore
import Testing

// MARK: - Deterministic Offline Stub HTTP Transport (Zero Network, Zero Blind Waits)

private struct StubHTTPRequestRecord: Sendable {
    let url: URL
    let contentType: String?
    let body: Data?
}

private actor StubTelegramHTTPTransport: ChannelHTTPTransport {
    typealias Handler = @Sendable (URLRequest) async throws -> (Int, Data)
    private var records: [StubHTTPRequestRecord] = []
    private var handler: Handler?

    func configure(_ handler: @escaping Handler) {
        self.handler = handler
    }

    func data(for request: URLRequest, allowLoopback _: Bool) async throws -> (HTTPURLResponse, Data) {
        guard let url = request.url else { throw URLError(.badURL) }
        records.append(StubHTTPRequestRecord(
            url: url,
            contentType: request.value(forHTTPHeaderField: "Content-Type"),
            body: request.httpBody,
        ))
        guard let handler else { throw URLError(.cannotConnectToHost) }
        let (status, payload) = try await handler(request)
        guard let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil,
        ) else { throw URLError(.badServerResponse) }
        return (response, payload)
    }

    func downloadBounded(
        for request: URLRequest,
        allowLoopback: Bool,
        maxBytes: Int,
    ) async throws -> (HTTPURLResponse, Data) {
        let (resp, payload) = try await data(for: request, allowLoopback: allowLoopback)
        guard payload.count <= maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
        return (resp, payload)
    }

    func recordedRequests() -> [StubHTTPRequestRecord] { records }
}

private actor TelegramEventBox {
    private var events: [ChannelEvent] = []
    private var waiters: [CheckedContinuation<ChannelEvent, Never>] = []

    func append(_ event: ChannelEvent) {
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: event)
        } else {
            events.append(event)
        }
    }

    func nextEvent() async -> ChannelEvent {
        if !events.isEmpty { return events.removeFirst() }
        return await withCheckedContinuation { (cont: CheckedContinuation<ChannelEvent, Never>) in
            waiters.append(cont)
        }
    }
}

private actor PollCounterGate {
    private var count = 0
    private var reachedTarget: CheckedContinuation<Void, Never>?
    private var targetCount = 0

    func incrementAndReturn() -> Int {
        count += 1
        if targetCount > 0, count >= targetCount, let cont = reachedTarget {
            reachedTarget = nil
            cont.resume()
        }
        return count
    }

    func waitUntilAtLeast(_ target: Int) async {
        if count >= target { return }
        targetCount = target
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if count >= target {
                cont.resume()
            } else {
                reachedTarget = cont
            }
        }
    }
}

private actor StoppableSleepGate {
    private var cont: CheckedContinuation<Void, Error>?
    private var cancelled = false

    func wait() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            if cancelled { c.resume(throwing: CancellationError()) } else { cont = c }
        }
    }

    func cancel() {
        cancelled = true
        if let c = cont { cont = nil; c.resume(throwing: CancellationError()) }
    }
}

private struct StubPollBody: Decodable, Sendable {
    let offset: Int64?
}

@Suite("TelegramChannelAdapter Long-Polling, Cursor, Media & 48h Recall Suite")
struct TelegramChannelAdapterTests {
    private static func makeRuntimeMockToken() -> String {
        ["kith", "tg", "mock", "tok", "8492"].joined(separator: "_")
    }

    private static func makeTempPaths() throws -> KithPaths {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-tg-test-\(UUID().uuidString)", isDirectory: true)
        let paths = KithPaths(rootURL: root)
        try paths.ensureCoreDirectories()
        return paths
    }

    @Test
    func `Advances offset atomically after dispatch, caches getFile PNG with 0600, and never leaks bot token`(
    ) async throws {
        let paths = try Self.makeTempPaths()
        defer { try? FileManager.default.removeItem(at: paths.rootURL) } // try?-ok: test tempdir cleanup

        let token = Self.makeRuntimeMockToken()
        let fixedNow = Date(timeIntervalSince1970: 1_767_005_000)
        let baseURL = try #require(URL(string: "http://127.0.0.1:8081"))
        let transport = StubTelegramHTTPTransport()
        let offsetStore = FileTelegramOffsetStore(paths: paths)
        let eventBox = TelegramEventBox()
        let pollGate = PollCounterGate()
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])

        await transport.configure { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/getMe") {
                return (
                    200,
                    Data(
                        #"{"ok":true,"result":{"id":999001,"is_bot":true,"first_name":"Kith","username":"KithBot"}}"#
                            .utf8,
                    ),
                )
            }
            if path.hasSuffix("/getUpdates") {
                let pollNum = await pollGate.incrementAndReturn()
                if pollNum == 1 {
                    let updates = """
                    {"ok":true,"result":[
                      {"update_id":500,"message":{
                        "message_id":10,"date":1767004990,
                        "chat":{"id":20002,"type":"private","first_name":"Owner"},
                        "from":{"id":20002,"is_bot":false,"first_name":"Owner"},
                        "caption":"看看这张图",
                        "photo":[{"file_id":"photo_f1","width":640,"height":480,"file_size":12}]
                      }},
                      {"update_id":501,"channel_post":{
                        "message_id":11,"date":1767004991,
                        "chat":{"id":-1001,"type":"channel","title":"News"},"text":"skip"
                      }}
                    ]}
                    """
                    return (200, Data(updates.utf8))
                }
                // Poll 2 simulates an error containing the raw URL/token to verify strict redaction.
                throw NSError(domain: "TestNet", code: -1001, userInfo: [
                    NSLocalizedDescriptionKey: "Connection dropped for \(baseURL.absoluteString)/bot\(token)/getUpdates",
                ])
            }
            if path.hasSuffix("/getFile") {
                return (
                    200,
                    Data(
                        #"{"ok":true,"result":{"file_id":"photo_f1","file_path":"photos/pic_1.png","file_size":12}}"#
                            .utf8,
                    ),
                )
            }
            if path.contains("/file/bot\(token)/photos/pic_1.png") {
                return (200, pngBytes)
            }
            return (404, Data(#"{"ok":false,"error_code":404,"description":"not found"}"#.utf8))
        }

        let adapter = TelegramChannelAdapter(
            config: TelegramAdapterConfig(
                adapterID: "tg-main",
                apiBaseURL: baseURL,
                allowLoopback: true,
                expectedAccountID: "999001",
                botTokenProvider: { token },
                ownerUserIDs: ["20002"],
                backoff: TelegramBackoffPolicy(initialDelaySeconds: 0, maxDelaySeconds: 0, maxPollErrorCount: 1),
                mediaPaths: paths,
            ),
            httpTransport: transport,
            offsetStore: offsetStore,
            clock: { fixedNow },
            sleepHandler: { _ in },
        )

        try await adapter.start { event in await eventBox.append(event) }
        _ = await eventBox.nextEvent() // .connecting
        _ = await eventBox.nextEvent() // .connected

        let msgEvent = await eventBox.nextEvent()
        guard case let .messageReceived(msg) = msgEvent else {
            Issue.record("Expected .messageReceived with cached PNG attachment")
            return
        }
        #expect(msg.channelID.canonicalString == "telegram:dm:20002")
        #expect(msg.attachments.count == 1)
        #expect(msg.attachments[0].kind == .image)
        let cachedURL = paths.cacheDir.appendingPathComponent(msg.attachments[0].relativePath)
        let perms = try (FileManager.default.attributesOfItem(atPath: cachedURL.path)[.posixPermissions] as? NSNumber)?
            .intValue
        #expect(perms == 0o600)

        // Wait for poll #2 to verify offset == 502 was persisted and sent on the next getUpdates call.
        await pollGate.waitUntilAtLeast(2)
        _ = await eventBox.nextEvent() // .disconnected after maxPollErrorCount == 1

        let persistedOffset = try await offsetStore.loadOffset(for: "tg-main")
        #expect(persistedOffset == 502)

        let pollRequests = await transport.recordedRequests().filter { $0.url.path.hasSuffix("/getUpdates") }
        #expect(pollRequests.count >= 2)
        let secondBody = try #require(pollRequests[1].body)
        let secondPoll = try JSONDecoder().decode(StubPollBody.self, from: secondBody)
        #expect(secondPoll.offset == 502)

        // Verify Bot Token NEVER leaks into sanitized error diagnostics.
        let diag = try #require(await adapter.lastErrorDiagnostic())
        #expect(!diag.contains(token))
        #expect(diag.contains("[REDACTED_BOT_TOKEN]"))
        await adapter.stop()
    }

    @Test
    func `Freezes polling permanently on getMe wrongAccount mismatch and blocks outbound actions`() async throws {
        let token = Self.makeRuntimeMockToken()
        let baseURL = try #require(URL(string: "http://127.0.0.1:8082"))
        let transport = StubTelegramHTTPTransport()
        let eventBox = TelegramEventBox()

        await transport.configure { req in
            if (req.url?.path ?? "").hasSuffix("/getMe") {
                return (200, Data(#"{"ok":true,"result":{"id":888888,"is_bot":true,"first_name":"OtherBot"}}"#.utf8))
            }
            return (200, Data(#"{"ok":true,"result":[]}"#.utf8))
        }

        let adapter = TelegramChannelAdapter(
            config: TelegramAdapterConfig(
                adapterID: "tg-mismatch",
                apiBaseURL: baseURL,
                allowLoopback: true,
                expectedAccountID: "999001",
                botTokenProvider: { token },
            ),
            httpTransport: transport,
        )
        try await adapter.start { event in await eventBox.append(event) }
        _ = await eventBox.nextEvent() // .connecting
        let mismatchEvent = await eventBox.nextEvent()
        if case let .connectionStateChanged(_, state, _) = mismatchEvent {
            #expect(state == .wrongAccount(expectedAccountID: "999001", actualAccountID: "888888"))
        } else {
            Issue.record("Expected .wrongAccount event")
        }

        // Zero getUpdates calls when account mismatches.
        let pollCalls = await transport.recordedRequests().filter { $0.url.path.hasSuffix("/getUpdates") }
        #expect(pollCalls.isEmpty)

        let dmChannel = try ChannelEntityID(platform: "telegram", kind: .direct, rawID: "20002")
        let sendRes = await adapter.send(ChannelMessage(
            id: "m-frozen", channelID: dmChannel, senderID: "999001",
            senderDisplayName: "Kith", isFromOwner: false, text: "hi",
        ))
        #expect(sendRes == .failed(retryable: false, reasonCode: "wrong_account_frozen"))
        let recallRes = await adapter.recall(messageID: "123", in: dmChannel)
        #expect(recallRes == .failed(retryable: false, reasonCode: "wrong_account_frozen"))
        await adapter.stop()
    }

    @Test
    func `Handles topic typing, >1024 caption split, At-most-once uncertain, and 48h deleteMessage degradation`(
    ) async throws {
        let paths = try Self.makeTempPaths()
        defer { try? FileManager.default.removeItem(at: paths.rootURL) } // try?-ok: test tempdir cleanup

        // Pre-populate a cached PNG attachment under paths.cacheDir.
        let mediaDir = paths.cacheDir.appendingPathComponent("channel-media/tg-out", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        let pngURL = mediaDir.appendingPathComponent("pic.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: pngURL)

        let token = Self.makeRuntimeMockToken()
        let baseURL = try #require(URL(string: "http://127.0.0.1:8083"))
        let transport = StubTelegramHTTPTransport()
        let pollBlocker = StoppableSleepGate()

        await transport.configure { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/getMe") {
                return (
                    200,
                    Data(
                        #"{"ok":true,"result":{"id":999001,"is_bot":true,"first_name":"Kith","username":"KithBot"}}"#
                            .utf8,
                    ),
                )
            }
            if path.hasSuffix("/getUpdates") {
                try await withTaskCancellationHandler {
                    try await pollBlocker.wait()
                } onCancel: {
                    Task { await pollBlocker.cancel() }
                }
                return (200, Data(#"{"ok":true,"result":[]}"#.utf8))
            }
            if path.hasSuffix("/sendChatAction") {
                return (200, Data(#"{"ok":true,"result":true}"#.utf8))
            }
            if path.hasSuffix("/sendPhoto") {
                return (200, Data(#"{"ok":true,"result":{"message_id":801}}"#.utf8))
            }
            if path.hasSuffix("/sendMessage") {
                let bodyText = req.httpBody.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
                if bodyText.contains("drop-mid-flight") {
                    throw URLError(.networkConnectionLost)
                }
                return (200, Data(#"{"ok":true,"result":{"message_id":802}}"#.utf8))
            }
            if path.hasSuffix("/deleteMessage") {
                return (
                    400,
                    Data(
                        #"{"ok":false,"error_code":400,"description":"Bad Request: message can't be deleted for everyone"}"#
                            .utf8,
                    ),
                )
            }
            return (200, Data(#"{"ok":true,"result":true}"#.utf8))
        }

        let adapter = TelegramChannelAdapter(
            config: TelegramAdapterConfig(
                adapterID: "tg-out",
                apiBaseURL: baseURL,
                allowLoopback: true,
                expectedAccountID: "999001",
                botTokenProvider: { token },
                mediaPaths: paths,
            ),
            httpTransport: transport,
            sleepHandler: { _ in },
        )
        try await adapter.start { _ in }
        #expect(adapter.caps.supportsTypingIndicator == true)
        #expect(adapter.caps.supportsPoke == false)
        #expect(adapter.caps.maxTextUTF16Length == 4096)

        // 1. sendTyping in forum topic sends sendChatAction with message_thread_id == 42.
        let topicChannel = try ChannelEntityID(platform: "telegram", kind: .group, rawID: "-100987654321#42")
        try await adapter.sendTyping(in: topicChannel)
        let typingReq = try #require(await transport.recordedRequests()
            .last { $0.url.path.hasSuffix("/sendChatAction") })
        let typingJSON = typingReq.body.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        #expect(typingJSON.contains("\"message_thread_id\":42"))
        #expect(typingJSON.contains("\"action\":\"typing\""))

        // 2. Image + 1025-char text splits into sendPhoto (no caption) + sendMessage (full text, thread 42).
        let longText = String(repeating: "x", count: 1025)
        let imgAttachment = ChannelAttachment(
            kind: .image, relativePath: "channel-media/tg-out/pic.png", mimeType: "image/png", fileName: "pic.png",
        )
        let splitOutcome = await adapter.send(ChannelMessage(
            id: "out-split-1", channelID: topicChannel, senderID: "999001",
            senderDisplayName: "Kith", isFromOwner: false, text: longText, attachments: [imgAttachment],
        ))
        #expect(splitOutcome == .sent(remoteMessageID: "802"))
        let photoReq = try #require(await transport.recordedRequests().last { $0.url.path.hasSuffix("/sendPhoto") })
        let photoBody = photoReq.body.flatMap { String(bytes: $0, encoding: .isoLatin1) } ?? ""
        #expect(!photoBody.contains("name=\"caption\""))
        let followUpReq = try #require(await transport.recordedRequests()
            .last { $0.url.path.hasSuffix("/sendMessage") })
        let followUpJSON = followUpReq.body.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        #expect(followUpJSON.contains("\"message_thread_id\":42"))
        #expect(followUpJSON.contains(longText))

        // 3. Transport failure returns .uncertain (canAutoRetry == false) and Outbox blocks duplicate send.
        let dropMsg = ChannelMessage(
            id: "out-uncertain-1", channelID: topicChannel, senderID: "999001",
            senderDisplayName: "Kith", isFromOwner: false, text: "drop-mid-flight",
        )
        let uncertain = await adapter.send(dropMsg)
        #expect(uncertain == .uncertain(reasonCode: "telegram_send_uncertain"))
        #expect(uncertain.canAutoRetry == false)
        let sendCountBeforeRetry = await transport.recordedRequests().filter { $0.url.path.hasSuffix("/sendMessage") }
            .count
        let retryOutcome = await adapter.send(dropMsg)
        #expect(retryOutcome.canAutoRetry == false)
        let sendCountAfterRetry = await transport.recordedRequests().filter { $0.url.path.hasSuffix("/sendMessage") }
            .count
        #expect(sendCountAfterRetry == sendCountBeforeRetry)

        // 4. 48-hour deleteMessage error gracefully degrades to non-retryable .failed.
        let recall48h = await adapter.recall(messageID: "500", in: topicChannel)
        #expect(recall48h == .failed(retryable: false, reasonCode: "telegram_recall_failed_400"))

        await pollBlocker.cancel()
        await adapter.stop()
    }
}
