// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithChannels
import KithContracts
import KithCore
import KithDaemon
import KithMemory
import os
import Testing

@Suite("DaemonPhase5VoiceBridge Cross-Module Real SQLite, IM Voice & WebRTC Tests")
struct Phase5VoiceBridgeTests {
    @Test
    func `Real SQLite WAL + VoicePrefetcher hard-blocks remote providers and queues post-turn memory writes`(
    ) async throws {
        let (rootURL, paths) = try Self.makeTempPaths()
        defer { try? FileManager.default.removeItem(at: rootURL) } // try?-ok: test temp cleanup

        let store = try await CharacterDatabaseStore.open(characterID: "char-alice", paths: paths)

        let ingestor = MemoryIngestor()
        let ingested = try await ingestor.ingest(
            MemoryFactCandidate(
                id: "fact-coffee-01",
                characterID: "char-alice",
                layer: .semantic,
                subjectKind: "owner",
                audienceScope: "private_owner",
                gist: "主人周末喜欢喝手冲拿铁",
                importance: 0.9,
            ),
            into: store,
        )
        if case .inserted = ingested {
            // Seeded real SQLite fact + FTS5 row successfully.
        } else {
            Issue.record("Expected real SQLite memory fact insertion, got \(ingested)")
        }

        let remoteEmbedder = RemoteProbeEmbeddingProvider()
        let cloudResponder = CapturingVoiceCloudResponder(reply: "你周末最爱喝手冲拿铁呀！")
        let localBrain = DualLocalAuxiliaryBrain(
            primaryBackend: StubVoiceLocalBackend(reply: "本地离线回复"),
            fallbackBackend: StubVoiceLocalBackend(reply: "MLX离线回复"),
        )
        let ttsRouter = DualTrackTTSRouter(
            localEngine: DeterministicTTSEngine(engineID: "local.qwen3.tts"),
            configuration: TTSRouteConfiguration(activeTrack: .localMLX),
        )
        let bridge = DaemonPhase5VoiceBridge(paths: paths)

        let launch = VoiceCallLaunchRequest(
            sessionID: "call-sqlite-01",
            characterID: "char-alice",
            memoryStore: store,
            cloudResponder: cloudResponder,
            localFallbackBrain: localBrain,
            ttsRouter: ttsRouter,
            embeddingProvider: remoteEmbedder,
        )
        let initialCapsule = try await bridge.startVoiceCall(launch)
        #expect(initialCapsule.phase == .listening)

        let outcome = try await bridge.processVoiceTurn(
            sessionID: "call-sqlite-01",
            transcript: "我周末喜欢喝什么",
        )
        #expect(outcome.memoryWriteQueued)
        #expect(remoteEmbedder.callCount() == 0)

        let telemetry = try #require(await bridge.lastPrefetchTelemetry(for: "call-sqlite-01"))
        #expect(telemetry.blockedRemoteProviders)
        #expect(telemetry.snippetCount >= 1)

        let passedSnippets = await cloudResponder.capturedSnippets()
        #expect(passedSnippets.contains { $0.contains("手冲拿铁") })

        #expect(await bridge.pendingMemoryWriteCount() == 1)
        let drainedRecords = OSAllocatedUnfairLock<[PostTurnMemoryRecord]>(initialState: [])
        let drainedCount = try await bridge.drainQueuedVoiceMemories { record in
            drainedRecords.withLock { $0.append(record) }
        }
        #expect(drainedCount == 1)
        #expect(await bridge.pendingMemoryWriteCount() == 0)
        let capturedRecord = try #require(drainedRecords.withLock { $0.first })
        #expect(capturedRecord.userTranscript == "我周末喜欢喝什么")
        #expect(capturedRecord.assistantReply == "你周末最爱喝手冲拿铁呀！")

        let summary = try await bridge.endVoiceCall(sessionID: "call-sqlite-01")
        #expect(summary.queuedMemoryWriteCount == 1)
        #expect(await bridge.activeSessionCount() == 0)
        #expect(await bridge.completedCards().count == 1)
        try store.close()
    }

    @Test
    func `Async IM voice delivery enforces capability probe, 0600 WAV container inspection, and text fallbacks`(
    ) async throws {
        let (rootURL, paths) = try Self.makeTempPaths()
        defer { try? FileManager.default.removeItem(at: rootURL) } // try?-ok: test temp cleanup

        let channelID = try ChannelEntityID.parse("telegram:dm:42001")
        let deterministicWAVBuilder: VoiceOutboundAttachmentBuilder = { pcm, _, targetPaths in
            let outboundDir = targetPaths.cacheDir.appendingPathComponent("voice-outbound", isDirectory: true)
            try FileManager.default.createDirectory(at: outboundDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o700)],
                ofItemAtPath: outboundDir.path,
            )
            let fileName = "voice-test-\(UUID().uuidString.lowercased()).wav"
            let fileURL = outboundDir.appendingPathComponent(fileName, isDirectory: false)
            let wavData = try VoiceAudioContainerInspector.encodePCMFloatAsWAV(pcm)
            try wavData.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o600)],
                ofItemAtPath: fileURL.path,
            )
            let inspected = try VoiceAudioContainerInspector.inspectFile(at: fileURL)
            return ChannelAttachment(
                kind: .voice,
                relativePath: VoiceOutboundTranscoder.cacheRelativePath(forFileName: fileName),
                mimeType: "audio/wav",
                fileName: fileName,
                byteSize: Int64(wavData.count),
                durationSeconds: inspected.durationSeconds,
            )
        }

        let bridge = DaemonPhase5VoiceBridge(paths: paths, attachmentBuilder: deterministicWAVBuilder)
        let ttsRouter = DualTrackTTSRouter(
            localEngine: DeterministicTTSEngine(engineID: "local.qwen3.tts"),
            configuration: TTSRouteConfiguration(activeTrack: .localMLX),
        )

        // Scenario 1: Voice-capable channel + explicit voice request -> validated 0600 WAV sent
        let voiceAdapter = StubVoiceChannelAdapter(id: "tg-main", supportsVoice: true)
        let result1 = await bridge.deliverReplyWithVoicePolicy(
            userMessage: "发个语音说晚安",
            replyText: "晚安呀，好梦！✨",
            channelID: channelID,
            adapter: voiceAdapter,
            ttsRouter: ttsRouter,
            policyConfig: VoiceReplyPolicyConfig(policy: .onlyWhenRequested),
        )
        if case let .sentVoice(_, attachment, metadata, outcome) = result1 {
            #expect(attachment.relativePath.hasPrefix("voice-outbound/"))
            #expect(!attachment.relativePath.hasPrefix("cache/"))
            #expect(metadata.format == .wav)
            #expect(metadata.durationSeconds > 0)
            if case .sent = outcome {} else { Issue.record("Expected .sent outcome") }

            let fileURL = paths.cacheDir.appendingPathComponent(attachment.relativePath, isDirectory: false)
            let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            #expect(perms == 0o600)
        } else {
            Issue.record("Expected .sentVoice delivery result, got \(result1)")
        }
        let sentVoiceMsgs = await voiceAdapter.sentMessages()
        #expect(sentVoiceMsgs.count == 1)
        #expect(sentVoiceMsgs[0].attachments.count == 1)

        // Scenario 2: Channel lacks voice capability OR user denies voice -> pure text, zero attachments
        let textOnlyAdapter = StubVoiceChannelAdapter(id: "text-only", supportsVoice: false)
        let result2a = await bridge.deliverReplyWithVoicePolicy(
            userMessage: "发个语音说晚安",
            replyText: "晚安！",
            channelID: channelID,
            adapter: textOnlyAdapter,
            ttsRouter: ttsRouter,
            policyConfig: VoiceReplyPolicyConfig(policy: .alwaysVoice),
        )
        if case .sentText = result2a {} else { Issue.record("Expected .sentText when channel lacks voice cap") }

        let result2b = await bridge.deliverReplyWithVoicePolicy(
            userMessage: "别发语音，打字说晚安",
            replyText: "好的，打字说晚安。",
            channelID: channelID,
            adapter: voiceAdapter,
            ttsRouter: ttsRouter,
            policyConfig: VoiceReplyPolicyConfig(policy: .alwaysVoice),
        )
        if case .sentText = result2b {} else { Issue.record("Expected .sentText when user denies voice") }
        #expect(await (textOnlyAdapter.sentMessages()).first?.attachments.isEmpty == true)

        // Scenario 3: TTS failure -> graceful fallback to original plain text (never drops reply!)
        let failingRouter = DualTrackTTSRouter(
            localEngine: FailingTTSEngine(),
            configuration: TTSRouteConfiguration(activeTrack: .localMLX, enableAutoFallback: false),
        )
        let fallbackAdapter = StubVoiceChannelAdapter(id: "tg-fallback", supportsVoice: true)
        let result3 = await bridge.deliverReplyWithVoicePolicy(
            userMessage: "发条语音给我听",
            replyText: "今天也辛苦啦，早点休息。",
            channelID: channelID,
            adapter: fallbackAdapter,
            ttsRouter: failingRouter,
            policyConfig: VoiceReplyPolicyConfig(policy: .onlyWhenRequested),
        )
        if case .sentTextFallback = result3 {} else { Issue.record("Expected .sentTextFallback on TTS error") }
        let fallbackMsgs = await fallbackAdapter.sentMessages()
        #expect(fallbackMsgs.count == 1)
        #expect(fallbackMsgs[0].text == "今天也辛苦啦，早点休息。")
        #expect(fallbackMsgs[0].attachments.isEmpty)
    }

    @Test
    func `WebRTC signaling hook accepts offer/ICE and closes active voice call with summary card on hangup`(
    ) async throws {
        let (rootURL, paths) = try Self.makeTempPaths()
        defer { try? FileManager.default.removeItem(at: rootURL) } // try?-ok: test temp cleanup

        let store = try await CharacterDatabaseStore.open(characterID: "char-rtc", paths: paths)

        let bridge = DaemonPhase5VoiceBridge(paths: paths)
        let ttsRouter = DualTrackTTSRouter(
            localEngine: DeterministicTTSEngine(engineID: "local.qwen3.tts"),
            configuration: TTSRouteConfiguration(activeTrack: .localMLX),
        )
        let launch = VoiceCallLaunchRequest(
            sessionID: "rtc-call-1",
            characterID: "char-rtc",
            memoryStore: store,
            cloudResponder: CapturingVoiceCloudResponder(reply: "听见啦"),
            localFallbackBrain: DualLocalAuxiliaryBrain(
                primaryBackend: StubVoiceLocalBackend(reply: "离线"),
                fallbackBackend: StubVoiceLocalBackend(reply: "离线"),
            ),
            ttsRouter: ttsRouter,
        )
        _ = try await bridge.startVoiceCall(launch)
        #expect(await bridge.activeSessionCount() == 1)

        let offerAck = await bridge.handleWebRTCSignal(
            WebRTCAudioTrackSignal(
                sessionID: "rtc-call-1",
                payload: .offer(WebRTCSessionDescription(type: .offer, sdp: "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111")),
            ),
        )
        #expect(offerAck.accepted)
        #expect(offerAck.action == .offerAccepted)

        let iceAck = await bridge.handleWebRTCSignal(
            WebRTCAudioTrackSignal(
                sessionID: "rtc-call-1",
                payload: .iceCandidate(
                    WebRTCICECandidate(candidate: "candidate:1 1 UDP 2122252543 192.0.2.1 54321 typ host"),
                ),
            ),
        )
        #expect(iceAck.accepted)
        #expect(iceAck.action == .iceCandidateAccepted)

        let hangupAck = await bridge.handleWebRTCSignal(
            WebRTCAudioTrackSignal(sessionID: "rtc-call-1", payload: .hangup(reason: "remote_hangup")),
        )
        #expect(hangupAck.accepted)
        #expect(hangupAck.action == .hangupClosedCall)
        #expect(hangupAck.summaryCard?.sessionID == "rtc-call-1")
        #expect(await bridge.activeSessionCount() == 0)
        #expect(await bridge.webRTCSignalCount(for: "rtc-call-1") == 3)

        // Second hangup is idempotent with no active call
        let repeatHangup = await bridge.handleWebRTCSignal(
            WebRTCAudioTrackSignal(sessionID: "rtc-call-1", payload: .hangup(reason: nil)),
        )
        #expect(repeatHangup.accepted)
        #expect(repeatHangup.action == .hangupNoActiveCall)
        #expect(repeatHangup.summaryCard == nil)
        try store.close()
    }

    private static func makeTempPaths() throws -> (URL, KithPaths) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-phase5-bridge-\(UUID().uuidString)", isDirectory: true)
        let paths = KithPaths(rootURL: root)
        try paths.ensureCoreDirectories()
        return (root, paths)
    }
}

private final class RemoteProbeEmbeddingProvider: EmbeddingProvider, Sendable {
    let providerID = "remote.embed.probe"
    let endpoint = "https://embed.example.com/v1"
    let modelName = "text-embedding-3-small"
    let isLocal = false
    private let calls = OSAllocatedUnfairLock(initialState: 0)

    func callCount() -> Int { calls.withLock { $0 } }

    func embed(texts _: [String]) async throws -> [[Float]] {
        calls.withLock { $0 += 1 }
        return [[0.1, 0.2, 0.3]]
    }
}

private actor CapturingVoiceCloudResponder: VoiceCloudResponder {
    private let reply: String
    private var snippets: [String] = []

    init(reply: String) { self.reply = reply }
    func capturedSnippets() -> [String] { snippets }

    func generateReply(
        transcript _: String,
        memorySnippets: [String],
        history _: [VoiceCallTranscriptTurn],
    ) async throws -> String {
        snippets = memorySnippets
        return reply
    }
}

private struct StubVoiceLocalBackend: LocalTextInferenceBackend, Sendable {
    let backendKind: LocalAuxiliaryBackendKind = .appleFoundationModels
    let reply: String
    func checkAvailability() async -> LocalBackendAvailability { .available }
    func generate(prompt _: String, systemPrompt _: String?, maxTokens _: Int) async throws -> String { reply }
    func unloadWeights(reason _: String) async {}
}

private struct DeterministicTTSEngine: StreamingTTSEngine, Sendable {
    let engineID: String
    let kind: VoiceEngineKind = .mlxQwen3TTS

    func synthesizeStream(_ request: TTSSynthesisRequest) -> AsyncThrowingStream<TTSAudioChunk, Error> {
        let id = engineID
        return AsyncThrowingStream { continuation in
            let samples = (0 ..< 4800).map { 0.25 * Float(sin(2.0 * Double.pi * 440.0 * Double($0) / 24000.0)) }
            let pcm = PCMFloatChunk(samples: samples, sampleRate: 24000)
            continuation.yield(
                TTSAudioChunk(
                    pcm: pcm,
                    sentenceIndex: request.sentenceIndex,
                    chunkIndex: 0,
                    isFinalChunkOfSentence: true,
                    providerID: id,
                ),
            )
            continuation.finish()
        }
    }

    func unload() async {}
}

private struct FailingTTSEngine: StreamingTTSEngine, Sendable {
    let engineID = "failing.tts"
    let kind: VoiceEngineKind = .mlxQwen3TTS

    func synthesizeStream(_: TTSSynthesisRequest) -> AsyncThrowingStream<TTSAudioChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(
                throwing: KithDomainError(
                    code: .providerUnavailable,
                    userFacingSummaryKey: "voice.tts.failed",
                    diagnosticDetail: "Simulated TTS engine error.",
                ),
            )
        }
    }

    func unload() async {}
}

private actor StubVoiceChannelAdapter: ChannelAdapter {
    nonisolated let id: String
    nonisolated let caps: ChannelCaps
    private var sent: [ChannelMessage] = []

    init(id: String, supportsVoice: Bool) {
        self.id = id
        caps = ChannelCaps(
            supportsQuote: true,
            supportsRecall: true,
            supportsEdit: false,
            supportsTypingIndicator: true,
            supportsVoiceMessage: supportsVoice,
            supportsImage: true,
            supportsVideo: false,
            supportsFile: true,
            supportsMergedForward: false,
            supportsPoke: false,
            supportsMention: true,
            maxTextUTF16Length: 4096,
        )
    }

    func start(eventHandler _: @escaping @Sendable (ChannelEvent) async -> Void) async throws {}
    func stop() async {}

    func send(_ message: ChannelMessage) async -> DeliveryOutcome {
        sent.append(message)
        return .sent(remoteMessageID: "remote-\(sent.count)")
    }

    func recall(messageID _: String, in _: ChannelEntityID) async -> DeliveryOutcome { .sent(remoteMessageID: "ok") }
    func sendTyping(in _: ChannelEntityID) async throws {}
    func sentMessages() -> [ChannelMessage] { sent }
}
