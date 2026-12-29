// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Tuned acoustic and semantic turn-taking thresholds for a given barge-in sensitivity preset.
public struct BargeInThresholds: Sendable, Equatable, Codable {
    public let vadSpeechThreshold: Float
    public let minSustainedSpeechMs: Double
    public let minRMSAmplitude: Float
    public let smartTurnThreshold: Float
    public let pauseCheckDelayMs: Double
    public let maxSilenceCommitMs: Double

    public init(
        vadSpeechThreshold: Float, minSustainedSpeechMs: Double, minRMSAmplitude: Float,
        smartTurnThreshold: Float, pauseCheckDelayMs: Double, maxSilenceCommitMs: Double,
    ) {
        self.vadSpeechThreshold = vadSpeechThreshold
        self.minSustainedSpeechMs = minSustainedSpeechMs
        self.minRMSAmplitude = minRMSAmplitude
        self.smartTurnThreshold = smartTurnThreshold
        self.pauseCheckDelayMs = pauseCheckDelayMs
        self.maxSilenceCommitMs = maxSilenceCommitMs
    }
}

/// Three-tier barge-in sensitivity presets balancing fast interruption against speaker/cough rejection.
public enum BargeInSensitivity: String, Sendable, Equatable, Codable, CaseIterable {
    case sensitive
    case balanced
    case conservative

    public var thresholds: BargeInThresholds {
        switch self {
        case .sensitive:
            BargeInThresholds(
                vadSpeechThreshold: 0.45, minSustainedSpeechMs: 120, minRMSAmplitude: 0.015,
                smartTurnThreshold: 0.60, pauseCheckDelayMs: 350, maxSilenceCommitMs: 900,
            )
        case .balanced:
            BargeInThresholds(
                vadSpeechThreshold: 0.60, minSustainedSpeechMs: 220, minRMSAmplitude: 0.025,
                smartTurnThreshold: 0.70, pauseCheckDelayMs: 450, maxSilenceCommitMs: 1200,
            )
        case .conservative:
            BargeInThresholds(
                vadSpeechThreshold: 0.78, minSustainedSpeechMs: 380, minRMSAmplitude: 0.045,
                smartTurnThreshold: 0.80, pauseCheckDelayMs: 550, maxSilenceCommitMs: 1500,
            )
        }
    }
}

/// User microphone capture mode during a real-time voice call.
public enum VoiceInputCaptureMode: String, Sendable, Equatable, Codable {
    case handsFreeVAD = "hands_free_vad"
    case pushToTalk = "push_to_talk"
}

/// Active turn-taking phase governing whether speech commits an utterance or interrupts playback.
public enum VoiceTurnControllerPhase: String, Sendable, Equatable, Codable {
    case listening
    case speaking
}

/// Reason an accumulated user speech utterance was finalized and dispatched to ASR.
public enum UtteranceCommitTrigger: String, Sendable, Equatable, Codable {
    case semanticTurnComplete = "semantic_turn_complete"
    case silenceTimeout = "silence_timeout"
    case pushToTalkRelease = "push_to_talk_release"
}

/// Deterministic action emitted after processing a PCM audio frame or control transition.
public enum VoiceTurnAction: Sendable, Equatable {
    case ignoredMuted
    case ignoredPTTNotPressed
    case idle
    case bufferingSpeech(accumulatedDurationSeconds: Double)
    case awaitingContinuation(silenceDurationMs: Double, endpointProbability: Float?)
    case commitUtterance(audio: PCMFloatChunk, trigger: UtteranceCommitTrigger)
    case bargeInTriggered(interruption: DeliveryInterruptionRecord, detectedSpeechMs: Double)
}

/// Immediate playback stop hook invoked synchronously upon barge-in to cut audio within < 100ms.
public protocol VoicePlaybackInterrupter: Sendable {
    func stopImmediatePlayback(reason: TurnInterruptionReason) async
}

/// Real-time turn-taking controller combining 3-tier barge-in sensitivity, Push-to-Talk,
/// hard global mute, SileroVAD + SmartTurn semantic endpointing, and DeliveryLockCoordinator interruption.
public actor BargeInTurnController {
    private static let msEpsilon = 1e-6

    private let channelKey: String
    private let vad: any VoiceActivityDetector
    private let semanticTurn: any SemanticTurnDetector
    private let deliveryLock: DeliveryLockCoordinator
    private let playbackInterrupter: (any VoicePlaybackInterrupter)?
    private let maxBufferedSeconds: Double
    private let clock: @Sendable () -> Date

    private var sensitivity: BargeInSensitivity
    private var inputMode: VoiceInputCaptureMode
    private var phase: VoiceTurnControllerPhase = .listening
    private var isMuted = false
    private var isPTTPressed = false
    private var stateGeneration: UInt64 = 0
    private var silenceDurationMs: Double = 0
    private var bargeInSpeechMs: Double = 0
    private var utteranceBuffer = BoundedPCMBuffer()
    private var bargeInBuffer = BoundedPCMBuffer()

    public init(
        channelKey: String,
        vad: any VoiceActivityDetector,
        semanticTurn: any SemanticTurnDetector,
        deliveryLock: DeliveryLockCoordinator,
        playbackInterrupter: (any VoicePlaybackInterrupter)? = nil,
        sensitivity: BargeInSensitivity = .balanced,
        inputMode: VoiceInputCaptureMode = .handsFreeVAD,
        maxBufferedSeconds: Double = 30.0,
        clock: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.channelKey = channelKey
        self.vad = vad
        self.semanticTurn = semanticTurn
        self.deliveryLock = deliveryLock
        self.playbackInterrupter = playbackInterrupter
        self.sensitivity = sensitivity
        self.inputMode = inputMode
        self.maxBufferedSeconds = max(1.0, maxBufferedSeconds)
        self.clock = clock
    }

    public func currentPhase() -> VoiceTurnControllerPhase { phase }
    public func currentSensitivity() -> BargeInSensitivity { sensitivity }
    public func currentInputMode() -> VoiceInputCaptureMode { inputMode }
    public func isMutedState() -> Bool { isMuted }
    public func currentBufferedDurationSeconds() -> Double { utteranceBuffer.durationSeconds }
    public func setSensitivity(_ newSensitivity: BargeInSensitivity) { sensitivity = newSensitivity }

    public func setInputMode(_ newMode: VoiceInputCaptureMode) {
        inputMode = newMode
        isPTTPressed = false
        clearAllBuffers()
    }

    public func setPhase(_ newPhase: VoiceTurnControllerPhase) {
        phase = newPhase
        if newPhase == .speaking {
            clearBargeInScratch()
            silenceDurationMs = 0
            stateGeneration &+= 1
        }
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        if muted {
            isPTTPressed = false
            clearAllBuffers()
        }
    }

    /// Handles Push-to-Talk press/release transitions; releasing with buffered audio commits immediately.
    @discardableResult
    public func setPushToTalkPressed(_ pressed: Bool) async -> VoiceTurnAction {
        guard !isMuted else {
            isPTTPressed = false
            clearAllBuffers()
            return .ignoredMuted
        }
        guard inputMode == .pushToTalk else { return .idle }

        if pressed {
            isPTTPressed = true
            guard phase == .speaking else { return .idle }
            phase = .listening
            clearBargeInScratch()
            stateGeneration &+= 1
            let record = await deliveryLock.interruptDelivery(
                channelKey: channelKey,
                reason: .ownerBargeIn,
                now: clock(),
            )
            await playbackInterrupter?.stopImmediatePlayback(reason: .ownerBargeIn)
            return .bargeInTriggered(interruption: record, detectedSpeechMs: 0)
        }

        isPTTPressed = false
        guard !utteranceBuffer.isEmpty else { return .idle }
        let audio = utteranceBuffer.makeChunk()
        clearUtteranceBuffer()
        return .commitUtterance(audio: audio, trigger: .pushToTalkRelease)
    }

    /// Processes one inbound PCM frame according to mute, PTT, barge-in sensitivity, and VAD+SmartTurn rules.
    public func ingestPCM(_ chunk: PCMFloatChunk) async throws -> VoiceTurnAction {
        guard !isMuted else { return .ignoredMuted }
        guard !chunk.samples.isEmpty, chunk.hasOnlyFiniteSamples else { return .idle }

        if inputMode == .pushToTalk {
            guard isPTTPressed else { return .ignoredPTTNotPressed }
            utteranceBuffer.append(chunk, maxSeconds: maxBufferedSeconds)
            return .bufferingSpeech(accumulatedDurationSeconds: utteranceBuffer.durationSeconds)
        }

        let thresholds = sensitivity.thresholds
        let generation = stateGeneration
        let vadDecision = try await vad.evaluate(chunk)
        guard !isMuted else { return .ignoredMuted }
        guard generation == stateGeneration else { return .idle }

        let isSpeechHit = vadDecision.speechProbability.isFinite
            && vadDecision.speechProbability >= thresholds.vadSpeechThreshold
            && chunk.rmsAmplitude >= thresholds.minRMSAmplitude

        switch phase {
        case .speaking:
            return await handleSpeakingFrame(chunk: chunk, isSpeechHit: isSpeechHit, thresholds: thresholds)
        case .listening:
            return try await handleListeningFrame(
                chunk: chunk, isSpeechHit: isSpeechHit, thresholds: thresholds, generation: generation,
            )
        }
    }

    private func handleSpeakingFrame(
        chunk: PCMFloatChunk,
        isSpeechHit: Bool,
        thresholds: BargeInThresholds,
    ) async -> VoiceTurnAction {
        guard isSpeechHit else {
            clearBargeInScratch()
            return .idle
        }
        bargeInBuffer.append(chunk, maxSeconds: maxBufferedSeconds)
        bargeInSpeechMs += chunk.durationSeconds * 1000.0
        guard bargeInSpeechMs + Self.msEpsilon >= thresholds.minSustainedSpeechMs else {
            return .idle
        }

        let detectedSpeechMs = bargeInSpeechMs
        utteranceBuffer = bargeInBuffer
        clearBargeInScratch()
        phase = .listening
        silenceDurationMs = 0
        stateGeneration &+= 1

        let interruption = await deliveryLock.interruptDelivery(
            channelKey: channelKey,
            reason: .ownerBargeIn,
            now: clock(),
        )
        await playbackInterrupter?.stopImmediatePlayback(reason: .ownerBargeIn)
        return .bargeInTriggered(interruption: interruption, detectedSpeechMs: detectedSpeechMs)
    }

    private func handleListeningFrame(
        chunk: PCMFloatChunk,
        isSpeechHit: Bool,
        thresholds: BargeInThresholds,
        generation: UInt64,
    ) async throws -> VoiceTurnAction {
        if isSpeechHit {
            silenceDurationMs = 0
            utteranceBuffer.append(chunk, maxSeconds: maxBufferedSeconds)
            return .bufferingSpeech(accumulatedDurationSeconds: utteranceBuffer.durationSeconds)
        }
        guard !utteranceBuffer.isEmpty else { return .idle }

        silenceDurationMs += chunk.durationSeconds * 1000.0
        if silenceDurationMs + Self.msEpsilon < thresholds.pauseCheckDelayMs {
            return .awaitingContinuation(silenceDurationMs: silenceDurationMs, endpointProbability: nil)
        }
        if silenceDurationMs + Self.msEpsilon >= thresholds.maxSilenceCommitMs {
            return await finalizeUtterance(trigger: .silenceTimeout)
        }

        let turnDecision = try await semanticTurn.predictTurnCompletion(
            utteranceBuffer.makeChunk(),
            threshold: thresholds.smartTurnThreshold,
        )
        guard !isMuted else { return .ignoredMuted }
        guard generation == stateGeneration else { return .idle }

        if turnDecision.isTurnComplete {
            return await finalizeUtterance(trigger: .semanticTurnComplete)
        }
        return .awaitingContinuation(
            silenceDurationMs: silenceDurationMs,
            endpointProbability: turnDecision.endpointProbability,
        )
    }

    private func finalizeUtterance(trigger: UtteranceCommitTrigger) async -> VoiceTurnAction {
        let audio = utteranceBuffer.makeChunk()
        clearUtteranceBuffer()
        await vad.reset()
        await semanticTurn.reset()
        return .commitUtterance(audio: audio, trigger: trigger)
    }

    private func clearUtteranceBuffer() {
        utteranceBuffer.clear()
        silenceDurationMs = 0
        stateGeneration &+= 1
    }

    private func clearBargeInScratch() {
        bargeInBuffer.clear()
        bargeInSpeechMs = 0
    }

    private func clearAllBuffers() {
        clearUtteranceBuffer()
        clearBargeInScratch()
    }
}

private struct BoundedPCMBuffer: Sendable {
    private var samples: [Float] = []
    private var sampleRate = 16000
    private var channels = 1
    private var startTimestamp: Double = 0

    var isEmpty: Bool { samples.isEmpty }

    var durationSeconds: Double {
        Double(samples.count / max(1, channels)) / Double(max(1, sampleRate))
    }

    mutating func append(_ chunk: PCMFloatChunk, maxSeconds: Double) {
        if samples.isEmpty {
            sampleRate = chunk.sampleRate
            channels = chunk.channels
            startTimestamp = chunk.timestampSeconds
        }
        let maxSamples = Int(maxSeconds * Double(sampleRate) * Double(channels))
        let remaining = max(0, maxSamples - samples.count)
        guard remaining > 0 else { return }
        samples.append(contentsOf: chunk.samples.prefix(remaining))
    }

    func makeChunk() -> PCMFloatChunk {
        PCMFloatChunk(samples: samples, sampleRate: sampleRate, channels: channels, timestampSeconds: startTimestamp)
    }

    mutating func clear() {
        samples.removeAll(keepingCapacity: true)
    }
}
