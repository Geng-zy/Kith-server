// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Seven-state real-time voice call orchestrator managing audio route setup, floating capsule snapshots,
/// seamless cloud-to-on-device offline degradation & recovery, barge-in cutoff, and hangup summary cards.
public actor VoiceCallSessionActor {
    private static let offlineFallbackNotice = "网络有点不稳定，我先用本地离线模式陪你聊。"
    private static let offlineSystemPrompt = "你正在离线状态下用自然温柔的口语陪伴主人语音聊天，回复简洁清晰。"

    public nonisolated let sessionID: String
    public nonisolated let characterID: String

    private let cloudResponder: any VoiceCloudResponder
    private let localFallbackBrain: DualLocalAuxiliaryBrain
    private let ttsRouter: DualTrackTTSRouter
    private let routeController: SplitAudioRouteController?
    private let bargeInController: BargeInTurnController?
    private let prefetchHook: VoiceMemoryPrefetchHook?
    private let postTurnEnqueueHook: VoicePostTurnMemoryEnqueueHook?
    private let capsuleObserver: VoiceCapsuleObserver?
    private let clock: @Sendable () -> Date

    private var phase: VoiceCallPhase = .idle
    private var startedAt: Date?
    private var endedAt: Date?
    private var isMuted = false
    private var isPTTActive = false
    private var activeRouteSummary = "默认音频路由"
    private var isOfflineDegraded = false
    private var wasEverOfflineDegraded = false
    private var announcedOfflineInCurrentOutage = false
    private var liveTranscriptPreview: String?
    private var transcriptTurns: [VoiceCallTranscriptTurn] = []
    private var queuedMemoryWriteCount = 0
    private var sentenceIndexCounter = 0
    private var activeSpeakingInterrupted = false
    private var cachedSummaryCard: VoiceCallSummaryCard?

    public init(
        sessionID: String,
        characterID: String,
        cloudResponder: any VoiceCloudResponder,
        localFallbackBrain: DualLocalAuxiliaryBrain,
        ttsRouter: DualTrackTTSRouter,
        routeController: SplitAudioRouteController? = nil,
        bargeInController: BargeInTurnController? = nil,
        prefetchHook: VoiceMemoryPrefetchHook? = nil,
        postTurnEnqueueHook: VoicePostTurnMemoryEnqueueHook? = nil,
        capsuleObserver: VoiceCapsuleObserver? = nil,
        clock: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.sessionID = sessionID
        self.characterID = characterID
        self.cloudResponder = cloudResponder
        self.localFallbackBrain = localFallbackBrain
        self.ttsRouter = ttsRouter
        self.routeController = routeController
        self.bargeInController = bargeInController
        self.prefetchHook = prefetchHook
        self.postTurnEnqueueHook = postTurnEnqueueHook
        self.capsuleObserver = capsuleObserver
        self.clock = clock
    }

    public func currentPhase() -> VoiceCallPhase { phase }

    public func currentCapsuleSnapshot() async -> VoiceCallCapsuleSnapshot {
        await buildCapsuleSnapshot(at: clock())
    }

    /// Transitions `.idle` → `.connecting` (refreshing split audio route if present) → `.listening`.
    @discardableResult
    public func startCall() async throws -> VoiceCallCapsuleSnapshot {
        guard phase == .idle else {
            throw invalidPhaseError("Cannot start call from phase '\(phase.rawValue)'.")
        }
        startedAt = clock()
        phase = .connecting
        _ = await publishSnapshot()

        if let routeController {
            do {
                let plan = try await routeController.refreshRoute()
                activeRouteSummary = plan.routeSummary
            } catch {
                phase = .idle
                startedAt = nil
                _ = await publishSnapshot()
                throw error
            }
        }

        phase = isMuted ? .muted : .listening
        await bargeInController?.setPhase(.listening)
        return await publishSnapshot()
    }

    /// Toggles microphone mute state and synchronizes `BargeInTurnController`.
    @discardableResult
    public func setMuted(_ muted: Bool) async -> VoiceCallCapsuleSnapshot {
        isMuted = muted
        await bargeInController?.setMuted(muted)
        if phase != .idle, phase != .ended {
            if muted {
                phase = .muted
            } else if phase == .muted {
                phase = .listening
            }
        }
        return await publishSnapshot()
    }

    /// Updates floating capsule Push-to-Talk active indicator.
    @discardableResult
    public func setPushToTalkActive(_ active: Bool) async -> VoiceCallCapsuleSnapshot {
        isPTTActive = active
        return await publishSnapshot()
    }

    /// Cuts active playback immediately on owner barge-in and returns to `.listening`.
    @discardableResult
    public func notifyBargeIn() async -> VoiceCallCapsuleSnapshot {
        if phase == .speaking {
            activeSpeakingInterrupted = true
            phase = isMuted ? .muted : .listening
            await bargeInController?.setPhase(.listening)
        }
        return await publishSnapshot()
    }

    /// Executes one full conversational voice turn with zero-network memory prefetch,
    /// seamless cloud→local offline degradation + auto-recovery, and sentence-level TTS output.
    public func processUserUtterance(transcript: String) async throws -> VoiceCallTurnOutcome {
        guard phase == .listening, !isMuted else {
            throw invalidPhaseError(
                "Utterances can only be processed in active .listening phase (current: '\(phase.rawValue)').",
            )
        }
        let cleanedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTranscript.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "voice.call.empty_transcript",
                diagnosticDetail: "Transcript must not be empty.",
            )
        }

        let userTurn = VoiceCallTranscriptTurn(
            id: "turn-owner-\(transcriptTurns.count + 1)",
            role: "owner",
            text: cleanedTranscript,
            timestamp: clock(),
        )
        phase = .thinking
        liveTranscriptPreview = cleanedTranscript
        _ = await publishSnapshot()

        do {
            let memorySnippets = await prefetchHook?(characterID, cleanedTranscript) ?? []
            let (replyText, usedOffline, didRecover) = try await generateReplyWithOfflineFallback(
                transcript: cleanedTranscript,
                memorySnippets: memorySnippets,
            )

            guard phase != .ended else {
                throw CancellationError()
            }

            activeSpeakingInterrupted = false
            phase = isMuted ? .muted : .speaking
            await bargeInController?.setPhase(.speaking)
            liveTranscriptPreview = replyText
            _ = await publishSnapshot()

            let sentenceIndex = sentenceIndexCounter
            sentenceIndexCounter += 1
            var audioChunks: [TTSAudioChunk] = []
            var wasInterrupted = false
            for try await chunk in ttsRouter.synthesizeSentence(replyText, sentenceIndex: sentenceIndex) {
                if activeSpeakingInterrupted || phase == .ended {
                    wasInterrupted = true
                    break
                }
                audioChunks.append(chunk)
            }

            let assistantTurn = VoiceCallTranscriptTurn(
                id: "turn-assistant-\(transcriptTurns.count + 2)",
                role: "assistant",
                text: replyText,
                timestamp: clock(),
                wasOfflineDegraded: usedOffline,
                wasInterrupted: wasInterrupted,
            )
            transcriptTurns.append(userTurn)
            transcriptTurns.append(assistantTurn)

            let memoryQueued = await postTurnEnqueueHook?(characterID, userTurn, assistantTurn) ?? false
            if memoryQueued {
                queuedMemoryWriteCount += 1
            }

            if phase != .ended {
                phase = isMuted ? .muted : .listening
                await bargeInController?.setPhase(.listening)
                _ = await publishSnapshot()
            }

            return VoiceCallTurnOutcome(
                userTurn: userTurn,
                assistantTurn: assistantTurn,
                audioChunks: audioChunks,
                usedOfflineFallback: usedOffline,
                didRecoverToCloud: didRecover,
                memoryWriteQueued: memoryQueued,
            )
        } catch {
            if phase != .ended {
                phase = isMuted ? .muted : .listening
                await bargeInController?.setPhase(.listening)
                _ = await publishSnapshot()
            }
            throw error
        }
    }

    /// Idempotently ends the voice call, publishes the final `.ended` snapshot, and emits a summary card.
    public func endCall() async -> VoiceCallSummaryCard {
        if let existing = cachedSummaryCard {
            return existing
        }
        let endTime = clock()
        let startTime = startedAt ?? endTime
        endedAt = endTime
        phase = .ended
        isPTTActive = false
        activeSpeakingInterrupted = true
        await bargeInController?.setPhase(.listening)

        let duration = max(0, endTime.timeIntervalSince(startTime))
        let pairCount = transcriptTurns.count / 2
        let offlineTag = wasEverOfflineDegraded ? "（期间曾启用端侧离线降级）" : ""
        let summaryText = "本次通话共 \(pairCount) 轮对话，时长 \(Int(duration.rounded())) 秒\(offlineTag)。"

        let card = VoiceCallSummaryCard(
            sessionID: sessionID,
            characterID: characterID,
            startedAt: startTime,
            endedAt: endTime,
            durationSeconds: duration,
            transcriptTurns: transcriptTurns,
            summaryText: summaryText,
            queuedMemoryWriteCount: queuedMemoryWriteCount,
            wasOfflineDegraded: wasEverOfflineDegraded,
        )
        cachedSummaryCard = card
        _ = await publishSnapshot()
        return card
    }

    // MARK: - Helpers

    private func generateReplyWithOfflineFallback(
        transcript: String,
        memorySnippets: [String],
    ) async throws -> (reply: String, usedOffline: Bool, didRecover: Bool) {
        do {
            let cloudReply = try await cloudResponder.generateReply(
                transcript: transcript,
                memorySnippets: memorySnippets,
                history: transcriptTurns,
            )
            let didRecover = isOfflineDegraded
            isOfflineDegraded = false
            announcedOfflineInCurrentOutage = false
            return (cloudReply, false, didRecover)
        } catch let refusal as ModelRouteRefusalError {
            throw refusal
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            isOfflineDegraded = true
            wasEverOfflineDegraded = true
            let offlinePrompt = Self.buildOfflinePrompt(
                transcript: transcript,
                memorySnippets: memorySnippets,
                history: transcriptTurns,
            )
            let localResult = try await localFallbackBrain.generate(
                prompt: offlinePrompt,
                systemPrompt: Self.offlineSystemPrompt,
                maxTokens: 256,
            )
            let cleanedLocal = localResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !announcedOfflineInCurrentOutage {
                announcedOfflineInCurrentOutage = true
                let combined = cleanedLocal.isEmpty
                    ? Self.offlineFallbackNotice
                    : "\(Self.offlineFallbackNotice)\(cleanedLocal)"
                return (combined, true, false)
            }
            return (cleanedLocal, true, false)
        }
    }

    private func buildCapsuleSnapshot(at now: Date) async -> VoiceCallCapsuleSnapshot {
        let elapsed: Double = if let startedAt {
            max(0, (endedAt ?? now).timeIntervalSince(startedAt))
        } else {
            0
        }
        let track = await ttsRouter.currentConfiguration().activeTrack
        let ttsLabel = track == .localMLX ? "本地 Qwen3-TTS" : "云端流式 TTS"
        return VoiceCallCapsuleSnapshot(
            sessionID: sessionID,
            characterID: characterID,
            phase: phase,
            elapsedSeconds: elapsed,
            isMuted: isMuted,
            isPTTActive: isPTTActive,
            activeRouteSummary: activeRouteSummary,
            activeTTSLabel: ttsLabel,
            isOfflineDegraded: isOfflineDegraded,
            liveTranscriptPreview: liveTranscriptPreview,
            updatedAt: now,
        )
    }

    private func publishSnapshot() async -> VoiceCallCapsuleSnapshot {
        let snapshot = await buildCapsuleSnapshot(at: clock())
        await capsuleObserver?(snapshot)
        return snapshot
    }

    private static func buildOfflinePrompt(
        transcript: String,
        memorySnippets: [String],
        history: [VoiceCallTranscriptTurn],
    ) -> String {
        var lines: [String] = []
        if !memorySnippets.isEmpty {
            lines.append("已知记忆：" + memorySnippets.prefix(4).joined(separator: "；"))
        }
        let recent = history.suffix(4)
        for turn in recent {
            lines.append("\(turn.role == "owner" ? "主人" : "我")：\(turn.text)")
        }
        lines.append("主人：\(transcript)")
        return lines.joined(separator: "\n")
    }

    private func invalidPhaseError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "voice.call.invalid_phase",
            diagnosticDetail: detail,
        )
    }
}
