// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Wire protocol version for local-only Unix Domain Socket IPC between `KithApp` and `KithDaemon`.
public struct DaemonProtocolVersion: Sendable, Equatable, Codable {
    public let major: Int
    public let minor: Int

    public static let current = DaemonProtocolVersion(major: 1, minor: 0)

    public init(major: Int, minor: Int) {
        self.major = major
        self.minor = minor
    }
}

public enum ExternalVolumeStatus: Sendable, Equatable, Codable {
    case internalStorage
    case mounted(volumeID: String)
    case offlineReadOnly(expectedVolumeID: String)
}

public enum BackgroundTaskPhase: String, Sendable, Hashable, Codable {
    case queued
    case running
    case completed
    case failed
    case cancelled
}

public struct BackgroundTaskProgress: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let kind: String
    public let titleKey: String
    public let fractionCompleted: Double
    public let phase: BackgroundTaskPhase
    public let detail: String?

    public init(
        id: String,
        kind: String,
        titleKey: String,
        fractionCompleted: Double,
        phase: BackgroundTaskPhase,
        detail: String? = nil,
    ) {
        self.id = id
        self.kind = kind
        self.titleKey = titleKey
        self.fractionCompleted = min(1.0, max(0.0, fractionCompleted))
        self.phase = phase
        self.detail = detail
    }
}

public enum DaemonRequestPayload: Sendable, Equatable, Codable {
    case ping
    case getStatus
    case hardwareSnapshot
    case getActiveLeases
    case applyRuntimeConfig(RuntimeConfigPatch)
    case reclaimModels(reason: String)
    case sendMessage(channelID: ChannelEntityID, text: String, attachmentRelativePaths: [String])
    case sendWebRTCSignal(WebRTCAudioTrackSignal)
    case cancelTask(taskID: String)
    case shutdown

    public var methodName: String {
        switch self {
        case .ping: "ping"
        case .getStatus: "status"
        case .hardwareSnapshot: "hardwareSnapshot"
        case .getActiveLeases: "getActiveLeases"
        case .applyRuntimeConfig: "applyRuntimeConfig"
        case .reclaimModels: "reclaimModels"
        case .sendMessage: "sendMessage"
        case .sendWebRTCSignal: "sendWebRTCSignal"
        case .cancelTask: "cancelTask"
        case .shutdown: "shutdown"
        }
    }
}

public struct DaemonRequest: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let protocolVersion: DaemonProtocolVersion
    public let payload: DaemonRequestPayload

    public init(
        id: String,
        protocolVersion: DaemonProtocolVersion = .current,
        payload: DaemonRequestPayload,
    ) {
        self.id = id
        self.protocolVersion = protocolVersion
        self.payload = payload
    }
}

public struct DaemonStatusSnapshot: Sendable, Equatable, Codable {
    public let pid: Int32
    public let uptimeSeconds: Int
    public let memoryTier: HardwareMemoryTier
    public let volumeStatus: ExternalVolumeStatus
    public let activeTaskCount: Int
    public let keepaliveState: String

    public init(
        pid: Int32 = 0,
        uptimeSeconds: Int,
        memoryTier: HardwareMemoryTier,
        volumeStatus: ExternalVolumeStatus,
        activeTaskCount: Int,
        keepaliveState: String = "inactive",
    ) {
        self.pid = pid
        self.uptimeSeconds = uptimeSeconds
        self.memoryTier = memoryTier
        self.volumeStatus = volumeStatus
        self.activeTaskCount = activeTaskCount
        self.keepaliveState = keepaliveState
    }
}

public struct DaemonHardwareSnapshotPayload: Sendable, Equatable, Codable {
    public let physicalMemoryBytes: UInt64
    public let recommendedMaxWorkingSetBytes: UInt64?
    public let detectedTier: HardwareMemoryTier
    public let effectiveTier: HardwareMemoryTier
    public let manualOverride: HardwareMemoryTier?
    public let isOverridingAboveHardware: Bool
    public let budget: HardwareMemoryBudget
    public let pressureLevel: String

    public init(
        physicalMemoryBytes: UInt64,
        recommendedMaxWorkingSetBytes: UInt64?,
        detectedTier: HardwareMemoryTier,
        effectiveTier: HardwareMemoryTier,
        manualOverride: HardwareMemoryTier?,
        isOverridingAboveHardware: Bool,
        budget: HardwareMemoryBudget,
        pressureLevel: String,
    ) {
        self.physicalMemoryBytes = physicalMemoryBytes
        self.recommendedMaxWorkingSetBytes = recommendedMaxWorkingSetBytes
        self.detectedTier = detectedTier
        self.effectiveTier = effectiveTier
        self.manualOverride = manualOverride
        self.isOverridingAboveHardware = isOverridingAboveHardware
        self.budget = budget
        self.pressureLevel = pressureLevel
    }
}

public struct DaemonReclaimModelsPayload: Sendable, Equatable, Codable {
    public let reason: String
    public let succeededHandlerIDs: [String]
    public let failedHandlerIDs: [String]

    public init(reason: String, succeededHandlerIDs: [String], failedHandlerIDs: [String]) {
        self.reason = reason
        self.succeededHandlerIDs = succeededHandlerIDs
        self.failedHandlerIDs = failedHandlerIDs
    }
}

public enum DaemonResponsePayload: Sendable, Equatable, Codable {
    case pong(timestamp: Date, pid: Int32 = 0)
    case status(DaemonStatusSnapshot)
    case hardwareSnapshot(DaemonHardwareSnapshotPayload)
    case activeLeases(ActiveLeaseSummary)
    case runtimeConfigApplied(RuntimeConfigAppliedSnapshot)
    case reclaimResult(DaemonReclaimModelsPayload)
    case delivery(DeliveryOutcome)
    case acknowledged
}

public enum DaemonResponseResult: Sendable, Equatable, Codable {
    case ok(DaemonResponsePayload)
    case error(KithDomainError)
}

public struct DaemonResponse: Sendable, Equatable, Codable {
    public let requestID: String
    public let protocolVersion: DaemonProtocolVersion
    public let result: DaemonResponseResult

    public init(
        requestID: String,
        protocolVersion: DaemonProtocolVersion = .current,
        result: DaemonResponseResult,
    ) {
        self.requestID = requestID
        self.protocolVersion = protocolVersion
        self.result = result
    }
}

public enum DaemonServerEvent: Sendable, Equatable, Codable {
    case heartbeat(timestamp: Date, uptimeSeconds: Int, memoryTier: HardwareMemoryTier)
    case channelEvent(ChannelEvent)
    case taskProgress(BackgroundTaskProgress)
    case storageAndMemoryChanged(memoryTier: HardwareMemoryTier, volumeStatus: ExternalVolumeStatus)
    case runtimeConfigUpdated(RuntimeConfigAppliedSnapshot)
    case webRTCSignal(WebRTCAudioTrackSignal)
    case daemonShuttingDown(pid: Int32, reason: String)
}

/// Alias preserving semantic clarity when referencing daemon server push event payloads.
public typealias DaemonEventPayload = DaemonServerEvent

/// Top-level local UDS IPC frame (4-byte big-endian length prefix + UTF-8 JSON payload).
public enum DaemonIPCFrame: Sendable, Equatable, Codable {
    case request(DaemonRequest)
    case response(DaemonResponse)
    case event(DaemonServerEvent)
}
