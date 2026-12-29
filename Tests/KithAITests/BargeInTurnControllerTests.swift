// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import os
import Testing

@Suite("BargeInTurnController 3-Tier Sensitivity, SmartTurn & PTT Tests")
struct BargeInTurnControllerTests {
    @Test
    func `3-tier sensitivity thresholds prevent cough false-triggers and interrupt playback with opening audio intact`(
    ) async throws {
        let speechFrame = Self.makeFrame(durationMs: 100, amplitude: 0.03)
        let loudFrame = Self.makeFrame(durationMs: 100, amplitude: 0.08)
        let silentFrame = Self.makeFrame(durationMs: 100, amplitude: 0.0)

        // 1. Sensitive (120ms): 2nd 100ms frame (200ms) interrupts immediately & preserves opening syllables
        let vad1 = ScriptedVAD(probabilities: [0.65, 0.65])
        let lock1 = DeliveryLockCoordinator()
        let interrupter1 = MockPlaybackInterrupter()
        let interruptReason = OSAllocatedUnfairLock<TurnInterruptionReason?>(initialState: nil)
        let token1 = await lock1.beginTurnDelivery(channelKey: "voice:dm:owner") { reason in
            interruptReason.withLock { $0 = reason }
        }
        let sensitive = BargeInTurnController(
            channelKey: "voice:dm:owner",
            vad: vad1,
            semanticTurn: ScriptedSmartTurn(results: []),
            deliveryLock: lock1,
            playbackInterrupter: interrupter1,
            sensitivity: .sensitive,
        )
        await sensitive.setPhase(.speaking)

        let s1 = try await sensitive.ingestPCM(speechFrame)
        #expect(s1 == .idle)
        let s2 = try await sensitive.ingestPCM(speechFrame)
        if case let .bargeInTriggered(record, detectedMs) = s2 {
            #expect(record.reason == .ownerBargeIn)
            #expect(abs(detectedMs - 200.0) < 1e-3)
        } else {
            Issue.record("Expected .bargeInTriggered on 2nd frame under .sensitive, got \(s2)")
        }
        #expect(await !lock1.isEpochActive(token1))
        #expect(interruptReason.withLock { $0 } == .ownerBargeIn)
        #expect(await interrupter1.reasons() == [.ownerBargeIn])
        #expect(await sensitive.currentPhase() == .listening)
        #expect(await abs(sensitive.currentBufferedDurationSeconds() - 0.2) < 1e-6)

        // 2. Balanced (220ms): brief cough interrupted by silence resets counter; 3 consecutive frames trigger
        let vad2 = ScriptedVAD(probabilities: [0.65, 0.65, 0.05, 0.65, 0.65, 0.65])
        let lock2 = DeliveryLockCoordinator()
        let interrupter2 = MockPlaybackInterrupter()
        let balanced = BargeInTurnController(
            channelKey: "voice:dm:owner",
            vad: vad2,
            semanticTurn: ScriptedSmartTurn(results: []),
            deliveryLock: lock2,
            playbackInterrupter: interrupter2,
            sensitivity: .balanced,
        )
        await balanced.setPhase(.speaking)

        #expect(try await balanced.ingestPCM(speechFrame) == .idle)
        #expect(try await balanced.ingestPCM(speechFrame) == .idle)
        #expect(try await balanced.ingestPCM(silentFrame) == .idle) // cough gap resets counter
        #expect(try await balanced.ingestPCM(speechFrame) == .idle)
        #expect(try await balanced.ingestPCM(speechFrame) == .idle)
        let b6 = try await balanced.ingestPCM(speechFrame)
        if case let .bargeInTriggered(_, detectedMs) = b6 {
            #expect(abs(detectedMs - 300.0) < 1e-3)
        } else {
            Issue.record("Expected .bargeInTriggered on 3rd consecutive frame under .balanced, got \(b6)")
        }
        #expect(await interrupter2.reasons() == [.ownerBargeIn])

        // 3. Conservative (0.78 / 380ms / rms >= 0.045): 0.65 never triggers; 4x 0.85 loud frames (400ms) triggers
        let vad3 = ScriptedVAD(probabilities: [0.65, 0.65, 0.65, 0.65, 0.85, 0.85, 0.85, 0.85])
        let conservative = BargeInTurnController(
            channelKey: "voice:dm:owner",
            vad: vad3,
            semanticTurn: ScriptedSmartTurn(results: []),
            deliveryLock: DeliveryLockCoordinator(),
            sensitivity: .conservative,
        )
        await conservative.setPhase(.speaking)

        for _ in 0 ..< 4 {
            #expect(try await conservative.ingestPCM(speechFrame) == .idle)
        }
        for _ in 0 ..< 3 {
            #expect(try await conservative.ingestPCM(loudFrame) == .idle)
        }
        let c8 = try await conservative.ingestPCM(loudFrame)
        if case let .bargeInTriggered(_, detectedMs) = c8 {
            #expect(abs(detectedMs - 400.0) < 1e-3)
        } else {
            Issue.record("Expected .bargeInTriggered after 400ms high-confidence speech under .conservative")
        }
    }

    @Test
    func `VAD + SmartTurn waits during mid-sentence pause and commits full utterance once semantically complete`(
    ) async throws {
        let speech150ms = Self.makeFrame(durationMs: 150, amplitude: 0.05)
        let silence150ms = Self.makeFrame(durationMs: 150, amplitude: 0.0)

        let vad = ScriptedVAD(probabilities: [
            0.90, 0.90, // 300ms first half
            0.05, 0.05, 0.05, // 450ms mid-sentence pause -> SmartTurn says incomplete
            0.90, 0.90, // 300ms second half
            0.05, 0.05, 0.05, // 450ms final pause -> SmartTurn says complete
        ])
        let smartTurn = ScriptedSmartTurn(results: [
            SemanticTurnDecision(endpointProbability: 0.25, isTurnComplete: false, thresholdUsed: 0.70),
            SemanticTurnDecision(endpointProbability: 0.91, isTurnComplete: true, thresholdUsed: 0.70),
        ])
        let controller = BargeInTurnController(
            channelKey: "voice:dm:owner",
            vad: vad,
            semanticTurn: smartTurn,
            deliveryLock: DeliveryLockCoordinator(),
            sensitivity: .balanced,
        )

        #expect(try await controller.ingestPCM(speech150ms) == .bufferingSpeech(accumulatedDurationSeconds: 0.15))
        #expect(try await controller.ingestPCM(speech150ms) == .bufferingSpeech(accumulatedDurationSeconds: 0.30))

        // First 300ms of silence (< 450ms pauseCheckDelayMs) -> no SmartTurn call yet
        #expect(try await controller.ingestPCM(silence150ms)
            == .awaitingContinuation(silenceDurationMs: 150, endpointProbability: nil))
        #expect(try await controller.ingestPCM(silence150ms)
            == .awaitingContinuation(silenceDurationMs: 300, endpointProbability: nil))
        #expect(await smartTurn.callCount() == 0)

        // 450ms pause -> SmartTurn returns 0.25 incomplete -> keeps waiting (does NOT cut user off!)
        let midPause = try await controller.ingestPCM(silence150ms)
        #expect(midPause == .awaitingContinuation(silenceDurationMs: 450, endpointProbability: 0.25))
        #expect(await smartTurn.callCount() == 1)

        // User continues speaking second half (300ms) -> silence resets, total speech = 600ms
        #expect(try await controller.ingestPCM(speech150ms) == .bufferingSpeech(accumulatedDurationSeconds: 0.45))
        #expect(try await controller.ingestPCM(speech150ms) == .bufferingSpeech(accumulatedDurationSeconds: 0.60))

        // 450ms pause after completion -> SmartTurn returns 0.91 complete -> commits full 600ms audio
        _ = try await controller.ingestPCM(silence150ms)
        _ = try await controller.ingestPCM(silence150ms)
        let committed = try await controller.ingestPCM(silence150ms)
        if case let .commitUtterance(audio, trigger) = committed {
            #expect(trigger == .semanticTurnComplete)
            #expect(abs(audio.durationSeconds - 0.60) < 1e-6)
        } else {
            Issue.record("Expected .commitUtterance(.semanticTurnComplete), got \(committed)")
        }
        #expect(await vad.resetCount() == 1)
        #expect(await smartTurn.resetCount() == 1)
    }

    @Test
    func `Push-to-Talk commits on release and global mute drops all frames with zero VAD calls`() async throws {
        let speechFrame = Self.makeFrame(durationMs: 100, amplitude: 0.06)
        let vad = ScriptedVAD(probabilities: [0.95, 0.95])
        let lock = DeliveryLockCoordinator()
        let interrupter = MockPlaybackInterrupter()
        let controller = BargeInTurnController(
            channelKey: "voice:dm:owner",
            vad: vad,
            semanticTurn: ScriptedSmartTurn(results: []),
            deliveryLock: lock,
            playbackInterrupter: interrupter,
            inputMode: .pushToTalk,
        )

        #expect(try await controller.ingestPCM(speechFrame) == .ignoredPTTNotPressed)
        // Pressing PTT during .speaking immediately interrupts playback and switches to .listening
        await controller.setPhase(.speaking)
        let pttBarge = await controller.setPushToTalkPressed(true)
        if case let .bargeInTriggered(record, _) = pttBarge {
            #expect(record.reason == .ownerBargeIn)
        } else {
            Issue.record("Expected PTT press during .speaking to trigger barge-in, got \(pttBarge)")
        }
        #expect(await interrupter.reasons() == [.ownerBargeIn])
        #expect(try await controller.ingestPCM(speechFrame) == .bufferingSpeech(accumulatedDurationSeconds: 0.1))
        #expect(try await controller.ingestPCM(speechFrame) == .bufferingSpeech(accumulatedDurationSeconds: 0.2))

        let released = await controller.setPushToTalkPressed(false)
        if case let .commitUtterance(audio, trigger) = released {
            #expect(trigger == .pushToTalkRelease)
            #expect(abs(audio.durationSeconds - 0.2) < 1e-6)
        } else {
            Issue.record("Expected .commitUtterance(.pushToTalkRelease), got \(released)")
        }

        // Buffer audio while pressed, then enable global mute -> clears buffer & hard-drops frames with 0 VAD calls
        _ = await controller.setPushToTalkPressed(true)
        _ = try await controller.ingestPCM(speechFrame)
        await controller.setMuted(true)
        #expect(await controller.currentBufferedDurationSeconds() == 0)
        #expect(try await controller.ingestPCM(speechFrame) == .ignoredMuted)

        await controller.setInputMode(.handsFreeVAD)
        #expect(try await controller.ingestPCM(speechFrame) == .ignoredMuted)
        #expect(await vad.evalCount() == 0)
    }

    private static func makeFrame(durationMs: Int, amplitude: Float, sampleRate: Int = 16000) -> PCMFloatChunk {
        let count = sampleRate * durationMs / 1000
        let samples = Array(repeating: amplitude, count: count)
        return PCMFloatChunk(samples: samples, sampleRate: sampleRate, channels: 1)
    }
}

private actor ScriptedVAD: VoiceActivityDetector {
    private var probabilities: [Float]
    private var evaluations = 0
    private var resets = 0

    init(probabilities: [Float]) { self.probabilities = probabilities }

    func evaluate(_ chunk: PCMFloatChunk) async throws -> VoiceVADDecision {
        evaluations += 1
        let prob = probabilities.isEmpty ? 0.0 : probabilities.removeFirst()
        return VoiceVADDecision(
            speechProbability: prob,
            isSpeech: prob >= 0.5,
            timestampSeconds: chunk.timestampSeconds,
        )
    }

    func reset() async { resets += 1 }
    func evalCount() -> Int { evaluations }
    func resetCount() -> Int { resets }
}

private actor ScriptedSmartTurn: SemanticTurnDetector {
    private var results: [SemanticTurnDecision]
    private var calls = 0
    private var resets = 0

    init(results: [SemanticTurnDecision]) { self.results = results }

    func predictTurnCompletion(_: PCMFloatChunk, threshold: Float) async throws -> SemanticTurnDecision {
        calls += 1
        if results.isEmpty {
            return SemanticTurnDecision(endpointProbability: 1.0, isTurnComplete: true, thresholdUsed: threshold)
        }
        return results.removeFirst()
    }

    func reset() async { resets += 1 }
    func callCount() -> Int { calls }
    func resetCount() -> Int { resets }
}

private actor MockPlaybackInterrupter: VoicePlaybackInterrupter {
    private var recorded: [TurnInterruptionReason] = []
    func stopImmediatePlayback(reason: TurnInterruptionReason) async { recorded.append(reason) }
    func reasons() -> [TurnInterruptionReason] { recorded }
}
