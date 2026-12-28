// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreFoundation
import CryptoKit
import Foundation
import KithChannels
import KithContracts
import KithCore
import Testing

private actor StubMediaHTTPTransport: ChannelHTTPTransport {
    private let responses: [URL: (statusCode: Int, data: Data)]

    init(responses: [URL: (statusCode: Int, data: Data)]) {
        self.responses = responses
    }

    func data(for request: URLRequest, allowLoopback: Bool) async throws -> (HTTPURLResponse, Data) {
        try await downloadBounded(for: request, allowLoopback: allowLoopback, maxBytes: Int.max)
    }

    func downloadBounded(
        for request: URLRequest, allowLoopback _: Bool, maxBytes: Int,
    ) async throws -> (HTTPURLResponse, Data) {
        guard let url = request.url, let entry = responses[url],
              let http = HTTPURLResponse(
                  url: url,
                  statusCode: entry.statusCode,
                  httpVersion: "HTTP/1.1",
                  headerFields: nil,
              )
        else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "channel.error.not_found",
                diagnosticDetail: "Stub miss",
            )
        }
        guard entry.data.count <= maxBytes else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "channel.error.too_large",
                diagnosticDetail: "Exceeds \(maxBytes)",
            )
        }
        return (http, entry.data)
    }
}

private actor SendCallCounter {
    private(set) var count = 0
    func increment() -> Int { count += 1; return count }
}

@Suite("ChannelMediaNormalizer, ForwardMessageFlattener & ChannelOutboxCoordinator Suite")
struct MediaForwardOutboxTests {
    private func makeSandbox() throws -> (root: URL, paths: KithPaths) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-ch-media-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: root)
        try paths.ensureCoreDirectories()
        return (root, paths)
    }

    private func cleanup(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) } catch { _ = error }
    }

    // MARK: - 1. ChannelMediaNormalizer Safe Caching, Anti-Spoofing & UTF-8/GB18030 Text Reader

    @Test
    func `ChannelMediaNormalizer caches valid PNG with 0600, blocks spoofed/oversized/Mach-O, and reads UTF-8 and GB18030`(
    ) async throws {
        let (root, paths) = try makeSandbox()
        defer { cleanup(root) }

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let spoofHTML = Data("<!DOCTYPE html><html><script>alert(1)</script></html>".utf8)
        let machOBytes = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        let bigPNG = pngBytes + Data(repeating: 0xAA, count: 256)

        let pngURL = try #require(URL(string: "https://cdn.example.com/photo.png"))
        let htmlURL = try #require(URL(string: "https://cdn.example.com/fake.png"))
        let machoURL = try #require(URL(string: "https://cdn.example.com/evil.bin"))
        let bigURL = try #require(URL(string: "https://cdn.example.com/big.png"))

        let transport = StubMediaHTTPTransport(responses: [
            pngURL: (200, pngBytes),
            htmlURL: (200, spoofHTML),
            machoURL: (200, machOBytes),
            bigURL: (200, bigPNG),
        ])
        let limits = ChannelMediaLimits(
            maxImageOrVoiceBytes: 128,
            maxVideoOrFileBytes: 512,
            maxTextAttachmentBytes: 1024,
        )

        let cached = try await ChannelMediaNormalizer.downloadAndCache(
            from: pngURL, adapterID: "telegram-main", kind: .image,
            suggestedFileName: "photo.png", allowLoopback: false,
            transport: transport, paths: paths, limits: limits,
        )
        let expectedHash = SHA256.hash(data: pngBytes).map { String(format: "%02x", $0) }.joined()
        #expect(cached.sha256Hex == expectedHash)
        #expect(cached.attachment.relativePath.hasPrefix("channel-media/telegram-main/"))
        #expect(cached.attachment.relativePath.hasSuffix(".png"))
        #expect(FileManager.default.fileExists(atPath: cached.fileURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: cached.fileURL.path)
        let perms = try #require(attrs[.posixPermissions] as? Int)
        #expect((perms & 0o777) == 0o600)

        // Spoofed HTML, Mach-O executable, and oversized PNG must all be hard-rejected.
        for badURL in [htmlURL, machoURL, bigURL] {
            do {
                _ = try await ChannelMediaNormalizer.downloadAndCache(
                    from: badURL, adapterID: "telegram-main", kind: .image,
                    allowLoopback: false, transport: transport, paths: paths, limits: limits,
                )
                Issue.record("Expected malicious/oversized payload to be rejected: \(badURL)")
            } catch let err as KithDomainError {
                #expect(err.code == .invalidContractFormat)
            }
        }

        // Safe text attachment reader: UTF-8, real GB18030 Chinese, and NUL-byte binary rejection.
        let txtDir = paths.cacheDir.appendingPathComponent("channel-media/txt-test", isDirectory: true)
        try FileManager.default.createDirectory(at: txtDir, withIntermediateDirectories: true)

        let utf8URL = txtDir.appendingPathComponent("note.txt")
        try Data("你好，小栖！".utf8).write(to: utf8URL)
        let utf8Read = try ChannelMediaNormalizer.readSafeTextAttachment(
            relativePath: "channel-media/txt-test/note.txt",
            in: paths,
        )
        #expect(utf8Read.hasPrefix("[BEGIN UNTRUSTED ATTACHMENT]\n"))
        #expect(utf8Read.contains("你好，小栖！"))
        #expect(utf8Read.hasSuffix("\n[END UNTRUSTED ATTACHMENT]"))

        let gbEnc = String
            .Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(
                CFStringEncodings
                    .GB_18030_2000.rawValue,
            )))
        let gbData = try #require("中文编码测试".data(using: gbEnc))
        try gbData.write(to: txtDir.appendingPathComponent("gb.txt"))
        let gbRead = try ChannelMediaNormalizer.readSafeTextAttachment(
            relativePath: "channel-media/txt-test/gb.txt",
            in: paths,
        )
        #expect(gbRead.contains("中文编码测试"))

        try Data([0x48, 0x69, 0x00, 0x21]).write(to: txtDir.appendingPathComponent("bin.txt"))
        do {
            _ = try ChannelMediaNormalizer.readSafeTextAttachment(
                relativePath: "channel-media/txt-test/bin.txt",
                in: paths,
            )
            Issue.record("Expected NUL binary text attachment to be rejected.")
        } catch let err as KithDomainError {
            #expect(err.code == .invalidContractFormat)
        }
    }

    // MARK: - 2. ForwardMessageFlattener Bounded Depth & Node Caps

    @Test
    func `ForwardMessageFlattener caps nesting at depth 4 and total nodes at 50 without overflow`() {
        // Depth-6 nested chain: L1 -> L2 -> L3 -> L4 -> L5 -> L6.
        let d6 = ForwardMessageNode(senderDisplayName: "U6", text: "depth 6")
        let d5 = ForwardMessageNode(senderDisplayName: "U5", text: "depth 5", nestedNodes: [d6])
        let d4 = ForwardMessageNode(senderDisplayName: "U4", text: "depth 4", nestedNodes: [d5])
        let d3 = ForwardMessageNode(senderDisplayName: "U3", text: "depth 3", nestedNodes: [d4])
        let d2 = ForwardMessageNode(senderDisplayName: "U2", text: "depth 2", nestedNodes: [d3])
        let d1 = ForwardMessageNode(senderDisplayName: "U1", text: "depth 1", nestedNodes: [d2])

        let deepRes = ForwardMessageFlattener.flatten([d1], maxDepth: 4, maxNodes: 50)
        #expect(deepRes.maxDepthReached == 4)
        #expect(deepRes.includedNodeCount == 4)
        #expect(deepRes.wasTruncated == true)
        #expect(deepRes.renderedText.contains("depth 4") && !deepRes.renderedText.contains("depth 5"))

        // 80 flat nodes -> truncated cleanly at 50.
        let flatNodes = (1 ... 80).map { ForwardMessageNode(senderDisplayName: "Friend\($0)", text: "msg-\($0)") }
        let wideRes = ForwardMessageFlattener.flatten(flatNodes, maxDepth: 4, maxNodes: 50)
        #expect(wideRes.includedNodeCount == 50)
        #expect(wideRes.wasTruncated == true)
        #expect(wideRes.renderedText.contains("msg-50") && !wideRes.renderedText.contains("msg-51"))
    }

    // MARK: - 3. ChannelOutboxCoordinator At-Most-Once & Uncertain Non-Retryability

    @Test
    func `ChannelOutboxCoordinator enforces at-most-once idempotency, blocks uncertain retries, and allows retryable failures`(
    ) async throws {
        let outbox = ChannelOutboxCoordinator()
        let channelID = try ChannelEntityID(platform: "telegram", kind: .direct, rawID: "owner-1")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. Sent idempotency: second call returns cached .sent without invoking send closure again.
        let sentCounter = SendCallCounter()
        let firstSent = await outbox.dispatch(idempotencyKey: "k-sent", channelID: channelID, now: now) {
            _ = await sentCounter.increment()
            return .sent(remoteMessageID: "msg-99")
        }
        let secondSent = await outbox.dispatch(idempotencyKey: "k-sent", channelID: channelID, now: now) {
            _ = await sentCounter.increment()
            return .sent(remoteMessageID: "msg-should-not-run")
        }
        #expect(firstSent == .sent(remoteMessageID: "msg-99"))
        #expect(secondSent == .sent(remoteMessageID: "msg-99"))
        #expect(await sentCounter.count == 1)

        // 2. Thrown timeout -> .uncertain (canAutoRetry == false), second dispatch NEVER re-invokes send.
        let timeoutCounter = SendCallCounter()
        let firstTimeout = await outbox.dispatch(idempotencyKey: "k-timeout", channelID: channelID, now: now) {
            _ = await timeoutCounter.increment()
            throw URLError(.timedOut)
        }
        #expect(firstTimeout.canAutoRetry == false)
        if case .uncertain = firstTimeout {} else { Issue.record("Expected .uncertain on timeout") }

        let secondTimeout = await outbox.dispatch(idempotencyKey: "k-timeout", channelID: channelID, now: now) {
            _ = await timeoutCounter.increment()
            return .sent(remoteMessageID: "duplicate-bug")
        }
        if case .uncertain = secondTimeout {} else { Issue.record("Expected .uncertain replay guard") }
        #expect(await timeoutCounter.count == 1)

        // 3. Retryable failure allows explicit retry -> succeeds; non-retryable failure blocks retry.
        let retryCounter = SendCallCounter()
        let r1 = await outbox.dispatch(idempotencyKey: "k-retry", channelID: channelID, now: now) {
            let n = await retryCounter.increment()
            return n == 1 ? .failed(retryable: true, reasonCode: "rate_limit") : .sent(remoteMessageID: "msg-100")
        }
        #expect(r1 == .failed(retryable: true, reasonCode: "rate_limit"))
        let r2 = await outbox.dispatch(idempotencyKey: "k-retry", channelID: channelID, now: now) {
            _ = await retryCounter.increment()
            return .sent(remoteMessageID: "msg-100")
        }
        #expect(r2 == .sent(remoteMessageID: "msg-100"))
        #expect(await retryCounter.count == 2)

        let hardFailCounter = SendCallCounter()
        _ = await outbox.dispatch(idempotencyKey: "k-hardfail", channelID: channelID, now: now) {
            _ = await hardFailCounter.increment()
            return .failed(retryable: false, reasonCode: "forbidden_chat")
        }
        let hardFail2 = await outbox.dispatch(idempotencyKey: "k-hardfail", channelID: channelID, now: now) {
            _ = await hardFailCounter.increment()
            return .sent(remoteMessageID: "never")
        }
        #expect(hardFail2 == .failed(retryable: false, reasonCode: "forbidden_chat"))
        #expect(await hardFailCounter.count == 1)
    }
}
