// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Heavy multimodal workload categories coordinated by `DaemonPhase7MultimodalBridge`.
public enum MultimodalHeavyTaskKind: String, Sendable, Equatable, Codable, CaseIterable {
    case localImageMflux = "local_image_mflux"
    case cloudImage = "cloud_image"
    case colabImage = "colab_image"
    case singingCover = "singing_cover"
    case matAnyone2 = "mat_anyone_2"

    /// Associated isolated `uv` sub-venv checked against `MultimodalConsentLedger` (nil for pure cloud APIs).
    public var requiredSubVenv: UVSubVenvKind? {
        switch self {
        case .localImageMflux: .mflux
        case .cloudImage: nil
        case .colabImage: .colab
        case .singingCover: .zeroShotSVC
        case .matAnyone2: .matAnyone2
        }
    }

    /// Only local GPU/unified-memory-heavy tasks trigger MLX model reclaim on `<= 16GB` hardware;
    /// pure cloud/Colab tasks never evict resident local voice or helper LM weights.
    public var requiresLocalGPUReclaimOnCompactTier: Bool {
        switch self {
        case .localImageMflux, .singingCover, .matAnyone2: true
        case .cloudImage, .colabImage: false
        }
    }
}

/// Outbound media attachment category checked against `ChannelCaps` prior to IM delivery.
public enum MultimodalOutboundMediaKind: String, Sendable, Equatable, Codable {
    case image
    case audio
    case video
    case file

    public var defaultMaxBytes: Int64 {
        switch self {
        case .image: 20 * 1024 * 1024
        case .audio: 25 * 1024 * 1024
        case .video: 50 * 1024 * 1024
        case .file: 50 * 1024 * 1024
        }
    }
}

/// Delivery capability decision produced by `DaemonPhase7MultimodalBridge.evaluateDeliveryCapability`.
public enum MultimodalDeliveryPlan: Sendable, Equatable {
    case deliverMedia
    case downgradeToDesktopNotice(reason: String)
}

/// Active multimodal task metadata exposed via `ActiveLeaseSummary` to prevent unsafe shutdowns.
public struct ActiveMultimodalTaskRecord: Sendable, Equatable, Identifiable {
    public var id: String { taskID }

    public let taskID: String
    public let kind: MultimodalHeavyTaskKind
    public let characterID: String
    public let startedAt: Date

    public init(taskID: String, kind: MultimodalHeavyTaskKind, characterID: String, startedAt: Date) {
        self.taskID = taskID
        self.kind = kind
        self.characterID = characterID
        self.startedAt = startedAt
    }
}

/// Execution receipt returned by `DaemonPhase7MultimodalBridge.runHeavyTask`.
public struct MultimodalTaskReceipt<Payload: Sendable>: Sendable {
    public let taskID: String
    public let kind: MultimodalHeavyTaskKind
    public let didReclaimLocalMLXModels: Bool
    public let reclaimedModelCount: Int
    public let payload: Payload

    public init(
        taskID: String,
        kind: MultimodalHeavyTaskKind,
        didReclaimLocalMLXModels: Bool,
        reclaimedModelCount: Int,
        payload: Payload,
    ) {
        self.taskID = taskID
        self.kind = kind
        self.didReclaimLocalMLXModels = didReclaimLocalMLXModels
        self.reclaimedModelCount = max(0, reclaimedModelCount)
        self.payload = payload
    }
}
