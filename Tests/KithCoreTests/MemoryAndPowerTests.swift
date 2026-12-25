// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore
import os
import Testing

private struct MockHardwareMemoryProbe: HardwareMemoryProbe, Sendable {
    let physicalGiB: UInt64
    let metalWorkingSetGiB: UInt64?

    func sample() -> HardwareMemoryProbeResult {
        let gib: UInt64 = 1024 * 1024 * 1024
        return HardwareMemoryProbeResult(
            physicalMemoryBytes: physicalGiB * gib,
            recommendedMaxWorkingSetBytes: metalWorkingSetGiB.map { $0 * gib }
        )
    }
}

private final class MockSleepAssertionBackend: SleepAssertionBackend, Sendable {
    struct State: Sendable {
        var nextID: UInt32 = 100
        var activeIDs: Set<UInt32> = []
        var createCount = 0
        var releaseCount = 0
        var powerSource: PowerSourceSnapshot
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(powerSource: PowerSourceSnapshot) {
        self.lock = OSAllocatedUnfairLock(initialState: State(powerSource: powerSource))
    }

    func setPowerSource(_ snapshot: PowerSourceSnapshot) {
        lock.withLock { $0.powerSource = snapshot }
    }

    func snapshotState() -> State {
        lock.withLock { $0 }
    }

    func createPreventIdleSleepAssertion(name: String) throws -> UInt32 {
        lock.withLock { state in
            state.nextID += 1
            let id = state.nextID
            state.activeIDs.insert(id)
            state.createCount += 1
            return id
        }
    }

    func releaseAssertion(id: UInt32) throws {
        lock.withLock { state in
            state.activeIDs.remove(id)
            state.releaseCount += 1
        }
    }

    func currentPowerSource() -> PowerSourceSnapshot {
        lock.withLock { $0.powerSource }
    }
}

/// Deterministic one-shot async gate replacing sleep/polling in concurrency tests.
private actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !opened else { return }
        opened = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation in
            if opened {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }
}

@Suite("HardwareMemoryGovernor & PowerKeepaliveController")
struct MemoryAndPowerTests {
    // MARK: - HardwareMemoryGovernor

    @Test("HardwareMemoryGovernor classifies 16GB/32GB/64GB tiers with monotonic budgets and override warnings")
    func threeTierDetectionAndManualOverride() async {
        let gov16 = HardwareMemoryGovernor(probe: MockHardwareMemoryProbe(physicalGiB: 16, metalWorkingSetGiB: 10))
        let gov32 = HardwareMemoryGovernor(probe: MockHardwareMemoryProbe(physicalGiB: 32, metalWorkingSetGiB: 21))
        let gov64 = HardwareMemoryGovernor(probe: MockHardwareMemoryProbe(physicalGiB: 64, metalWorkingSetGiB: 48))

        let snap16 = await gov16.snapshot()
        let snap32 = await gov32.snapshot()
        let snap64 = await gov64.snapshot()

        #expect(snap16.detectedTier == .compact16GB)
        #expect(snap32.detectedTier == .balanced24To36GB)
        #expect(snap64.detectedTier == .abundant48GBPlus)
        #expect(snap16.isOverridingAboveHardware == false)

        // Strictly monotonic adaptive budgets (zero hardcoded 4GB/16GB global ceiling).
        #expect(snap16.budget.mlxGPUCacheLimitBytes < snap32.budget.mlxGPUCacheLimitBytes)
        #expect(snap32.budget.mlxGPUCacheLimitBytes < snap64.budget.mlxGPUCacheLimitBytes)
        #expect(snap16.budget.mfluxCacheLimitGB < snap32.budget.mfluxCacheLimitGB)
        #expect(snap32.budget.mfluxCacheLimitGB < snap64.budget.mfluxCacheLimitGB)
        #expect(snap16.budget.maxConcurrentHeavySubprocesses == 1)
        #expect(snap64.budget.maxConcurrentHeavySubprocesses == 2)

        // Manual override above hardware flags warning cleanly without blocking.
        let boosted = await gov16.setManualOverride(.abundant48GBPlus)
        #expect(boosted.detectedTier == .compact16GB)
        #expect(boosted.effectiveTier == .abundant48GBPlus)
        #expect(boosted.isOverridingAboveHardware == true)
        #expect(boosted.budget == HardwareMemoryBudget.defaultBudget(for: .abundant48GBPlus))

        // Clearing override restores detected tier.
        let restored = await gov16.setManualOverride(nil)
        #expect(restored.effectiveTier == .compact16GB)
        #expect(restored.isOverridingAboveHardware == false)
    }

    @Test("HardwareMemoryGovernor invokes all reclaim handlers under pressure even when one handler throws")
    func memoryPressureReclaimFaultIsolation() async {
        let governor = HardwareMemoryGovernor(probe: MockHardwareMemoryProbe(physicalGiB: 16, metalWorkingSetGiB: 10))
        let calledReasons = OSAllocatedUnfairLock(initialState: [String: [String]]())

        await governor.registerReclaimHandler(id: "a-mlx-audio") { reason in
            calledReasons.withLock { $0["a-mlx-audio", default: []].append(reason) }
        }
        await governor.registerReclaimHandler(id: "b-failing-engine") { _ in
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.test.reclaim",
                diagnosticDetail: "Simulated handler failure."
            )
        }
        await governor.registerReclaimHandler(id: "c-mlx-lm") { reason in
            calledReasons.withLock { $0["c-mlx-lm", default: []].append(reason) }
        }

        let report = await governor.handlePressureEvent(.critical)
        #expect(report?.reason == "memory_pressure_critical")
        #expect(report?.succeededHandlerIDs == ["a-mlx-audio", "c-mlx-lm"])
        #expect(report?.failedHandlerIDs == ["b-failing-engine"])
        #expect(await governor.snapshot().pressureLevel == .critical)

        let manualReport = await governor.reclaimAllModels(reason: "user_manual_clear")
        #expect(manualReport.succeededHandlerIDs == ["a-mlx-audio", "c-mlx-lm"])
        #expect(manualReport.failedHandlerIDs == ["b-failing-engine"])

        let recorded = calledReasons.withLock { $0 }
        #expect(recorded["a-mlx-audio"] == ["memory_pressure_critical", "user_manual_clear"])
        #expect(recorded["c-mlx-lm"] == ["memory_pressure_critical", "user_manual_clear"])
    }

    @Test("HardwareMemoryGovernor enforces 16GB mutual exclusion, 48GB 2-way concurrency, and instant waiter cancellation")
    func heavyComputeSlotSchedulingAndCancellation() async throws {
        // 1. 16GB tier: strictly <= 1 concurrent heavy task.
        let gov16 = HardwareMemoryGovernor(probe: MockHardwareMemoryProbe(physicalGiB: 16, metalWorkingSetGiB: 10))
        let concurrencyTracker = OSAllocatedUnfairLock(initialState: (active: 0, maxObserved: 0))
        let job1Entered = AsyncGate()
        let job1Release = AsyncGate()
        let job2Queued = AsyncGate()

        let task1 = Task {
            try await gov16.withHeavyComputeSlot(taskID: "job-1") {
                concurrencyTracker.withLock { state in
                    state.active += 1
                    state.maxObserved = max(state.maxObserved, state.active)
                }
                await job1Entered.open()
                await job1Release.wait()
                concurrencyTracker.withLock { $0.active -= 1 }
                return "job-1-done"
            }
        }

        await job1Entered.wait()

        let task2 = Task {
            try await gov16.withHeavyComputeSlot(
                taskID: "job-2",
                onQueued: { Task { await job2Queued.open() } }
            ) {
                concurrencyTracker.withLock { state in
                    state.active += 1
                    state.maxObserved = max(state.maxObserved, state.active)
                }
                concurrencyTracker.withLock { $0.active -= 1 }
                return "job-2-done"
            }
        }

        await job2Queued.wait()
        #expect(await gov16.activeHeavyTaskCount() == 1)
        #expect(await gov16.waitingHeavyTaskCount() == 1)

        await job1Release.open()
        let r1 = try await task1.value
        let r2 = try await task2.value
        #expect(r1 == "job-1-done")
        #expect(r2 == "job-2-done")
        #expect(concurrencyTracker.withLock { $0.maxObserved } == 1)

        // 2. 48GB+ tier: allows 2 concurrent tasks; 3rd task queues and unblocks immediately on cancel.
        let gov64 = HardwareMemoryGovernor(probe: MockHardwareMemoryProbe(physicalGiB: 64, metalWorkingSetGiB: 48))
        let gAEntered = AsyncGate()
        let gBEntered = AsyncGate()
        let gReleaseBoth = AsyncGate()
        let gCQueued = AsyncGate()

        let tA = Task {
            try await gov64.withHeavyComputeSlot(taskID: "A") {
                await gAEntered.open()
                await gReleaseBoth.wait()
            }
        }
        let tB = Task {
            try await gov64.withHeavyComputeSlot(taskID: "B") {
                await gBEntered.open()
                await gReleaseBoth.wait()
            }
        }

        // Both A and B must enter concurrently without blocking each other.
        await gAEntered.wait()
        await gBEntered.wait()
        #expect(await gov64.activeHeavyTaskCount() == 2)

        let tC = Task {
            try await gov64.withHeavyComputeSlot(
                taskID: "C",
                onQueued: { Task { await gCQueued.open() } }
            ) {
                "should-not-run"
            }
        }

        await gCQueued.wait()
        #expect(await gov64.waitingHeavyTaskCount() == 1)

        // Cancelling queued task C must immediately unblock it with CancellationError.
        tC.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await tC.value
        }
        #expect(await gov64.waitingHeavyTaskCount() == 0)

        await gReleaseBoth.open()
        try await tA.value
        try await tB.value
        #expect(await gov64.activeHeavyTaskCount() == 0)
    }

    // MARK: - PowerKeepaliveController

    @Test("PowerKeepaliveController manages desktop/AC assertions, low-battery deferral, voice exemption, and releaseAll")
    func powerKeepaliveStateTransitions() async throws {
        // Desktop Mac (AC power, no battery).
        let backend = MockSleepAssertionBackend(
            powerSource: PowerSourceSnapshot(isOnACPower: true, batteryPercentage: nil)
        )
        let observedStates = OSAllocatedUnfairLock(initialState: [KeepaliveState]())
        let controller = PowerKeepaliveController(
            backend: backend,
            lowBatteryThreshold: 20,
            onStateChange: { snap in
                observedStates.withLock { $0.append(snap.state) }
            }
        )

        // Nested begin() reuses a single OS assertion without leaking duplicates.
        let s1 = try await controller.begin(reason: .unattendedDaemon)
        let s2 = try await controller.begin(reason: .heavyMultimodalTask)
        #expect(s1.state == .active)
        #expect(s2.state == .active)
        #expect(s2.isHoldingAssertion == true)
        #expect(s2.isAppNapDisabled == true)
        #expect(backend.snapshotState().createCount == 1)
        #expect(backend.snapshotState().activeIDs.count == 1)

        // Unplug & drop battery to 15% with only unattendedDaemon/heavyTask -> must defer and release assertion.
        let lowBattery = PowerSourceSnapshot(isOnACPower: false, batteryPercentage: 15)
        backend.setPowerSource(lowBattery)
        let s3 = try await controller.refreshPowerState()
        #expect(s3.state == .deferredLowBattery)
        #expect(s3.isHoldingAssertion == false)
        #expect(s3.isAppNapDisabled == false)
        #expect(backend.snapshotState().activeIDs.isEmpty)

        // Starting an active voice call during low battery MUST re-acquire assertion so the call never drops.
        let s4 = try await controller.begin(reason: .activeVoiceCall)
        #expect(s4.state == .active)
        #expect(s4.isHoldingAssertion == true)
        #expect(s4.isAppNapDisabled == true)
        #expect(backend.snapshotState().activeIDs.count == 1)

        // Ending voice call while still on 15% battery returns to .deferredLowBattery.
        let s5 = try await controller.end(reason: .activeVoiceCall)
        #expect(s5.state == .deferredLowBattery)
        #expect(s5.isHoldingAssertion == false)
        #expect(s5.isAppNapDisabled == false)

        // Plugging AC back in automatically restores assertion.
        backend.setPowerSource(PowerSourceSnapshot(isOnACPower: true, batteryPercentage: 16))
        let s6 = try await controller.refreshPowerState()
        #expect(s6.state == .active)
        #expect(s6.isHoldingAssertion == true)
        #expect(s6.isAppNapDisabled == true)

        // releaseAll() is idempotent and leaves zero leaked assertions.
        let s7 = try await controller.releaseAll()
        let s8 = try await controller.releaseAll()
        #expect(s7.state == .inactive)
        #expect(s8.state == .inactive)
        #expect(s8.isAppNapDisabled == false)
        #expect(backend.snapshotState().activeIDs.isEmpty)
        #expect(observedStates.withLock { $0.contains(.deferredLowBattery) } == true)
    }

    @Test("IOKitSleepAssertionBackend smoke test creates and immediately releases a real macOS IOPMAssertion")
    func realIOKitAssertionSmokeTest() throws {
        let backend = IOKitSleepAssertionBackend()
        let power = backend.currentPowerSource()
        if let pct = power.batteryPercentage {
            #expect(pct >= 0 && pct <= 100)
        }

        let assertionID = try backend.createPreventIdleSleepAssertion(name: "Kith-server Step 9 IOKit Smoke Test")
        try backend.releaseAssertion(id: assertionID)
    }

    @Test("HardwareMemoryGovernor enforces 16GB mutual exclusion when concurrent tasks share identical taskID")
    func duplicateTaskIDStillStrictlyMutuallyExclusiveOn16GB() async throws {
        let gov16 = HardwareMemoryGovernor(probe: MockHardwareMemoryProbe(physicalGiB: 16, metalWorkingSetGiB: 10))
        let tracker = OSAllocatedUnfairLock(initialState: (active: 0, maxObserved: 0))
        let firstEntered = AsyncGate()
        let firstRelease = AsyncGate()
        let secondQueued = AsyncGate()

        let t1 = Task {
            try await gov16.withHeavyComputeSlot(taskID: "same-task-id") {
                tracker.withLock {
                    $0.active += 1
                    $0.maxObserved = max($0.maxObserved, $0.active)
                }
                await firstEntered.open()
                await firstRelease.wait()
                tracker.withLock { $0.active -= 1 }
            }
        }
        await firstEntered.wait()

        let t2 = Task {
            try await gov16.withHeavyComputeSlot(
                taskID: "same-task-id",
                onQueued: { Task { await secondQueued.open() } }
            ) {
                tracker.withLock {
                    $0.active += 1
                    $0.maxObserved = max($0.maxObserved, $0.active)
                }
                tracker.withLock { $0.active -= 1 }
            }
        }

        await secondQueued.wait()
        #expect(await gov16.activeHeavyTaskCount() == 1)
        #expect(await gov16.waitingHeavyTaskCount() == 1)

        await firstRelease.open()
        try await t1.value
        try await t2.value
        #expect(tracker.withLock { $0.maxObserved } == 1)
        #expect(await gov16.activeHeavyTaskCount() == 0)
    }
}
