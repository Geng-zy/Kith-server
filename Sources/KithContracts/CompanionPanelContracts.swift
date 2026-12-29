// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Cross-process 7-phase voice call lifecycle mirrored to `KithApp` over local UDS.
public enum DesktopVoiceCallPhase: String, CaseIterable, Sendable, Equatable, Codable {
    case idle
    case connecting
    case listening
    case thinking
    case speaking
    case muted
    case ended
}

/// Live next-sentence TTS track choice selectable from the floating voice capsule.
public enum DesktopTTSTrackChoice: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case localMLX
    case cloudStreaming

    public var id: String { rawValue }
}

/// Three-tier barge-in sensitivity exposed in the voice call HUD.
public enum DesktopBargeInSensitivity: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case sensitive
    case balanced
    case conservative

    public var id: String { rawValue }
}

/// Immutable floating voice capsule snapshot decoupled from `KithAI`.
public struct DesktopVoiceCapsuleState: Sendable, Equatable, Codable {
    public let sessionID: String
    public let characterName: String
    public let phase: DesktopVoiceCallPhase
    public let elapsedSeconds: Double
    public let audioLevelNormalized: Double
    public let isMuted: Bool
    public let isPTTActive: Bool
    public let activeTrack: DesktopTTSTrackChoice
    public let usesBluetoothSplitMic: Bool
    public let bargeInSensitivity: DesktopBargeInSensitivity
    public let isOfflineDegraded: Bool
    public let liveTranscriptPreview: String?

    public init(
        sessionID: String,
        characterName: String,
        phase: DesktopVoiceCallPhase = .idle,
        elapsedSeconds: Double = 0,
        audioLevelNormalized: Double = 0,
        isMuted: Bool = false,
        isPTTActive: Bool = false,
        activeTrack: DesktopTTSTrackChoice = .localMLX,
        usesBluetoothSplitMic: Bool = true,
        bargeInSensitivity: DesktopBargeInSensitivity = .balanced,
        isOfflineDegraded: Bool = false,
        liveTranscriptPreview: String? = nil,
    ) {
        self.sessionID = sessionID
        self.characterName = characterName
        self.phase = phase
        self.elapsedSeconds = (elapsedSeconds.isFinite && elapsedSeconds > 0) ? elapsedSeconds : 0
        self.audioLevelNormalized = audioLevelNormalized.isFinite
            ? min(1.0, max(0.0, audioLevelNormalized))
            : 0.0
        self.isMuted = isMuted
        self.isPTTActive = isPTTActive
        self.activeTrack = activeTrack
        self.usesBluetoothSplitMic = usesBluetoothSplitMic
        self.bargeInSensitivity = bargeInSensitivity
        self.isOfflineDegraded = isOfflineDegraded
        self.liveTranscriptPreview = liveTranscriptPreview
    }

    public var formattedElapsedDuration: String {
        let total = max(0, Int(elapsedSeconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    public func updating(
        phase: DesktopVoiceCallPhase? = nil,
        audioLevelNormalized: Double? = nil,
        isMuted: Bool? = nil,
        isPTTActive: Bool? = nil,
        activeTrack: DesktopTTSTrackChoice? = nil,
        usesBluetoothSplitMic: Bool? = nil,
        bargeInSensitivity: DesktopBargeInSensitivity? = nil,
        isOfflineDegraded: Bool? = nil,
    ) -> DesktopVoiceCapsuleState {
        DesktopVoiceCapsuleState(
            sessionID: sessionID,
            characterName: characterName,
            phase: phase ?? self.phase,
            elapsedSeconds: elapsedSeconds,
            audioLevelNormalized: audioLevelNormalized ?? self.audioLevelNormalized,
            isMuted: isMuted ?? self.isMuted,
            isPTTActive: isPTTActive ?? self.isPTTActive,
            activeTrack: activeTrack ?? self.activeTrack,
            usesBluetoothSplitMic: usesBluetoothSplitMic ?? self.usesBluetoothSplitMic,
            bargeInSensitivity: bargeInSensitivity ?? self.bargeInSensitivity,
            isOfflineDegraded: isOfflineDegraded ?? self.isOfflineDegraded,
            liveTranscriptPreview: liveTranscriptPreview,
        )
    }
}

/// Single turn inside an archived voice call transcript.
public struct DesktopVoiceTranscriptLine: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let isFromOwner: Bool
    public let text: String
    public let timestamp: Date
    public let wasOfflineDegraded: Bool
    public let wasInterrupted: Bool

    public init(
        id: String,
        isFromOwner: Bool,
        text: String,
        timestamp: Date,
        wasOfflineDegraded: Bool = false,
        wasInterrupted: Bool = false,
    ) {
        self.id = id
        self.isFromOwner = isFromOwner
        self.text = text
        self.timestamp = timestamp
        self.wasOfflineDegraded = wasOfflineDegraded
        self.wasInterrupted = wasInterrupted
    }
}

/// Expandable voice call summary card emitted on hangup and archived in the conversation timeline.
public struct DesktopVoiceCallSummaryCard: Sendable, Equatable, Codable, Identifiable {
    public var id: String { sessionID }
    public let sessionID: String
    public let characterName: String
    public let startedAt: Date
    public let endedAt: Date
    public let durationSeconds: Double
    public let summaryText: String
    public let transcriptLines: [DesktopVoiceTranscriptLine]
    public let queuedMemoryWriteCount: Int
    public let wasOfflineDegraded: Bool

    public init(
        sessionID: String,
        characterName: String,
        startedAt: Date,
        endedAt: Date,
        durationSeconds: Double,
        summaryText: String,
        transcriptLines: [DesktopVoiceTranscriptLine],
        queuedMemoryWriteCount: Int,
        wasOfflineDegraded: Bool,
    ) {
        self.sessionID = sessionID
        self.characterName = characterName
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = (durationSeconds.isFinite && durationSeconds > 0) ? durationSeconds : 0
        self.summaryText = summaryText
        self.transcriptLines = transcriptLines
        self.queuedMemoryWriteCount = max(0, queuedMemoryWriteCount)
        self.wasOfflineDegraded = wasOfflineDegraded
    }

    public var formattedDuration: String {
        let total = max(0, Int(durationSeconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// Source channel label displayed softly inside the Brain Inspector memory card.
public enum BrainMemorySourceKind: String, CaseIterable, Sendable, Equatable, Codable {
    case hotCache
    case localFTS
    case localVector
    case entityGraph
}

/// Human-friendly recalled memory clue rendered inside the Brain Inspector drawer.
public struct BrainMemoryClueCard: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let gist: String
    public let sourceKind: BrainMemorySourceKind
    public let relevanceLabel: String

    public init(id: String, gist: String, sourceKind: BrainMemorySourceKind, relevanceLabel: String) {
        self.id = id
        self.gist = gist
        self.sourceKind = sourceKind
        self.relevanceLabel = relevanceLabel
    }
}

/// Gentle card-oriented turn telemetry snapshot (zero raw JSON payloads).
public struct BrainInspectorSnapshot: Sendable, Equatable, Codable {
    public let turnID: String
    public let memoryClues: [BrainMemoryClueCard]
    public let activeModelDisplayName: String
    public let isPromptCacheHit: Bool
    public let contextFillRatio: Double
    public let todaySpendUSD: Double
    public let dailyBudgetUSD: Double
    public let toolSafetyTier: ToolSecurityTier
    public let plainLanguageSummary: String

    public init(
        turnID: String,
        memoryClues: [BrainMemoryClueCard],
        activeModelDisplayName: String,
        isPromptCacheHit: Bool,
        contextFillRatio: Double,
        todaySpendUSD: Double,
        dailyBudgetUSD: Double,
        toolSafetyTier: ToolSecurityTier,
        plainLanguageSummary: String,
    ) {
        self.turnID = turnID
        self.memoryClues = memoryClues
        self.activeModelDisplayName = activeModelDisplayName
        self.isPromptCacheHit = isPromptCacheHit
        self.contextFillRatio = contextFillRatio.isFinite ? min(1.0, max(0.0, contextFillRatio)) : 0.0
        self.todaySpendUSD = (todaySpendUSD.isFinite && todaySpendUSD > 0) ? todaySpendUSD : 0
        self.dailyBudgetUSD = (dailyBudgetUSD.isFinite && dailyBudgetUSD > 0) ? dailyBudgetUSD : 0
        self.toolSafetyTier = toolSafetyTier
        self.plainLanguageSummary = plainLanguageSummary
    }
}
