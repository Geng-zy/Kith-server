// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import os
import Testing

@Suite("VoiceCallSessionActor 7-Phase Lifecycle, Offline Degradation & Relative Path Tests")
struct VoiceCallSessionTests {
    @Test
    func `7-phase call lifecycle emits floating capsule snapshots, integrates hooks, and builds summary card`(
    ) async throws {
        let clock = StepClock(startEpoch: 1_760_000_000, stepSeconds: 5.0)
        let airPods = AudioHardwareDeviceDescriptor(
            deviceID: 10, uid: "bt-airpods", name: "AirPods Pro",
            transport: .bluetoothA2DP, hasInput: true, hasOutput: true, isDefaultInput: true, isDefaultOutput: true,
        )
        let builtInMic = AudioHardwareDeviceDescriptor(
            deviceID: 11, uid: "mac-mic", name: "Mac Built-in Mic",
            transport: .builtIn, hasInput: true, hasOutput: false,
        )
        let routeController = SplitAudioRouteController(
            probe: StaticAudioProbe(devices: [airPods, builtInMic]),
            applier: NoOpRouteApplier(),
        )
        let ttsRouter = DualTrackTTSRouter(
            localEngine: FixedChunkTTSEngine(engineID: "local.qwen3.tts"),
            configuration: TTSRouteConfiguration(activeTrack: .localMLX),
        )
        let localBrain = DualLocalAuxiliaryBrain(
            primaryBackend: StubLocalTextBackend(kind: .appleFoundationModels, reply: "离线兜底"),
            fallbackBackend: StubLocalTextBackend(kind: .mlxSwiftLM, reply: "MLX兜底"),
        )
        let cloud = ScriptedCloudResponder(steps: [.reply("今天过得挺顺利的呀！")])

        let observedPhases = OSAllocatedUnfairLock<[VoiceCallPhase]>(initialState: [])
        let prefetchQueries = OSAllocatedUnfairLock<[String]>(initialState: [])
        let enqueuedPairs = OSAllocatedUnfairLock<Int>(initialState: 0)

        let session = VoiceCallSessionActor(
            sessionID: "call-001",
            characterID: "char-alice",
            cloudResponder: cloud,
            localFallbackBrain: localBrain,
            ttsRouter: ttsRouter,
            routeController: routeController,
            prefetchHook: { _, transcript in
                prefetchQueries.withLock { $0.append(transcript) }
                return ["主人喜欢拿铁"]
            },
            postTurnEnqueueHook: { _, _, _ in
                enqueuedPairs.withLock { $0 += 1 }
                return true
            },
            capsuleObserver: { snapshot in
                observedPhases.withLock { $0.append(snapshot.phase) }
            },
            clock: { clock.next() },
        )

        #expect(await session.currentPhase() == .idle)

        let connected = try await session.startCall()
        #expect(connected.phase == .listening)
        #expect(connected.activeRouteSummary.contains("AirPods Pro"))
        #expect(connected.activeRouteSummary.contains("Mac Built-in Mic"))
        #expect(connected.activeTTSLabel == "本地 Qwen3-TTS")

        let muted = await session.setMuted(true)
        #expect(muted.phase == .muted)
        #expect(muted.isMuted)
        let unmuted = await session.setMuted(false)
        #expect(unmuted.phase == .listening)

        let turn = try await session.processUserUtterance(transcript: "你今天怎么样？")
        #expect(!turn.usedOfflineFallback)
        #expect(!turn.didRecoverToCloud)
        #expect(turn.memoryWriteQueued)
        #expect(turn.audioChunks.count == 1)
        #expect(turn.assistantTurn.text == "今天过得挺顺利的呀！")
        #expect(prefetchQueries.withLock { $0 } == ["你今天怎么样？"])
        #expect(enqueuedPairs.withLock { $0 } == 1)

        let card = await session.endCall()
        #expect(await session.currentPhase() == .ended)
        #expect(card.sessionID == "call-001")
        #expect(card.characterID == "char-alice")
        #expect(card.transcriptTurns.count == 2)
        #expect(card.queuedMemoryWriteCount == 1)
        #expect(!card.wasOfflineDegraded)
        #expect(card.durationSeconds > 0)
        // Idempotent second endCall returns exact cached card
        #expect(await session.endCall() == card)

        let phases = observedPhases.withLock { $0 }
        #expect(phases.contains(.connecting))
        #expect(phases.contains(.listening))
        #expect(phases.contains(.muted))
        #expect(phases.contains(.thinking))
        #expect(phases.contains(.speaking))
        #expect(phases.contains(.ended))
    }

    @Test
    func `Cloud outage degrades seamlessly to DualLocalAuxiliaryBrain without repeating notice and recovers`(
    ) async throws {
        let clock = StepClock(startEpoch: 1_760_001_000, stepSeconds: 3.0)
        let ttsRouter = DualTrackTTSRouter(
            localEngine: FixedChunkTTSEngine(engineID: "local.qwen3.tts"),
            configuration: TTSRouteConfiguration(activeTrack: .localMLX),
        )
        let localBrain = DualLocalAuxiliaryBrain(
            primaryBackend: StubLocalTextBackend(kind: .appleFoundationModels, reply: "我一直在听你说呢。"),
            fallbackBackend: StubLocalTextBackend(kind: .mlxSwiftLM, reply: "MLX离线回复"),
        )
        let cloud = ScriptedCloudResponder(steps: [
            .failure(URLError(.notConnectedToInternet)),
            .failure(URLError(.timedOut)),
            .reply("网络回来啦，刚才的事我都记着。"),
        ])

        let session = VoiceCallSessionActor(
            sessionID: "call-offline",
            characterID: "char-alice",
            cloudResponder: cloud,
            localFallbackBrain: localBrain,
            ttsRouter: ttsRouter,
            clock: { clock.next() },
        )
        _ = try await session.startCall()

        // Turn 1: outage -> degrades to local brain with gentle one-time notice
        let turn1 = try await session.processUserUtterance(transcript: "喂，能听见吗？")
        #expect(turn1.usedOfflineFallback)
        #expect(!turn1.didRecoverToCloud)
        #expect(turn1.assistantTurn.wasOfflineDegraded)
        #expect(turn1.assistantTurn.text.contains("网络有点不稳定"))
        #expect(turn1.assistantTurn.text.contains("我一直在听你说呢。"))
        #expect(await session.currentCapsuleSnapshot().isOfflineDegraded)

        // Turn 2: still offline -> local brain answers cleanly without repeating offline notice
        let turn2 = try await session.processUserUtterance(transcript: "我下班路上有点堵车")
        #expect(turn2.usedOfflineFallback)
        #expect(!turn2.didRecoverToCloud)
        #expect(!turn2.assistantTurn.text.contains("网络有点不稳定"))
        #expect(turn2.assistantTurn.text == "我一直在听你说呢。")

        // Turn 3: cloud recovers -> seamlessly switches back to cloud responder
        let turn3 = try await session.processUserUtterance(transcript: "现在到家了")
        #expect(!turn3.usedOfflineFallback)
        #expect(turn3.didRecoverToCloud)
        #expect(!turn3.assistantTurn.wasOfflineDegraded)
        #expect(turn3.assistantTurn.text == "网络回来啦，刚才的事我都记着。")
        #expect(await !(session.currentCapsuleSnapshot().isOfflineDegraded))

        let summary = await session.endCall()
        #expect(summary.wasOfflineDegraded)
        #expect(summary.transcriptTurns.count == 6)
        #expect(summary.summaryText.contains("端侧离线降级"))
    }

    @Test
    func `VoiceOutboundTranscoder.cacheRelativePath stays strictly relative to cacheDir without double cache prefix`(
    ) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-voice-relpath-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) } // try?-ok: test temp cleanup
        let paths = KithPaths(rootURL: root)
        try paths.ensureCoreDirectories()

        let relativePath = VoiceOutboundTranscoder.cacheRelativePath(forFileName: "voice-1.ogg")
        #expect(relativePath == "voice-outbound/voice-1.ogg")
        #expect(!relativePath.hasPrefix("cache/"))

        let resolved = paths.cacheDir.appendingPathComponent(relativePath, isDirectory: false)
        let validated = try PathGuard.validateContainedURL(
            resolved,
            within: paths.cacheDir,
            allowNonexistentLeaf: true,
        )
        #expect(validated.path.hasSuffix("/cache/voice-outbound/voice-1.ogg"))
        #expect(!validated.path.contains("/cache/cache/"))
    }
}

private struct StaticAudioProbe: AudioHardwareProbe, Sendable {
    let devices: [AudioHardwareDeviceDescriptor]
    func enumerateDevices() throws -> [AudioHardwareDeviceDescriptor] { devices }
}

private actor NoOpRouteApplier: AudioEngineRouteApplier {
    func applyRoutePlan(_: SplitAudioRoutePlan) async throws {}
}

private struct FixedChunkTTSEngine: StreamingTTSEngine, Sendable {
    let engineID: String
    let kind: VoiceEngineKind = .mlxQwen3TTS

    func synthesizeStream(_ request: TTSSynthesisRequest) -> AsyncThrowingStream<TTSAudioChunk, Error> {
        let id = engineID
        return AsyncThrowingStream { continuation in
            let chunk = TTSAudioChunk(
                pcm: PCMFloatChunk(samples: [0.1, 0.2, -0.1, 0.05], sampleRate: 24000),
                sentenceIndex: request.sentenceIndex,
                chunkIndex: 0,
                isFinalChunkOfSentence: true,
                providerID: id,
            )
            continuation.yield(chunk)
            continuation.finish()
        }
    }

    func unload() async {}
}

private struct StubLocalTextBackend: LocalTextInferenceBackend, Sendable {
    let backendKind: LocalAuxiliaryBackendKind
    let reply: String
    init(kind: LocalAuxiliaryBackendKind, reply: String) {
        backendKind = kind
        self.reply = reply
    }

    func checkAvailability() async -> LocalBackendAvailability { .available }
    func generate(prompt _: String, systemPrompt _: String?, maxTokens _: Int) async throws -> String { reply }
    func unloadWeights(reason _: String) async {}
}

private actor ScriptedCloudResponder: VoiceCloudResponder {
    enum Step: Sendable {
        case reply(String)
        case failure(any Error)
    }

    private var steps: [Step]
    init(steps: [Step]) { self.steps = steps }

    func generateReply(
        transcript _: String,
        memorySnippets _: [String],
        history _: [VoiceCallTranscriptTurn],
    ) async throws -> String {
        guard !steps.isEmpty else { return "ok" }
        switch steps.removeFirst() {
        case let .reply(text): return text
        case let .failure(error): throw error
        }
    }
}

private final class StepClock: Sendable {
    private let state: OSAllocatedUnfairLock<(Double, Double)>
    init(startEpoch: Double, stepSeconds: Double) {
        state = OSAllocatedUnfairLock(initialState: (startEpoch, stepSeconds))
    }

    func next() -> Date {
        let epoch = state.withLock { current -> Double in
            let value = current.0
            current.0 += current.1
            return value
        }
        return Date(timeIntervalSince1970: epoch)
    }
}
