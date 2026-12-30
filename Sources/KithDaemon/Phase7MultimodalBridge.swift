// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithChannels
import KithContracts
import KithCore
import KithMemory

/// Top-layer DAG bridge uniting `KithCore`, `KithContracts`, `KithAI`, and `KithChannels` for Phase 7 multimodal jobs:
/// - Enforces pre-execution `MultimodalConsentLedger` & non-commercial `S-Lab License 1.0` / IM zero-silent gates;
/// - Enforces 3-tier `HardwareMemoryGovernor` mutual exclusion (`<= 16GB` reclaims local MLX before heavy local jobs);
/// - Tracks in-flight jobs in `ActiveLeaseSummary` and propagates instant `cancelTask` signals (`-pgid` / VM teardown);
/// - Probes `ChannelCaps` before IM delivery and degrades gracefully to desktop viewing notices when unsupported.
public actor DaemonPhase7MultimodalBridge {
    private let memoryGovernor: HardwareMemoryGovernor
    private let consentLedger: MultimodalConsentLedger
    private let reclaimAllLocalMLXModels: @Sendable () async -> Int
    private let clock: @Sendable () -> Date

    private var activeTasks: [String: ActiveMultimodalTaskRecord] = [:]
    private var startingTaskIDs: Set<String> = []
    private var cancelHandlers: [String: @Sendable () -> Void] = [:]
    private var pendingCancelIDs: Set<String> = []

    public init(
        memoryGovernor: HardwareMemoryGovernor,
        consentLedger: MultimodalConsentLedger,
        reclaimAllLocalMLXModels: (@Sendable () async -> Int)? = nil,
        clock: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.memoryGovernor = memoryGovernor
        self.consentLedger = consentLedger
        self.reclaimAllLocalMLXModels = reclaimAllLocalMLXModels ?? {
            let report = await memoryGovernor.reclaimAllModels(reason: "heavy_multimodal_compact_tier_reclaim")
            return report.succeededHandlerIDs.count
        }
        self.clock = clock
    }

    /// Runs a heavy multimodal workload under consent gating, 3-tier memory mutual exclusion,
    /// active-lease tracking, and task-level instant cancellation propagation.
    public func runHeavyTask<Payload: Sendable>(
        taskID: String,
        kind: MultimodalHeavyTaskKind,
        characterID: String,
        origin: MultimodalTriggerOrigin,
        isSubVenvInstalled: Bool = true,
        operation: @escaping @Sendable () async throws -> Payload,
    ) async throws -> MultimodalTaskReceipt<Payload> {
        let cleanTaskID = taskID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTaskID.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Multimodal taskID must not be empty.",
            )
        }
        guard activeTasks[cleanTaskID] == nil, !startingTaskIDs.contains(cleanTaskID) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Multimodal task '\(cleanTaskID)' is already active.",
            )
        }
        startingTaskIDs.insert(cleanTaskID)
        defer { startingTaskIDs.remove(cleanTaskID) }

        // Gate 1: Verify consent / zero-silent-IM policy BEFORE reclaiming local MLX models or launching workers.
        if let subVenv = kind.requiredSubVenv {
            let decision = await consentLedger.evaluateDownloadGate(
                for: subVenv,
                origin: origin,
                isInstalled: isSubVenvInstalled,
            )
            guard decision == .allowed else {
                let detail = switch decision {
                case .allowed:
                    ""
                case let .requiresDesktopConsent(spec):
                    "Multimodal task '\(kind.rawValue)' requires explicit desktop consent (\(spec.licenseName))."
                case let .blockedSilentIMDownload(spec, _):
                    "Blocked silent non-desktop invocation of '\(kind.rawValue)' (\(spec.licenseName)) from '\(origin.rawValue)'."
                }
                throw KithDomainError(
                    code: .permissionDenied,
                    userFacingSummaryKey: MultimodalConsentLedger.imRedirectGuideKey,
                    diagnosticDetail: detail,
                    isRetryable: false,
                )
            }
        }

        try Task.checkCancellation()

        // Gate 2: Register active lease immediately so graceful-exit checks see in-flight multimodal work.
        let record = ActiveMultimodalTaskRecord(
            taskID: cleanTaskID,
            kind: kind,
            characterID: characterID,
            startedAt: clock(),
        )
        activeTasks[cleanTaskID] = record
        defer {
            activeTasks.removeValue(forKey: cleanTaskID)
            cancelHandlers.removeValue(forKey: cleanTaskID)
            pendingCancelIDs.remove(cleanTaskID)
        }

        // Gate 3: Three-tier hardware memory mutual exclusion (<= 16GB or critical pressure reclaims local MLX first).
        var didReclaim = false
        var reclaimedCount = 0
        if kind.requiresLocalGPUReclaimOnCompactTier {
            let memSnap = await memoryGovernor.snapshot()
            if memSnap.effectiveTier == .compact16GB || memSnap.pressureLevel == .critical {
                reclaimedCount = await reclaimAllLocalMLXModels()
                didReclaim = true
            }
        }

        if pendingCancelIDs.remove(cleanTaskID) != nil || Task.isCancelled {
            throw CancellationError()
        }

        let governor = memoryGovernor
        let requiresSlot = kind.requiresLocalGPUReclaimOnCompactTier
        let workTask = Task<Payload, Error> {
            if requiresSlot {
                try await governor.withHeavyComputeSlot(taskID: cleanTaskID) {
                    try await operation()
                }
            } else {
                try await operation()
            }
        }
        cancelHandlers[cleanTaskID] = { workTask.cancel() }

        let payload = try await withTaskCancellationHandler {
            try await workTask.value
        } onCancel: {
            workTask.cancel()
        }

        return MultimodalTaskReceipt(
            taskID: cleanTaskID,
            kind: kind,
            didReclaimLocalMLXModels: didReclaim,
            reclaimedModelCount: reclaimedCount,
            payload: payload,
        )
    }

    /// Immediately cancels an active multimodal task, propagating `CancellationError` down to `-pgid` / VM teardown.
    @discardableResult
    public func cancelTask(taskID: String) -> Bool {
        guard activeTasks[taskID] != nil else {
            return false
        }
        if let handler = cancelHandlers[taskID] {
            handler()
        } else {
            pendingCancelIDs.insert(taskID)
        }
        return true
    }

    /// Number of currently active in-flight multimodal jobs.
    public func activeMultimodalLeaseCount() -> Int {
        activeTasks.count
    }

    /// Merges active multimodal jobs into `ActiveLeaseSummary` so quit/restart confirmation never interrupts active
    /// work.
    public func mergedActiveLeaseSummary(base: ActiveLeaseSummary = .empty()) -> ActiveLeaseSummary {
        let multimodalItems = activeTasks.values
            .sorted { $0.startedAt < $1.startedAt }
            .map { record in
                ActiveLeaseItem(
                    id: "multimodal-\(record.taskID)",
                    kind: .mediaSubprocess,
                    titleKey: "lease.kind.media_subprocess",
                    detail: "\(record.kind.rawValue) (\(record.characterID))",
                    startedAt: record.startedAt,
                    isInterruptible: true,
                )
            }
        return ActiveLeaseSummary(
            items: base.items + multimodalItems,
            capturedAt: clock(),
        )
    }

    /// Probes target `ChannelCaps` and byte limits before sending multimodal artifacts back to IM channels.
    public static func evaluateDeliveryCapability(
        mediaKind: MultimodalOutboundMediaKind,
        fileSizeBytes: Int64,
        channelCaps: ChannelCaps,
        maxFileSizeBytes: Int64? = nil,
    ) -> MultimodalDeliveryPlan {
        guard fileSizeBytes > 0 else {
            return .downgradeToDesktopNotice(reason: "empty_media_payload")
        }

        let effectiveLimit = max(1, maxFileSizeBytes ?? mediaKind.defaultMaxBytes)
        guard fileSizeBytes <= effectiveLimit else {
            return .downgradeToDesktopNotice(
                reason: "media_exceeds_channel_size_limit:\(fileSizeBytes)>\(effectiveLimit)",
            )
        }

        switch mediaKind {
        case .image:
            return channelCaps.supportsImage
                ? .deliverMedia
                : .downgradeToDesktopNotice(reason: "channel_lacks_image_support")
        case .audio:
            return (channelCaps.supportsVoiceMessage || channelCaps.supportsFile)
                ? .deliverMedia
                : .downgradeToDesktopNotice(reason: "channel_lacks_audio_and_file_support")
        case .video:
            return (channelCaps.supportsVideo || channelCaps.supportsFile)
                ? .deliverMedia
                : .downgradeToDesktopNotice(reason: "channel_lacks_video_and_file_support")
        case .file:
            return channelCaps.supportsFile
                ? .deliverMedia
                : .downgradeToDesktopNotice(reason: "channel_lacks_file_support")
        }
    }
}
