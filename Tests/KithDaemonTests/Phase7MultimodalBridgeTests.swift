// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore
@testable import KithDaemon
import os
import Testing

@Suite("Phase 7 Step 39b — Top-Layer DaemonPhase7MultimodalBridge Integration Suite")
struct Phase7MultimodalBridgeTests {
    private struct FixedMemoryProbe: HardwareMemoryProbe {
        let gigabytes: UInt64

        func sample() -> HardwareMemoryProbeResult {
            HardwareMemoryProbeResult(physicalMemoryBytes: gigabytes * 1024 * 1024 * 1024)
        }
    }

    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step39b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch {
            Issue.record("Failed to clean up temporary directory: \(error)")
        }
    }

    // MARK: - 1. Three-Tier Hardware Memory Mutual Exclusion (<=16GB Reclaim vs 24-36GB Coexistence)

    @Test
    func `Compact 16GB tier reclaims MLX strictly before local heavy tasks, spares cloud tasks, and 32GB tier coexists`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }
        let ledger = try MultimodalConsentLedger(paths: paths)

        // 1a. <= 16GB tier: local mflux & singingCover MUST reclaim local MLX strictly BEFORE worker_start.
        let compactGov = HardwareMemoryGovernor(probe: FixedMemoryProbe(gigabytes: 16))
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let compactBridge = DaemonPhase7MultimodalBridge(
            memoryGovernor: compactGov,
            consentLedger: ledger,
            reclaimAllLocalMLXModels: {
                events.withLock { $0.append("reclaim_mlx") }
                return 2
            },
        )

        let mfluxReceipt = try await compactBridge.runHeavyTask(
            taskID: "job-mflux-16",
            kind: .localImageMflux,
            characterID: "char_kith",
            origin: .desktopUI,
            isSubVenvInstalled: true,
        ) {
            events.withLock { $0.append("worker_start") }
            return "ok-mflux"
        }
        #expect(mfluxReceipt.didReclaimLocalMLXModels == true)
        #expect(mfluxReceipt.reclaimedModelCount == 2)
        #expect(mfluxReceipt.payload == "ok-mflux")
        #expect(events.withLock { $0 } == ["reclaim_mlx", "worker_start"])

        // 1b. <= 16GB tier: pure cloud image MUST NOT evict local MLX models.
        let cloudReclaimCount = OSAllocatedUnfairLock(initialState: 0)
        let cloudBridge = DaemonPhase7MultimodalBridge(
            memoryGovernor: compactGov,
            consentLedger: ledger,
            reclaimAllLocalMLXModels: {
                cloudReclaimCount.withLock { $0 += 1 }
                return 1
            },
        )
        let cloudReceipt = try await cloudBridge.runHeavyTask(
            taskID: "job-cloud-16",
            kind: .cloudImage,
            characterID: "char_kith",
            origin: .desktopUI,
        ) {
            "ok-cloud"
        }
        #expect(cloudReceipt.didReclaimLocalMLXModels == false)
        #expect(cloudReclaimCount.withLock { $0 } == 0)

        // 1c. 24-36GB tier (32 GB) under normal pressure: local heavy task coexists with local MLX (zero reclaim).
        let balancedGov = HardwareMemoryGovernor(probe: FixedMemoryProbe(gigabytes: 32))
        let balancedReclaims = OSAllocatedUnfairLock(initialState: 0)
        let balancedBridge = DaemonPhase7MultimodalBridge(
            memoryGovernor: balancedGov,
            consentLedger: ledger,
            reclaimAllLocalMLXModels: {
                balancedReclaims.withLock { $0 += 1 }
                return 1
            },
        )
        let balancedReceipt = try await balancedBridge.runHeavyTask(
            taskID: "job-mflux-32",
            kind: .localImageMflux,
            characterID: "char_kith",
            origin: .desktopUI,
            isSubVenvInstalled: true,
        ) {
            "ok-coexist"
        }
        #expect(balancedReceipt.didReclaimLocalMLXModels == false)
        #expect(balancedReclaims.withLock { $0 } == 0)
    }

    // MARK: - 2. ActiveLeaseSummary Quit Protection & Instant cancelTask Propagation (Zero Polling)

    @Test
    func `In-flight multimodal job registers ActiveLeaseSummary and cancelTask immediately propagates cancellation and clears lease`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }
        let ledger = try MultimodalConsentLedger(paths: paths)
        let gov = HardwareMemoryGovernor(probe: FixedMemoryProbe(gigabytes: 32))
        let bridge = DaemonPhase7MultimodalBridge(memoryGovernor: gov, consentLedger: ledger)

        struct LatchState: Sendable {
            var started = false
            var workerCancelled = false
            var startCont: CheckedContinuation<Void, Never>?
            var holdCont: CheckedContinuation<Void, Error>?
        }
        let latch = OSAllocatedUnfairLock(initialState: LatchState())

        let runningTask = Task {
            try await bridge.runHeavyTask(
                taskID: "job-cancel-test",
                kind: .singingCover,
                characterID: "char_kith",
                origin: .desktopUI,
                isSubVenvInstalled: true,
            ) {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                        let ready = latch.withLock { state -> CheckedContinuation<Void, Never>? in
                            state.started = true
                            state.holdCont = cont
                            let c = state.startCont
                            state.startCont = nil
                            return c
                        }
                        ready?.resume()
                    }
                } onCancel: {
                    let pending = latch.withLock { state -> CheckedContinuation<Void, Error>? in
                        state.workerCancelled = true
                        let c = state.holdCont
                        state.holdCont = nil
                        return c
                    }
                    pending?.resume(throwing: CancellationError())
                }
                return "never"
            }
        }

        // Wait deterministically until worker is inside the active execution slot.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let already = latch.withLock { state -> Bool in
                if state.started { return true }
                state.startCont = cont
                return false
            }
            if already { cont.resume() }
        }

        #expect(await bridge.activeMultimodalLeaseCount() == 1)
        let summary = await bridge.mergedActiveLeaseSummary(base: .empty())
        #expect(summary.hasActiveLeases == true)
        #expect(summary.totalCount == 1)
        #expect(summary.items.first?.kind == .mediaSubprocess)

        // Cancel via bridge API -> immediate cancellation propagation & lease release.
        let didSignalCancel = await bridge.cancelTask(taskID: "job-cancel-test")
        #expect(didSignalCancel == true)

        var threwCancellation = false
        do {
            _ = try await runningTask.value
            Issue.record("Expected CancellationError after bridge.cancelTask")
        } catch is CancellationError {
            threwCancellation = true
        }
        #expect(threwCancellation == true)
        #expect(latch.withLock { $0.workerCancelled } == true)
        #expect(await bridge.activeMultimodalLeaseCount() == 0)
        #expect(await bridge.mergedActiveLeaseSummary(base: .empty()).hasActiveLeases == false)
    }

    // MARK: - 3. IM Zero-Silent Gate & ChannelCaps Delivery Capability Downgrade

    @Test
    func `IM silent trigger blocks before MLX reclaim or worker spawn and ChannelCaps downgrades unsupported or oversized media`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }
        let ledger = try MultimodalConsentLedger(paths: paths)
        let gov = HardwareMemoryGovernor(probe: FixedMemoryProbe(gigabytes: 16))

        let counters = OSAllocatedUnfairLock(initialState: (reclaims: 0, workers: 0))
        let bridge = DaemonPhase7MultimodalBridge(
            memoryGovernor: gov,
            consentLedger: ledger,
            reclaimAllLocalMLXModels: {
                counters.withLock { $0.reclaims += 1 }
                return 1
            },
        )

        do {
            _ = try await bridge.runHeavyTask(
                taskID: "job-im-blocked",
                kind: .localImageMflux,
                characterID: "char_kith",
                origin: .imGateway,
                isSubVenvInstalled: false,
            ) {
                counters.withLock { $0.workers += 1 }
                return "should-not-run"
            }
            Issue.record("Expected permissionDenied for uninstalled mflux triggered via IM")
        } catch let error as KithDomainError {
            #expect(error.code == .permissionDenied)
        }
        let finalCounters = counters.withLock { $0 }
        #expect(finalCounters.reclaims == 0)
        #expect(finalCounters.workers == 0)

        // ChannelCaps capability probing & graceful desktop notice downgrade
        let richCaps = ChannelCaps(
            supportsQuote: true, supportsRecall: true, supportsEdit: false,
            supportsTypingIndicator: true, supportsVoiceMessage: true, supportsImage: true,
            supportsVideo: true, supportsFile: true, supportsMergedForward: false,
            supportsPoke: false, supportsMention: true, maxTextUTF16Length: 4096,
        )
        let textOnlyCaps = ChannelCaps(
            supportsQuote: false, supportsRecall: false, supportsEdit: false,
            supportsTypingIndicator: false, supportsVoiceMessage: false, supportsImage: false,
            supportsVideo: false, supportsFile: false, supportsMergedForward: false,
            supportsPoke: false, supportsMention: false, maxTextUTF16Length: 2000,
        )

        #expect(
            DaemonPhase7MultimodalBridge.evaluateDeliveryCapability(
                mediaKind: .image, fileSizeBytes: 2_000_000, channelCaps: richCaps,
            ) == .deliverMedia,
        )
        #expect(
            DaemonPhase7MultimodalBridge.evaluateDeliveryCapability(
                mediaKind: .audio, fileSizeBytes: 4_000_000, channelCaps: richCaps,
            ) == .deliverMedia,
        )

        let noImagePlan = DaemonPhase7MultimodalBridge.evaluateDeliveryCapability(
            mediaKind: .image, fileSizeBytes: 1_000_000, channelCaps: textOnlyCaps,
        )
        if case .downgradeToDesktopNotice = noImagePlan {
            #expect(true)
        } else {
            Issue.record("Expected downgradeToDesktopNotice when channel lacks image capability")
        }

        let oversizedPlan = DaemonPhase7MultimodalBridge.evaluateDeliveryCapability(
            mediaKind: .image, fileSizeBytes: 30 * 1024 * 1024, channelCaps: richCaps,
        )
        if case .downgradeToDesktopNotice = oversizedPlan {
            #expect(true)
        } else {
            Issue.record("Expected downgradeToDesktopNotice when image exceeds channel byte ceiling")
        }
    }
}
