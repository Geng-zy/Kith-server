// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Active synthesis track selection for `DualTrackTTSRouter`.
public enum TTSTrackKind: String, Sendable, Equatable, Codable {
    case localMLX = "local_mlx"
    case cloudStreaming = "cloud_streaming"
}

/// Hot-swappable TTS routing parameters snapshotted at each sentence boundary.
public struct TTSRouteConfiguration: Sendable, Equatable, Codable {
    public let activeTrack: TTSTrackKind
    public let voiceID: String?
    public let referenceProfile: VoiceReferenceProfile?
    public let speedMultiplier: Double
    public let languageCode: String?
    public let enableAutoFallback: Bool

    public init(
        activeTrack: TTSTrackKind = .localMLX,
        voiceID: String? = nil,
        referenceProfile: VoiceReferenceProfile? = nil,
        speedMultiplier: Double = 1.0,
        languageCode: String? = "zh-CN",
        enableAutoFallback: Bool = true,
    ) {
        self.activeTrack = activeTrack
        self.voiceID = voiceID
        self.referenceProfile = referenceProfile
        let bounds = VoiceReferenceProfile.validSpeedRange
        self.speedMultiplier = speedMultiplier.isFinite
            ? min(max(speedMultiplier, bounds.lowerBound), bounds.upperBound)
            : 1.0
        self.languageCode = languageCode
        self.enableAutoFallback = enableAutoFallback
    }
}

/// Result of a closed-loop TTS → 16kHz PCM → ASR verification check.
public struct TTSASRSelfCheckReport: Sendable, Equatable, Codable {
    public let said: String
    public let heard: String
    public let providerID: String
    public let asrEngineID: String
    public let latencyMs: Int
    public let matched: Bool
    public let generatedDurationSeconds: Double

    public init(
        said: String,
        heard: String,
        providerID: String,
        asrEngineID: String,
        latencyMs: Int,
        matched: Bool,
        generatedDurationSeconds: Double,
    ) {
        self.said = said
        self.heard = heard
        self.providerID = providerID
        self.asrEngineID = asrEngineID
        self.latencyMs = latencyMs
        self.matched = matched
        self.generatedDurationSeconds = generatedDurationSeconds
    }
}

/// Dual-track streaming TTS router supporting sentence-boundary seamless hot-switching,
/// single-track failure fallback, reference vocal health inspection, and TTS→ASR self-check.
public actor DualTrackTTSRouter {
    private struct SentenceRouteSnapshot: Sendable {
        let primary: any StreamingTTSEngine
        let fallback: (any StreamingTTSEngine)?
        let configuration: TTSRouteConfiguration
    }

    private let localEngine: any StreamingTTSEngine
    private var cloudEngine: (any StreamingTTSEngine)?
    private var configuration: TTSRouteConfiguration
    private let clock: @Sendable () -> Date

    public init(
        localEngine: any StreamingTTSEngine,
        cloudEngine: (any StreamingTTSEngine)? = nil,
        configuration: TTSRouteConfiguration = .init(),
        clock: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.localEngine = localEngine
        self.cloudEngine = cloudEngine
        self.configuration = configuration
        self.clock = clock
    }

    // MARK: - Atomic Hot-Switch Controls

    public func currentConfiguration() -> TTSRouteConfiguration { configuration }

    public func switchTrack(to track: TTSTrackKind) {
        configuration = TTSRouteConfiguration(
            activeTrack: track,
            voiceID: configuration.voiceID,
            referenceProfile: configuration.referenceProfile,
            speedMultiplier: configuration.speedMultiplier,
            languageCode: configuration.languageCode,
            enableAutoFallback: configuration.enableAutoFallback,
        )
    }

    public func updateConfiguration(_ newConfiguration: TTSRouteConfiguration) {
        configuration = newConfiguration
    }

    public func updateCloudEngine(_ newCloudEngine: (any StreamingTTSEngine)?) {
        cloudEngine = newCloudEngine
    }

    // MARK: - Sentence-Boundary Streaming Synthesis

    /// Synthesizes one sentence using the track/voice/speed snapshotted at sentence launch.
    /// Any `switchTrack` or `updateConfiguration` calls mid-sentence take effect cleanly on sentence `N+1`.
    public nonisolated func synthesizeSentence(
        _ text: String,
        sentenceIndex: Int,
    ) -> AsyncThrowingStream<TTSAudioChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let snapshot = try await self.snapshotForSentence()
                    let request = TTSSynthesisRequest(
                        text: text,
                        sentenceIndex: sentenceIndex,
                        voiceID: snapshot.configuration.voiceID,
                        referenceProfile: snapshot.configuration.referenceProfile,
                        speedMultiplier: snapshot.configuration.speedMultiplier,
                        languageCode: snapshot.configuration.languageCode,
                    )
                    var emittedCount = 0
                    do {
                        for try await chunk in snapshot.primary.synthesizeStream(request) {
                            try Task.checkCancellation()
                            emittedCount += 1
                            continuation.yield(chunk)
                        }
                        continuation.finish()
                    } catch {
                        guard emittedCount == 0, let fallback = snapshot.fallback else {
                            throw error
                        }
                        for try await chunk in fallback.synthesizeStream(request) {
                            try Task.checkCancellation()
                            continuation.yield(chunk)
                        }
                        continuation.finish()
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Reference Inspection & Closed-Loop Self-Check

    /// Runs pure-math quality inspection (duration, RMS, clipping, silence, NaN) on a reference vocal sample.
    public nonisolated func inspectReferenceAudio(_ pcm: PCMFloatChunk) -> VoiceReferenceHealthReport {
        VoiceReferenceAnalyzer.analyze(pcm: pcm)
    }

    /// Synthesizes `phrase` on the active TTS track, resamples to 16kHz mono PCM, and verifies round-trip ASR.
    public func runClosedLoopSelfCheck(
        phrase: String = "你好，小栖语音链路自检正常。",
        asrEngine: any StreamingASREngine,
        localeIdentifier: String = "zh-CN",
    ) async throws -> TTSASRSelfCheckReport {
        let startedAt = clock()
        var collectedChunks: [TTSAudioChunk] = []
        for try await chunk in synthesizeSentence(phrase, sentenceIndex: 0) {
            collectedChunks.append(chunk)
        }
        guard let firstChunk = collectedChunks.first else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.selfcheck.empty_tts",
                diagnosticDetail: "TTS produced zero audio chunks during closed-loop self-check.",
            )
        }

        let resampled16k = Self.mergeAndResampleToMono16k(chunks: collectedChunks)
        guard !resampled16k.samples.isEmpty, resampled16k.hasOnlyFiniteSamples else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.selfcheck.invalid_audio",
                diagnosticDetail: "Merged TTS audio was empty or non-finite during closed-loop self-check.",
            )
        }

        let asrEvent = try await asrEngine.transcribeFinal(resampled16k, localeIdentifier: localeIdentifier)
        let heardText: String = switch asrEvent {
        case let .partial(text, _): text
        case let .final(text, _, _): text
        }
        let endedAt = clock()
        let latencyMs = max(0, Int((endedAt.timeIntervalSince(startedAt) * 1000.0).rounded()))

        let normSaid = Self.normalizeForComparison(phrase)
        let normHeard = Self.normalizeForComparison(heardText)
        let matched = !normSaid.isEmpty && normSaid == normHeard

        return TTSASRSelfCheckReport(
            said: phrase,
            heard: heardText,
            providerID: firstChunk.providerID,
            asrEngineID: asrEngine.engineID,
            latencyMs: latencyMs,
            matched: matched,
            generatedDurationSeconds: resampled16k.durationSeconds,
        )
    }

    // MARK: - Internal Routing & Resampling

    private func snapshotForSentence() throws -> SentenceRouteSnapshot {
        switch configuration.activeTrack {
        case .localMLX:
            return SentenceRouteSnapshot(
                primary: localEngine,
                fallback: configuration.enableAutoFallback ? cloudEngine : nil,
                configuration: configuration,
            )
        case .cloudStreaming:
            if let cloudEngine {
                return SentenceRouteSnapshot(
                    primary: cloudEngine,
                    fallback: configuration.enableAutoFallback ? localEngine : nil,
                    configuration: configuration,
                )
            }
            if configuration.enableAutoFallback {
                return SentenceRouteSnapshot(
                    primary: localEngine,
                    fallback: nil,
                    configuration: configuration,
                )
            }
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.tts.cloud_unconfigured",
                diagnosticDetail: "Cloud TTS track selected without a configured cloud engine.",
            )
        }
    }

    static func mergeAndResampleToMono16k(chunks: [TTSAudioChunk]) -> PCMFloatChunk {
        let targetRate = 16000
        var outputSamples: [Float] = []
        for chunk in chunks {
            let mono = downmixToMono(chunk.pcm)
            if chunk.pcm.sampleRate == targetRate {
                outputSamples.append(contentsOf: mono)
            } else {
                outputSamples.append(
                    contentsOf: linearResample(mono, fromRate: chunk.pcm.sampleRate, toRate: targetRate),
                )
            }
        }
        return PCMFloatChunk(samples: outputSamples, sampleRate: targetRate, channels: 1)
    }

    private static func downmixToMono(_ pcm: PCMFloatChunk) -> [Float] {
        guard pcm.channels > 1 else { return pcm.samples }
        let frames = pcm.frameCount
        var mono = [Float]()
        mono.reserveCapacity(frames)
        let invChannels = 1.0 / Float(pcm.channels)
        for frame in 0 ..< frames {
            var sum: Float = 0
            let base = frame * pcm.channels
            for ch in 0 ..< pcm.channels {
                sum += pcm.samples[base + ch]
            }
            mono.append(sum * invChannels)
        }
        return mono
    }

    private static func linearResample(_ samples: [Float], fromRate: Int, toRate: Int) -> [Float] {
        guard !samples.isEmpty, fromRate > 0, toRate > 0 else { return [] }
        let targetCount = max(1, Int((Double(samples.count) * Double(toRate) / Double(fromRate)).rounded()))
        guard samples.count > 1, targetCount > 1 else { return [samples[0]] }
        let ratio = Double(samples.count - 1) / Double(targetCount - 1)
        var resampled = [Float]()
        resampled.reserveCapacity(targetCount)
        for index in 0 ..< targetCount {
            let srcPos = Double(index) * ratio
            let low = Int(srcPos)
            let high = min(low + 1, samples.count - 1)
            let frac = Float(srcPos - Double(low))
            resampled.append(samples[low] * (1.0 - frac) + samples[high] * frac)
        }
        return resampled
    }

    private static func normalizeForComparison(_ text: String) -> String {
        text.lowercased().unicodeScalars
            .filter {
                !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
            }
            .map(String.init)
            .joined()
    }
}
