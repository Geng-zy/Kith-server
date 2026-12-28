// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import MLX
import MLXAudioCore
import MLXAudioSTS
import MLXAudioSTT
import MLXAudioTTS
import MLXAudioVAD

/// Injectable pure-Sendable runtime backend abstracting MLX voice model lifecycle and inference.
public protocol MLXVoiceRuntimeBackend: Sendable {
    func loadModel(kind: VoiceEngineKind, from directoryURL: URL) async throws
    func transcribe(audio: PCMFloatChunk, localeIdentifier: String) async throws -> ASRTranscriptEvent
    func synthesize(request: TTSSynthesisRequest, referenceAudio: PCMFloatChunk?) async throws -> [TTSAudioChunk]
    func evaluateVAD(chunk: PCMFloatChunk) async throws -> VoiceVADDecision
    func resetVAD() async
    func predictTurnCompletion(chunk: PCMFloatChunk, threshold: Float) async throws -> SemanticTurnDecision
    func denoise(chunk: PCMFloatChunk, isLast: Bool, preferMossFormer: Bool) async throws -> PCMFloatChunk
    func resetDenoiser() async
    func unloadAll() async
}

/// Production actor isolating non-Sendable mlx-audio-swift 0.2.2 MLX Module handles cleanly under Swift 6.
public actor ProductionMLXVoiceRuntimeBackend: MLXVoiceRuntimeBackend {
    private var asrModel: Qwen3ASRModel?
    private var ttsModel: Qwen3TTSModel?
    private var vadModel: SileroVAD?
    private var smartTurnModel: SmartTurnModel?
    private var deepFilterModel: DeepFilterNetModel?
    private var deepFilterStreamer: DeepFilterNetStreamer?
    private var mossFormerModel: MossFormer2SEModel?

    public init() {}

    public func loadModel(kind: VoiceEngineKind, from directoryURL: URL) async throws {
        switch kind {
        case .mlxQwen3ASR:
            asrModel = try await Qwen3ASRModel.fromModelDirectory(directoryURL)
        case .mlxQwen3TTS:
            ttsModel = try await Qwen3TTSModel.fromModelDirectory(directoryURL)
        case .mlxSileroVAD:
            vadModel = try SileroVAD.fromModelDirectory(directoryURL)
        case .mlxSmartTurn:
            smartTurnModel = try SmartTurnModel.fromModelDirectory(directoryURL)
        case .mlxDeepFilterNet:
            let model = try DeepFilterNetModel.fromLocal(directoryURL)
            deepFilterModel = model
            deepFilterStreamer = DeepFilterNetStreamer(model: model, config: DeepFilterNetStreamingConfig())
        case .mlxMossFormer2SE:
            mossFormerModel = try MossFormer2SEModel.fromDirectory(directoryURL)
        case .appleSpeechFastPath, .cloudStreamingTTS:
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "voice.model.unsupported_local_kind",
                diagnosticDetail: "Engine kind '\(kind.rawValue)' is not a local MLX model.",
            )
        }
    }

    public func transcribe(audio: PCMFloatChunk, localeIdentifier: String) async throws -> ASRTranscriptEvent {
        guard let asrModel else {
            throw Self.notLoadedError(.mlxQwen3ASR)
        }
        let array = MLXArray(audio.samples)
        let output = asrModel.generate(audio: array, language: localeIdentifier)
        return .final(
            text: output.text,
            confidence: nil,
            durationSeconds: audio.durationSeconds,
        )
    }

    public func synthesize(
        request: TTSSynthesisRequest,
        referenceAudio: PCMFloatChunk?,
    ) async throws -> [TTSAudioChunk] {
        guard let ttsModel else {
            throw Self.notLoadedError(.mlxQwen3TTS)
        }
        let params = GenerateParameters()
        let stream: AsyncThrowingStream<AudioGeneration, Error>
        if let referenceAudio,
           let refText = request.referenceProfile?.transcriptText,
           !refText.isEmpty {
            let refTensor = MLXArray(referenceAudio.samples).materialized()
            let conditioning = try ttsModel.prepareReferenceConditioning(
                refAudio: refTensor,
                refText: refText,
                language: request.languageCode,
            )
            stream = ttsModel.generateStream(
                text: request.text,
                conditioning: conditioning,
                generationParameters: params,
            )
        } else {
            let refTensor = referenceAudio.map { MLXArray($0.samples).materialized() }
            stream = ttsModel.generateStream(
                text: request.text,
                voice: request.voiceID,
                refAudio: refTensor,
                refText: request.referenceProfile?.transcriptText,
                language: request.languageCode,
                generationParameters: params,
            )
        }

        let sampleRate = ttsModel.sampleRate
        var rawArrays: [[Float]] = []
        for try await event in stream {
            if case let .audio(materialized) = event {
                rawArrays.append(materialized.asArray(Float.self))
            }
        }
        return rawArrays.enumerated().map { index, samples in
            TTSAudioChunk(
                pcm: PCMFloatChunk(samples: samples, sampleRate: sampleRate, channels: 1),
                sentenceIndex: request.sentenceIndex,
                chunkIndex: index,
                isFinalChunkOfSentence: index == rawArrays.count - 1,
                providerID: VoiceEngineKind.mlxQwen3TTS.rawValue,
            )
        }
    }

    public func evaluateVAD(chunk: PCMFloatChunk) async throws -> VoiceVADDecision {
        guard let vadModel else {
            throw Self.notLoadedError(.mlxSileroVAD)
        }
        let probs = try vadModel.predictProba(MLXArray(chunk.samples), sampleRate: chunk.sampleRate)
        let prob = probs.max().item(Float.self)
        return VoiceVADDecision(
            speechProbability: prob,
            isSpeech: prob >= 0.5,
            timestampSeconds: chunk.timestampSeconds,
        )
    }

    public func resetVAD() async {
        // SileroVAD.predictProba is stateless per window; stateful streaming resets in Step 27b.
    }

    public func predictTurnCompletion(chunk: PCMFloatChunk, threshold: Float) async throws -> SemanticTurnDecision {
        guard let smartTurnModel else {
            throw Self.notLoadedError(.mlxSmartTurn)
        }
        let output = try smartTurnModel.predictEndpoint(
            MLXArray(chunk.samples),
            sampleRate: chunk.sampleRate,
            threshold: threshold,
        )
        return SemanticTurnDecision(
            endpointProbability: output.probability,
            isTurnComplete: output.prediction == 1,
            thresholdUsed: threshold,
        )
    }

    public func denoise(
        chunk: PCMFloatChunk,
        isLast: Bool,
        preferMossFormer: Bool,
    ) async throws -> PCMFloatChunk {
        if preferMossFormer, let mossFormerModel {
            let enhanced = try mossFormerModel.enhance(MLXArray(chunk.samples))
            eval(enhanced)
            return PCMFloatChunk(
                samples: enhanced.asArray(Float.self),
                sampleRate: chunk.sampleRate,
                channels: chunk.channels,
                timestampSeconds: chunk.timestampSeconds,
            )
        }
        guard let deepFilterStreamer else {
            throw Self.notLoadedError(.mlxDeepFilterNet)
        }
        let samples = try deepFilterStreamer.processChunk(chunk.samples, isLast: isLast)
        return PCMFloatChunk(
            samples: samples,
            sampleRate: chunk.sampleRate,
            channels: chunk.channels,
            timestampSeconds: chunk.timestampSeconds,
        )
    }

    public func resetDenoiser() async {
        deepFilterStreamer?.reset()
    }

    public func unloadAll() async {
        asrModel = nil
        ttsModel = nil
        vadModel = nil
        smartTurnModel = nil
        deepFilterStreamer = nil
        deepFilterModel = nil
        mossFormerModel = nil
    }

    private static func notLoadedError(_ kind: VoiceEngineKind) -> KithDomainError {
        KithDomainError(
            code: .providerUnavailable,
            userFacingSummaryKey: "voice.model.not_loaded",
            diagnosticDetail: "Local MLX voice model '\(kind.rawValue)' is not loaded.",
        )
    }
}
