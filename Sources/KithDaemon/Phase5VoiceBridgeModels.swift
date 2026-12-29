// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import KithMemory

/// Telemetry captured on every real-time voice turn prefetch proving zero external network usage.
public struct VoicePrefetchTelemetry: Sendable, Equatable, Codable {
    public let sessionID: String
    public let characterID: String
    public let blockedRemoteProviders: Bool
    public let hotCacheCount: Int
    public let localFTSCount: Int
    public let localVectorCount: Int
    public let latencyMs: Double
    public let snippetCount: Int

    public init(
        sessionID: String,
        characterID: String,
        blockedRemoteProviders: Bool,
        hotCacheCount: Int,
        localFTSCount: Int,
        localVectorCount: Int,
        latencyMs: Double,
        snippetCount: Int,
    ) {
        self.sessionID = sessionID
        self.characterID = characterID
        self.blockedRemoteProviders = blockedRemoteProviders
        self.hotCacheCount = hotCacheCount
        self.localFTSCount = localFTSCount
        self.localVectorCount = localVectorCount
        self.latencyMs = latencyMs
        self.snippetCount = snippetCount
    }
}

/// Closed outcome enum for asynchronous IM voice-message policy delivery with graceful text fallback.
public enum VoiceMessageDeliveryResult: Sendable, Equatable {
    case sentText(reason: String, outcome: DeliveryOutcome)
    case sentVoice(
        reason: String,
        attachment: ChannelAttachment,
        audioMetadata: InspectedAudioContainer,
        outcome: DeliveryOutcome,
    )
    case sentTextFallback(reason: String, fallbackError: String, outcome: DeliveryOutcome)
}

/// Closed action enum describing how `DaemonPhase5VoiceBridge` handled a WebRTC audio-track signal.
public enum WebRTCSignalAction: String, Sendable, Equatable, Codable {
    case offerAccepted = "offer_accepted"
    case answerAccepted = "answer_accepted"
    case iceCandidateAccepted = "ice_candidate_accepted"
    case hangupClosedCall = "hangup_closed_call"
    case hangupNoActiveCall = "hangup_no_active_call"
    case rejectedUnsupportedSchema = "rejected_unsupported_schema"
    case rejectedInvalidPayload = "rejected_invalid_payload"
}

/// Acknowledgment emitted by `DaemonPhase5VoiceBridge.handleWebRTCSignal(_:)`.
public struct WebRTCSignalAck: Sendable, Equatable, Codable {
    public let sessionID: String
    public let accepted: Bool
    public let action: WebRTCSignalAction
    public let summaryCard: VoiceCallSummaryCard?
    public let note: String

    public init(
        sessionID: String,
        accepted: Bool,
        action: WebRTCSignalAction,
        summaryCard: VoiceCallSummaryCard? = nil,
        note: String,
    ) {
        self.sessionID = sessionID
        self.accepted = accepted
        self.action = action
        self.summaryCard = summaryCard
        self.note = note
    }
}

/// Injectable outbound voice file encoder writing to `KithPaths.cacheDir/voice-outbound/` (`0600`).
public typealias VoiceOutboundAttachmentBuilder = @Sendable (
    _ pcm: PCMFloatChunk,
    _ targetFormat: OutboundVoiceTargetFormat,
    _ paths: KithPaths,
) async throws -> ChannelAttachment

/// Default production attachment builder backed by `VoiceOutboundTranscoder` (`ManagedFFmpeg`).
public enum VoiceOutboundAttachmentFactory: Sendable {
    public static func defaultManagedFFmpegBuilder(
        runner: ProcessGroupRunner = ProcessGroupRunner(),
        timeout: Duration = .seconds(20),
    ) -> VoiceOutboundAttachmentBuilder {
        { pcm, format, paths in
            try await VoiceOutboundTranscoder.transcodeToCachedVoiceFile(
                pcm: pcm,
                targetFormat: format,
                paths: paths,
                runner: runner,
                timeout: timeout,
            )
        }
    }
}

/// Launch configuration assembling a real-time voice call session across `KithMemory` and `KithAI`.
public struct VoiceCallLaunchRequest: Sendable {
    public let sessionID: String
    public let characterID: String
    public let channelEntityID: String
    public let memoryStore: CharacterDatabaseStore
    public let cloudResponder: any VoiceCloudResponder
    public let localFallbackBrain: DualLocalAuxiliaryBrain
    public let ttsRouter: DualTrackTTSRouter
    public let routeController: SplitAudioRouteController?
    public let bargeInController: BargeInTurnController?
    public let vectorBackend: any VectorIndexBackend
    public let embeddingProvider: (any EmbeddingProvider)?
    public let rerankerProvider: (any RerankerProvider)?
    public let capsuleObserver: VoiceCapsuleObserver?

    public init(
        sessionID: String,
        characterID: String,
        channelEntityID: String = "desktop:dm:voice",
        memoryStore: CharacterDatabaseStore,
        cloudResponder: any VoiceCloudResponder,
        localFallbackBrain: DualLocalAuxiliaryBrain,
        ttsRouter: DualTrackTTSRouter,
        routeController: SplitAudioRouteController? = nil,
        bargeInController: BargeInTurnController? = nil,
        vectorBackend: any VectorIndexBackend = SQLiteVecVectorBackend(),
        embeddingProvider: (any EmbeddingProvider)? = nil,
        rerankerProvider: (any RerankerProvider)? = nil,
        capsuleObserver: VoiceCapsuleObserver? = nil,
    ) {
        self.sessionID = sessionID
        self.characterID = characterID
        self.channelEntityID = channelEntityID
        self.memoryStore = memoryStore
        self.cloudResponder = cloudResponder
        self.localFallbackBrain = localFallbackBrain
        self.ttsRouter = ttsRouter
        self.routeController = routeController
        self.bargeInController = bargeInController
        self.vectorBackend = vectorBackend
        self.embeddingProvider = embeddingProvider
        self.rerankerProvider = rerankerProvider
        self.capsuleObserver = capsuleObserver
    }
}
