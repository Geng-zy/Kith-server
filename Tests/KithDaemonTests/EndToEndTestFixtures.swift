// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import GRDB
import KithAI
import KithChannels
import KithContracts
import KithCore
import KithDaemon
import KithMemory
import os
import Testing

struct E2EFixedMemoryProbe: HardwareMemoryProbe, Sendable {
    let gigabytes: UInt64

    func sample() -> HardwareMemoryProbeResult {
        let bytes = gigabytes * 1024 * 1024 * 1024
        return HardwareMemoryProbeResult(physicalMemoryBytes: bytes, recommendedMaxWorkingSetBytes: bytes / 2)
    }
}

struct E2ENoopSleepBackend: SleepAssertionBackend, Sendable {
    func createPreventIdleSleepAssertion(name _: String) throws -> UInt32 { 1 }
    func releaseAssertion(id _: UInt32) throws {}
    func currentPowerSource() -> PowerSourceSnapshot {
        PowerSourceSnapshot(isOnACPower: true, batteryPercentage: 100)
    }
}

struct E2ELocalEmbeddingProvider: EmbeddingProvider, Sendable {
    let providerID = "e2e-local-embed"
    let endpoint = "local://mlx-embed"
    let modelName = "bge-e2e-4d"
    let isLocal = true

    func embed(texts: [String]) async throws -> [[Float]] {
        texts.map { ($0.contains("骑行") || $0.contains("湖边")) ? [0.8, 0.6, 0.0, 0.0] : [0.0, 0.0, 0.8, 0.6] }
    }
}

final class E2ERemoteProbeEmbedder: EmbeddingProvider, Sendable {
    let providerID = "e2e-remote-embed"
    let endpoint = "https://embed.example.com/v1"
    let modelName = "remote-embed"
    let isLocal = false
    private let countLock = OSAllocatedUnfairLock(initialState: 0)

    func embed(texts _: [String]) async throws -> [[Float]] {
        countLock.withLock { $0 += 1 }
        return [[1.0, 0.0, 0.0, 0.0]]
    }

    func callCount() -> Int { countLock.withLock { $0 } }
}

actor E2ELeakingStubLLMProvider: LLMProvider {
    nonisolated let id = "e2e-stub-llm"
    nonisolated let capabilities = LLMCapabilities(
        supportsVision: false,
        maxContextTokens: 32768,
        maxOutputTokens: 2048,
    )
    private let syntheticSecret: String
    private var calls = 0

    init(syntheticSecret: String) { self.syntheticSecret = syntheticSecret }
    func callCount() -> Int { calls }

    nonisolated func streamCompletion(_: LLMRequest) -> AsyncThrowingStream<LLMChunk, Error> {
        let leakedKey = syntheticSecret
        return AsyncThrowingStream { continuation in
            Task {
                await self.increment()
                let raw = "<think>internal hidden reasoning</think>"
                    + "[本轮动态上下文] key=\(leakedKey) 晚上记得早点休息呀！"
                continuation.yield(.textDelta(raw))
                continuation.yield(.completed(finishReason: "stop", usage: nil))
                continuation.finish()
            }
        }
    }

    private func increment() { calls += 1 }
}

actor E2EOutboxBackedChannelAdapter: ChannelAdapter {
    nonisolated let id: String
    nonisolated let caps: ChannelCaps
    private let outbox = ChannelOutboxCoordinator()
    private var sentMessages: [ChannelMessage] = []

    init(id: String, caps: ChannelCaps) {
        self.id = id
        self.caps = caps
    }

    func start(eventHandler _: @escaping @Sendable (ChannelEvent) async -> Void) async throws {}
    func stop() async {}
    func sendTyping(in _: ChannelEntityID) async throws {}
    func recall(messageID _: String, in _: ChannelEntityID) async -> DeliveryOutcome { .sent(remoteMessageID: "r") }
    func recordedMessages() -> [ChannelMessage] { sentMessages }

    func send(_ message: ChannelMessage) async -> DeliveryOutcome {
        await outbox.dispatch(idempotencyKey: "\(id):\(message.id)", channelID: message.channelID) {
            await self.record(message)
        }
    }

    private func record(_ message: ChannelMessage) -> DeliveryOutcome {
        sentMessages.append(message)
        return .sent(remoteMessageID: "e2e-remote-\(sentMessages.count)")
    }
}

actor E2EVoiceCloudResponder: VoiceCloudResponder {
    private var captured: [[String]] = []

    func generateReply(
        transcript _: String,
        memorySnippets: [String],
        history _: [VoiceCallTranscriptTurn],
    ) async throws -> String {
        captured.append(memorySnippets)
        return "你睡前最喜欢喝热洋甘菊茶啦！"
    }

    func capturedMemoryBatches() -> [[String]] { captured }
}

struct E2ELocalVoiceFallbackBrain: LocalTextInferenceBackend, Sendable {
    let backendKind: LocalAuxiliaryBackendKind = .appleFoundationModels
    func checkAvailability() async -> LocalBackendAvailability { .available }
    func generate(prompt _: String, systemPrompt _: String?, maxTokens _: Int) async throws -> String { "本地安心陪你呀。" }
    func unloadWeights(reason _: String) async {}
}

struct E2EDeterministicTTSEngine: StreamingTTSEngine, Sendable {
    let engineID = "e2e-local-tts"
    let kind: VoiceEngineKind = .mlxQwen3TTS

    func synthesizeStream(_ request: TTSSynthesisRequest) -> AsyncThrowingStream<TTSAudioChunk, Error> {
        let id = engineID
        return AsyncThrowingStream { continuation in
            let samples = (0 ..< 2400).map { idx in Float(sin(Double(idx) * 0.05) * 0.25) }
            continuation.yield(TTSAudioChunk(
                pcm: PCMFloatChunk(samples: samples, sampleRate: 24000, channels: 1),
                sentenceIndex: request.sentenceIndex,
                chunkIndex: 0,
                isFinalChunkOfSentence: true,
                providerID: id,
            ))
            continuation.finish()
        }
    }

    func unload() async {}
}

actor E2EAsyncGate {
    private var entered = false
    private var released = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func signalEnteredAndWaitForRelease() async {
        entered = true
        let pending = enterWaiters
        enterWaiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
        if released { return }
        await withCheckedContinuation { cont in
            if released { cont.resume() } else { releaseWaiters.append(cont) }
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { cont in
            if entered { cont.resume() } else { enterWaiters.append(cont) }
        }
    }

    func release() {
        released = true
        let pending = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

enum E2EHelpers {
    static let fullTelegramCaps = ChannelCaps(
        supportsQuote: true,
        supportsRecall: true,
        supportsEdit: false,
        supportsTypingIndicator: true,
        supportsVoiceMessage: true,
        supportsImage: true,
        supportsVideo: true,
        supportsFile: true,
        supportsMergedForward: false,
        supportsPoke: false,
        supportsMention: true,
        maxTextUTF16Length: 4096,
    )

    static let textOnlyCaps = ChannelCaps(
        supportsQuote: false,
        supportsRecall: false,
        supportsEdit: false,
        supportsTypingIndicator: false,
        supportsVoiceMessage: false,
        supportsImage: false,
        supportsVideo: false,
        supportsFile: false,
        supportsMergedForward: false,
        supportsPoke: false,
        supportsMention: false,
        maxTextUTF16Length: 2000,
    )

    static func cleanupDirectory(_ url: URL) {
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            // Best-effort temporary sandbox cleanup.
        }
    }

    static func verifyMemoryRecallAndRegretCascade(
        store: CharacterDatabaseStore,
        charID: String,
        channelID: ChannelEntityID,
        fixedNow: Date,
    ) async throws {
        let localEmbedder = E2ELocalEmbeddingProvider()
        let vectorBackend = SQLiteVecVectorBackend()
        let spaceHash = try VectorSpaceFingerprint.make(
            endpoint: localEmbedder.endpoint,
            model: localEmbedder.modelName,
        )
        let unixNow = Int64(fixedNow.timeIntervalSince1970)

        try await store.write { db in
            try db.execute(
                sql: """
                INSERT INTO messages (
                    id, character_id, channel_entity_id, sender_id,
                    is_from_owner, direction, body, is_recalled, is_incognito, created_at
                ) VALUES (?, ?, ?, ?, 1, 'in', ?, 0, 0, ?)
                """,
                arguments: ["msg-e2e-01", charID, channelID.canonicalString, "owner-1", "我周日喜欢去湖边骑行", unixNow],
            )
        }

        let ingestor = MemoryIngestor(vectorBackend: vectorBackend)
        let candidate = MemoryFactCandidate(
            id: "fact-e2e-cycling",
            characterID: charID,
            layer: .semantic,
            subjectKind: "owner",
            audienceScope: "private_owner",
            gist: "主人周日喜欢去湖边骑行",
            sourceMessageID: "msg-e2e-01",
            importance: 0.9,
            embedding: [0.8, 0.6, 0.0, 0.0],
            embeddingSpaceHash: spaceHash,
            observedAt: fixedNow,
        )
        let ingestOutcome = try await ingestor.ingest(candidate, into: store)
        guard case .inserted("fact-e2e-cycling", _) = ingestOutcome else {
            Issue.record("Unexpected ingest outcome: \(ingestOutcome)")
            return
        }

        let retriever = HybridRetriever(vectorBackend: vectorBackend, embeddingProvider: localEmbedder)
        let recallBefore = try await retriever.retrieve(
            from: store,
            query: RetrievalQuery(characterID: charID, queryText: "周日湖边骑行", now: fixedNow),
        )
        let matchedFact = try #require(recallBefore.facts.first { $0.factID == "fact-e2e-cycling" })
        #expect(matchedFact.matchedChannels.contains(.fts) && matchedFact.matchedChannels.contains(.vector))

        let regret = try await RegretCascadeCleaner.applyMessageRegret(
            in: store,
            characterID: charID,
            messageID: "msg-e2e-01",
            mode: .physicalDelete,
            now: fixedNow,
        )
        #expect(regret.messageAffected && regret.deletedFactIDs == ["fact-e2e-cycling"] && regret
            .tombstonesRecorded >= 1)

        let counts: (Int, Int, Int, Int) = try await store.read { db in
            let msgs = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM messages WHERE id = ?",
                arguments: ["msg-e2e-01"],
            ) ?? -1
            let facts = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM memory_facts WHERE id = ?",
                arguments: ["fact-e2e-cycling"],
            ) ?? -1
            let fts = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM memory_facts_fts WHERE fact_id = ?",
                arguments: ["fact-e2e-cycling"],
            ) ?? -1
            let tomb = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM memory_deletions WHERE target_id = ?",
                arguments: ["msg-e2e-01"],
            ) ?? -1
            return (msgs, facts, fts, tomb)
        }
        #expect(counts.0 == 0 && counts.1 == 0 && counts.2 == 0 && counts.3 >= 1)

        let vecAfter = try await store.read { db in
            try vectorBackend.searchCosine(
                in: db,
                characterID: charID,
                queryVector: [0.8, 0.6, 0.0, 0.0],
                spaceHash: spaceHash,
                allowedScopes: ["private_owner"],
                limit: 5,
            )
        }
        #expect(vecAfter.isEmpty)
        #expect(try await ingestor.ingest(candidate, into: store) == .abortedSourceRecalled)

        _ = try await ingestor.ingest(
            MemoryFactCandidate(
                id: "fact-e2e-tea",
                characterID: charID,
                layer: .semantic,
                subjectKind: "owner",
                audienceScope: "private_owner",
                gist: "主人睡前喜欢喝洋甘菊茶",
                importance: 0.9,
                observedAt: fixedNow,
            ),
            into: store,
        )
    }

    static func exportAndVerifyZeroLeakageZip(
        paths: KithPaths,
        rootDir: URL,
        syntheticAPIKey: String,
        liveLeases: ActiveLeaseSummary,
        fixedNow: Date,
    ) async throws {
        let hostHome = NSHomeDirectory()
        let hostUser = NSUserName()
        let privateChatMarker = "E2E_SECRET_CHAT_7741"
        let diagLogURL = paths.logsDir.appendingPathComponent("e2e-runtime.jsonl", isDirectory: false)
        let logPayload = [
            "{\"level\":\"info\",\"message\":\"trace \(hostHome)/private auth=\(syntheticAPIKey)\"}",
            "{\"level\":\"debug\",\"message_content\":\"\(privateChatMarker)\"}",
        ].joined(separator: "\n") + "\n"
        try Data(logPayload.utf8).write(to: diagLogURL)

        let memorySnapshot = try ProcessMemoryMetrics.captureCurrentProcess(hardwareTierOverride: .compact16GB)
        let runner = ProcessGroupRunner()
        let exporter = DiagnosticBundleExporter(paths: paths, runner: runner)
        let receipt = try await exporter.export(
            input: DiagnosticBundleInput(
                sanitizedConfigSummary: [
                    "endpoint": "https://alt-endpoint.example.com/v1",
                    "api_key": syntheticAPIKey,
                ],
                memorySnapshot: memorySnapshot,
                memoryPressureLevel: .normal,
                activeLeaseSummary: liveLeases,
                logFileURLs: [diagLogURL],
            ),
            createdAt: fixedNow,
        )

        var zipStat = stat()
        #expect(Darwin.lstat(receipt.archiveURL.path, &zipStat) == 0)
        #expect((zipStat.st_mode & 0o777) == 0o600)

        let inspectDir = rootDir.appendingPathComponent("e2e-unzip", isDirectory: true)
        try FileManager.default.createDirectory(at: inspectDir, withIntermediateDirectories: true)
        let unzipEnv = try SubprocessEnvironment(paths: paths)
        let unzipResult = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-q", "-o", receipt.archiveURL.path, "-d", inspectDir.path],
            environment: unzipEnv,
            timeout: .seconds(15),
        )
        #expect(unzipResult.exitCode == 0)

        let bundleRoot = inspectDir.appendingPathComponent("kith-diagnostic-bundle", isDirectory: true)
        for jsonName in ["manifest.json", "system_profile.json", "runtime_and_models.json", "leases.json"] {
            let jsonData = try Data(contentsOf: bundleRoot.appendingPathComponent(jsonName))
            #expect(try (JSONSerialization.jsonObject(with: jsonData)) is [String: Any])
        }

        let extracted = try collectRegularFiles(under: inspectDir)
        #expect(extracted.count >= 5)
        for fileURL in extracted {
            let data = try Data(contentsOf: fileURL)
            let content = String(bytes: data, encoding: .utf8) ?? String(decoding: data, as: Unicode.UTF8.self)
            #expect(!content.contains(syntheticAPIKey))
            #expect(!content.contains(privateChatMarker))
            #expect(!content.contains(hostHome))
            if hostUser.count >= 2 {
                #expect(!content.localizedCaseInsensitiveContains(hostUser))
            }
        }
    }

    private static func collectRegularFiles(under root: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles],
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator where try url.resourceValues(forKeys: [.isRegularFileKey])
            .isRegularFile == true {
            files.append(url)
        }
        return files
    }
}
