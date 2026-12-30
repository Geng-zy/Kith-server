// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import os
import Testing

@Suite("Phase 7 Step 37b — Local mflux, Cloud SSRF/Protocol & Ephemeral Colab Image Backends")
struct ImageGenerationBackendsTests {
    private static let minimalValidPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
    ])

    private struct StaticHostResolver: HostResolver {
        let map: [String: [String]]

        func resolveIPAddresses(host: String) async throws -> [String] {
            if let ips = map[host.lowercased()] {
                return ips
            }
            return ["93.184.216.34"]
        }
    }

    private struct RecordedHTTPRequest: Sendable {
        let url: String
        let method: String
        let headers: [String: String]
        let bodyText: String
    }

    private final class StubHTTPTransport: CloudImageHTTPTransport {
        let records = OSAllocatedUnfairLock(initialState: [RecordedHTTPRequest]())
        private let handler: @Sendable (URLRequest, Int, TimeInterval, Int) throws -> CloudImageHTTPResponse

        init(handler: @escaping @Sendable (URLRequest, Int, TimeInterval, Int) throws -> CloudImageHTTPResponse) {
            self.handler = handler
        }

        func send(
            _ request: URLRequest,
            timeoutSeconds: TimeInterval,
            maxResponseBytes: Int,
        ) async throws -> CloudImageHTTPResponse {
            let callIndex = records.withLock { list -> Int in
                let idx = list.count
                list.append(
                    RecordedHTTPRequest(
                        url: request.url?.absoluteString ?? "",
                        method: request.httpMethod ?? "GET",
                        headers: request.allHTTPHeaderFields ?? [:],
                        bodyText: request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) } ?? "",
                    ),
                )
                return idx
            }
            return try handler(request, callIndex, timeoutSeconds, maxResponseBytes)
        }
    }

    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step37b-\(UUID().uuidString)", isDirectory: true)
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

    private func makeRouteDecision(track: ImageGenerationTrack) -> MediaRouteDecision {
        MediaRouteDecision(
            selectedTrack: track, localModelPreset: nil, localMfluxCacheLimitGB: nil,
            alignedWidth: 1024, alignedHeight: 1024, requiresLowRAMFlag: false,
            shouldDegradeReferenceImageToTextOnly: false, blindVisionHallucinationGuardNote: nil, fallbackReason: nil,
        )
    }

    // MARK: - 1. MfluxLocalImageBackend Guards

    @Test
    func `MfluxLocalImageBackend enforces 3-tier cache limits, --low-ram, --prompt= defense, truststore, 0600, and ref containment`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let validRef = paths.cacheDir.appendingPathComponent("allowed_ref.png")
        try Self.minimalValidPNG.write(to: validRef)

        let captured = OSAllocatedUnfairLock(initialState: (calls: 0, args: [String](), env: [String: String]()))
        let backend = MfluxLocalImageBackend(paths: paths) { args, extraEnv in
            captured.withLock { state in
                state.calls += 1
                state.args = args
                state.env = extraEnv
            }
            if let outIdx = args.firstIndex(of: "--output"), outIdx + 1 < args.count {
                try Self.minimalValidPNG.write(to: URL(fileURLWithPath: args[outIdx + 1]))
            }
            return UVCommandOutcome(
                exitCode: 0, terminatingSignal: nil, wasTimedOut: false,
                wasCancelled: false, stdoutTail: "ok", stderrTail: "",
            )
        }

        // Reject arbitrary host path & traversal BEFORE spawning any subprocess.
        let baseConfig = MediaRoutingPolicyConfig(
            defaultLocalModel: .flux2Klein4B,
            isLocalMfluxInstalled: true,
            hardwareMemoryTier: .compact16GB,
        )
        for evilRef in ["/etc/passwd", "../outside.png"] {
            let evilReq = ImageGenerationRequest(
                requestID: "req-evil",
                characterID: "char-kith",
                prompt: "sunset",
                referenceImagePath: evilRef,
            )
            guard case let .routed(decision) = MediaRoutingEngine.decideRoute(request: evilReq, config: baseConfig)
            else {
                Issue.record("Expected local route")
                return
            }
            do {
                _ = try await backend.generate(request: evilReq, decision: decision)
                Issue.record("Expected securityPathTraversal for '\(evilRef)'")
            } catch let error as KithDomainError {
                #expect(error.code == .securityPathTraversal)
            }
        }
        #expect(captured.withLock { $0.calls } == 0)

        // Verify all 3 hardware tiers (4/8/16 GB), --prompt= injection defense, HF_HUB_OFFLINE, truststore, and 0600.
        for (tier, expectedGB) in [
            (HardwareMemoryTier.compact16GB, "4"),
            (.balanced24To36GB, "8"),
            (.abundant48GBPlus, "16"),
        ] {
            let cfg = MediaRoutingPolicyConfig(
                defaultLocalModel: .flux2Klein4B,
                isLocalMfluxInstalled: true,
                hardwareMemoryTier: tier,
            )
            let req = ImageGenerationRequest(
                requestID: "req-\(tier.rawValue)",
                characterID: "char-kith",
                prompt: "--evil-flag injected prompt",
                referenceImagePath: validRef.path,
                hasVisionReviewCapability: false,
            )
            guard case let .routed(decision) = MediaRoutingEngine.decideRoute(request: req, config: cfg) else {
                Issue.record("Expected local route for tier \(tier)")
                return
            }
            let output = try await backend.generate(request: req, decision: decision)
            let snap = captured.withLock { $0 }
            #expect(snap.args.contains("--low-ram"))
            #expect(snap.args.contains("--mlx-cache-limit-gb"))
            #expect(snap.args.contains(expectedGB))
            #expect(snap.args.contains("--prompt=--evil-flag injected prompt"))
            #expect(!snap.args.contains(where: { $0.hasPrefix("--image-path=") })) // degraded for flux2Klein4B
            #expect(snap.env["HF_HUB_OFFLINE"] == "1")
            #expect(snap.env["KITH_USE_TRUSTSTORE"] == "1")
            #expect(output.mimeType == "image/png")
            #expect(output.wasReferenceImageDegraded == true)
            #expect(output.blindVisionHallucinationGuardNote != nil)

            let attrs = try FileManager.default.attributesOfItem(atPath: output.imageURL.path)
            let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            #expect((mode & 0o777) == 0o600)
        }
    }

    // MARK: - 2. CloudImageGenerationBackend Protocol & Security Matrix

    @Test
    func `CloudImageGenerationBackend enforces Gemini header auth, Seedream watermark=false, OpenAI 400 strip, moderation non-fallback, and CDN guards`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let syntheticKey = ["test", "img", "key", "runtime", "only"].joined(separator: "_")
        let validB64 = Self.minimalValidPNG.base64EncodedString()
        let resolver = StaticHostResolver(map: [
            "api.example.test": ["93.184.216.34"],
            "cdn.example.test": ["93.184.216.35"],
            "meta.evil.test": ["169.254.169.254"],
        ])
        let cloudDecision = makeRouteDecision(track: .cloudAPI)
        let req = ImageGenerationRequest(requestID: "req-cloud", characterID: "char-kith", prompt: "starlit meadow")

        // 2a. Gemini: strictly x-goog-api-key header, zero ?key= query string.
        let geminiTransport = StubHTTPTransport { _, _, _, _ in
            let json = #"{"candidates":[{"content":{"parts":[{"inlineData":{"mimeType":"image/png","data":"\#(validB64)"}}]}}]}"#
            return CloudImageHTTPResponse(statusCode: 200, body: Data(json.utf8))
        }
        let geminiBackend = CloudImageGenerationBackend(paths: paths, transport: geminiTransport, resolver: resolver)
        let geminiCfg = try CloudImageProviderConfig(
            kind: .geminiNative,
            endpointURL: #require(URL(string: "https://api.example.test/v1beta/models/imagen:generateContent")),
            apiKey: syntheticKey,
            model: "imagen-3",
        )
        let geminiOut = try await geminiBackend.generate(request: req, decision: cloudDecision, provider: geminiCfg)
        #expect(geminiOut.mimeType == "image/png")
        let geminiRecord = try #require(geminiTransport.records.withLock { $0.first })
        #expect(geminiRecord.headers["x-goog-api-key"] == syntheticKey)
        #expect(!geminiRecord.url.contains("key="))

        // 2b. Seedream: explicitly sends "watermark":false & fetches validated CDN PNG.
        let seedreamTransport = StubHTTPTransport { urlReq, idx, _, _ in
            if idx == 0 {
                return CloudImageHTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"data":[{"url":"https://cdn.example.test/out.png"}]}"#.utf8),
                )
            }
            #expect(urlReq.url?.host == "cdn.example.test")
            return CloudImageHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "image/png"],
                body: Self.minimalValidPNG,
            )
        }
        let seedreamBackend = CloudImageGenerationBackend(
            paths: paths,
            transport: seedreamTransport,
            resolver: resolver,
        )
        let seedreamCfg = try CloudImageProviderConfig(
            kind: .seedream,
            endpointURL: #require(URL(string: "https://api.example.test/v1/images/generations")),
            apiKey: syntheticKey,
            model: "seedream-4",
        )
        _ = try await seedreamBackend.generate(request: req, decision: cloudDecision, provider: seedreamCfg)
        let seedreamBody = try #require(seedreamTransport.records.withLock { $0.first?.bodyText })
        #expect(seedreamBody.contains("\"watermark\":false"))

        // 2c. OpenAI-compatible 400 unsupported optional parameter -> single stripped retry succeeds.
        let stripTransport = StubHTTPTransport { _, idx, _, _ in
            if idx == 0 {
                return CloudImageHTTPResponse(
                    statusCode: 400,
                    body: Data(#"{"error":{"message":"Unknown parameter: style and quality are unsupported"}}"#.utf8),
                )
            }
            return CloudImageHTTPResponse(statusCode: 200, body: Data(#"{"data":[{"b64_json":"\#(validB64)"}]}"#.utf8))
        }
        let stripBackend = CloudImageGenerationBackend(paths: paths, transport: stripTransport, resolver: resolver)
        let openAICfg = try CloudImageProviderConfig(
            kind: .openAICompatible,
            endpointURL: #require(URL(string: "https://api.example.test/v1/images/generations")),
            apiKey: syntheticKey,
            model: "gpt-image-1",
            optionalQuality: "hd",
            optionalStyle: "vivid",
        )
        let stripOut = try await stripBackend.generate(request: req, decision: cloudDecision, provider: openAICfg)
        #expect(stripOut.mimeType == "image/png")
        let stripCalls = stripTransport.records.withLock { $0 }
        #expect(stripCalls.count == 2)
        #expect(stripCalls[0].bodyText.contains("\"style\""))
        #expect(!stripCalls[1].bodyText.contains("\"style\""))
        #expect(!stripCalls[1].bodyText.contains("\"quality\""))

        // 2d. Content moderation refusal -> fallbackable == false and ZERO retries.
        let modTransport = StubHTTPTransport { _, _, _, _ in
            CloudImageHTTPResponse(
                statusCode: 400,
                body: Data(#"{"error":{"code":"content_policy_violation","message":"PROHIBITED_CONTENT"}}"#.utf8),
            )
        }
        let modBackend = CloudImageGenerationBackend(paths: paths, transport: modTransport, resolver: resolver)
        do {
            _ = try await modBackend.generate(request: req, decision: cloudDecision, provider: openAICfg)
            Issue.record("Expected CloudImageBackendError for moderation refusal")
        } catch let error as CloudImageBackendError {
            #expect(error.fallbackable == false)
            #expect(error.httpStatusCode == 400)
        }
        #expect(modTransport.records.withLock { $0.count } == 1)

        // 2e. CDN SSRF (169.254.169.254), >20MB oversize, and disguised HTML spoof all blocked.
        let ssrfCDNTransport = StubHTTPTransport { _, _, _, _ in
            CloudImageHTTPResponse(
                statusCode: 200,
                body: Data(#"{"data":[{"url":"https://meta.evil.test/img.png"}]}"#.utf8),
            )
        }
        let ssrfCDNBackend = CloudImageGenerationBackend(paths: paths, transport: ssrfCDNTransport, resolver: resolver)
        do {
            _ = try await ssrfCDNBackend.generate(request: req, decision: cloudDecision, provider: openAICfg)
            Issue.record("Expected securitySSRFBlocked for 169.254.169.254 CDN")
        } catch let error as KithDomainError {
            #expect(error.code == .securitySSRFBlocked)
        }

        let spoofTransport = StubHTTPTransport { _, idx, _, _ in
            if idx == 0 {
                return CloudImageHTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"data":[{"url":"https://cdn.example.test/spoof.png"}]}"#.utf8),
                )
            }
            return CloudImageHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "image/png"],
                body: Data("<html>not-an-image</html>".utf8),
            )
        }
        let spoofBackend = CloudImageGenerationBackend(paths: paths, transport: spoofTransport, resolver: resolver)
        do {
            _ = try await spoofBackend.generate(request: req, decision: cloudDecision, provider: openAICfg)
            Issue.record("Expected invalidContractFormat for disguised HTML payload")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        let oversizedData = Data(repeating: 0x00, count: ImageMagicValidator.maxImageBytes + 1)
        do {
            _ = try ImageMagicValidator.validateImageData(oversizedData)
            Issue.record("Expected invalidContractFormat for >20MB image payload")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
    }

    // MARK: - 3. GoogleColabImageBackend Unconditional VM Teardown (Success, Error & Cancellation)

    @Test
    func `GoogleColabImageBackend unconditionally destroys remote VM on success, failure, and mid-flight Task cancellation`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let colabDecision = makeRouteDecision(track: .googleColab)
        let req = ImageGenerationRequest(requestID: "req-colab", characterID: "char-kith", prompt: "neon harbor")

        final class MockColabDriver: ColabSessionDriver {
            let destroyedSessions = OSAllocatedUnfairLock(initialState: [String]())
            let mode: @Sendable (String) async throws -> ColabGenerationPayload

            init(mode: @escaping @Sendable (String) async throws -> ColabGenerationPayload) {
                self.mode = mode
            }

            func launchAndGenerate(
                sessionID: String,
                request _: ImageGenerationRequest,
                decision _: MediaRouteDecision,
            ) async throws -> ColabGenerationPayload {
                try await mode(sessionID)
            }

            func destroyVM(sessionID: String) async throws {
                destroyedSessions.withLock { $0.append(sessionID) }
            }
        }

        // Case 1: Normal completion -> destroyVM called exactly once.
        let okDriver = MockColabDriver { _ in ColabGenerationPayload(
            imageData: Self.minimalValidPNG,
            appliedArguments: ["colab"],
        ) }
        let okBackend = GoogleColabImageBackend(paths: paths, driver: okDriver)
        let okOut = try await okBackend.generate(request: req, decision: colabDecision)
        #expect(okOut.mimeType == "image/png")
        #expect(okDriver.destroyedSessions.withLock { $0.count } == 1)

        // Case 2: Remote generation throws -> destroyVM STILL called exactly once.
        let errDriver = MockColabDriver { _ in
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "GPU OOM",
            )
        }
        let errBackend = GoogleColabImageBackend(paths: paths, driver: errDriver)
        do {
            _ = try await errBackend.generate(request: req, decision: colabDecision)
            Issue.record("Expected subprocessFailed from Colab driver")
        } catch let error as KithDomainError {
            #expect(error.code == .subprocessFailed)
        }
        #expect(errDriver.destroyedSessions.withLock { $0.count } == 1)

        // Case 3: External Task cancellation while suspended -> destroyVM STILL called exactly once (zero polling).
        struct SuspendState: Sendable {
            var entered = false
            var enterCont: CheckedContinuation<Void, Never>?
            var holdCont: CheckedContinuation<Void, Error>?
        }
        let suspendBox = OSAllocatedUnfairLock(initialState: SuspendState())
        let cancelDriver = MockColabDriver { _ in
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    let ready = suspendBox.withLock { state -> CheckedContinuation<Void, Never>? in
                        state.entered = true
                        state.holdCont = cont
                        let c = state.enterCont
                        state.enterCont = nil
                        return c
                    }
                    ready?.resume()
                }
            } onCancel: {
                let pending = suspendBox.withLock { state -> CheckedContinuation<Void, Error>? in
                    let c = state.holdCont
                    state.holdCont = nil
                    return c
                }
                pending?.resume(throwing: CancellationError())
            }
            return ColabGenerationPayload(imageData: Self.minimalValidPNG)
        }

        let cancelBackend = GoogleColabImageBackend(paths: paths, driver: cancelDriver)
        let cancelTask = Task {
            try await cancelBackend.generate(request: req, decision: colabDecision)
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let already = suspendBox.withLock { state -> Bool in
                if state.entered { return true }
                state.enterCont = cont
                return false
            }
            if already { cont.resume() }
        }

        cancelTask.cancel()
        var didCancel = false
        do {
            _ = try await cancelTask.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            didCancel = true
        }
        #expect(didCancel == true)
        #expect(cancelDriver.destroyedSessions.withLock { $0.count } == 1)
    }
}
