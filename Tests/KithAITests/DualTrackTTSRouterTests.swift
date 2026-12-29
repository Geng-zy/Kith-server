// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import os
import Testing

@Suite("DualTrackTTSRouter, CloudStreamingTTSEngine & Closed-Loop Self-Check Tests")
struct DualTrackTTSRouterTests {
    @Test
    func `Next-sentence hot switch completes sentence N smoothly and switches track and speed on N+1, with fallback`(
    ) async throws {
        let localEngine = StubStreamingTTSEngine(engineID: "local.qwen3.tts", kind: .mlxQwen3TTS, chunkCount: 2)
        let cloudEngine = StubStreamingTTSEngine(engineID: "cloud.openai.tts", kind: .cloudStreamingTTS, chunkCount: 1)
        let router = DualTrackTTSRouter(
            localEngine: localEngine,
            cloudEngine: cloudEngine,
            configuration: TTSRouteConfiguration(activeTrack: .localMLX, speedMultiplier: 1.0),
        )

        var sentence0Chunks: [TTSAudioChunk] = []
        for try await chunk in router.synthesizeSentence("第一句继续本地播完。", sentenceIndex: 0) {
            sentence0Chunks.append(chunk)
            if chunk.chunkIndex == 0 {
                await router.updateConfiguration(
                    TTSRouteConfiguration(activeTrack: .cloudStreaming, voiceID: "nova", speedMultiplier: 1.2),
                )
            }
        }
        #expect(sentence0Chunks.count == 2)
        #expect(sentence0Chunks.allSatisfy { $0.providerID == "local.qwen3.tts" && $0.sentenceIndex == 0 })

        var sentence1Chunks: [TTSAudioChunk] = []
        for try await chunk in router.synthesizeSentence("第二句无缝切云端。", sentenceIndex: 1) {
            sentence1Chunks.append(chunk)
        }
        #expect(sentence1Chunks.count == 1)
        #expect(sentence1Chunks[0].providerID == "cloud.openai.tts")
        #expect(sentence1Chunks[0].sentenceIndex == 1)
        let cloudReq = try #require(await cloudEngine.lastRequest())
        #expect(abs(cloudReq.speedMultiplier - 1.2) < 1e-6)
        #expect(cloudReq.voiceID == "nova")

        // Single-track cloud failure automatically falls back to local engine
        await cloudEngine.setShouldFail(true)
        var fallbackChunks: [TTSAudioChunk] = []
        for try await chunk in router.synthesizeSentence("云端故障自动兜底。", sentenceIndex: 2) {
            fallbackChunks.append(chunk)
        }
        #expect(fallbackChunks.count == 2)
        #expect(fallbackChunks.allSatisfy { $0.providerID == "local.qwen3.tts" })
    }

    @Test
    func `CloudStreamingTTSEngine enforces SSRF, draft endpoint key isolation, WAV decoding, and HTML rejection`(
    ) async throws {
        let store = InMemoryTestSecretStore()
        let oldTestCred = ["kith", "draft", "old", "cred"].joined(separator: "-")
        let newTestCred = ["kith", "draft", "new", "cred"].joined(separator: "-")
        try await store.set(oldTestCred, forKey: "tts.cloud.api_key")

        let endpointA = try #require(URL(string: "https://tts-a.example.com/v1"))
        let endpointB = try #require(URL(string: "https://tts-b.example.com/v1"))
        let configA = CloudTTSEndpointConfig(
            providerID: "cloud.tts.a",
            baseURL: endpointA,
            modelID: "tts-1",
            defaultVoiceID: "alloy",
            responseFormat: "wav",
            sampleRate: 24000,
            secretKey: "tts.cloud.api_key",
        )
        let configB = CloudTTSEndpointConfig(
            providerID: "cloud.tts.b",
            baseURL: endpointB,
            modelID: "tts-1",
            defaultVoiceID: "alloy",
            responseFormat: "wav",
            sampleRate: 24000,
            secretKey: "tts.cloud.api_key",
        )

        let wavPayload = Self.makeRIFFWavePCM16(sampleRate: 24000, sampleValues: [0, 16384, -16384, 8192])
        let transport = MockCloudTTSTransport(statusCode: 200, contentType: "audio/wav", body: wavPayload)
        let resolver = FixedPublicDNSResolver(ips: ["93.184.216.34"])
        let engine = CloudStreamingTTSEngine(
            config: configA,
            secretStore: store,
            transport: transport,
            hostResolver: resolver,
        )

        // 1. Draft changes endpoint A -> B with .unchanged -> MUST reject with 0 HTTP requests
        do {
            _ = try await engine.previewWithDraft(
                config: configB,
                savedEndpoint: configA.endpointDescriptor,
                draftPatch: .unchanged,
                request: TTSSynthesisRequest(text: "切端点禁发旧密钥"),
                store: store,
            )
            Issue.record("Expected endpoint switch with .unchanged to refuse sending old key")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
        #expect(await transport.recordedRequests().isEmpty)

        // 2. Draft changes endpoint A -> B with explicit .set(newTestCred) -> sends ONLY new credential & decodes WAV
        let previewChunks = try await engine.previewWithDraft(
            config: configB,
            savedEndpoint: configA.endpointDescriptor,
            draftPatch: .set(newTestCred),
            request: TTSSynthesisRequest(text: "使用新密钥试听"),
            store: store,
        )
        #expect(previewChunks.count == 1)
        #expect(previewChunks[0].pcm.sampleRate == 24000)
        #expect(previewChunks[0].pcm.samples.count == 4)
        #expect(abs(previewChunks[0].pcm.samples[1] - 0.5) < 1e-4)
        let sentAuth = await transport.recordedRequests().first?.value(forHTTPHeaderField: "Authorization")
        #expect(sentAuth == "Bearer \(newTestCred)")

        // 3. Private IP SSRF hard block (0 HTTP calls)
        let privateConfig = try CloudTTSEndpointConfig(
            providerID: "cloud.private",
            baseURL: #require(URL(string: "http://192.168.1.20/v1")),
            modelID: "tts-1",
            defaultVoiceID: "alloy",
            secretKey: "tts.cloud.api_key",
        )
        do {
            _ = try await engine.previewWithDraft(
                config: privateConfig,
                savedEndpoint: nil,
                draftPatch: .clear,
                request: TTSSynthesisRequest(text: "私网拦截"),
                store: store,
            )
            Issue.record("Expected private IPv4 endpoint to be blocked by SSRFGuard")
        } catch let error as KithDomainError {
            #expect(error.code == .securitySSRFBlocked)
        }
        #expect(await transport.recordedRequests().count == 1)

        // 4. HTTP 200 disguised HTML error page hard-rejected
        await transport.setResponse(
            statusCode: 200,
            contentType: "application/octet-stream",
            body: Data("<!DOCTYPE html><html><body>Gateway Error</body></html>".utf8),
        )
        do {
            _ = try await engine.previewWithDraft(
                config: configA,
                savedEndpoint: configA.endpointDescriptor,
                draftPatch: .unchanged,
                request: TTSSynthesisRequest(text: "HTML 伪装拦截"),
                store: store,
            )
            Issue.record("Expected disguised HTTP 200 HTML payload to be rejected")
        } catch let error as KithDomainError {
            #expect(error.code == .providerUnavailable)
        }
    }

    @Test
    func `Reference vocal inspection and TTS->ASR closed-loop self-check resample to 16kHz and report latency`(
    ) async throws {
        let localEngine = StubStreamingTTSEngine(
            engineID: "local.qwen3.tts",
            kind: .mlxQwen3TTS,
            chunkCount: 2,
            sampleRate: 24000,
            framesPerChunk: 12000, // 0.5s each -> 1.0s total @ 24kHz
        )
        let virtualClock = SequenceClock(timestamps: [
            Date(timeIntervalSince1970: 1_760_000_000.000),
            Date(timeIntervalSince1970: 1_760_000_000.145),
        ])
        let router = DualTrackTTSRouter(
            localEngine: localEngine,
            configuration: TTSRouteConfiguration(activeTrack: .localMLX),
            clock: { virtualClock.next() },
        )

        // Reference vocal inspection: 5s clean sine passes, 1s short sine fails
        let cleanRef = PCMFloatChunk(
            samples: (0 ..< 80000).map { 0.25 * Float(sin(2.0 * Double.pi * 440.0 * Double($0) / 16000.0)) },
            sampleRate: 16000,
        )
        #expect(router.inspectReferenceAudio(cleanRef).isUsable)
        let shortRef = PCMFloatChunk(samples: Array(repeating: 0.2, count: 16000), sampleRate: 16000)
        #expect(!router.inspectReferenceAudio(shortRef).isUsable)

        // Closed-loop TTS -> 16kHz resample -> ASR verification
        let stubASR = CapturingStubASR(engineID: "stub.qwen3.asr", responseText: "你好 小栖语音链路自检正常")
        let report = try await router.runClosedLoopSelfCheck(
            phrase: "你好，小栖语音链路自检正常。",
            asrEngine: stubASR,
            localeIdentifier: "zh-CN",
        )
        #expect(report.matched)
        #expect(report.providerID == "local.qwen3.tts")
        #expect(report.asrEngineID == "stub.qwen3.asr")
        #expect(report.latencyMs == 145)
        #expect(abs(report.generatedDurationSeconds - 1.0) < 1e-3)

        let receivedPCM = try #require(await stubASR.lastAudio())
        #expect(receivedPCM.sampleRate == 16000)
        #expect(receivedPCM.channels == 1)
        #expect(receivedPCM.frameCount == 16000)
    }

    private static func makeRIFFWavePCM16(sampleRate: Int, sampleValues: [Int16]) -> Data {
        let dataSize = UInt32(sampleValues.count * 2)
        let byteRate = UInt32(sampleRate * 2)
        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&data, 36 + dataSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&data, 16)
        appendUInt16LE(&data, 1) // PCM
        appendUInt16LE(&data, 1) // mono
        appendUInt32LE(&data, UInt32(sampleRate))
        appendUInt32LE(&data, byteRate)
        appendUInt16LE(&data, 2) // blockAlign
        appendUInt16LE(&data, 16) // bitsPerSample
        data.append(contentsOf: "data".utf8)
        appendUInt32LE(&data, dataSize)
        for sample in sampleValues {
            appendUInt16LE(&data, UInt16(bitPattern: sample))
        }
        return data
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}

private actor StubStreamingTTSEngine: StreamingTTSEngine {
    nonisolated let engineID: String
    nonisolated let kind: VoiceEngineKind
    private let chunkCount: Int
    private let sampleRate: Int
    private let framesPerChunk: Int
    private var shouldFail = false
    private var capturedRequest: TTSSynthesisRequest?

    init(
        engineID: String,
        kind: VoiceEngineKind,
        chunkCount: Int,
        sampleRate: Int = 24000,
        framesPerChunk: Int = 240,
    ) {
        self.engineID = engineID
        self.kind = kind
        self.chunkCount = chunkCount
        self.sampleRate = sampleRate
        self.framesPerChunk = framesPerChunk
    }

    func setShouldFail(_ fail: Bool) { shouldFail = fail }
    func lastRequest() -> TTSSynthesisRequest? { capturedRequest }

    nonisolated func synthesizeStream(_ request: TTSSynthesisRequest) -> AsyncThrowingStream<TTSAudioChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let fail = await self.recordAndCheckFailure(request)
                if fail {
                    continuation.finish(
                        throwing: KithDomainError(
                            code: .providerUnavailable,
                            userFacingSummaryKey: "voice.tts.stub_failure",
                            diagnosticDetail: "Simulated TTS track error.",
                        ),
                    )
                    return
                }
                for idx in 0 ..< self.chunkCount {
                    let pcm = PCMFloatChunk(
                        samples: Array(repeating: 0.2, count: self.framesPerChunk),
                        sampleRate: self.sampleRate,
                    )
                    continuation.yield(
                        TTSAudioChunk(
                            pcm: pcm,
                            sentenceIndex: request.sentenceIndex,
                            chunkIndex: idx,
                            isFinalChunkOfSentence: idx == self.chunkCount - 1,
                            providerID: self.engineID,
                        ),
                    )
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func unload() async {}

    private func recordAndCheckFailure(_ request: TTSSynthesisRequest) -> Bool {
        capturedRequest = request
        return shouldFail
    }
}

private actor InMemoryTestSecretStore: SecretStore {
    private var map: [String: String] = [:]
    func get(forKey key: String) async throws -> String? { map[key] }
    func set(_ value: String, forKey key: String) async throws { map[key] = value }
    func remove(forKey key: String) async throws { map.removeValue(forKey: key) }
    func allKeys() async throws -> Set<String> { Set(map.keys) }
}

private actor MockCloudTTSTransport: CloudTTSHTTPTransport {
    private var statusCode: Int
    private var contentType: String
    private var body: Data
    private var requests: [URLRequest] = []

    init(statusCode: Int, contentType: String, body: Data) {
        self.statusCode = statusCode
        self.contentType = contentType
        self.body = body
    }

    func setResponse(statusCode: Int, contentType: String, body: Data) {
        self.statusCode = statusCode
        self.contentType = contentType
        self.body = body
    }

    func recordedRequests() -> [URLRequest] { requests }

    func sendSpeechRequest(_ request: URLRequest) async throws -> (HTTPURLResponse, Data) {
        requests.append(request)
        let url = request.url ?? URL(fileURLWithPath: "/")
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": contentType],
        ) ?? HTTPURLResponse()
        return (response, body)
    }
}

private struct FixedPublicDNSResolver: HostResolver, Sendable {
    let ips: [String]
    func resolveIPAddresses(host _: String) async throws -> [String] { ips }
}

private actor CapturingStubASR: StreamingASREngine {
    nonisolated let engineID: String
    nonisolated let kind: VoiceEngineKind = .mlxQwen3ASR
    private let responseText: String
    private var capturedAudio: PCMFloatChunk?

    init(engineID: String, responseText: String) {
        self.engineID = engineID
        self.responseText = responseText
    }

    nonisolated func transcribeStream(
        _: AsyncStream<PCMFloatChunk>,
        localeIdentifier _: String,
    ) -> AsyncThrowingStream<ASRTranscriptEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func transcribeFinal(_ audio: PCMFloatChunk, localeIdentifier _: String) async throws -> ASRTranscriptEvent {
        capturedAudio = audio
        return .final(text: responseText, confidence: 0.99, durationSeconds: audio.durationSeconds)
    }

    func unload() async {}
    func lastAudio() -> PCMFloatChunk? { capturedAudio }
}

private final class SequenceClock: Sendable {
    private let state: OSAllocatedUnfairLock<[Date]>
    init(timestamps: [Date]) { state = OSAllocatedUnfairLock(initialState: timestamps) }
    func next() -> Date {
        state.withLock { dates in
            if dates.count > 1 { return dates.removeFirst() }
            return dates.first ?? Date(timeIntervalSince1970: 0)
        }
    }
}
