// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithAI
import KithChannels
import KithContracts
import KithCore
import KithMemory

/// Configuration for bootstrapping a headless local-UDS `KithDaemonRuntime`.
public struct KithDaemonConfiguration: Sendable, Equatable {
    public let paths: KithPaths
    public let socketURL: URL
    public let pidFileURL: URL
    public let expectedExternalSentinelUUID: UUID?
    public let enableUnattendedKeepalive: Bool

    public init(
        paths: KithPaths,
        socketURL: URL? = nil,
        pidFileURL: URL? = nil,
        expectedExternalSentinelUUID: UUID? = nil,
        enableUnattendedKeepalive: Bool = true,
    ) {
        self.paths = paths
        self.socketURL = (socketURL ?? paths.daemonSocketFile).standardizedFileURL
        self.pidFileURL = (pidFileURL ?? paths.daemonPIDFile).standardizedFileURL
        self.expectedExternalSentinelUUID = expectedExternalSentinelUUID
        self.enableUnattendedKeepalive = enableUnattendedKeepalive
    }
}

/// Headless 24h local-UDS daemon runtime assembling core governance, keepalive,
/// subprocess containment, and control-plane RPC routing (zero TCP/HTTP listeners, zero XPC).
public actor KithDaemonRuntime {
    public let configuration: KithDaemonConfiguration
    public let logger: KithLogger
    public let memoryGovernor: HardwareMemoryGovernor
    public let powerController: PowerKeepaliveController
    public let processRunner: ProcessGroupRunner
    public let server: LocalUDSServer

    private let activeLeasesProvider: @Sendable () async -> ActiveLeaseSummary
    private let onRuntimeConfigApplied: (@Sendable (RuntimeConfigPatch, RuntimeConfigAppliedSnapshot) async throws
        -> Void)?
    private var configRevision: UInt64 = 0
    private var isApplyingRuntimeConfig = false
    private var startedAt: Date?
    private var isRunning = false
    private var isStopped = false
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        configuration: KithDaemonConfiguration,
        memoryProbe: any HardwareMemoryProbe = SystemHardwareMemoryProbe(),
        sleepBackend: any SleepAssertionBackend = IOKitSleepAssertionBackend(),
        emitToOSLog: Bool = true,
        activeLeasesProvider: @escaping @Sendable () async -> ActiveLeaseSummary = { .empty() },
        onRuntimeConfigApplied: (@Sendable (RuntimeConfigPatch, RuntimeConfigAppliedSnapshot) async throws -> Void)? =
            nil,
    ) {
        self.configuration = configuration
        self.activeLeasesProvider = activeLeasesProvider
        self.onRuntimeConfigApplied = onRuntimeConfigApplied
        let logger = KithLogger(
            logsDirectory: configuration.paths.logsDir,
            fileName: "kith-daemon.jsonl",
            subsystem: "com.kith.daemon",
            emitToOSLog: emitToOSLog,
        )
        self.logger = logger
        memoryGovernor = HardwareMemoryGovernor(probe: memoryProbe, logger: logger)
        powerController = PowerKeepaliveController(backend: sleepBackend)
        processRunner = ProcessGroupRunner()
        server = LocalUDSServer(
            socketURL: configuration.socketURL,
            pidFileURL: configuration.pidFileURL,
        )
    }

    /// Starts core directories, memory pressure monitoring, keepalive, and local-only UDS server.
    public func start() async throws {
        guard !isRunning else { return }

        try configuration.paths.ensureCoreDirectories()
        await memoryGovernor.startMonitoringPressure()

        if configuration.enableUnattendedKeepalive {
            do {
                _ = try await powerController.begin(reason: .unattendedDaemon)
            } catch {
                await logBestEffort(
                    level: .warning,
                    message: "Unattended keepalive assertion unavailable on startup: \(error)",
                )
            }
        }

        try await server.start(
            handler: { [weak self] request in
                guard let self else {
                    return DaemonResponse(
                        requestID: request.id,
                        result: .error(
                            KithDomainError(
                                code: .daemonUnavailable,
                                userFacingSummaryKey: "error.daemon.unavailable",
                                diagnosticDetail: "KithDaemonRuntime has deallocated.",
                            ),
                        ),
                    )
                }
                return await handleRequest(request)
            },
            onAfterResponseSent: { [weak self] request in
                if case .shutdown = request.payload {
                    await self?.stop(reason: "rpc_shutdown")
                }
            },
        )

        startedAt = Date()
        isRunning = true
        isStopped = false

        await logBestEffort(
            level: .info,
            message: "KithCoreDaemon started on local UDS (pid=\(Darwin.getpid())).",
            metadata: [
                "modules": [
                    KithMemoryModule.moduleName,
                    KithAIModule.moduleName,
                    KithChannelsModule.moduleName,
                ].joined(separator: ","),
            ],
        )
    }

    /// Suspends until `stop(reason:)` completes (used by executable entry point).
    public func waitUntilStopped() async {
        if isStopped { return }
        await withCheckedContinuation { continuation in
            if isStopped {
                continuation.resume()
            } else {
                stopWaiters.append(continuation)
            }
        }
    }

    /// Deterministic, idempotent graceful shutdown sequence:
    /// 1) Broadcast shutdown event -> 2) Stop UDS server (.sock/.pid cleanup) ->
    /// 3) Kill active subprocess groups -> 4) Release keepalive assertions -> 5) Flush logger.
    public func stop(reason: String = "requested") async {
        guard !isStopped else { return }
        let wasRunning = isRunning
        isRunning = false

        if wasRunning {
            do {
                try await server.broadcast(
                    .daemonShuttingDown(pid: Darwin.getpid(), reason: reason),
                )
            } catch {
                await logBestEffort(
                    level: .warning,
                    message: "Failed to broadcast shutdown event: \(error)",
                )
            }
        }

        await server.stop()
        await memoryGovernor.stopMonitoringPressure()
        processRunner.terminateAllActiveGroups()

        do {
            _ = try await powerController.releaseAll()
        } catch {
            await logBestEffort(
                level: .warning,
                message: "Failed to release power keepalive assertions during shutdown: \(error)",
            )
        }

        await logBestEffort(
            level: .info,
            message: "KithCoreDaemon stopped cleanly (reason=\(reason)).",
        )
        do {
            try await logger.flush()
        } catch {
            // Best-effort final log flush on exit.
        }

        isStopped = true
        let waiters = stopWaiters
        stopWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    // MARK: - Control-Plane RPC Routing

    private func handleRequest(_ request: DaemonRequest) async -> DaemonResponse {
        switch request.payload {
        case .ping:
            return DaemonResponse(
                requestID: request.id,
                protocolVersion: .current,
                result: .ok(.pong(timestamp: Date(), pid: Darwin.getpid())),
            )

        case .getStatus:
            let uptime = startedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
            let memSnap = await memoryGovernor.snapshot()
            let activeTasks = await memoryGovernor.activeHeavyTaskCount()
            let keepalive = await powerController.status()
            let storage = ExternalVolumeGuard.evaluateStorageState(
                modelsRoot: configuration.paths.modelsRoot,
                expectedExternalSentinelUUID: configuration.expectedExternalSentinelUUID,
            )
            let status = DaemonStatusSnapshot(
                pid: Darwin.getpid(),
                uptimeSeconds: uptime,
                memoryTier: memSnap.effectiveTier,
                volumeStatus: storage.ipcVolumeStatus,
                activeTaskCount: activeTasks,
                keepaliveState: keepalive.state.rawValue,
            )
            return DaemonResponse(
                requestID: request.id,
                protocolVersion: .current,
                result: .ok(.status(status)),
            )

        case .hardwareSnapshot:
            let snap = await memoryGovernor.snapshot()
            let payload = DaemonHardwareSnapshotPayload(
                physicalMemoryBytes: snap.physicalMemoryBytes,
                recommendedMaxWorkingSetBytes: snap.recommendedMaxWorkingSetBytes,
                detectedTier: snap.detectedTier,
                effectiveTier: snap.effectiveTier,
                manualOverride: snap.manualOverride,
                isOverridingAboveHardware: snap.isOverridingAboveHardware,
                budget: snap.budget,
                pressureLevel: snap.pressureLevel.rawValue,
            )
            return DaemonResponse(
                requestID: request.id,
                protocolVersion: .current,
                result: .ok(.hardwareSnapshot(payload)),
            )

        case .getActiveLeases:
            let summary = await activeLeasesProvider()
            return DaemonResponse(
                requestID: request.id,
                protocolVersion: .current,
                result: .ok(.activeLeases(summary)),
            )

        case let .applyRuntimeConfig(patch):
            return await handleApplyRuntimeConfig(requestID: request.id, patch: patch)

        case let .reclaimModels(reason):
            let report = await memoryGovernor.reclaimAllModels(reason: reason)
            let payload = DaemonReclaimModelsPayload(
                reason: report.reason,
                succeededHandlerIDs: report.succeededHandlerIDs,
                failedHandlerIDs: report.failedHandlerIDs,
            )
            return DaemonResponse(
                requestID: request.id,
                protocolVersion: .current,
                result: .ok(.reclaimResult(payload)),
            )

        case .shutdown:
            return DaemonResponse(
                requestID: request.id,
                protocolVersion: .current,
                result: .ok(.acknowledged),
            )

        case .sendMessage, .sendWebRTCSignal, .cancelTask:
            return DaemonResponse(
                requestID: request.id,
                protocolVersion: .current,
                result: .error(
                    KithDomainError(
                        code: .daemonIPCProtocolMismatch,
                        userFacingSummaryKey: "error.daemon.not_implemented",
                        diagnosticDetail: "RPC '\(request.payload.methodName)' is wired in Phase 3/4.",
                    ),
                ),
            )
        }
    }

    private func handleApplyRuntimeConfig(requestID: String, patch: RuntimeConfigPatch) async -> DaemonResponse {
        guard !isApplyingRuntimeConfig else {
            return errorResponse(
                requestID: requestID,
                code: .invalidContractFormat,
                summaryKey: "error.config.revision_conflict",
                detail: "Another runtime config update is already in progress.",
                isRetryable: true,
            )
        }
        isApplyingRuntimeConfig = true
        defer { isApplyingRuntimeConfig = false }

        do {
            try patch.validate()
        } catch let domainError as KithDomainError {
            return DaemonResponse(requestID: requestID, result: .error(domainError))
        } catch {
            return errorResponse(
                requestID: requestID,
                code: .invalidContractFormat,
                summaryKey: "error.config.invalid_patch",
                detail: "Runtime config patch validation failed: \(error)",
            )
        }

        guard patch.expectedRevision == configRevision else {
            return errorResponse(
                requestID: requestID,
                code: .invalidContractFormat,
                summaryKey: "error.config.revision_conflict",
                detail: "Expected config revision \(patch.expectedRevision) != current \(configRevision).",
                isRetryable: true,
            )
        }

        let nextRevision = configRevision + 1
        let snapshot = RuntimeConfigAppliedSnapshot(
            revision: nextRevision,
            appliedAt: Date(),
            requiredRestart: false,
            changedFields: patch.changedFieldNames,
        )

        if let onRuntimeConfigApplied {
            do {
                try await onRuntimeConfigApplied(patch, snapshot)
            } catch let domainError as KithDomainError {
                return DaemonResponse(requestID: requestID, result: .error(domainError))
            } catch {
                return errorResponse(
                    requestID: requestID,
                    code: .storagePersistenceFailure,
                    summaryKey: "error.config.apply_failed",
                    detail: "Failed to apply runtime config patch: \(error)",
                    isRetryable: true,
                )
            }
        }

        if let tierOverride = patch.memoryTierOverride { _ = await memoryGovernor.setManualOverride(tierOverride) }
        configRevision = nextRevision
        if isRunning {
            do {
                try await server.broadcast(.runtimeConfigUpdated(snapshot))
            } catch {
                await logBestEffort(level: .warning, message: "Failed to broadcast runtimeConfigUpdated: \(error)")
            }
        }
        return DaemonResponse(requestID: requestID, result: .ok(.runtimeConfigApplied(snapshot)))
    }

    private func errorResponse(
        requestID: String,
        code: KithErrorCode,
        summaryKey: String,
        detail: String,
        isRetryable: Bool = false,
    ) -> DaemonResponse {
        DaemonResponse(
            requestID: requestID,
            result: .error(KithDomainError(
                code: code,
                userFacingSummaryKey: summaryKey,
                diagnosticDetail: detail,
                isRetryable: isRetryable,
            )),
        )
    }

    private func logBestEffort(
        level: KithLogLevel,
        message: String,
        metadata: [String: String] = [:],
    ) async {
        do {
            try await logger.log(
                level: level,
                category: "daemon",
                message: message,
                metadata: metadata,
            )
        } catch {
            // Logging failure must never crash daemon lifecycle transitions.
        }
    }
}
