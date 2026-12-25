// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Dispatch
import Foundation
import KithContracts
import Metal
import os

/// System memory pressure severity observed via `DispatchSourceMemoryPressure`.
public enum MemoryPressureLevel: String, Sendable, Equatable, Codable {
    case normal
    case warning
    case critical
}

/// Raw hardware memory sample from host OS / Metal.
public struct HardwareMemoryProbeResult: Sendable, Equatable {
    public let physicalMemoryBytes: UInt64
    public let recommendedMaxWorkingSetBytes: UInt64?

    public init(physicalMemoryBytes: UInt64, recommendedMaxWorkingSetBytes: UInt64? = nil) {
        self.physicalMemoryBytes = physicalMemoryBytes
        self.recommendedMaxWorkingSetBytes = recommendedMaxWorkingSetBytes
    }
}

/// Pluggable hardware memory probe enabling deterministic 16GB/32GB/64GB unit tests.
public protocol HardwareMemoryProbe: Sendable {
    func sample() -> HardwareMemoryProbeResult
}

/// Default Apple Silicon probe querying `ProcessInfo.physicalMemory` and Metal recommended working set.
public struct SystemHardwareMemoryProbe: HardwareMemoryProbe, Sendable {
    public init() {}

    public func sample() -> HardwareMemoryProbeResult {
        let physical = ProcessInfo.processInfo.physicalMemory
        let metalWorkingSet = MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize
        return HardwareMemoryProbeResult(
            physicalMemoryBytes: physical,
            recommendedMaxWorkingSetBytes: metalWorkingSet
        )
    }
}

/// Immutable snapshot of current hardware tier, adaptive budget, manual override warning, and pressure state.
public struct HardwareMemorySnapshot: Sendable, Equatable, Codable {
    public let physicalMemoryBytes: UInt64
    public let recommendedMaxWorkingSetBytes: UInt64?
    public let detectedTier: HardwareMemoryTier
    public let effectiveTier: HardwareMemoryTier
    public let manualOverride: HardwareMemoryTier?
    public let isOverridingAboveHardware: Bool
    public let budget: HardwareMemoryBudget
    public let pressureLevel: MemoryPressureLevel
}

/// Result of broadcasting a model-reclaim pass across all registered engines.
public struct MemoryReclaimReport: Sendable, Equatable {
    public let reason: String
    public let succeededHandlerIDs: [String]
    public let failedHandlerIDs: [String]
}

/// Three-tier Apple Silicon adaptive memory governor managing dynamic MLX/mflux budgets,
/// memory-pressure model eviction, and tier-scaled heavy-subprocess concurrency slots.
public actor HardwareMemoryGovernor {
    private struct HeavyWaiter {
        let slotToken: UUID
        let taskID: String
        let continuation: CheckedContinuation<Void, Error>
    }

    public let physicalMemoryBytes: UInt64
    public let recommendedMaxWorkingSetBytes: UInt64?
    public let detectedTier: HardwareMemoryTier

    private let logger: KithLogger?
    private let pressureSourceLock = OSAllocatedUnfairLock<(any DispatchSourceMemoryPressure)?>(initialState: nil)

    private var manualOverride: HardwareMemoryTier?
    private var pressureLevel: MemoryPressureLevel = .normal
    private var reclaimHandlers: [String: @Sendable (String) async throws -> Void] = [:]
    private var activeHeavySlots: Set<UUID> = []
    private var waitingHeavyTasks: [HeavyWaiter] = []

    public init(
        probe: any HardwareMemoryProbe = SystemHardwareMemoryProbe(),
        logger: KithLogger? = nil
    ) {
        let sample = probe.sample()
        self.physicalMemoryBytes = sample.physicalMemoryBytes
        self.recommendedMaxWorkingSetBytes = sample.recommendedMaxWorkingSetBytes
        self.detectedTier = HardwareMemoryTier.classify(physicalMemoryBytes: sample.physicalMemoryBytes)
        self.logger = logger
    }

    deinit {
        let source = pressureSourceLock.withLock { current -> (any DispatchSourceMemoryPressure)? in
            let old = current
            current = nil
            return old
        }
        source?.cancel()
    }

    /// Returns the current immutable hardware and adaptive budget snapshot.
    public func snapshot() -> HardwareMemorySnapshot {
        let effective = manualOverride ?? detectedTier
        return HardwareMemorySnapshot(
            physicalMemoryBytes: physicalMemoryBytes,
            recommendedMaxWorkingSetBytes: recommendedMaxWorkingSetBytes,
            detectedTier: detectedTier,
            effectiveTier: effective,
            manualOverride: manualOverride,
            isOverridingAboveHardware: effective > detectedTier,
            budget: HardwareMemoryBudget.defaultBudget(for: effective),
            pressureLevel: pressureLevel
        )
    }

    /// Applies or clears a user manual tier override and wakes waiting heavy tasks if concurrency expanded.
    @discardableResult
    public func setManualOverride(_ tier: HardwareMemoryTier?) -> HardwareMemorySnapshot {
        manualOverride = tier
        wakeEligibleHeavyWaiters()
        return snapshot()
    }

    /// Registers a named reclaim callback invoked under memory pressure or explicit model eviction.
    public func registerReclaimHandler(
        id: String,
        handler: @escaping @Sendable (String) async throws -> Void
    ) {
        reclaimHandlers[id] = handler
    }

    /// Unregisters a previously registered reclaim callback.
    public func unregisterReclaimHandler(id: String) {
        reclaimHandlers.removeValue(forKey: id)
    }

    /// Begins listening to macOS `DispatchSourceMemoryPressure` (`.warning` and `.critical`).
    public func startMonitoringPressure() {
        let queue = DispatchQueue(label: "kith.memory.pressure", qos: .utility)
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            let event = source.data
            let level: MemoryPressureLevel = event.contains(.critical) ? .critical : .warning
            Task { [weak self] in
                await self?.handlePressureEvent(level)
            }
        }
        let previous = pressureSourceLock.withLock { current -> (any DispatchSourceMemoryPressure)? in
            let old = current
            current = source
            return old
        }
        previous?.cancel()
        source.resume()
    }

    /// Stops listening to macOS memory pressure events.
    public func stopMonitoringPressure() {
        let existing = pressureSourceLock.withLock { current -> (any DispatchSourceMemoryPressure)? in
            let old = current
            current = nil
            return old
        }
        existing?.cancel()
    }

    /// Deterministic memory pressure entrypoint (invoked by `DispatchSource` or unit tests).
    @discardableResult
    public func handlePressureEvent(_ level: MemoryPressureLevel) async -> MemoryReclaimReport? {
        pressureLevel = level
        guard level == .warning || level == .critical else {
            return nil
        }
        return await reclaimAllModels(reason: "memory_pressure_\(level.rawValue)")
    }

    /// Invokes every registered reclaim handler without letting a single failure block remaining handlers.
    @discardableResult
    public func reclaimAllModels(reason: String) async -> MemoryReclaimReport {
        let sortedIDs = reclaimHandlers.keys.sorted()
        var succeeded: [String] = []
        var failed: [String] = []

        for id in sortedIDs {
            guard let handler = reclaimHandlers[id] else { continue }
            do {
                try await handler(reason)
                succeeded.append(id)
            } catch {
                failed.append(id)
                if let logger {
                    do {
                        try await logger.log(
                            level: .warning,
                            category: "memory-governor",
                            message: "Model reclaim handler '\(id)' failed during '\(reason)'.",
                            metadata: ["handlerID": id, "reason": reason]
                        )
                    } catch {
                        // Logging failure must never interrupt remaining memory eviction callbacks.
                    }
                }
            }
        }

        return MemoryReclaimReport(
            reason: reason,
            succeededHandlerIDs: succeeded,
            failedHandlerIDs: failed
        )
    }

    /// Runs a heavy compute operation bounded by `effectiveTier`'s `maxConcurrentHeavySubprocesses`.
    /// Cancelling a queued caller immediately resumes it with `CancellationError` without deadlocking.
    public func withHeavyComputeSlot<T: Sendable>(
        taskID: String,
        onQueued: (@Sendable () -> Void)? = nil,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        let slotToken = try await acquireHeavySlot(taskID: taskID, onQueued: onQueued)
        do {
            let value = try await operation()
            releaseHeavySlot(token: slotToken)
            return value
        } catch {
            releaseHeavySlot(token: slotToken)
            throw error
        }
    }

    /// Returns count of currently active heavy compute tasks (diagnostic / test observability).
    public func activeHeavyTaskCount() -> Int {
        activeHeavySlots.count
    }

    /// Returns count of queued heavy compute waiters (diagnostic / test observability).
    public func waitingHeavyTaskCount() -> Int {
        waitingHeavyTasks.count
    }

    // MARK: - Slot Queue Helpers

    private func currentConcurrencyLimit() -> Int {
        let effective = manualOverride ?? detectedTier
        return max(1, HardwareMemoryBudget.defaultBudget(for: effective).maxConcurrentHeavySubprocesses)
    }

    private func acquireHeavySlot(taskID: String, onQueued: (@Sendable () -> Void)?) async throws -> UUID {
        if Task.isCancelled {
            throw CancellationError()
        }
        let slotToken = UUID()
        if activeHeavySlots.count < currentConcurrencyLimit() {
            activeHeavySlots.insert(slotToken)
            return slotToken
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if self.activeHeavySlots.count < self.currentConcurrencyLimit() {
                    self.activeHeavySlots.insert(slotToken)
                    continuation.resume()
                    return
                }
                self.waitingHeavyTasks.append(
                    HeavyWaiter(slotToken: slotToken, taskID: taskID, continuation: continuation)
                )
                onQueued?()
            }
        } onCancel: {
            Task { await self.cancelWaitingHeavySlot(slotToken: slotToken) }
        }
        return slotToken
    }

    private func cancelWaitingHeavySlot(slotToken: UUID) {
        guard let index = waitingHeavyTasks.firstIndex(where: { $0.slotToken == slotToken }) else {
            return
        }
        let waiter = waitingHeavyTasks.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func releaseHeavySlot(token: UUID) {
        activeHeavySlots.remove(token)
        wakeEligibleHeavyWaiters()
    }

    private func wakeEligibleHeavyWaiters() {
        let limit = currentConcurrencyLimit()
        while activeHeavySlots.count < limit && !waitingHeavyTasks.isEmpty {
            let next = waitingHeavyTasks.removeFirst()
            activeHeavySlots.insert(next.slotToken)
            next.continuation.resume()
        }
    }
}
