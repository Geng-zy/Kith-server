// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore
import MLX

/// Managed hub coordinating local mlx-audio-swift 0.2.2 voice models, corrupted/poisoned
/// weight auto-quarantine, and HardwareMemoryGovernor pressure eviction.
public actor MLXVoiceEngineHub {
    private let paths: KithPaths
    private let modelRelativeDirs: [VoiceEngineKind: String]
    private let backend: any MLXVoiceRuntimeBackend
    private let cacheClearer: @Sendable () -> Void
    private let clock: @Sendable () -> Date
    private var healthStates: [VoiceEngineKind: VoiceModelHealthState] = [:]

    public init(
        paths: KithPaths,
        modelRelativeDirs: [VoiceEngineKind: String],
        backend: any MLXVoiceRuntimeBackend = ProductionMLXVoiceRuntimeBackend(),
        cacheClearer: @escaping @Sendable () -> Void = { MLX.Memory.clearCache() },
        clock: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.paths = paths
        self.modelRelativeDirs = modelRelativeDirs
        self.backend = backend
        self.cacheClearer = cacheClearer
        self.clock = clock
    }

    /// Returns the current health/quarantine state for a managed voice model kind.
    public func healthState(for kind: VoiceEngineKind) -> VoiceModelHealthState {
        healthStates[kind] ?? .unloaded
    }

    /// Validates and loads the model directory for `kind`, auto-quarantining corrupted directories.
    public func ensureLoaded(_ kind: VoiceEngineKind) async throws {
        if case .ready = healthStates[kind] {
            return
        }
        if case let .quarantined(quarantinePath, reason) = healthStates[kind] {
            throw Self.providerError("Model '\(kind.rawValue)' is quarantined at \(quarantinePath): \(reason)")
        }
        guard let relativeDir = modelRelativeDirs[kind] else {
            throw Self.providerError("No local model directory configured for '\(kind.rawValue)'.")
        }

        let validatedURL: URL
        do {
            validatedURL = try VoiceModelQuarantineStore.validateModelDirectory(
                relativeDir: relativeDir,
                in: paths,
            )
        } catch let error as KithDomainError where error.code == .securityPathTraversal {
            throw error
        } catch {
            try quarantineIfDirectoryPresent(kind: kind, relativeDir: relativeDir, reason: "\(error)")
            throw Self.providerError("Validation failed for '\(kind.rawValue)': \(error)")
        }

        do {
            try await backend.loadModel(kind: kind, from: validatedURL)
            healthStates[kind] = .ready
        } catch {
            try quarantineIfDirectoryPresent(kind: kind, relativeDir: relativeDir, reason: "Load failed: \(error)")
            throw Self.providerError("Failed to load '\(kind.rawValue)': \(error)")
        }
    }

    /// Runs local MLX ASR transcription on a complete PCM chunk.
    public func transcribeFinal(
        _ audio: PCMFloatChunk,
        localeIdentifier: String,
    ) async throws -> ASRTranscriptEvent {
        try await ensureLoaded(.mlxQwen3ASR)
        return try await backend.transcribe(audio: audio, localeIdentifier: localeIdentifier)
    }

    /// Runs local MLX TTS synthesis and auto-quarantines the model if any NaN/Inf samples emerge.
    public func synthesize(
        _ request: TTSSynthesisRequest,
        referenceAudio: PCMFloatChunk? = nil,
    ) async throws -> [TTSAudioChunk] {
        try await ensureLoaded(.mlxQwen3TTS)
        let chunks = try await backend.synthesize(request: request, referenceAudio: referenceAudio)
        if chunks.contains(where: { !$0.pcm.hasOnlyFiniteSamples }) {
            await quarantinePoisonedModel(
                kind: .mlxQwen3TTS,
                reason: "Poisoned non-finite (NaN/Inf) PCM output detected during TTS synthesis.",
            )
            throw Self.providerError("TTS model produced non-finite samples and was quarantined.")
        }
        return chunks
    }

    /// Evaluates frame-level speech probability via local SileroVAD and guards finite outputs.
    public func evaluateVAD(_ chunk: PCMFloatChunk) async throws -> VoiceVADDecision {
        try await ensureLoaded(.mlxSileroVAD)
        let decision = try await backend.evaluateVAD(chunk: chunk)
        guard decision.speechProbability.isFinite else {
            await quarantinePoisonedModel(
                kind: .mlxSileroVAD,
                reason: "Poisoned non-finite VAD speechProbability detected.",
            )
            throw Self.providerError("VAD model produced non-finite output and was quarantined.")
        }
        return decision
    }

    public func resetVAD() async {
        await backend.resetVAD()
    }

    /// Predicts semantic turn completion via local SmartTurnModel and guards finite outputs.
    public func predictTurnCompletion(
        _ chunk: PCMFloatChunk,
        threshold: Float,
    ) async throws -> SemanticTurnDecision {
        try await ensureLoaded(.mlxSmartTurn)
        let decision = try await backend.predictTurnCompletion(chunk: chunk, threshold: threshold)
        guard decision.endpointProbability.isFinite else {
            await quarantinePoisonedModel(
                kind: .mlxSmartTurn,
                reason: "Poisoned non-finite SmartTurn endpointProbability detected.",
            )
            throw Self.providerError("SmartTurn model produced non-finite output and was quarantined.")
        }
        return decision
    }

    /// Runs single-stage audio denoising (DeepFilterNet or MossFormer2SE) and guards finite samples.
    public func denoise(
        _ chunk: PCMFloatChunk,
        isLast: Bool,
        preferMossFormer: Bool = false,
    ) async throws -> PCMFloatChunk {
        let targetKind: VoiceEngineKind = preferMossFormer ? .mlxMossFormer2SE : .mlxDeepFilterNet
        try await ensureLoaded(targetKind)
        let denoised = try await backend.denoise(
            chunk: chunk,
            isLast: isLast,
            preferMossFormer: preferMossFormer,
        )
        guard denoised.hasOnlyFiniteSamples else {
            await quarantinePoisonedModel(
                kind: targetKind,
                reason: "Poisoned non-finite PCM samples emitted by audio denoiser.",
            )
            throw Self.providerError("Audio denoiser produced non-finite samples and was quarantined.")
        }
        return denoised
    }

    public func resetDenoiser() async {
        await backend.resetDenoiser()
    }

    /// Unloads every resident MLX voice model handle and clears MLX GPU cache while keeping quarantines intact.
    public func unloadAll() async {
        await backend.unloadAll()
        for (kind, state) in healthStates where state == .ready {
            healthStates[kind] = .unloaded
        }
        cacheClearer()
    }

    /// Registers an automatic memory-pressure eviction hook with `HardwareMemoryGovernor`.
    public func registerWithMemoryGovernor(_ governor: HardwareMemoryGovernor) async -> UUID {
        let token = UUID()
        let handlerID = Self.reclaimHandlerID(for: token)
        await governor.registerReclaimHandler(id: handlerID) { [weak self] _ in
            await self?.unloadAll()
        }
        return token
    }

    /// Unregisters a previously registered memory-pressure eviction hook.
    public func unregisterFromMemoryGovernor(_ governor: HardwareMemoryGovernor, token: UUID) async {
        await governor.unregisterReclaimHandler(id: Self.reclaimHandlerID(for: token))
    }

    // MARK: - Quarantine Helpers

    private func quarantineIfDirectoryPresent(
        kind: VoiceEngineKind,
        relativeDir: String,
        reason: String,
    ) throws {
        let candidate = paths.mlxModelsDir.appendingPathComponent(relativeDir, isDirectory: true)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
            let state = try VoiceModelQuarantineStore.quarantineCorruptedDirectory(
                relativeDir: relativeDir,
                reason: reason,
                in: paths,
                now: clock(),
            )
            healthStates[kind] = state
        } else {
            healthStates[kind] = .unloaded
        }
        cacheClearer()
    }

    private func quarantinePoisonedModel(kind: VoiceEngineKind, reason: String) async {
        await backend.unloadAll()
        for (otherKind, state) in healthStates where state == .ready {
            healthStates[otherKind] = .unloaded
        }
        if let relativeDir = modelRelativeDirs[kind] {
            do {
                try quarantineIfDirectoryPresent(kind: kind, relativeDir: relativeDir, reason: reason)
                return
            } catch {
                healthStates[kind] = .quarantined(quarantinePath: relativeDir, reason: reason)
            }
        } else {
            healthStates[kind] = .quarantined(quarantinePath: kind.rawValue, reason: reason)
        }
        cacheClearer()
    }

    private static func reclaimHandlerID(for token: UUID) -> String {
        "kith.voice.mlx-hub.\(token.uuidString)"
    }

    private static func providerError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .providerUnavailable,
            userFacingSummaryKey: "voice.model.unavailable",
            diagnosticDetail: detail,
        )
    }
}

/// Thin `StreamingASREngine` adapter backed by `MLXVoiceEngineHub`.
public struct MLXVoiceHubASRAdapter: StreamingASREngine, Sendable {
    public let engineID: String
    public let kind: VoiceEngineKind = .mlxQwen3ASR
    private let hub: MLXVoiceEngineHub

    public init(engineID: String = "mlx.qwen3.asr", hub: MLXVoiceEngineHub) {
        self.engineID = engineID
        self.hub = hub
    }

    public func transcribeStream(
        _ audioStream: AsyncStream<PCMFloatChunk>,
        localeIdentifier: String,
    ) -> AsyncThrowingStream<ASRTranscriptEvent, Error> {
        let hub = hub
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var mergedSamples: [Float] = []
                    var sampleRate = 16000
                    var channels = 1
                    for await chunk in audioStream {
                        sampleRate = chunk.sampleRate
                        channels = chunk.channels
                        mergedSamples.append(contentsOf: chunk.samples)
                    }
                    let combined = PCMFloatChunk(
                        samples: mergedSamples,
                        sampleRate: sampleRate,
                        channels: channels,
                    )
                    let finalEvent = try await hub.transcribeFinal(combined, localeIdentifier: localeIdentifier)
                    continuation.yield(finalEvent)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func transcribeFinal(
        _ audio: PCMFloatChunk,
        localeIdentifier: String,
    ) async throws -> ASRTranscriptEvent {
        try await hub.transcribeFinal(audio, localeIdentifier: localeIdentifier)
    }

    public func unload() async {
        await hub.unloadAll()
    }
}

/// Thin `StreamingTTSEngine` adapter backed by `MLXVoiceEngineHub`.
public struct MLXVoiceHubTTSAdapter: StreamingTTSEngine, Sendable {
    public let engineID: String
    public let kind: VoiceEngineKind = .mlxQwen3TTS
    private let hub: MLXVoiceEngineHub

    public init(engineID: String = "mlx.qwen3.tts", hub: MLXVoiceEngineHub) {
        self.engineID = engineID
        self.hub = hub
    }

    public func synthesizeStream(_ request: TTSSynthesisRequest) -> AsyncThrowingStream<TTSAudioChunk, Error> {
        let hub = hub
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let chunks = try await hub.synthesize(request)
                    for chunk in chunks {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func unload() async {
        await hub.unloadAll()
    }
}

/// Thin `VoiceActivityDetector`, `SemanticTurnDetector`, and `AudioDenoiser` adapters backed by `MLXVoiceEngineHub`.
public struct MLXVoiceHubVADAdapter: VoiceActivityDetector, Sendable {
    private let hub: MLXVoiceEngineHub
    public init(hub: MLXVoiceEngineHub) { self.hub = hub }
    public func evaluate(_ chunk: PCMFloatChunk) async throws -> VoiceVADDecision { try await hub.evaluateVAD(chunk) }
    public func reset() async { await hub.resetVAD() }
}

public struct MLXVoiceHubTurnAdapter: SemanticTurnDetector, Sendable {
    private let hub: MLXVoiceEngineHub
    public init(hub: MLXVoiceEngineHub) { self.hub = hub }
    public func predictTurnCompletion(_ chunk: PCMFloatChunk, threshold: Float) async throws -> SemanticTurnDecision {
        try await hub.predictTurnCompletion(chunk, threshold: threshold)
    }

    public func reset() async {}
}

public struct MLXVoiceHubDenoiserAdapter: AudioDenoiser, Sendable {
    private let hub: MLXVoiceEngineHub
    private let preferMossFormer: Bool
    public init(hub: MLXVoiceEngineHub, preferMossFormer: Bool = false) {
        self.hub = hub
        self.preferMossFormer = preferMossFormer
    }

    public func process(_ chunk: PCMFloatChunk, isLast: Bool) async throws -> PCMFloatChunk {
        try await hub.denoise(chunk, isLast: isLast, preferMossFormer: preferMossFormer)
    }

    public func reset() async { await hub.resetDenoiser() }
}
