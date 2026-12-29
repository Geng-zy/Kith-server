// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithChannels
import KithContracts
import KithCore
import KithMemory

/// Top-layer DAG bridge uniting `KithCore`, `KithContracts`, `KithMemory`, `KithAI`, and `KithChannels`
/// for real-time zero-network-prefetch voice calls, asynchronous IM voice messages, and WebRTC signaling.
public actor DaemonPhase5VoiceBridge {
    private static let maxArchivedSummaryCards = 64

    private let paths: KithPaths
    private let prefetcher: VoicePrefetcher
    private let attachmentBuilder: VoiceOutboundAttachmentBuilder
    private let clock: @Sendable () -> Date

    private var activeSessions: [String: VoiceCallSessionActor] = [:]
    private var startingSessionIDs: Set<String> = []
    private var latestPrefetchTelemetry: [String: VoicePrefetchTelemetry] = [:]
    private var completedSummaryCards: [VoiceCallSummaryCard] = []
    private var webRTCSignalCounts: [String: Int] = [:]

    public init(
        paths: KithPaths,
        prefetcher: VoicePrefetcher = VoicePrefetcher(),
        attachmentBuilder: VoiceOutboundAttachmentBuilder? = nil,
        clock: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.paths = paths
        self.prefetcher = prefetcher
        self.attachmentBuilder = attachmentBuilder
            ?? VoiceOutboundAttachmentFactory.defaultManagedFFmpegBuilder()
        self.clock = clock
    }

    // MARK: - Closure A: Real-Time Voice Calls & Zero-External-Network Memory Prefetch

    /// Warms the character's in-memory hot cache, wires strict zero-external-network `VoicePrefetcher` hooks
    /// and non-blocking post-turn memory queueing, and starts a new `VoiceCallSessionActor`.
    @discardableResult
    public func startVoiceCall(_ request: VoiceCallLaunchRequest) async throws -> VoiceCallCapsuleSnapshot {
        let trimmedID = request.sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw invalidFormatError("Voice call sessionID must not be empty.")
        }
        guard activeSessions[trimmedID] == nil, !startingSessionIDs.contains(trimmedID) else {
            throw invalidFormatError("Voice call session '\(trimmedID)' is already active.")
        }
        startingSessionIDs.insert(trimmedID)
        defer { startingSessionIDs.remove(trimmedID) }

        _ = try await prefetcher.warmCache(characterID: request.characterID, from: request.memoryStore)

        let prefetcher = prefetcher
        let store = request.memoryStore
        let vectorBackend = request.vectorBackend
        let embeddingProvider = request.embeddingProvider
        let rerankerProvider = request.rerankerProvider
        let channelEntityID = request.channelEntityID
        let clock = clock

        let prefetchHook: VoiceMemoryPrefetchHook = { [weak self] characterID, transcript in
            do {
                let result = try await prefetcher.prefetchForVoiceTurn(
                    characterID: characterID,
                    queryText: transcript,
                    from: store,
                    vectorBackend: vectorBackend,
                    embeddingProvider: embeddingProvider,
                    rerankerProvider: rerankerProvider,
                    now: clock(),
                )
                let snippets = result.facts.map(\.gist)
                let telemetry = VoicePrefetchTelemetry(
                    sessionID: trimmedID,
                    characterID: characterID,
                    blockedRemoteProviders: result.blockedRemoteProviders,
                    hotCacheCount: result.usedHotCacheCount,
                    localFTSCount: result.usedLocalFTSCount,
                    localVectorCount: result.usedLocalVectorCount,
                    latencyMs: result.latencyMilliseconds,
                    snippetCount: snippets.count,
                )
                await self?.recordPrefetchTelemetry(telemetry)
                return snippets
            } catch {
                let telemetry = VoicePrefetchTelemetry(
                    sessionID: trimmedID,
                    characterID: characterID,
                    blockedRemoteProviders: (embeddingProvider?.isLocal == false)
                        || (rerankerProvider?.isLocal == false),
                    hotCacheCount: 0,
                    localFTSCount: 0,
                    localVectorCount: 0,
                    latencyMs: 0,
                    snippetCount: 0,
                )
                await self?.recordPrefetchTelemetry(telemetry)
                return []
            }
        }

        let postTurnHook: VoicePostTurnMemoryEnqueueHook = { characterID, userTurn, assistantTurn in
            let record = PostTurnMemoryRecord(
                id: "voice-mem-\(trimmedID)-\(userTurn.id)",
                characterID: characterID,
                channelEntityID: channelEntityID,
                userTranscript: userTurn.text,
                assistantReply: assistantTurn.text,
                recordedAt: assistantTurn.timestamp,
            )
            return await prefetcher.enqueuePostTurnRecord(record)
        }

        let session = VoiceCallSessionActor(
            sessionID: trimmedID,
            characterID: request.characterID,
            cloudResponder: request.cloudResponder,
            localFallbackBrain: request.localFallbackBrain,
            ttsRouter: request.ttsRouter,
            routeController: request.routeController,
            bargeInController: request.bargeInController,
            prefetchHook: prefetchHook,
            postTurnEnqueueHook: postTurnHook,
            capsuleObserver: request.capsuleObserver,
            clock: clock,
        )

        let snapshot = try await session.startCall()
        activeSessions[trimmedID] = session
        return snapshot
    }

    public func processVoiceTurn(
        sessionID: String,
        transcript: String,
    ) async throws -> VoiceCallTurnOutcome {
        let session = try requireActiveSession(sessionID)
        return try await session.processUserUtterance(transcript: transcript)
    }

    @discardableResult
    public func setMuted(sessionID: String, muted: Bool) async throws -> VoiceCallCapsuleSnapshot {
        let session = try requireActiveSession(sessionID)
        return await session.setMuted(muted)
    }

    @discardableResult
    public func setPushToTalkActive(sessionID: String, active: Bool) async throws -> VoiceCallCapsuleSnapshot {
        let session = try requireActiveSession(sessionID)
        return await session.setPushToTalkActive(active)
    }

    @discardableResult
    public func notifyBargeIn(sessionID: String) async throws -> VoiceCallCapsuleSnapshot {
        let session = try requireActiveSession(sessionID)
        return await session.notifyBargeIn()
    }

    @discardableResult
    public func endVoiceCall(sessionID: String) async throws -> VoiceCallSummaryCard {
        guard let session = activeSessions.removeValue(forKey: sessionID) else {
            throw invalidFormatError("No active voice call session '\(sessionID)'.")
        }
        let card = await session.endCall()
        archiveSummaryCard(card)
        return card
    }

    public func activeSessionCount() -> Int { activeSessions.count }
    public func completedCards() -> [VoiceCallSummaryCard] { completedSummaryCards }

    public func lastPrefetchTelemetry(for sessionID: String) -> VoicePrefetchTelemetry? {
        latestPrefetchTelemetry[sessionID]
    }

    public func webRTCSignalCount(for sessionID: String) -> Int {
        webRTCSignalCounts[sessionID] ?? 0
    }

    public func pendingMemoryWriteCount() async -> Int {
        await prefetcher.pendingWriteCount()
    }

    @discardableResult
    public func drainQueuedVoiceMemories(
        handler: @Sendable (PostTurnMemoryRecord) async throws -> Void,
    ) async throws -> Int {
        try await prefetcher.drainPendingWrites(handler: handler)
    }

    // MARK: - Closure B: Async IM Voice Policy Delivery with Container Inspection & Text Fallback

    /// Evaluates character voice policy against `adapter.caps.supportsVoiceMessage`, synthesizes & validates
    /// a `0600` cached voice file when chosen, and gracefully falls back to plain text on any synthesis/IO failure.
    public func deliverReplyWithVoicePolicy(
        userMessage: String,
        replyText: String,
        channelID: ChannelEntityID,
        senderID: String = "kith-assistant",
        senderDisplayName: String = "Kith",
        adapter: any ChannelAdapter,
        ttsRouter: DualTrackTTSRouter,
        policyConfig: VoiceReplyPolicyConfig = .init(),
        targetFormat: OutboundVoiceTargetFormat = .oggOpus,
        randomRoll: Double = 0.25,
    ) async -> VoiceMessageDeliveryResult {
        let decision = VoiceMessagePolicyEngine.evaluate(
            userMessage: userMessage,
            replyText: replyText,
            channelSupportsVoice: adapter.caps.supportsVoiceMessage,
            config: policyConfig,
            randomRoll: randomRoll,
        )

        switch decision {
        case let .sendText(reason):
            let textMessage = ChannelMessage(
                id: "msg-txt-\(UUID().uuidString.lowercased())",
                channelID: channelID,
                senderID: senderID,
                senderDisplayName: senderDisplayName,
                isFromOwner: false,
                text: replyText,
                timestamp: clock(),
            )
            let outcome = await adapter.send(textMessage)
            return .sentText(reason: reason, outcome: outcome)

        case let .sendVoice(sanitizedSpeechText, reason):
            do {
                let mergedPCM = try await synthesizeMergedPCM(text: sanitizedSpeechText, using: ttsRouter)
                let attachment = try await attachmentBuilder(mergedPCM, targetFormat, paths)
                guard !attachment.relativePath.isEmpty, !attachment.relativePath.hasPrefix("cache/") else {
                    throw invalidFormatError("Voice attachment relativePath must be relative to cacheDir.")
                }
                let resolvedURL = try PathGuard.validateContainedURL(
                    paths.cacheDir.appendingPathComponent(attachment.relativePath, isDirectory: false),
                    within: paths.cacheDir,
                    allowNonexistentLeaf: false,
                )
                let inspected = try VoiceAudioContainerInspector.inspectFile(at: resolvedURL)
                guard inspected.durationSeconds > 0 else {
                    throw KithDomainError(
                        code: .providerUnavailable,
                        userFacingSummaryKey: "voice.audio.invalid_container",
                        diagnosticDetail: "Inspected outbound voice container had non-positive duration.",
                    )
                }

                let voiceMessage = ChannelMessage(
                    id: "msg-voice-\(UUID().uuidString.lowercased())",
                    channelID: channelID,
                    senderID: senderID,
                    senderDisplayName: senderDisplayName,
                    isFromOwner: false,
                    text: "",
                    attachments: [attachment],
                    timestamp: clock(),
                )
                let outcome = await adapter.send(voiceMessage)
                return .sentVoice(
                    reason: reason,
                    attachment: attachment,
                    audioMetadata: inspected,
                    outcome: outcome,
                )
            } catch {
                let fallbackMessage = ChannelMessage(
                    id: "msg-fallback-\(UUID().uuidString.lowercased())",
                    channelID: channelID,
                    senderID: senderID,
                    senderDisplayName: senderDisplayName,
                    isFromOwner: false,
                    text: replyText,
                    timestamp: clock(),
                )
                let outcome = await adapter.send(fallbackMessage)
                return .sentTextFallback(
                    reason: reason,
                    fallbackError: "\(error)",
                    outcome: outcome,
                )
            }
        }
    }

    // MARK: - Closure C: Reserved WebRTC Audio-Track Signaling Hook

    /// Routes versioned `WebRTCAudioTrackSignal` envelopes (offer/answer/ICE/hangup), linking `.hangup`
    /// directly to active call teardown and returning the generated `VoiceCallSummaryCard`.
    public func handleWebRTCSignal(_ signal: WebRTCAudioTrackSignal) async -> WebRTCSignalAck {
        let sessionID = signal.sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionID.isEmpty else {
            return WebRTCSignalAck(
                sessionID: signal.sessionID,
                accepted: false,
                action: .rejectedInvalidPayload,
                note: "WebRTC signal sessionID must not be empty.",
            )
        }
        guard signal.schemaVersion == .v1 else {
            return WebRTCSignalAck(
                sessionID: sessionID,
                accepted: false,
                action: .rejectedUnsupportedSchema,
                note: "Unsupported WebRTC signaling schema version.",
            )
        }

        switch signal.payload {
        case let .offer(description):
            guard !description.sdp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return WebRTCSignalAck(
                    sessionID: sessionID, accepted: false, action: .rejectedInvalidPayload,
                    note: "WebRTC offer SDP must not be empty.",
                )
            }
            webRTCSignalCounts[sessionID, default: 0] += 1
            return WebRTCSignalAck(
                sessionID: sessionID, accepted: true, action: .offerAccepted,
                note: "WebRTC audio-track offer accepted for reserved transport.",
            )

        case let .answer(description):
            guard !description.sdp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return WebRTCSignalAck(
                    sessionID: sessionID, accepted: false, action: .rejectedInvalidPayload,
                    note: "WebRTC answer SDP must not be empty.",
                )
            }
            webRTCSignalCounts[sessionID, default: 0] += 1
            return WebRTCSignalAck(
                sessionID: sessionID, accepted: true, action: .answerAccepted,
                note: "WebRTC audio-track answer accepted.",
            )

        case let .iceCandidate(candidate):
            guard !candidate.candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return WebRTCSignalAck(
                    sessionID: sessionID, accepted: false, action: .rejectedInvalidPayload,
                    note: "WebRTC ICE candidate must not be empty.",
                )
            }
            webRTCSignalCounts[sessionID, default: 0] += 1
            return WebRTCSignalAck(
                sessionID: sessionID, accepted: true, action: .iceCandidateAccepted,
                note: "WebRTC ICE candidate accepted.",
            )

        case let .hangup(reason):
            webRTCSignalCounts[sessionID, default: 0] += 1
            guard let session = activeSessions.removeValue(forKey: sessionID) else {
                return WebRTCSignalAck(
                    sessionID: sessionID, accepted: true, action: .hangupNoActiveCall,
                    note: reason ?? "No active call found for WebRTC hangup.",
                )
            }
            let card = await session.endCall()
            archiveSummaryCard(card)
            return WebRTCSignalAck(
                sessionID: sessionID, accepted: true, action: .hangupClosedCall,
                summaryCard: card,
                note: reason ?? "Active voice call closed by WebRTC hangup.",
            )
        }
    }

    // MARK: - Internal Helpers

    private func recordPrefetchTelemetry(_ telemetry: VoicePrefetchTelemetry) {
        latestPrefetchTelemetry[telemetry.sessionID] = telemetry
    }

    private func archiveSummaryCard(_ card: VoiceCallSummaryCard) {
        completedSummaryCards.append(card)
        if completedSummaryCards.count > Self.maxArchivedSummaryCards {
            completedSummaryCards.removeFirst(completedSummaryCards.count - Self.maxArchivedSummaryCards)
        }
    }

    private func requireActiveSession(_ sessionID: String) throws -> VoiceCallSessionActor {
        guard let session = activeSessions[sessionID] else {
            throw invalidFormatError("No active voice call session '\(sessionID)'.")
        }
        return session
    }

    private func synthesizeMergedPCM(text: String, using ttsRouter: DualTrackTTSRouter) async throws -> PCMFloatChunk {
        var samples: [Float] = []
        var sampleRate = 24000
        var channels = 1
        for try await chunk in ttsRouter.synthesizeSentence(text, sentenceIndex: 0) {
            guard chunk.pcm.hasOnlyFiniteSamples else {
                throw KithDomainError(
                    code: .providerUnavailable,
                    userFacingSummaryKey: "voice.tts.invalid_audio_payload",
                    diagnosticDetail: "TTS produced non-finite samples for outbound voice message.",
                )
            }
            if samples.isEmpty {
                sampleRate = chunk.pcm.sampleRate
                channels = chunk.pcm.channels
            }
            samples.append(contentsOf: chunk.pcm.samples)
        }
        guard !samples.isEmpty else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.tts.invalid_audio_payload",
                diagnosticDetail: "TTS produced empty audio for outbound voice message.",
            )
        }
        return PCMFloatChunk(samples: samples, sampleRate: sampleRate, channels: channels)
    }

    private func invalidFormatError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "voice.bridge.invalid_request",
            diagnosticDetail: detail,
        )
    }
}
