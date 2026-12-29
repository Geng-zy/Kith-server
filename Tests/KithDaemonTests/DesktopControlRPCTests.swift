// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore
@testable import KithDaemon
import Testing

private struct FixedMemoryProbe: HardwareMemoryProbe, Sendable {
    let bytes: UInt64

    func sample() -> HardwareMemoryProbeResult {
        HardwareMemoryProbeResult(
            physicalMemoryBytes: bytes,
            recommendedMaxWorkingSetBytes: bytes / 2,
        )
    }
}

private struct NoopSleepBackend: SleepAssertionBackend, Sendable {
    func createPreventIdleSleepAssertion(name: String) throws -> UInt32 {
        1
    }

    func releaseAssertion(id: UInt32) throws {}

    func currentPowerSource() -> PowerSourceSnapshot {
        PowerSourceSnapshot(isOnACPower: true, batteryPercentage: 100)
    }
}

@Suite("Phase 6 Step 31a — KithDaemonRuntime Active Leases & Hot Config RPC Tests")
struct DesktopControlRPCTests {
    @Test
    func `KithDaemonRuntime serves getActiveLeases and zero-restart applyRuntimeConfig with revision guard`(
    ) async throws {
        let shortID = String(UUID().uuidString.prefix(8))
        let rootDir = URL(fileURLWithPath: "/tmp/kith-rpc-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: rootDir)
            } catch {
                // Best-effort temp cleanup.
            }
        }

        let paths = KithPaths(rootURL: rootDir)
        let startedAt = Date(timeIntervalSince1970: 1_767_000_000)
        let expectedLeases = ActiveLeaseSummary(
            items: [
                ActiveLeaseItem(
                    id: "voice-1",
                    kind: .voiceCall,
                    titleKey: "lease.voice_call",
                    detail: "Voice call with companion",
                    startedAt: startedAt,
                    isInterruptible: true,
                ),
                ActiveLeaseItem(
                    id: "media-1",
                    kind: .mediaSubprocess,
                    titleKey: "lease.media_subprocess",
                    detail: "Transcoding voice clip",
                    startedAt: startedAt,
                    isInterruptible: false,
                ),
            ],
            capturedAt: startedAt,
        )

        let config = KithDaemonConfiguration(
            paths: paths,
            socketURL: rootDir.appendingPathComponent("d.sock"),
            pidFileURL: rootDir.appendingPathComponent("d.pid"),
            enableUnattendedKeepalive: false,
        )
        let runtime = KithDaemonRuntime(
            configuration: config,
            memoryProbe: FixedMemoryProbe(bytes: 32 * 1024 * 1024 * 1024),
            sleepBackend: NoopSleepBackend(),
            emitToOSLog: false,
            activeLeasesProvider: { expectedLeases },
        )

        try await runtime.start()
        let client = LocalUDSClient(socketURL: config.socketURL)
        try client.connect()

        // 1. Query active leases over real local UDS
        let leaseResponse = try await client.send(DaemonRequest(id: "r1", payload: .getActiveLeases))
        guard case let .ok(.activeLeases(actualLeases)) = leaseResponse.result else {
            Issue.record("Expected .ok(.activeLeases), got \(leaseResponse.result)")
            await client.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }
        #expect(actualLeases == expectedLeases)
        #expect(actualLeases.totalCount == 2)
        #expect(actualLeases.nonInterruptibleCount == 1)

        // 2. Apply zero-restart runtime config patch at expectedRevision == 0
        let validPatch = RuntimeConfigPatch(
            expectedRevision: 0,
            quietHoursEnabled: true,
            providerCredentialPatch: ProviderCredentialPatch(
                providerID: "primary-llm",
                endpointURL: "https://api.example.test/v1",
                endpointDidChange: true,
                secretPatch: .clear,
            ),
            memoryTierOverride: .compact16GB,
        )
        let applyResponse = try await client.send(
            DaemonRequest(id: "r2", payload: .applyRuntimeConfig(validPatch)),
        )
        guard case let .ok(.runtimeConfigApplied(snapshot)) = applyResponse.result else {
            Issue.record("Expected .ok(.runtimeConfigApplied), got \(applyResponse.result)")
            await client.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }
        #expect(snapshot.revision == 1)
        #expect(!snapshot.requiredRestart)
        #expect(snapshot.changedFields.contains("memoryTierOverride"))
        #expect(snapshot.changedFields.contains("providerCredentialPatch"))
        #expect(snapshot.changedFields.contains("quietHoursEnabled"))

        // Verify hot-applied memoryTierOverride is live without restarting daemon
        let hwResponse = try await client.send(DaemonRequest(id: "r3", payload: .hardwareSnapshot))
        guard case let .ok(.hardwareSnapshot(hw)) = hwResponse.result else {
            Issue.record("Expected .ok(.hardwareSnapshot), got \(hwResponse.result)")
            await client.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }
        #expect(hw.effectiveTier == .compact16GB)
        #expect(hw.manualOverride == .compact16GB)

        // 3. Stale expectedRevision == 0 must be rejected with invalidContractFormat
        let staleResponse = try await client.send(
            DaemonRequest(id: "r4", payload: .applyRuntimeConfig(RuntimeConfigPatch(expectedRevision: 0))),
        )
        guard case let .error(staleError) = staleResponse.result else {
            Issue.record("Expected .error(.invalidContractFormat) for stale revision")
            await client.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }
        #expect(staleError.code == .invalidContractFormat)

        // 4. Endpoint change with .unchanged secret must be rejected
        let unsafePatch = RuntimeConfigPatch(
            expectedRevision: 1,
            providerCredentialPatch: ProviderCredentialPatch(
                providerID: "primary-llm",
                endpointURL: "https://other.example.test/v1",
                endpointDidChange: true,
                secretPatch: .unchanged,
            ),
        )
        let unsafeResponse = try await client.send(
            DaemonRequest(id: "r5", payload: .applyRuntimeConfig(unsafePatch)),
        )
        guard case let .error(unsafeError) = unsafeResponse.result else {
            Issue.record("Expected .error(.invalidContractFormat) for unsafe endpoint switch")
            await client.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }
        #expect(unsafeError.code == .invalidContractFormat)

        await client.disconnect()
        await runtime.stop(reason: "test_done")
    }

    @Test
    func `KithDaemonRuntime rejects concurrent same-revision applyRuntimeConfig during async suspension`() async throws {
        let shortID = String(UUID().uuidString.prefix(8))
        let rootDir = URL(fileURLWithPath: "/tmp/kith-reent-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: rootDir)
            } catch {
                // Best-effort temp cleanup.
            }
        }

        let gate = HotConfigReentrancyGate()
        let config = KithDaemonConfiguration(
            paths: KithPaths(rootURL: rootDir),
            socketURL: rootDir.appendingPathComponent("d.sock"),
            pidFileURL: rootDir.appendingPathComponent("d.pid"),
            enableUnattendedKeepalive: false,
        )
        let runtime = KithDaemonRuntime(
            configuration: config,
            memoryProbe: FixedMemoryProbe(bytes: 32 * 1024 * 1024 * 1024),
            sleepBackend: NoopSleepBackend(),
            emitToOSLog: false,
            onRuntimeConfigApplied: { _, _ in
                await gate.enterAndWaitForRelease()
            },
        )

        try await runtime.start()
        let clientA = LocalUDSClient(socketURL: config.socketURL)
        let clientB = LocalUDSClient(socketURL: config.socketURL)
        try clientA.connect()
        try clientB.connect()

        let patchA = RuntimeConfigPatch(expectedRevision: 0, quietHoursEnabled: true)
        let patchB = RuntimeConfigPatch(expectedRevision: 0, quietHoursEnabled: false)

        async let firstCall = clientA.send(DaemonRequest(id: "reent-1", payload: .applyRuntimeConfig(patchA)))
        await gate.waitUntilFirstEntered()

        // While firstCall is suspended inside onRuntimeConfigApplied, fire second concurrent request
        let secondResp = try await clientB.send(DaemonRequest(id: "reent-2", payload: .applyRuntimeConfig(patchB)))
        guard case let .error(conflictError) = secondResp.result else {
            Issue.record("Expected revision_conflict error for concurrent applyRuntimeConfig, got \(secondResp.result)")
            await gate.releaseFirst()
            _ = try await firstCall
            await clientA.disconnect()
            await clientB.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }
        #expect(conflictError.code == .invalidContractFormat)
        #expect(conflictError.userFacingSummaryKey == "error.config.revision_conflict")

        await gate.releaseFirst()
        let firstResp = try await firstCall
        guard case let .ok(.runtimeConfigApplied(snapshot)) = firstResp.result else {
            Issue.record("Expected first applyRuntimeConfig to succeed, got \(firstResp.result)")
            await clientA.disconnect()
            await clientB.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }
        #expect(snapshot.revision == 1)
        #expect(await gate.invocationCount() == 1)

        await clientA.disconnect()
        await clientB.disconnect()
        await runtime.stop(reason: "test_done")
    }

    @Test
    func `Onboarding Step 1 three-state secret patch applies live over local UDS with zero restart`() async throws {
        let shortID = String(UUID().uuidString.prefix(8))
        let rootDir = URL(fileURLWithPath: "/tmp/kith-onb-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: rootDir) } catch { /* best-effort cleanup */ }
        }

        let config = KithDaemonConfiguration(
            paths: KithPaths(rootURL: rootDir),
            socketURL: rootDir.appendingPathComponent("d.sock"),
            pidFileURL: rootDir.appendingPathComponent("d.pid"),
            enableUnattendedKeepalive: false,
        )
        let runtime = KithDaemonRuntime(
            configuration: config,
            memoryProbe: FixedMemoryProbe(bytes: 32 * 1024 * 1024 * 1024),
            sleepBackend: NoopSleepBackend(),
            emitToOSLog: false,
        )
        try await runtime.start()

        let client = LocalUDSClient(socketURL: config.socketURL)
        try client.connect()

        let syntheticKey = ["onb", "key", "demo", "7744"].joined(separator: "_")
        let patch = RuntimeConfigPatch(
            expectedRevision: 0,
            providerCredentialPatch: ProviderCredentialPatch(
                providerID: "deepseek",
                endpointURL: "https://api.deepseek.example/v1",
                endpointDidChange: true,
                secretPatch: .replace(syntheticKey),
            ),
        )
        let response = try await client.send(DaemonRequest(id: "onb-1", payload: .applyRuntimeConfig(patch)))
        guard case let .ok(.runtimeConfigApplied(snapshot)) = response.result else {
            Issue.record("Expected runtimeConfigApplied for onboarding patch, got \(response.result)")
            await client.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }
        #expect(snapshot.revision == 1)
        #expect(!snapshot.requiredRestart)
        #expect(snapshot.changedFields == ["providerCredentialPatch"])

        // Confirm daemon stayed alive without restart on same socket
        let ping = try await client.send(DaemonRequest(id: "onb-ping", payload: .ping))
        guard case .ok(.pong) = ping.result else {
            Issue.record("Expected pong confirming zero-restart daemon uptime")
            await client.disconnect()
            await runtime.stop(reason: "test_failed")
            return
        }

        await client.disconnect()
        await runtime.stop(reason: "test_done")
    }
}

private actor HotConfigReentrancyGate {
    private var invocations = 0
    private var entered = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var released = false

    func enterAndWaitForRelease() async {
        invocations += 1
        entered = true
        if let waiter = enteredWaiter {
            enteredWaiter = nil
            waiter.resume()
        }
        if !released {
            await withCheckedContinuation { continuation in
                if released {
                    continuation.resume()
                } else {
                    releaseWaiter = continuation
                }
            }
        }
    }

    func waitUntilFirstEntered() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            if entered {
                continuation.resume()
            } else {
                enteredWaiter = continuation
            }
        }
    }

    func releaseFirst() {
        released = true
        if let waiter = releaseWaiter {
            releaseWaiter = nil
            waiter.resume()
        }
    }

    func invocationCount() -> Int {
        invocations
    }
}
