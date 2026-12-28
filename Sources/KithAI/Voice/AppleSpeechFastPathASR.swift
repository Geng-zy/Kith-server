// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AVFAudio
import CoreMedia
import Foundation
import KithContracts
#if canImport(Speech)
    import Speech
#endif

/// Injectable pure-Sendable backend abstracting macOS 26+ SpeechAnalyzer streaming ASR.
public protocol AppleSpeechFastPathBackend: Sendable {
    func isAvailable(localeIdentifier: String) async -> Bool
    func transcribeStream(
        _ audioStream: AsyncStream<PCMFloatChunk>,
        localeIdentifier: String,
    ) -> AsyncThrowingStream<ASRTranscriptEvent, Error>
    func transcribeFinal(
        _ audio: PCMFloatChunk,
        localeIdentifier: String,
    ) async throws -> ASRTranscriptEvent
}

/// Production macOS 26+ SpeechAnalyzer + SpeechTranscriber fast-path backend (zero warnings on macOS 15 target).
public struct SystemAppleSpeechFastPathBackend: AppleSpeechFastPathBackend, Sendable {
    public init() {}

    public func isAvailable(localeIdentifier: String) async -> Bool {
        #if canImport(Speech)
            if #available(macOS 26.0, *) {
                guard SpeechTranscriber.isAvailable else { return false }
                let requested = Locale(identifier: localeIdentifier)
                guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
                    return false
                }
                let installed = await SpeechTranscriber.installedLocales
                return installed.contains { $0.identifier == supported.identifier }
            }
        #endif
        return false
    }

    public func transcribeStream(
        _ audioStream: AsyncStream<PCMFloatChunk>,
        localeIdentifier: String,
    ) -> AsyncThrowingStream<ASRTranscriptEvent, Error> {
        #if canImport(Speech)
            if #available(macOS 26.0, *) {
                return AsyncThrowingStream { continuation in
                    let task = Task {
                        do {
                            try await Self.runSpeechAnalyzerStream(
                                audioStream: audioStream,
                                localeIdentifier: localeIdentifier,
                                yield: { continuation.yield($0) },
                            )
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
            }
        #endif
        return AsyncThrowingStream { continuation in
            continuation.finish(throwing: Self.unavailableError("SpeechAnalyzer requires macOS 26.0 or newer."))
        }
    }

    public func transcribeFinal(
        _ audio: PCMFloatChunk,
        localeIdentifier: String,
    ) async throws -> ASRTranscriptEvent {
        let singleStream = AsyncStream<PCMFloatChunk> { continuation in
            continuation.yield(audio)
            continuation.finish()
        }
        var latestText = ""
        var finalEvent: ASRTranscriptEvent?
        for try await event in transcribeStream(singleStream, localeIdentifier: localeIdentifier) {
            switch event {
            case let .partial(text, _):
                latestText = text
            case .final:
                finalEvent = event
            }
        }
        return finalEvent ?? .final(text: latestText, confidence: nil, durationSeconds: audio.durationSeconds)
    }

    #if canImport(Speech)
        @available(macOS 26.0, *)
        private static func runSpeechAnalyzerStream(
            audioStream: AsyncStream<PCMFloatChunk>,
            localeIdentifier: String,
            yield: @escaping @Sendable (ASRTranscriptEvent) -> Void,
        ) async throws {
            let requested = Locale(identifier: localeIdentifier)
            guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
                throw unavailableError("Unsupported SpeechTranscriber locale: \(localeIdentifier)")
            }
            let transcriber = SpeechTranscriber(locale: resolved, preset: .progressiveTranscription)
            let analyzer = SpeechAnalyzer(modules: [transcriber])

            let inputStream = AsyncStream<AnalyzerInput> { continuation in
                let feedTask = Task {
                    for await chunk in audioStream {
                        if let input = makeAnalyzerInput(from: chunk) {
                            continuation.yield(input)
                        }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in feedTask.cancel() }
            }

            async let analysisCompletion = analyzer.analyzeSequence(inputStream)
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                if result.isFinal {
                    let duration = CMTimeGetSeconds(result.range.duration)
                    yield(.final(
                        text: text,
                        confidence: nil,
                        durationSeconds: duration.isFinite ? max(0, duration) : 0,
                    ))
                } else {
                    let elapsed = CMTimeGetSeconds(result.range.end)
                    yield(.partial(text: text, elapsedSeconds: elapsed.isFinite ? max(0, elapsed) : 0))
                }
            }
            _ = try await analysisCompletion
        }

        @available(macOS 26.0, *)
        private static func makeAnalyzerInput(from chunk: PCMFloatChunk) -> AnalyzerInput? {
            guard !chunk.samples.isEmpty, chunk.hasOnlyFiniteSamples, let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(chunk.sampleRate),
                channels: AVAudioChannelCount(chunk.channels),
                interleaved: false,
            ) else { return nil }
            let frames = AVAudioFrameCount(chunk.frameCount)
            guard frames > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let channelData = buffer.floatChannelData
            else { return nil }
            buffer.frameLength = frames
            for channel in 0 ..< chunk.channels {
                let destination = channelData[channel]
                for frame in 0 ..< chunk.frameCount {
                    destination[frame] = chunk.samples[frame * chunk.channels + channel]
                }
            }
            return AnalyzerInput(buffer: buffer)
        }
    #endif

    private static func unavailableError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .providerUnavailable,
            userFacingSummaryKey: "voice.asr.fast_path_unavailable",
            diagnosticDetail: detail,
        )
    }
}

/// On-device macOS 26+ SpeechAnalyzer fast-path ASR with seamless fallback to Qwen3-ASR.
public actor AppleSpeechFastPathASR: StreamingASREngine {
    public let engineID: String
    public let kind: VoiceEngineKind = .appleSpeechFastPath
    private let backend: any AppleSpeechFastPathBackend
    private let fallbackEngine: (any StreamingASREngine)?

    public init(
        engineID: String = "apple.speech.fast-path",
        backend: any AppleSpeechFastPathBackend = SystemAppleSpeechFastPathBackend(),
        fallbackEngine: (any StreamingASREngine)? = nil,
    ) {
        self.engineID = engineID
        self.backend = backend
        self.fallbackEngine = fallbackEngine
    }

    public func isFastPathAvailable(localeIdentifier: String) async -> Bool {
        await backend.isAvailable(localeIdentifier: localeIdentifier)
    }

    public nonisolated func transcribeStream(
        _ audioStream: AsyncStream<PCMFloatChunk>,
        localeIdentifier: String,
    ) -> AsyncThrowingStream<ASRTranscriptEvent, Error> {
        let backend = backend
        let fallbackEngine = fallbackEngine
        return AsyncThrowingStream { continuation in
            let task = Task {
                let available = await backend.isAvailable(localeIdentifier: localeIdentifier)
                if !available {
                    await Self.runFallbackStream(
                        audioStream: audioStream,
                        localeIdentifier: localeIdentifier,
                        fallbackEngine: fallbackEngine,
                        reason: "Apple SpeechAnalyzer fast path unavailable for locale '\(localeIdentifier)'.",
                        continuation: continuation,
                    )
                    return
                }

                let buffer = PCMChunkReplayBuffer()
                let (teeStream, teeContinuation) = AsyncStream.makeStream(of: PCMFloatChunk.self)
                let pumpTask = Task {
                    for await chunk in audioStream {
                        await buffer.append(chunk)
                        teeContinuation.yield(chunk)
                    }
                    teeContinuation.finish()
                }
                defer { pumpTask.cancel() }

                do {
                    for try await event in backend.transcribeStream(teeStream, localeIdentifier: localeIdentifier) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    guard let fallbackEngine else {
                        continuation.finish(throwing: error)
                        return
                    }
                    // Drain any remaining inbound chunks into the replay buffer before switching to fallback.
                    await pumpTask.value
                    let replayChunks = await buffer.snapshot()
                    let replayStream = AsyncStream<PCMFloatChunk> { replayContinuation in
                        for chunk in replayChunks {
                            replayContinuation.yield(chunk)
                        }
                        replayContinuation.finish()
                    }
                    await Self.runFallbackStream(
                        audioStream: replayStream,
                        localeIdentifier: localeIdentifier,
                        fallbackEngine: fallbackEngine,
                        reason: "\(error)",
                        continuation: continuation,
                    )
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func transcribeFinal(
        _ audio: PCMFloatChunk,
        localeIdentifier: String,
    ) async throws -> ASRTranscriptEvent {
        if await backend.isAvailable(localeIdentifier: localeIdentifier) {
            do {
                return try await backend.transcribeFinal(audio, localeIdentifier: localeIdentifier)
            } catch {
                if let fallbackEngine {
                    return try await fallbackEngine.transcribeFinal(audio, localeIdentifier: localeIdentifier)
                }
                throw error
            }
        }
        guard let fallbackEngine else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.asr.fast_path_unavailable",
                diagnosticDetail: "Apple SpeechAnalyzer fast path unavailable and no fallback ASR configured.",
            )
        }
        return try await fallbackEngine.transcribeFinal(audio, localeIdentifier: localeIdentifier)
    }

    public func unload() async {
        await fallbackEngine?.unload()
    }

    private static func runFallbackStream(
        audioStream: AsyncStream<PCMFloatChunk>,
        localeIdentifier: String,
        fallbackEngine: (any StreamingASREngine)?,
        reason: String,
        continuation: AsyncThrowingStream<ASRTranscriptEvent, Error>.Continuation,
    ) async {
        guard let fallbackEngine else {
            continuation.finish(
                throwing: KithDomainError(
                    code: .providerUnavailable,
                    userFacingSummaryKey: "voice.asr.fast_path_unavailable",
                    diagnosticDetail: reason,
                ),
            )
            return
        }
        do {
            for try await event in fallbackEngine.transcribeStream(audioStream, localeIdentifier: localeIdentifier) {
                continuation.yield(event)
            }
            continuation.finish()
        } catch {
            continuation.finish(throwing: error)
        }
    }
}

private actor PCMChunkReplayBuffer {
    private var chunks: [PCMFloatChunk] = []

    func append(_ chunk: PCMFloatChunk) {
        chunks.append(chunk)
    }

    func snapshot() -> [PCMFloatChunk] {
        chunks
    }
}
