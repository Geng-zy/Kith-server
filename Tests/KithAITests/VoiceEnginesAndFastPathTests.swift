// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import os
import Testing

@Suite("VoiceEngines, Auto-Quarantine & SpeechAnalyzer Fast Path Tests")
struct VoiceEnginesAndFastPathTests {
    @Test
    func `Corrupted model directories and poisoned NaN outputs trigger safe quarantine and PathGuard enforcement`(
    ) async throws {
        let (rootURL, paths) = try Self.makeTempPaths()
        defer { try? FileManager.default.removeItem(at: rootURL) } // try?-ok: test temp cleanup

        // 1. Truncated 0-byte .safetensors directory -> auto-quarantined
        let truncatedDir = paths.mlxModelsDir.appendingPathComponent("qwen3-tts-broken", isDirectory: true)
        try FileManager.default.createDirectory(at: truncatedDir, withIntermediateDirectories: true)
        try Data("{\"model_type\":\"qwen3_tts\"}".utf8)
            .write(to: truncatedDir.appendingPathComponent("config.json"))
        try Data().write(to: truncatedDir.appendingPathComponent("model.safetensors"))

        // 2. Malformed config.json directory -> auto-quarantined
        let badConfigDir = paths.mlxModelsDir.appendingPathComponent("qwen3-asr-badcfg", isDirectory: true)
        try FileManager.default.createDirectory(at: badConfigDir, withIntermediateDirectories: true)
        try Data("{not-json".utf8).write(to: badConfigDir.appendingPathComponent("config.json"))
        try Data([0x01, 0x02, 0x03]).write(to: badConfigDir.appendingPathComponent("weights.safetensors"))

        // 3. Valid directory for poisoned NaN output test
        let poisonedDir = paths.mlxModelsDir.appendingPathComponent("qwen3-tts-poison", isDirectory: true)
        try Self.createValidModelDirectory(at: poisonedDir)

        let cacheClearCount = OSAllocatedUnfairLock(initialState: 0)
        let backend = StubMLXVoiceBackend(emitPoisonedTTS: false)
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_123)
        let hub = MLXVoiceEngineHub(
            paths: paths,
            modelRelativeDirs: [
                .mlxQwen3TTS: "qwen3-tts-broken",
                .mlxQwen3ASR: "qwen3-asr-badcfg",
                .mlxSileroVAD: "../escape",
            ],
            backend: backend,
            cacheClearer: { cacheClearCount.withLock { $0 += 1 } },
            clock: { fixedNow },
        )

        do {
            try await hub.ensureLoaded(.mlxQwen3TTS)
            Issue.record("Expected 0-byte truncated weight directory to fail and quarantine")
        } catch let error as KithDomainError {
            #expect(error.code == .providerUnavailable)
        }
        #expect(!FileManager.default.fileExists(atPath: truncatedDir.path))
        let ttsState = await hub.healthState(for: .mlxQwen3TTS)
        if case let .quarantined(quarantinePath, _) = ttsState {
            #expect(quarantinePath == "qwen3-tts-broken.quarantined-1760000123")
            let fullQuarantineURL = paths.mlxModelsDir.appendingPathComponent(quarantinePath, isDirectory: true)
            #expect(FileManager.default.fileExists(atPath: fullQuarantineURL.path))
        } else {
            Issue.record("Expected .quarantined state for truncated model, got \(ttsState)")
        }

        do {
            try await hub.ensureLoaded(.mlxQwen3ASR)
            Issue.record("Expected malformed config.json directory to fail and quarantine")
        } catch let error as KithDomainError {
            #expect(error.code == .providerUnavailable)
        }
        let asrState = await hub.healthState(for: .mlxQwen3ASR)
        if case let .quarantined(quarantinePath, _) = asrState {
            #expect(quarantinePath == "qwen3-asr-badcfg.quarantined-1760000123")
        } else {
            Issue.record("Expected .quarantined state for malformed config, got \(asrState)")
        }

        do {
            try await hub.ensureLoaded(.mlxSileroVAD)
            Issue.record("Expected path traversal relativeDir to be blocked by PathGuard")
        } catch let error as KithDomainError {
            #expect(error.code == .securityPathTraversal)
        }

        // 4. Poisoned NaN TTS output triggers auto-quarantine and MLX cache clear
        let poisonClearCount = OSAllocatedUnfairLock(initialState: 0)
        let poisonHub = MLXVoiceEngineHub(
            paths: paths,
            modelRelativeDirs: [.mlxQwen3TTS: "qwen3-tts-poison"],
            backend: StubMLXVoiceBackend(emitPoisonedTTS: true),
            cacheClearer: { poisonClearCount.withLock { $0 += 1 } },
            clock: { fixedNow },
        )
        do {
            _ = try await poisonHub.synthesize(TTSSynthesisRequest(text: "测试语音"))
            Issue.record("Expected poisoned NaN TTS output to throw and quarantine")
        } catch let error as KithDomainError {
            #expect(error.code == .providerUnavailable)
        }
        let poisonState = await poisonHub.healthState(for: .mlxQwen3TTS)
        if case let .quarantined(path, _) = poisonState {
            #expect(path.hasPrefix("qwen3-tts-poison.quarantined-"))
        } else {
            Issue.record("Expected poisoned TTS model to transition to .quarantined")
        }
        #expect(poisonClearCount.withLock { $0 } >= 1)
        #expect(cacheClearCount.withLock { $0 } >= 2)
    }

    @Test
    func `Three-tier ASR selector and HardwareMemoryGovernor pressure reclaim evict all resident MLX voice models`(
    ) async throws {
        let compactWithSpeech = VoiceTierASRSelector.selectPlan(for: .compact16GB, appleSpeechAvailable: true)
        #expect(compactWithSpeech.primaryEngine == .appleSpeechFastPath)
        #expect(compactWithSpeech.fallbackEngine == .mlxQwen3ASR)
        #expect(!compactWithSpeech.keepQwen3ASRResident)

        let compactWithoutSpeech = VoiceTierASRSelector.selectPlan(for: .compact16GB, appleSpeechAvailable: false)
        #expect(compactWithoutSpeech.primaryEngine == .mlxQwen3ASR)
        #expect(!compactWithoutSpeech.keepQwen3ASRResident)

        let balanced = VoiceTierASRSelector.selectPlan(for: .balanced24To36GB, appleSpeechAvailable: true)
        #expect(balanced.primaryEngine == .mlxQwen3ASR)
        #expect(balanced.keepQwen3ASRResident)
        #expect(balanced.enableSpeechAnalyzerPreview)

        let abundant = VoiceTierASRSelector.selectPlan(for: .abundant48GBPlus, appleSpeechAvailable: false)
        #expect(abundant.primaryEngine == .mlxQwen3ASR)
        #expect(abundant.keepQwen3ASRResident)

        let (rootURL, paths) = try Self.makeTempPaths()
        defer { try? FileManager.default.removeItem(at: rootURL) } // try?-ok: test temp cleanup
        try Self.createValidModelDirectory(at: paths.mlxModelsDir.appendingPathComponent("asr", isDirectory: true))
        try Self.createValidModelDirectory(at: paths.mlxModelsDir.appendingPathComponent("tts", isDirectory: true))
        try Self.createValidModelDirectory(at: paths.mlxModelsDir.appendingPathComponent("vad", isDirectory: true))

        let backend = StubMLXVoiceBackend(emitPoisonedTTS: false)
        let cacheClearCount = OSAllocatedUnfairLock(initialState: 0)
        let hub = MLXVoiceEngineHub(
            paths: paths,
            modelRelativeDirs: [.mlxQwen3ASR: "asr", .mlxQwen3TTS: "tts", .mlxSileroVAD: "vad"],
            backend: backend,
            cacheClearer: { cacheClearCount.withLock { $0 += 1 } },
        )

        try await hub.ensureLoaded(.mlxQwen3ASR)
        try await hub.ensureLoaded(.mlxQwen3TTS)
        try await hub.ensureLoaded(.mlxSileroVAD)
        #expect(await hub.healthState(for: .mlxQwen3ASR) == .ready)
        #expect(await hub.healthState(for: .mlxQwen3TTS) == .ready)
        #expect(await hub.healthState(for: .mlxSileroVAD) == .ready)

        let governor = HardwareMemoryGovernor(probe: FixedMemoryProbe(bytes: 16 * 1024 * 1024 * 1024))
        let token = await hub.registerWithMemoryGovernor(governor)
        let report = await governor.handlePressureEvent(.critical)

        #expect(report?.succeededHandlerIDs.count == 1)
        #expect(await hub.healthState(for: .mlxQwen3ASR) == .unloaded)
        #expect(await hub.healthState(for: .mlxQwen3TTS) == .unloaded)
        #expect(await hub.healthState(for: .mlxSileroVAD) == .unloaded)
        #expect(await backend.unloadCount() == 1)
        #expect(cacheClearCount.withLock { $0 } == 1)

        await hub.unregisterFromMemoryGovernor(governor, token: token)
    }

    @Test
    func `AppleSpeechFastPathASR streams partial-to-final on fast path and seamlessly falls back to Qwen3-ASR`(
    ) async throws {
        let sampleChunk = PCMFloatChunk(samples: [0.1, 0.2, 0.1, -0.1], sampleRate: 16000)

        // 1. Fast path available -> partial then final without touching fallback
        let fallback1 = StubFallbackASREngine(transcript: "fallback-unused")
        let fastEngine = AppleSpeechFastPathASR(
            backend: StubAppleSpeechBackend(available: true, shouldFailStream: false),
            fallbackEngine: fallback1,
        )
        let events1 = try await Self.collectStream(
            fastEngine.transcribeStream(Self.makeChunkStream([sampleChunk]), localeIdentifier: "zh-CN"),
        )
        #expect(events1 == [
            .partial(text: "你好", elapsedSeconds: 0.2),
            .final(text: "你好呀", confidence: 0.98, durationSeconds: 0.5),
        ])
        #expect(await fallback1.callCount() == 0)

        // 2. Fast path unavailable -> seamless fallback on both stream and final APIs
        let fallback2 = StubFallbackASREngine(transcript: "Qwen3回退结果")
        let unavailableEngine = AppleSpeechFastPathASR(
            backend: StubAppleSpeechBackend(available: false, shouldFailStream: false),
            fallbackEngine: fallback2,
        )
        let events2 = try await Self.collectStream(
            unavailableEngine.transcribeStream(Self.makeChunkStream([sampleChunk]), localeIdentifier: "zh-CN"),
        )
        #expect(events2 == [.final(text: "Qwen3回退结果", confidence: 0.95, durationSeconds: 0.00025)])
        let directFinal = try await unavailableEngine.transcribeFinal(sampleChunk, localeIdentifier: "zh-CN")
        #expect(directFinal == .final(text: "Qwen3回退结果", confidence: 0.95, durationSeconds: 0.00025))
        #expect(await fallback2.callCount() == 2)

        // 3. Fast path throws mid-stream -> replays buffered chunks seamlessly to fallback
        let fallback3 = StubFallbackASREngine(transcript: "异常恢复成功")
        let failingEngine = AppleSpeechFastPathASR(
            backend: StubAppleSpeechBackend(available: true, shouldFailStream: true),
            fallbackEngine: fallback3,
        )
        let events3 = try await Self.collectStream(
            failingEngine.transcribeStream(Self.makeChunkStream([sampleChunk]), localeIdentifier: "zh-CN"),
        )
        #expect(events3 == [.final(text: "异常恢复成功", confidence: 0.95, durationSeconds: 0.00025)])
        #expect(await fallback3.callCount() == 1)
    }

    // MARK: - Helpers

    private static func makeTempPaths() throws -> (URL, KithPaths) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-voice-test-\(UUID().uuidString)", isDirectory: true)
        let paths = KithPaths(rootURL: root)
        try paths.ensureCoreDirectories()
        return (root, paths)
    }

    private static func createValidModelDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("{\"model_type\":\"stub\"}".utf8).write(to: url.appendingPathComponent("config.json"))
        try Data([0x10, 0x20, 0x30, 0x40]).write(to: url.appendingPathComponent("model.safetensors"))
    }

    private static func makeChunkStream(_ chunks: [PCMFloatChunk]) -> AsyncStream<PCMFloatChunk> {
        AsyncStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
    }

    private static func collectStream(
        _ stream: AsyncThrowingStream<ASRTranscriptEvent, Error>,
    ) async throws -> [ASRTranscriptEvent] {
        var result: [ASRTranscriptEvent] = []
        for try await event in stream { result.append(event) }
        return result
    }
}

private struct FixedMemoryProbe: HardwareMemoryProbe, Sendable {
    let bytes: UInt64
    func sample() -> HardwareMemoryProbeResult { HardwareMemoryProbeResult(physicalMemoryBytes: bytes) }
}

private actor StubMLXVoiceBackend: MLXVoiceRuntimeBackend {
    private let emitPoisonedTTS: Bool
    private var unloads = 0

    init(emitPoisonedTTS: Bool) { self.emitPoisonedTTS = emitPoisonedTTS }

    func loadModel(kind _: VoiceEngineKind, from _: URL) async throws {}
    func transcribe(audio: PCMFloatChunk, localeIdentifier _: String) async throws -> ASRTranscriptEvent {
        .final(text: "stub-asr", confidence: 0.99, durationSeconds: audio.durationSeconds)
    }

    func synthesize(request: TTSSynthesisRequest, referenceAudio _: PCMFloatChunk?) async throws -> [TTSAudioChunk] {
        let samples: [Float] = emitPoisonedTTS ? [0.1, .nan, -0.1] : [0.1, 0.2, -0.1]
        return [
            TTSAudioChunk(
                pcm: PCMFloatChunk(samples: samples, sampleRate: 24000),
                sentenceIndex: request.sentenceIndex,
                chunkIndex: 0,
                isFinalChunkOfSentence: true,
                providerID: VoiceEngineKind.mlxQwen3TTS.rawValue,
            ),
        ]
    }

    func evaluateVAD(chunk: PCMFloatChunk) async throws -> VoiceVADDecision {
        VoiceVADDecision(speechProbability: 0.9, isSpeech: true, timestampSeconds: chunk.timestampSeconds)
    }

    func resetVAD() async {}
    func predictTurnCompletion(chunk _: PCMFloatChunk, threshold: Float) async throws -> SemanticTurnDecision {
        SemanticTurnDecision(endpointProbability: 0.85, isTurnComplete: true, thresholdUsed: threshold)
    }

    func denoise(chunk: PCMFloatChunk, isLast _: Bool, preferMossFormer _: Bool) async throws -> PCMFloatChunk {
        chunk
    }

    func resetDenoiser() async {}
    func unloadAll() async { unloads += 1 }
    func unloadCount() -> Int { unloads }
}

private struct StubAppleSpeechBackend: AppleSpeechFastPathBackend, Sendable {
    let available: Bool
    let shouldFailStream: Bool

    func isAvailable(localeIdentifier _: String) async -> Bool { available }

    func transcribeStream(
        _ audioStream: AsyncStream<PCMFloatChunk>,
        localeIdentifier _: String,
    ) -> AsyncThrowingStream<ASRTranscriptEvent, Error> {
        let fail = shouldFailStream
        return AsyncThrowingStream { continuation in
            let task = Task {
                for await _ in audioStream { break }
                if fail {
                    continuation.finish(
                        throwing: KithDomainError(
                            code: .providerUnavailable,
                            userFacingSummaryKey: "voice.asr.fast_path_unavailable",
                            diagnosticDetail: "Simulated SpeechAnalyzer mid-stream failure.",
                        ),
                    )
                    return
                }
                continuation.yield(.partial(text: "你好", elapsedSeconds: 0.2))
                continuation.yield(.final(text: "你好呀", confidence: 0.98, durationSeconds: 0.5))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func transcribeFinal(_ audio: PCMFloatChunk, localeIdentifier _: String) async throws -> ASRTranscriptEvent {
        if shouldFailStream {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.asr.fast_path_unavailable",
                diagnosticDetail: "Simulated SpeechAnalyzer failure.",
            )
        }
        return .final(text: "你好呀", confidence: 0.98, durationSeconds: audio.durationSeconds)
    }
}

private actor StubFallbackASREngine: StreamingASREngine {
    nonisolated let engineID = "stub.qwen3.asr"
    nonisolated let kind: VoiceEngineKind = .mlxQwen3ASR
    private let transcript: String
    private var invocations = 0

    init(transcript: String) { self.transcript = transcript }

    nonisolated func transcribeStream(
        _ audioStream: AsyncStream<PCMFloatChunk>,
        localeIdentifier: String,
    ) -> AsyncThrowingStream<ASRTranscriptEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var samples: [Float] = []
                var rate = 16000
                for await chunk in audioStream {
                    rate = chunk.sampleRate
                    samples.append(contentsOf: chunk.samples)
                }
                let finalEvent = try await self.transcribeFinal(
                    PCMFloatChunk(samples: samples, sampleRate: rate),
                    localeIdentifier: localeIdentifier,
                )
                continuation.yield(finalEvent)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func transcribeFinal(_ audio: PCMFloatChunk, localeIdentifier _: String) async throws -> ASRTranscriptEvent {
        invocations += 1
        return .final(text: transcript, confidence: 0.95, durationSeconds: audio.durationSeconds)
    }

    func unload() async {}
    func callCount() -> Int { invocations }
}
