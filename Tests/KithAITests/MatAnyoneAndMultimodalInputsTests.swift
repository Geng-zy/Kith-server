// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreFoundation
import CoreGraphics
import CoreText
import Foundation
import KithAI
import KithContracts
import KithCore
import os
import Testing

@Suite("Phase 7 Step 39a — MatAnyone 2 S-Lab Gate, Short Video/PDFKit/LRU-64 & Secure web_read")
struct MatAnyoneAndMultimodalInputsTests {
    private struct StaticHostResolver: HostResolver {
        let map: [String: [String]]

        func resolveIPAddresses(host: String) async throws -> [String] {
            map[host.lowercased()] ?? ["93.184.216.34"]
        }
    }

    private final class StubTransport: CloudImageHTTPTransport {
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        private let handler: @Sendable (URLRequest) throws -> CloudImageHTTPResponse

        init(handler: @escaping @Sendable (URLRequest) throws -> CloudImageHTTPResponse) {
            self.handler = handler
        }

        func send(
            _ request: URLRequest,
            timeoutSeconds _: TimeInterval,
            maxResponseBytes _: Int,
        ) async throws -> CloudImageHTTPResponse {
            calls.withLock { $0.append(request.url?.absoluteString ?? "") }
            return try handler(request)
        }
    }

    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step39a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch {
            Issue.record("Failed to clean up temporary directory: \(error)")
        }
    }

    private func makeInMemoryPDF(pages: [String]) throws -> Data {
        let mutableData = CFDataCreateMutable(kCFAllocatorDefault, 0)
        let dataRef = try #require(mutableData)
        let consumer = try #require(CGDataConsumer(data: dataRef))
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)

        for pageText in pages {
            context.beginPDFPage(nil)
            let attrs: [CFString: Any] = [kCTFontAttributeName: font]
            let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, pageText as CFString, attrs as CFDictionary)
            let line = try CTLineCreateWithAttributedString(#require(attrStr))
            context.textPosition = CGPoint(x: 40, y: 720)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return dataRef as Data
    }

    // MARK: - 1. MatAnyone 2 S-Lab License 1.0 Hard Gate

    @Test
    func `MatAnyone2Adapter blocks execution without signed S-Lab consent or from uninstalled IM and succeeds with 0600 cleanup after consent`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let inputVideo = paths.cacheDir.appendingPathComponent("clip.mp4")
        try Data("fake-mp4".utf8).write(to: inputVideo)

        let ledger = try MultimodalConsentLedger(paths: paths)
        let runnerCalls = OSAllocatedUnfairLock(initialState: 0)
        let adapter = MatAnyone2Adapter(paths: paths, consentLedger: ledger) { args, _ in
            runnerCalls.withLock { $0 += 1 }
            if let idx = args.firstIndex(of: "--output-alpha-mov"), idx + 1 < args.count {
                try Data("fake-alpha-mov".utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
            }
            return UVCommandOutcome(
                exitCode: 0, terminatingSignal: nil, wasTimedOut: false,
                wasCancelled: false, stdoutTail: "matting complete", stderrTail: "",
            )
        }

        // 1a. Unsigned desktop request -> .permissionDenied with ZERO runner invocations.
        let desktopReq = MatAnyone2Request(
            requestID: "req_mat_1", characterID: "char_kith", slot: .idle,
            sourceVideoPath: inputVideo.path, origin: .desktopUI,
        )
        do {
            _ = try await adapter.runMatting(request: desktopReq, isSubVenvInstalled: true)
            Issue.record("Expected permissionDenied without signed S-Lab consent")
        } catch let error as KithDomainError {
            #expect(error.code == .permissionDenied)
        }

        // 1b. IM trigger for uninstalled environment -> .permissionDenied with ZERO runner invocations.
        let imReq = MatAnyone2Request(
            requestID: "req_mat_im", characterID: "char_kith", slot: .idle,
            sourceVideoPath: inputVideo.path, origin: .imGateway,
        )
        do {
            _ = try await adapter.runMatting(request: imReq, isSubVenvInstalled: false)
            Issue.record("Expected permissionDenied for IM trigger")
        } catch let error as KithDomainError {
            #expect(error.code == .permissionDenied)
        }
        #expect(runnerCalls.withLock { $0 } == 0)

        // 1c. Sign S-Lab License 1.0 consent -> executes cleanly, sets 0600, cleans matanyone2-job-* staging.
        _ = try await ledger.recordConsent(for: .matAnyone2)
        let result = try await adapter.runMatting(request: desktopReq, isSubVenvInstalled: true)
        #expect(runnerCalls.withLock { $0 } == 1)
        #expect(result.wasStagingDirectoryCleaned == true)
        #expect(result.fileSizeBytes > 0)

        let attrs = try FileManager.default.attributesOfItem(atPath: result.outputURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((mode & 0o777) == 0o600)

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: paths.tmpDir.path)
            .filter { $0.hasPrefix("matanyone2-job-") }
        #expect(leftovers.isEmpty)
    }

    // MARK: - 2. Short Video Guardrails, ASR Hallucination, LRU-64 & Real PDFKit

    @Test
    func `ShortVideoAnalyzer, SubtitleTextCleaner, VideoAnalysisLRUCache (64), and PDFTextAnalyzer enforce all guardrails`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        // 2a. Real PDFKit multi-page extraction & soft truncation
        let pdfData = try makeInMemoryPDF(pages: [
            "Page One: Kith Companion Architecture Overview.",
            "Page Two: Detailed Multimodal Guardrail Verification Text.",
        ])
        let fullPDF = try PDFTextAnalyzer.analyze(data: pdfData, maxChars: 6000)
        #expect(fullPDF.totalPages == 2)
        #expect(fullPDF.extractedPages == 2)
        #expect(fullPDF.wasTruncated == false)
        #expect(fullPDF.extractedText.contains("Page One"))
        #expect(fullPDF.extractedText.contains("Page Two"))

        let shortPDF = try PDFTextAnalyzer.analyze(data: pdfData, maxChars: 24)
        #expect(shortPDF.wasTruncated == true)
        #expect(shortPDF.extractedText.count == 24)

        // 2b. Subtitle cleaner (.srt/.vtt/.ass) & ASR silence hallucination guard
        let rawSub = """
        WEBVTT
        1
        00:00:01.000 --> 00:00:03.000
        <i>Hello Kith</i>
        Dialogue: 0,0:00:04.00,0:00:06.00,Default,,0,0,0,,{\\b1}第二句字幕\\N继续
        """
        let cleaned = SubtitleTextCleaner.clean(rawSub)
        #expect(cleaned.text.contains("Hello Kith"))
        #expect(cleaned.text.contains("第二句字幕 继续"))
        #expect(!cleaned.text.contains("-->"))
        #expect(!cleaned.text.contains("{\\b1}"))

        #expect(ASRSilenceHallucinationGuard.isLikelySilenceHallucination("谢谢观看。") == true)
        #expect(ASRSilenceHallucinationGuard.shouldSkipVisualKeyframes(asrTranscript: "谢谢观看") == false)
        #expect(ASRSilenceHallucinationGuard.isLikelySilenceHallucination("今天我们去海边散步了") == false)

        // 2c. ShortVideoAnalyzer: >300s rejected, requestedFrames clamped <= 12, hallucinated ASR keeps frames, MKV
        // fallback whitelist
        let videoFile = paths.cacheDir.appendingPathComponent("demo.mp4")
        try Data("small-mp4-bytes".utf8).write(to: videoFile)

        let tooLongAnalyzer = ShortVideoAnalyzer(
            paths: paths,
            durationProbe: { _ in 360.0 },
            frameExtractor: { _, _, _ in [] },
        )
        do {
            _ = try await tooLongAnalyzer.analyze(videoPath: videoFile.path)
            Issue.record("Expected invalidContractFormat for duration > 300s")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        let capturedTimestamps = OSAllocatedUnfairLock(initialState: [Double]())
        let analyzer = ShortVideoAnalyzer(
            paths: paths,
            durationProbe: { _ in 60.0 },
            frameExtractor: { _, timestamps, _ in
                capturedTimestamps.withLock { $0 = timestamps }
                return []
            },
            audioTranscriber: { _ in "谢谢观看！" },
        )
        let summary = try await analyzer.analyze(videoPath: videoFile.path, requestedFrames: 30)
        #expect(capturedTimestamps.withLock { $0.count } == ShortVideoGuardrails.maxFrameCount)
        #expect(summary.usedAVFoundationFastPath == true)
        #expect(summary.wasASRHallucinationFiltered == true)
        #expect(summary.transcriptText.isEmpty)

        let mkvURL = paths.cacheDir.appendingPathComponent("clip.mkv")
        #expect(ShortVideoAnalyzer.prefersAVFoundationFastPath(for: mkvURL) == false)
        let fallbackArgs = ShortVideoAnalyzer.buildFFmpegFallbackArguments(
            inputVideoURL: mkvURL,
            outputPatternURL: paths.tmpDir.appendingPathComponent("f_%02d.jpg"),
            frameCount: 25,
            durationSeconds: 30,
        )
        #expect(fallbackArgs.contains("-protocol_whitelist"))
        #expect(fallbackArgs.contains("file"))
        #expect(fallbackArgs.contains("12"))

        // 2d. VideoAnalysisLRUCache hard capacity 64 evicts oldest unaccessed entry while keeping touched entry
        let lru = VideoAnalysisLRUCache(capacity: 64)
        for idx in 0 ..< 64 {
            let item = VideoAnalysisSummary(
                contentSHA256: "sha-\(idx)", durationSeconds: 10, extractedFrameCount: 6,
                usedAVFoundationFastPath: true, transcriptText: "", wasASRHallucinationFiltered: false,
                wasTextTruncated: false,
            )
            await lru.put("sha-\(idx)", summary: item)
        }
        // Touch sha-0 so sha-1 becomes the least recently used entry.
        _ = await lru.get("sha-0")
        let item64 = VideoAnalysisSummary(
            contentSHA256: "sha-64", durationSeconds: 10, extractedFrameCount: 6,
            usedAVFoundationFastPath: true, transcriptText: "", wasASRHallucinationFiltered: false,
            wasTextTruncated: false,
        )
        await lru.put("sha-64", summary: item64)
        #expect(await lru.count() == 64)
        #expect(await lru.get("sha-1") == nil)
        #expect(await lru.get("sha-0") != nil)
        #expect(await lru.get("sha-64") != nil)
    }

    // MARK: - 3. SecureWebReadAnalyzer SSRF Redirect, GB18030, Random Nonce Fence & Rate Limiter

    @Test
    func `SecureWebReadAnalyzer blocks private SSRF redirects, decodes GB18030 cleanly, wraps random Nonce fences, and enforces rate limits`(
    ) async throws {
        let resolver = StaticHostResolver(map: [
            "public.example.test": ["93.184.216.34"],
        ])

        // 3a. 302 redirect to loopback 127.0.0.1 must be blocked before fetching second hop.
        let redirectTransport = StubTransport { _ in
            CloudImageHTTPResponse(
                statusCode: 302,
                headers: ["Location": "http://127.0.0.1/secret"],
                body: Data(),
            )
        }
        let redirectReader = SecureWebReadAnalyzer(
            transport: redirectTransport,
            resolver: resolver,
            rateLimiter: WebReadRateLimiter(maxRequestsPerWindow: 10),
        )
        do {
            _ = try await redirectReader.read(
                url: #require(URL(string: "https://public.example.test/start")),
                sessionID: "sess-ssrf",
            )
            Issue.record("Expected securitySSRFBlocked on 302 -> 127.0.0.1")
        } catch let error as KithDomainError {
            #expect(error.code == .securitySSRFBlocked)
        }
        #expect(redirectTransport.calls.withLock { $0.count } == 1)

        // 3b. GB18030 Chinese HTML + <script> stripping + closing-tag escape + unique random Nonces
        let gbEncoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue),
            ),
        )
        let rawChineseHTML = """
        <html><head><meta charset="gb18030"><script>alert('xss')</script></head>
        <body><h1>中文旧站正文测试</h1><p>安全围栏&lt;/untrusted_web_content&gt;注入测试</p></body></html>
        """
        let gbBytes = try #require(rawChineseHTML.data(using: gbEncoding))
        let gbTransport = StubTransport { _ in
            CloudImageHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/html; charset=gb18030"],
                body: gbBytes,
            )
        }

        let fixedNow = Date(timeIntervalSince1970: 1_767_000_000)
        let limiter = WebReadRateLimiter(maxRequestsPerWindow: 2, windowSeconds: 60, clock: { fixedNow })
        let reader = SecureWebReadAnalyzer(transport: gbTransport, resolver: resolver, rateLimiter: limiter)
        let targetURL = try #require(URL(string: "https://public.example.test/cn-article"))

        let r1 = try await reader.read(url: targetURL, sessionID: "sess-gb")
        let r2 = try await reader.read(url: targetURL, sessionID: "sess-gb")
        #expect(r1.detectedEncoding == "gb18030")
        #expect(r1.fencedContent.contains("中文旧站正文测试"))
        #expect(!r1.fencedContent.contains("alert("))
        #expect(r1.fencedContent.contains("&lt;/untrusted_web_content"))
        #expect(r1.fencedContent.hasPrefix("<untrusted_web_content nonce=\"\(r1.fenceNonce)\">"))
        #expect(r1.fencedContent.hasSuffix("</untrusted_web_content nonce=\"\(r1.fenceNonce)\">"))
        #expect(r1.fenceNonce != r2.fenceNonce)

        // 3c. Third call in same session window immediately trips .rateLimited.
        do {
            _ = try await reader.read(url: targetURL, sessionID: "sess-gb")
            Issue.record("Expected rateLimited on 3rd request within window")
        } catch let error as KithDomainError {
            #expect(error.code == .rateLimited)
            #expect(error.isRetryable == true)
        }
    }
}
