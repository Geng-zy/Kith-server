// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import MLXAudioCore
import MLXAudioSTS
import MLXAudioSTT
import MLXAudioTTS
import MLXAudioVAD

/// Compile-time and runtime probe verifying all pinned mlx-audio-swift 0.2.2 voice modules link cleanly.
public enum MLXAudioLinkageProbe: Sendable {
    public static let linkedTypeNames: [String] = [
        String(describing: Qwen3ASRModel.self),
        String(describing: Qwen3TTSModel.self),
        String(describing: SileroVAD.self),
        String(describing: SmartTurnModel.self),
        String(describing: DeepFilterNetStreamer.self),
        String(describing: MossFormer2SEModel.self),
    ]
}

/// Pure Sendable interleaved 32-bit float PCM audio buffer chunk.
public struct PCMFloatChunk: Sendable, Equatable {
    public let samples: [Float]
    public let sampleRate: Int
    public let channels: Int
    public let timestampSeconds: Double

    public init(samples: [Float], sampleRate: Int, channels: Int = 1, timestampSeconds: Double = 0) {
        self.samples = samples
        self.sampleRate = max(1, sampleRate)
        self.channels = max(1, channels)
        self.timestampSeconds = timestampSeconds
    }

    public var frameCount: Int { samples.count / channels }
    public var durationSeconds: Double { Double(frameCount) / Double(sampleRate) }
    public var hasOnlyFiniteSamples: Bool { samples.allSatisfy(\.isFinite) }

    public var rmsAmplitude: Float {
        guard !samples.isEmpty else { return 0 }
        var sumSquares = 0.0
        for sample in samples {
            guard sample.isFinite else { return .nan }
            let value = Double(sample)
            sumSquares += value * value
        }
        return Float(sqrt(sumSquares / Double(samples.count)))
    }

    public var peakAmplitude: Float {
        guard !samples.isEmpty else { return 0 }
        var peak: Float = 0
        for sample in samples {
            guard !sample.isNaN else { return .nan }
            peak = max(peak, abs(sample))
        }
        return peak
    }

    public func isEffectivelySilent(threshold: Float = 1e-4) -> Bool {
        guard !samples.isEmpty else { return true }
        guard hasOnlyFiniteSamples else { return false }
        return rmsAmplitude < threshold
    }
}

/// Streaming ASR incremental and finalized transcript event.
public enum ASRTranscriptEvent: Sendable, Equatable, Codable {
    case partial(text: String, elapsedSeconds: Double)
    case final(text: String, confidence: Double?, durationSeconds: Double)
}

/// Streaming TTS output chunk tagged by sentence and chunk sequence indices.
public struct TTSAudioChunk: Sendable, Equatable {
    public let pcm: PCMFloatChunk
    public let sentenceIndex: Int
    public let chunkIndex: Int
    public let isFinalChunkOfSentence: Bool
    public let providerID: String

    public init(
        pcm: PCMFloatChunk, sentenceIndex: Int, chunkIndex: Int,
        isFinalChunkOfSentence: Bool, providerID: String,
    ) {
        self.pcm = pcm
        self.sentenceIndex = sentenceIndex
        self.chunkIndex = chunkIndex
        self.isFinalChunkOfSentence = isFinalChunkOfSentence
        self.providerID = providerID
    }
}

/// Objective DSP quality inspection report for a zero-shot reference vocal sample.
public struct VoiceReferenceHealthReport: Sendable, Equatable, Codable {
    public let durationSeconds: Double
    public let rmsDBFS: Double
    public let clippingRatio: Double
    public let silenceRatio: Double
    public let isUsable: Bool
    public let issues: [String]

    public init(
        durationSeconds: Double, rmsDBFS: Double, clippingRatio: Double,
        silenceRatio: Double, isUsable: Bool, issues: [String],
    ) {
        self.durationSeconds = durationSeconds
        self.rmsDBFS = rmsDBFS
        self.clippingRatio = clippingRatio
        self.silenceRatio = silenceRatio
        self.isUsable = isUsable
        self.issues = issues
    }
}

/// Validated zero-shot voice cloning reference profile bound to a safe relative audio path.
public struct VoiceReferenceProfile: Sendable, Equatable, Codable {
    public static let validSpeedRange: ClosedRange<Double> = 0.75 ... 1.35

    public let id: String
    public let displayName: String
    public let relativeAudioPath: String
    public let transcriptText: String?
    public let sampleRate: Int
    public let durationSeconds: Double
    public let speedMultiplier: Double

    public init(
        id: String, displayName: String, relativeAudioPath: String,
        transcriptText: String? = nil, sampleRate: Int, durationSeconds: Double,
        speedMultiplier: Double = 1.0,
    ) throws {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !Self.containsControlScalar(trimmedID) else {
            throw Self.invalidProfileError("VoiceReferenceProfile.id must be non-empty without control characters")
        }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !Self.containsControlScalar(trimmedName) else {
            throw Self
                .invalidProfileError("VoiceReferenceProfile.displayName must be non-empty without control characters")
        }
        guard Self.isSafeRelativeAudioPath(relativeAudioPath) else {
            throw Self.invalidProfileError("VoiceReferenceProfile.relativeAudioPath violates relative path safety")
        }
        guard sampleRate > 0, durationSeconds.isFinite, durationSeconds > 0 else {
            throw Self.invalidProfileError("VoiceReferenceProfile sampleRate and durationSeconds must be positive")
        }
        guard speedMultiplier.isFinite, Self.validSpeedRange.contains(speedMultiplier) else {
            throw Self.invalidProfileError("VoiceReferenceProfile.speedMultiplier must lie within 0.75...1.35")
        }
        self.id = trimmedID
        self.displayName = trimmedName
        self.relativeAudioPath = relativeAudioPath
        self.transcriptText = transcriptText
        self.sampleRate = sampleRate
        self.durationSeconds = durationSeconds
        self.speedMultiplier = speedMultiplier
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: c.decode(String.self, forKey: .id),
            displayName: c.decode(String.self, forKey: .displayName),
            relativeAudioPath: c.decode(String.self, forKey: .relativeAudioPath),
            transcriptText: c.decodeIfPresent(String.self, forKey: .transcriptText),
            sampleRate: c.decode(Int.self, forKey: .sampleRate),
            durationSeconds: c.decode(Double.self, forKey: .durationSeconds),
            speedMultiplier: c.decode(Double.self, forKey: .speedMultiplier),
        )
    }

    private static func containsControlScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || (0x80 ... 0x9F).contains($0.value) }
    }

    private static func isSafeRelativeAudioPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !containsControlScalar(path) else {
            return false
        }
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func invalidProfileError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "voice.reference.invalid_profile",
            diagnosticDetail: detail,
        )
    }
}

/// Synthesis request payload for local MLX or cloud streaming TTS engines.
public struct TTSSynthesisRequest: Sendable, Equatable {
    public let text: String
    public let sentenceIndex: Int
    public let voiceID: String?
    public let referenceProfile: VoiceReferenceProfile?
    public let speedMultiplier: Double
    public let languageCode: String?

    public init(
        text: String, sentenceIndex: Int = 0, voiceID: String? = nil,
        referenceProfile: VoiceReferenceProfile? = nil, speedMultiplier: Double = 1.0,
        languageCode: String? = nil,
    ) {
        self.text = text
        self.sentenceIndex = sentenceIndex
        self.voiceID = voiceID
        self.referenceProfile = referenceProfile
        let bounds = VoiceReferenceProfile.validSpeedRange
        self.speedMultiplier = speedMultiplier.isFinite
            ? min(max(speedMultiplier, bounds.lowerBound), bounds.upperBound)
            : 1.0
        self.languageCode = languageCode
    }
}

/// Single-chunk voice activity detector decision.
public struct VoiceVADDecision: Sendable, Equatable {
    public let speechProbability: Float
    public let isSpeech: Bool
    public let timestampSeconds: Double

    public init(speechProbability: Float, isSpeech: Bool, timestampSeconds: Double) {
        self.speechProbability = speechProbability
        self.isSpeech = isSpeech
        self.timestampSeconds = timestampSeconds
    }
}

/// Semantic turn-completion endpoint decision (SmartTurn).
public struct SemanticTurnDecision: Sendable, Equatable {
    public let endpointProbability: Float
    public let isTurnComplete: Bool
    public let thresholdUsed: Float

    public init(endpointProbability: Float, isTurnComplete: Bool, thresholdUsed: Float) {
        self.endpointProbability = endpointProbability
        self.isTurnComplete = isTurnComplete
        self.thresholdUsed = thresholdUsed
    }
}

/// Canonical identifier for local Apple/MLX and cloud voice subsystem engines.
public enum VoiceEngineKind: String, Sendable, Equatable, Codable {
    case appleSpeechFastPath = "apple_speech_fast_path"
    case mlxQwen3ASR = "mlx_qwen3_asr"
    case mlxQwen3TTS = "mlx_qwen3_tts"
    case cloudStreamingTTS = "cloud_streaming_tts"
    case mlxSileroVAD = "mlx_silero_vad"
    case mlxSmartTurn = "mlx_smart_turn"
    case mlxDeepFilterNet = "mlx_deep_filter_net"
    case mlxMossFormer2SE = "mlx_moss_former2_se"
}

/// Lifecycle and quarantine state for on-device MLX voice model weights.
public enum VoiceModelHealthState: Sendable, Equatable, Codable {
    case ready
    case unloaded
    case quarantined(quarantinePath: String, reason: String)
}

/// Minimal streaming ASR engine boundary (Apple SpeechAnalyzer or MLX Qwen3-ASR).
public protocol StreamingASREngine: Sendable {
    var engineID: String { get }
    var kind: VoiceEngineKind { get }
    func transcribeStream(_ audioStream: AsyncStream<PCMFloatChunk>, localeIdentifier: String)
        -> AsyncThrowingStream<ASRTranscriptEvent, Error>
    func transcribeFinal(_ audio: PCMFloatChunk, localeIdentifier: String) async throws -> ASRTranscriptEvent
    func unload() async
}

/// Minimal streaming TTS engine boundary (MLX Qwen3-TTS or cloud streaming TTS).
public protocol StreamingTTSEngine: Sendable {
    var engineID: String { get }
    var kind: VoiceEngineKind { get }
    func synthesizeStream(_ request: TTSSynthesisRequest) -> AsyncThrowingStream<TTSAudioChunk, Error>
    func unload() async
}

/// Minimal frame-level voice activity detector boundary (MLX SileroVAD / FSMNVAD).
public protocol VoiceActivityDetector: Sendable {
    func evaluate(_ chunk: PCMFloatChunk) async throws -> VoiceVADDecision
    func reset() async
}

/// Minimal semantic turn-completion detector boundary (MLX SmartTurnModel).
public protocol SemanticTurnDetector: Sendable {
    func predictTurnCompletion(_ chunk: PCMFloatChunk, threshold: Float) async throws -> SemanticTurnDecision
    func reset() async
}

/// Minimal real-time single-stage audio denoiser boundary (DeepFilterNet / MossFormer2SE).
public protocol AudioDenoiser: Sendable {
    func process(_ chunk: PCMFloatChunk, isLast: Bool) async throws -> PCMFloatChunk
    func reset() async
}
