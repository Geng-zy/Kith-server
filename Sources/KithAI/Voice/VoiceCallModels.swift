// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Seven-state lifecycle phase of a real-time macOS voice call session.
public enum VoiceCallPhase: String, Sendable, Equatable, Codable {
    case idle
    case connecting
    case listening
    case thinking
    case speaking
    case muted
    case ended
}

/// Single owner or assistant dialogue turn recorded during a real-time voice call.
public struct VoiceCallTranscriptTurn: Sendable, Equatable, Codable {
    public let id: String
    public let role: String
    public let text: String
    public let timestamp: Date
    public let wasOfflineDegraded: Bool
    public let wasInterrupted: Bool

    public init(
        id: String,
        role: String,
        text: String,
        timestamp: Date,
        wasOfflineDegraded: Bool = false,
        wasInterrupted: Bool = false,
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.wasOfflineDegraded = wasOfflineDegraded
        self.wasInterrupted = wasInterrupted
    }
}

/// Immutable live status snapshot pushed to the floating desktop voice call capsule.
public struct VoiceCallCapsuleSnapshot: Sendable, Equatable, Codable {
    public let sessionID: String
    public let characterID: String
    public let phase: VoiceCallPhase
    public let elapsedSeconds: Double
    public let isMuted: Bool
    public let isPTTActive: Bool
    public let activeRouteSummary: String
    public let activeTTSLabel: String
    public let isOfflineDegraded: Bool
    public let liveTranscriptPreview: String?
    public let updatedAt: Date

    public init(
        sessionID: String,
        characterID: String,
        phase: VoiceCallPhase,
        elapsedSeconds: Double,
        isMuted: Bool,
        isPTTActive: Bool,
        activeRouteSummary: String,
        activeTTSLabel: String,
        isOfflineDegraded: Bool,
        liveTranscriptPreview: String?,
        updatedAt: Date,
    ) {
        self.sessionID = sessionID
        self.characterID = characterID
        self.phase = phase
        self.elapsedSeconds = elapsedSeconds
        self.isMuted = isMuted
        self.isPTTActive = isPTTActive
        self.activeRouteSummary = activeRouteSummary
        self.activeTTSLabel = activeTTSLabel
        self.isOfflineDegraded = isOfflineDegraded
        self.liveTranscriptPreview = liveTranscriptPreview
        self.updatedAt = updatedAt
    }
}

/// Structured call summary card emitted on hangup for desktop chat timeline rendering.
public struct VoiceCallSummaryCard: Sendable, Equatable, Codable {
    public let sessionID: String
    public let characterID: String
    public let startedAt: Date
    public let endedAt: Date
    public let durationSeconds: Double
    public let transcriptTurns: [VoiceCallTranscriptTurn]
    public let summaryText: String
    public let queuedMemoryWriteCount: Int
    public let wasOfflineDegraded: Bool

    public init(
        sessionID: String,
        characterID: String,
        startedAt: Date,
        endedAt: Date,
        durationSeconds: Double,
        transcriptTurns: [VoiceCallTranscriptTurn],
        summaryText: String,
        queuedMemoryWriteCount: Int,
        wasOfflineDegraded: Bool,
    ) {
        self.sessionID = sessionID
        self.characterID = characterID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.transcriptTurns = transcriptTurns
        self.summaryText = summaryText
        self.queuedMemoryWriteCount = queuedMemoryWriteCount
        self.wasOfflineDegraded = wasOfflineDegraded
    }
}

/// Result produced after completing one conversational voice turn.
public struct VoiceCallTurnOutcome: Sendable, Equatable {
    public let userTurn: VoiceCallTranscriptTurn
    public let assistantTurn: VoiceCallTranscriptTurn
    public let audioChunks: [TTSAudioChunk]
    public let usedOfflineFallback: Bool
    public let didRecoverToCloud: Bool
    public let memoryWriteQueued: Bool

    public init(
        userTurn: VoiceCallTranscriptTurn,
        assistantTurn: VoiceCallTranscriptTurn,
        audioChunks: [TTSAudioChunk],
        usedOfflineFallback: Bool,
        didRecoverToCloud: Bool,
        memoryWriteQueued: Bool,
    ) {
        self.userTurn = userTurn
        self.assistantTurn = assistantTurn
        self.audioChunks = audioChunks
        self.usedOfflineFallback = usedOfflineFallback
        self.didRecoverToCloud = didRecoverToCloud
        self.memoryWriteQueued = memoryWriteQueued
    }
}

/// Decoupled cloud conversational responder boundary used by `VoiceCallSessionActor`.
public protocol VoiceCloudResponder: Sendable {
    func generateReply(
        transcript: String,
        memorySnippets: [String],
        history: [VoiceCallTranscriptTurn],
    ) async throws -> String
}

/// Production cloud responder bridging `VoiceCallSessionActor` to Phase 3 `ModelRouter`.
public struct ModelRouterVoiceCloudResponder: VoiceCloudResponder, Sendable {
    private let modelRouter: ModelRouter
    private let sessionID: String
    private let systemPrompt: String
    private let maxOutputTokens: Int

    public init(
        modelRouter: ModelRouter,
        sessionID: String,
        systemPrompt: String = "你正在和主人进行实时语音通话，请用自然简洁的口语回复。",
        maxOutputTokens: Int = 256,
    ) {
        self.modelRouter = modelRouter
        self.sessionID = sessionID
        self.systemPrompt = systemPrompt
        self.maxOutputTokens = max(32, maxOutputTokens)
    }

    public func generateReply(
        transcript: String,
        memorySnippets: [String],
        history: [VoiceCallTranscriptTurn],
    ) async throws -> String {
        var messages: [LLMMessage] = [
            LLMMessage(role: .system, parts: [.text(systemPrompt)]),
        ]
        for turn in history.suffix(12) {
            let role: LLMMessageRole = turn.role == "owner" ? .user : .assistant
            messages.append(LLMMessage(role: role, parts: [.text(turn.text)]))
        }
        let userContent: String = if memorySnippets.isEmpty {
            transcript
        } else {
            "\(transcript)\n\n[本地记忆提示]\n" + memorySnippets.prefix(6).joined(separator: "\n")
        }
        messages.append(LLMMessage(role: .user, parts: [.text(userContent)]))

        let context = ModelRouteContext(sessionID: sessionID, isDesktopSession: true, isGroupChat: false)
        let target = await modelRouter.resolveTarget(for: context)
        let request = LLMRequest(
            requestID: "voice-\(UUID().uuidString.lowercased())",
            modelID: target.modelID,
            messages: messages,
            maxOutputTokens: maxOutputTokens,
        )
        let routed = try await modelRouter.executeWithRouting(request: request, context: context)
        let reply = routed.chunks.compactMap { chunk -> String? in
            if case let .textDelta(text) = chunk { return text }
            return nil
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)

        guard !reply.isEmpty else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.call.empty_cloud_reply",
                diagnosticDetail: "Cloud responder produced empty text reply.",
                isRetryable: true,
            )
        }
        return reply
    }
}

/// Zero-external-network local memory prefetch hook injected from `KithDaemon`.
public typealias VoiceMemoryPrefetchHook = @Sendable (
    _ characterID: String,
    _ transcript: String,
) async -> [String]

/// Non-blocking post-turn memory enqueue hook injected from `KithDaemon`.
public typealias VoicePostTurnMemoryEnqueueHook = @Sendable (
    _ characterID: String,
    _ userTurn: VoiceCallTranscriptTurn,
    _ assistantTurn: VoiceCallTranscriptTurn,
) async -> Bool

/// Live floating capsule snapshot observer callback.
public typealias VoiceCapsuleObserver = @Sendable (VoiceCallCapsuleSnapshot) async -> Void
