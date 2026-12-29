// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import Testing

@Suite("VoiceContracts & Reference DSP Analyzer Tests")
struct VoiceContractsTests {
    @Test
    func `PCMFloatChunk computes accurate DSP metrics and MLXAudio voice modules link cleanly`() {
        let linked = MLXAudioLinkageProbe.linkedTypeNames
        #expect(linked.contains("Qwen3ASRModel"))
        #expect(linked.contains("Qwen3TTSModel"))
        #expect(linked.contains("SileroVAD"))
        #expect(linked.contains("SmartTurnModel"))
        #expect(linked.contains("DeepFilterNetStreamer"))
        #expect(linked.contains("MossFormer2SEModel"))

        let sampleRate = 16000
        let durationSeconds = 2.0
        let amplitude: Float = 0.5
        let sineSamples = Self.makeSineWave(
            frequencyHz: 440,
            amplitude: amplitude,
            sampleRate: sampleRate,
            durationSeconds: durationSeconds,
        )
        let sineChunk = PCMFloatChunk(samples: sineSamples, sampleRate: sampleRate, channels: 1)

        #expect(sineChunk.frameCount == 32000)
        #expect(abs(sineChunk.durationSeconds - 2.0) < 1e-6)
        let expectedRMS = amplitude / Float(sqrt(2.0))
        #expect(abs(sineChunk.rmsAmplitude - expectedRMS) < 1e-3)
        #expect(abs(sineChunk.peakAmplitude - amplitude) < 1e-3)
        #expect(sineChunk.hasOnlyFiniteSamples)
        #expect(!sineChunk.isEffectivelySilent())

        let silentChunk = PCMFloatChunk(samples: Array(repeating: 0, count: 1600), sampleRate: sampleRate)
        #expect(silentChunk.hasOnlyFiniteSamples)
        #expect(silentChunk.rmsAmplitude == 0)
        #expect(silentChunk.isEffectivelySilent())

        let nanChunk = PCMFloatChunk(samples: [0.1, .nan, -0.1], sampleRate: sampleRate)
        #expect(!nanChunk.hasOnlyFiniteSamples)
        #expect(!nanChunk.isEffectivelySilent())

        let infChunk = PCMFloatChunk(samples: [0.1, .infinity, -0.1], sampleRate: sampleRate)
        #expect(!infChunk.hasOnlyFiniteSamples)
    }

    @Test
    func `VoiceReferenceProfile enforces path traversal and speed invariants across init and JSON decode`() throws {
        let validProfile = try VoiceReferenceProfile(
            id: "voice-warm-01",
            displayName: "Warm Companion",
            relativeAudioPath: "characters/alice/ref_voice.wav",
            transcriptText: "今天天气不错呀。",
            sampleRate: 24000,
            durationSeconds: 6.5,
            speedMultiplier: 1.1,
        )

        let encoded = try JSONEncoder().encode(validProfile)
        let decoded = try JSONDecoder().decode(VoiceReferenceProfile.self, from: encoded)
        #expect(decoded == validProfile)

        let invalidPaths = ["../secret.wav", "voices/../secret.wav", "/tmp/a.wav", "voices\\a.wav", ""]
        for badPath in invalidPaths {
            do {
                _ = try VoiceReferenceProfile(
                    id: "voice-bad",
                    displayName: "Bad",
                    relativeAudioPath: badPath,
                    sampleRate: 16000,
                    durationSeconds: 5.0,
                    speedMultiplier: 1.0,
                )
                Issue.record("Expected invalid relativeAudioPath '\(badPath)' to throw")
            } catch let error as KithDomainError {
                #expect(error.code == .invalidContractFormat)
            }
        }

        for badSpeed in [0.5, 2.0, Double.nan, Double.infinity] {
            do {
                _ = try VoiceReferenceProfile(
                    id: "voice-speed",
                    displayName: "Bad Speed",
                    relativeAudioPath: "voices/sample.wav",
                    sampleRate: 16000,
                    durationSeconds: 5.0,
                    speedMultiplier: badSpeed,
                )
                Issue.record("Expected out-of-range speed \(badSpeed) to throw")
            } catch let error as KithDomainError {
                #expect(error.code == .invalidContractFormat)
            }
        }

        let tamperedJSON = Data(
            """
            {
              "id": "v1",
              "displayName": "Tampered",
              "relativeAudioPath": "../escape.wav",
              "sampleRate": 16000,
              "durationSeconds": 5.0,
              "speedMultiplier": 1.0
            }
            """.utf8,
        )
        #expect(throws: KithDomainError.self) {
            _ = try JSONDecoder().decode(VoiceReferenceProfile.self, from: tamperedJSON)
        }

        let clampedLow = TTSSynthesisRequest(text: "你好", speedMultiplier: 0.2)
        let clampedHigh = TTSSynthesisRequest(text: "你好", speedMultiplier: 2.5)
        let clampedNaN = TTSSynthesisRequest(text: "你好", speedMultiplier: .nan)
        #expect(clampedLow.speedMultiplier == 0.75)
        #expect(clampedHigh.speedMultiplier == 1.35)
        #expect(clampedNaN.speedMultiplier == 1.0)

        let event: ASRTranscriptEvent = .final(text: "早安", confidence: 0.96, durationSeconds: 1.2)
        let eventData = try JSONEncoder().encode(event)
        #expect(try JSONDecoder().decode(ASRTranscriptEvent.self, from: eventData) == event)

        let health: VoiceModelHealthState = .quarantined(quarantinePath: "mlx/qwen.quarantined-1", reason: "corrupt")
        let healthData = try JSONEncoder().encode(health)
        #expect(try JSONDecoder().decode(VoiceModelHealthState.self, from: healthData) == health)
    }

    @Test
    func `VoiceReferenceAnalyzer evaluates clean, too-short, clipped, silent, and NaN waveforms`() throws {
        let sampleRate = 16000

        let cleanChunk = PCMFloatChunk(
            samples: Self.makeSineWave(frequencyHz: 440, amplitude: 0.25, sampleRate: sampleRate, durationSeconds: 5.0),
            sampleRate: sampleRate,
        )
        let cleanReport = VoiceReferenceAnalyzer.analyze(pcm: cleanChunk)
        #expect(cleanReport.isUsable)
        #expect(cleanReport.issues.isEmpty)
        #expect(abs(cleanReport.durationSeconds - 5.0) < 1e-6)
        #expect(cleanReport.rmsDBFS > -20.0 && cleanReport.rmsDBFS < -10.0)
        #expect(cleanReport.clippingRatio == 0)
        #expect(cleanReport.silenceRatio < 0.05)

        let shortChunk = PCMFloatChunk(
            samples: Self.makeSineWave(frequencyHz: 440, amplitude: 0.25, sampleRate: sampleRate, durationSeconds: 1.0),
            sampleRate: sampleRate,
        )
        let shortReport = VoiceReferenceAnalyzer.analyze(pcm: shortChunk)
        #expect(!shortReport.isUsable)
        #expect(shortReport.issues.contains { $0.contains("过短") })

        let clippedSamples: [Float] = (0 ..< (sampleRate * 5)).map { index in
            index.isMultiple(of: 2) ? 1.0 : -1.0
        }
        let clippedReport = VoiceReferenceAnalyzer.analyze(
            pcm: PCMFloatChunk(samples: clippedSamples, sampleRate: sampleRate),
        )
        #expect(!clippedReport.isUsable)
        #expect(clippedReport.clippingRatio > 0.99)
        #expect(clippedReport.issues.contains { $0.contains("削波") })

        let silentReport = VoiceReferenceAnalyzer.analyze(
            pcm: PCMFloatChunk(samples: Array(repeating: 0, count: sampleRate * 5), sampleRate: sampleRate),
        )
        #expect(!silentReport.isUsable)
        #expect(silentReport.rmsDBFS < -38.0)
        #expect(silentReport.silenceRatio >= 0.99)
        #expect(silentReport.issues.contains { $0.contains("响度过低") })
        #expect(silentReport.issues.contains { $0.contains("静音比例过高") })

        let nanReport = VoiceReferenceAnalyzer.analyze(
            pcm: PCMFloatChunk(samples: [0.1, .nan, 0.2], sampleRate: sampleRate),
        )
        #expect(!nanReport.isUsable)
        #expect(nanReport.issues.contains { $0.contains("NaN") })

        let encodedReport = try JSONEncoder().encode(silentReport)
        let decodedReport = try JSONDecoder().decode(VoiceReferenceHealthReport.self, from: encodedReport)
        #expect(decodedReport == silentReport)
    }

    private static func makeSineWave(
        frequencyHz: Double,
        amplitude: Float,
        sampleRate: Int,
        durationSeconds: Double,
    ) -> [Float] {
        let count = Int(Double(sampleRate) * durationSeconds)
        let angularStep = 2.0 * Double.pi * frequencyHz / Double(sampleRate)
        return (0 ..< count).map { index in
            amplitude * Float(sin(angularStep * Double(index)))
        }
    }
}
