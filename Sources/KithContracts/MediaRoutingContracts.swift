// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Three execution tracks supported by `MediaRouter` for image generation.
public enum ImageGenerationTrack: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case localMflux = "local_mflux"
    case cloudAPI = "cloud_api"
    case googleColab = "google_colab"
}

/// Curated Apple Silicon local `mflux` model presets with reference-edit and license metadata.
public enum LocalImageModelPreset: String, Sendable, Equatable, Codable, CaseIterable {
    case flux2Klein4B = "flux2_klein_4b"
    case zImageTurbo = "z_image_turbo"
    case flux3ImageKlein = "flux3_image_klein"
    case qwenImage21 = "qwen_image_2_1"

    /// Only Qwen-Image 2.1 supports reference-image editing; pure text-to-image presets degrade safely to text-only.
    public var supportsReferenceImageEdit: Bool {
        self == .qwenImage21
    }

    /// Advanced non-Apache weights require explicit upstream license confirmation in the desktop UI.
    public var requiresUpstreamLicenseConsent: Bool {
        self == .flux3ImageKlein || self == .qwenImage21
    }
}

/// Pure `Sendable` image generation request fed into deterministic `MediaRoutingEngine`.
public struct ImageGenerationRequest: Sendable, Equatable, Codable {
    public let requestID: String
    public let characterID: String
    public let prompt: String
    public let negativePrompt: String?
    public let width: Int
    public let height: Int
    public let referenceImagePath: String?
    public let containsProtectedPrivateContext: Bool
    public let isGroupChat: Bool
    public let groupUniqueSpeakerCount: Int
    public let hasVisionReviewCapability: Bool
    public let preferredTrack: ImageGenerationTrack?

    public init(
        requestID: String,
        characterID: String,
        prompt: String,
        negativePrompt: String? = nil,
        width: Int = 1024,
        height: Int = 1024,
        referenceImagePath: String? = nil,
        containsProtectedPrivateContext: Bool = false,
        isGroupChat: Bool = false,
        groupUniqueSpeakerCount: Int = 1,
        hasVisionReviewCapability: Bool = true,
        preferredTrack: ImageGenerationTrack? = nil,
    ) {
        self.requestID = requestID
        self.characterID = characterID
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.width = width
        self.height = height
        self.referenceImagePath = referenceImagePath
        self.containsProtectedPrivateContext = containsProtectedPrivateContext
        self.isGroupChat = isGroupChat
        self.groupUniqueSpeakerCount = max(0, groupUniqueSpeakerCount)
        self.hasVisionReviewCapability = hasVisionReviewCapability
        self.preferredTrack = preferredTrack
    }
}

/// Immutable policy snapshot governing deterministic three-track routing, three-tier memory budgets,
/// external SSD availability, and local serial queue capacity (`1...4`).
public struct MediaRoutingPolicyConfig: Sendable, Equatable, Codable {
    public static let minQueueDepth = 1
    public static let maxQueueDepth = 4
    public static let defaultTrackPriority: [ImageGenerationTrack] = [.localMflux, .cloudAPI, .googleColab]

    public let trackPriority: [ImageGenerationTrack]
    public let defaultLocalModel: LocalImageModelPreset
    public let isLocalMfluxInstalled: Bool
    public let isCloudConfigured: Bool
    public let isColabConfigured: Bool
    public let externalStorageOffline: Bool
    public let hardwareMemoryTier: HardwareMemoryTier
    public let maxLocalQueueDepth: Int

    public init(
        trackPriority: [ImageGenerationTrack] = MediaRoutingPolicyConfig.defaultTrackPriority,
        defaultLocalModel: LocalImageModelPreset = .flux2Klein4B,
        isLocalMfluxInstalled: Bool = false,
        isCloudConfigured: Bool = false,
        isColabConfigured: Bool = false,
        externalStorageOffline: Bool = false,
        hardwareMemoryTier: HardwareMemoryTier = .compact16GB,
        maxLocalQueueDepth: Int = MediaRoutingPolicyConfig.maxQueueDepth,
    ) {
        let deduped = Self.deduplicate(trackPriority)
        self.trackPriority = deduped.isEmpty ? Self.defaultTrackPriority : deduped
        self.defaultLocalModel = defaultLocalModel
        self.isLocalMfluxInstalled = isLocalMfluxInstalled
        self.isCloudConfigured = isCloudConfigured
        self.isColabConfigured = isColabConfigured
        self.externalStorageOffline = externalStorageOffline
        self.hardwareMemoryTier = hardwareMemoryTier
        self.maxLocalQueueDepth = min(Self.maxQueueDepth, max(Self.minQueueDepth, maxLocalQueueDepth))
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let trackPriority = try container.decodeIfPresent([ImageGenerationTrack].self, forKey: .trackPriority)
            ?? Self.defaultTrackPriority
        let defaultLocalModel = try container.decodeIfPresent(LocalImageModelPreset.self, forKey: .defaultLocalModel)
            ?? .flux2Klein4B
        let isLocalMfluxInstalled = try container.decodeIfPresent(Bool.self, forKey: .isLocalMfluxInstalled) ?? false
        let isCloudConfigured = try container.decodeIfPresent(Bool.self, forKey: .isCloudConfigured) ?? false
        let isColabConfigured = try container.decodeIfPresent(Bool.self, forKey: .isColabConfigured) ?? false
        let externalStorageOffline = try container.decodeIfPresent(Bool.self, forKey: .externalStorageOffline) ?? false
        let hardwareMemoryTier = try container.decodeIfPresent(HardwareMemoryTier.self, forKey: .hardwareMemoryTier)
            ?? .compact16GB
        let maxLocalQueueDepth = try container.decodeIfPresent(Int.self, forKey: .maxLocalQueueDepth)
            ?? Self.maxQueueDepth
        self.init(
            trackPriority: trackPriority,
            defaultLocalModel: defaultLocalModel,
            isLocalMfluxInstalled: isLocalMfluxInstalled,
            isCloudConfigured: isCloudConfigured,
            isColabConfigured: isColabConfigured,
            externalStorageOffline: externalStorageOffline,
            hardwareMemoryTier: hardwareMemoryTier,
            maxLocalQueueDepth: maxLocalQueueDepth,
        )
    }

    private static func deduplicate(_ tracks: [ImageGenerationTrack]) -> [ImageGenerationTrack] {
        var seen: Set<ImageGenerationTrack> = []
        var result: [ImageGenerationTrack] = []
        for track in tracks where seen.insert(track).inserted {
            result.append(track)
        }
        return result
    }
}

/// Deterministic routing output describing selected backend, aligned dimensions, adaptive memory budget,
/// reference-image degradation, and anti-hallucination guidance.
public struct MediaRouteDecision: Sendable, Equatable, Codable {
    public let selectedTrack: ImageGenerationTrack
    public let localModelPreset: LocalImageModelPreset?
    public let localMfluxCacheLimitGB: Int?
    public let alignedWidth: Int
    public let alignedHeight: Int
    public let requiresLowRAMFlag: Bool
    public let shouldDegradeReferenceImageToTextOnly: Bool
    public let blindVisionHallucinationGuardNote: String?
    public let fallbackReason: String?

    public init(
        selectedTrack: ImageGenerationTrack,
        localModelPreset: LocalImageModelPreset?,
        localMfluxCacheLimitGB: Int?,
        alignedWidth: Int,
        alignedHeight: Int,
        requiresLowRAMFlag: Bool,
        shouldDegradeReferenceImageToTextOnly: Bool,
        blindVisionHallucinationGuardNote: String?,
        fallbackReason: String?,
    ) {
        self.selectedTrack = selectedTrack
        self.localModelPreset = localModelPreset
        self.localMfluxCacheLimitGB = localMfluxCacheLimitGB
        self.alignedWidth = alignedWidth
        self.alignedHeight = alignedHeight
        self.requiresLowRAMFlag = requiresLowRAMFlag
        self.shouldDegradeReferenceImageToTextOnly = shouldDegradeReferenceImageToTextOnly
        self.blindVisionHallucinationGuardNote = blindVisionHallucinationGuardNote
        self.fallbackReason = fallbackReason
    }
}

/// Reason why a media generation request was hard-blocked before hitting any backend.
public enum MediaRouteBlockedReason: String, Sendable, Equatable, Codable {
    case privacyProtectedFromCloud = "privacy_protected_from_cloud"
    case groupMultiSpeakerRequiresL2Blocked = "group_multi_speaker_requires_l2_blocked"
    case noAvailableTrack = "no_available_track"
    case localQueueFull = "local_queue_full"
}

/// Deterministic outcome produced by `MediaRoutingEngine.decideRoute`.
public enum MediaRouteOutcome: Sendable, Equatable, Codable {
    case routed(MediaRouteDecision)
    case blocked(MediaRouteBlockedReason, diagnosticDetail: String)
}
