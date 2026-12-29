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
}
