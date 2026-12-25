// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import KithCore
import KithDaemon
import os
import Testing

private final class BundleLocatorAnchor {}

private struct StaticMemoryProbe: HardwareMemoryProbe, Sendable {
    let physicalGiB: UInt64

    func sample() -> HardwareMemoryProbeResult {
        HardwareMemoryProbeResult(
            physicalMemoryBytes: physicalGiB * 1024 * 1024 * 1024,
            recommendedMaxWorkingSetBytes: (physicalGiB / 2) * 1024 * 1024 * 1024
        )
    }
}

private final class NoOpSleepBackend: SleepAssertionBackend, Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: (active: Set<UInt32>(), nextID: UInt32(1)))

    func createPreventIdleSleepAssertion(name: String) throws -> UInt32 {
        lock.withLock { state in
            let id = state.nextID
            state.nextID += 1
            state.active.insert(id)
            return id
        }
    }

    func releaseAssertion(id: UInt32) throws {
        lock.withLock { _ = $0.active.remove(id) }
    }

    func currentPowerSource() -> PowerSourceSnapshot {
        PowerSourceSnapshot(isOnACPower: true, batteryPercentage: nil)
    }

    func activeCount() -> Int {
        lock.withLock { $0.active.count }
    }
}

@Suite("KithDaemon Runtime & Supervisor Integration")
struct KithDaemonIntegrationTests {
    private func makeShortDaemonDir() throws -> URL {
        let shortHex = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        let dir = URL(fileURLWithPath: "/tmp/kith-d-\(shortHex)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Issue.record("Failed to clean up temporary daemon directory: \(error)")
            }
        }
    }

    private func locateCompiledDaemonBinary() throws -> URL {
        let testBundleURL = Bundle(for: BundleLocatorAnchor.self).bundleURL
        let productsDir = testBundleURL.deletingLastPathComponent()
        let directCandidate = productsDir.appendingPathComponent("KithDaemon", isDirectory: false)
        if FileManager.default.isExecutableFile(atPath: directCandidate.path) {
            return directCandidate
        }
        throw KithDomainError(
            code: .daemonUnavailable,
            userFacingSummaryKey: "error.test.daemon_binary_missing",
            diagnosticDetail: "Compiled KithDaemon executable not found at \(directCandidate.path)."
        )
    }

    // MARK: - 1. End-to-End UDS Control-Plane RPC Loop

    @Test("KithDaemonRuntime serves ping, status, hardwareSnapshot, reclaimModels, and graceful shutdown over local UDS")
    func endToEndUDSControlPlaneRPC() async throws {
        let dir = try makeShortDaemonDir()
        defer { cleanup(dir) }

        let rootDir = dir.appendingPathComponent("r", isDirectory: true)
        let sockURL = dir.appendingPathComponent("kithd.sock")
        let pidURL = dir.appendingPathComponent("kithd.pid")
        let paths = KithPaths(rootURL: rootDir)

        let sleepBackend = NoOpSleepBackend()
        let config = KithDaemonConfiguration(
            paths: paths,
            socketURL: sockURL,
            pidFileURL: pidURL
        )
        let runtime = KithDaemonRuntime(
            configuration: config,
            memoryProbe: StaticMemoryProbe(physicalGiB: 32),
            sleepBackend: sleepBackend,
            emitToOSLog: false
        )

        let reclaimedFlag = OSAllocatedUnfairLock(initialState: false)
        await runtime.memoryGovernor.registerReclaimHandler(id: "test-engine") { _ in
            reclaimedFlag.withLock { $0 = true }
        }

        try await runtime.start()
        #expect(sleepBackend.activeCount() == 1)

        let client = LocalUDSClient(socketURL: sockURL)
        try client.connect()

        // 1. ping
        let pingResp = try await client.send(DaemonRequest(id: "req-ping", payload: .ping))
        guard case .ok(.pong(_, let pongPID)) = pingResp.result else {
            Issue.record("Unexpected ping response: \(pingResp)")
            return
        }
        #expect(pongPID == Darwin.getpid())
        #expect(pingResp.protocolVersion == .current)

        // 2. status
        let statusResp = try await client.send(DaemonRequest(id: "req-status", payload: .getStatus))
        guard case .ok(.status(let statusSnap)) = statusResp.result else {
            Issue.record("Unexpected status response: \(statusResp)")
            return
        }
        #expect(statusSnap.pid == Darwin.getpid())
        #expect(statusSnap.memoryTier == .balanced24To36GB)
        #expect(statusSnap.volumeStatus == .internalStorage)
        #expect(statusSnap.keepaliveState == KeepaliveState.active.rawValue)

        // 3. hardwareSnapshot
        let hwResp = try await client.send(DaemonRequest(id: "req-hw", payload: .hardwareSnapshot))
        guard case .ok(.hardwareSnapshot(let hwSnap)) = hwResp.result else {
            Issue.record("Unexpected hardwareSnapshot response: \(hwResp)")
            return
        }
        #expect(hwSnap.detectedTier == .balanced24To36GB)
        #expect(hwSnap.effectiveTier == .balanced24To36GB)
        #expect(hwSnap.isOverridingAboveHardware == false)

        // 4. reclaimModels
        let reclaimResp = try await client.send(
            DaemonRequest(id: "req-reclaim", payload: .reclaimModels(reason: "rpc_test"))
        )
        guard case .ok(.reclaimResult(let reclaimPayload)) = reclaimResp.result else {
            Issue.record("Unexpected reclaimModels response: \(reclaimResp)")
            return
        }
        #expect(reclaimPayload.reason == "rpc_test")
        #expect(reclaimPayload.succeededHandlerIDs == ["test-engine"])
        #expect(reclaimedFlag.withLock { $0 } == true)

        // 5. shutdown -> returns ok, then triggers deterministic stop() and removes .sock
        let shutdownResp = try await client.send(DaemonRequest(id: "req-stop", payload: .shutdown))
        #expect(shutdownResp.result == .ok(.acknowledged))

        await runtime.waitUntilStopped()
        await client.disconnect()

        #expect(FileManager.default.fileExists(atPath: sockURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: pidURL.path) == false)
        #expect(sleepBackend.activeCount() == 0)
    }

    // MARK: - 2. Real KithDaemon Binary Launch + kill -9 Auto-Recovery

    @Test("DaemonSupervisor launches real KithDaemon binary, auto-recovers from SIGKILL (kill -9), and cleans up on stop")
    func realDaemonBinaryKill9AutoRecovery() async throws {
        let dir = try makeShortDaemonDir()
        defer { cleanup(dir) }

        let daemonBinary = try locateCompiledDaemonBinary()
        let rootDir = dir.appendingPathComponent("r", isDirectory: true)
        let sockURL = dir.appendingPathComponent("kithd.sock")
        let pidURL = dir.appendingPathComponent("kithd.pid")
        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()

        let env = try SubprocessEnvironment(paths: paths)
        let supervisor = DaemonSupervisor(
            executableURL: daemonBinary,
            arguments: ["--root", rootDir.path, "--socket", sockURL.path, "--pid", pidURL.path],
            environment: env,
            policy: DaemonSupervisorPolicy(
                maxRapidCrashes: 3,
                rapidCrashWindowSeconds: 10,
                backoffIntervalsNanoseconds: [0]
            ),
            readinessMarker: KithDaemonEntry.readinessMarker
        )

        var stateIterator = supervisor.states.makeAsyncIterator()
        try await supervisor.start()

        // Deterministically wait for initial `.running(pid: pid1)` after readiness marker.
        var pid1: Int32 = 0
        while let state = await stateIterator.next() {
            if case .running(let pid) = state {
                pid1 = pid
                break
            }
        }
        #expect(pid1 > 0)

        // Connect over real local UDS and confirm ping returns pid1.
        let client1 = LocalUDSClient(socketURL: sockURL)
        try client1.connect()
        let ping1 = try await client1.send(DaemonRequest(id: "live-ping-1", payload: .ping))
        guard case .ok(.pong(_, let reportedPID1)) = ping1.result else {
            Issue.record("Unexpected ping1 response from real KithDaemon: \(ping1)")
            await supervisor.stop()
            return
        }
        #expect(reportedPID1 == pid1)
        await client1.disconnect()

        // Simulate abrupt daemon crash via real SIGKILL (kill -9).
        #expect(Darwin.kill(pid1, SIGKILL) == 0)

        // Deterministically observe restart and new `.running(pid: pid2)`.
        var sawRestarting = false
        var pid2: Int32 = 0
        while let state = await stateIterator.next() {
            switch state {
            case .restarting(let attempt):
                #expect(attempt == 1)
                sawRestarting = true
            case .running(let pid) where pid != pid1:
                pid2 = pid
                break
            default:
                continue
            }
            if pid2 > 0 { break }
        }
        #expect(sawRestarting == true)
        #expect(pid2 > 0)
        #expect(pid2 != pid1)

        // Reconnect over real local UDS and confirm ping returns recovered pid2.
        let client2 = LocalUDSClient(socketURL: sockURL)
        try client2.connect()
        let ping2 = try await client2.send(DaemonRequest(id: "live-ping-2", payload: .ping))
        guard case .ok(.pong(_, let reportedPID2)) = ping2.result else {
            Issue.record("Unexpected ping2 response from recovered KithDaemon: \(ping2)")
            await supervisor.stop()
            return
        }
        #expect(reportedPID2 == pid2)
        await client2.disconnect()

        // Gracefully stop supervisor and confirm pid2 exited (ESRCH) with .sock cleaned up.
        await supervisor.stop()
        #expect(await supervisor.state() == .stopped)

        let probeRC = Darwin.kill(pid2, 0)
        let probeErrno = errno
        #expect(probeRC != 0)
        #expect(probeErrno == ESRCH)
        #expect(FileManager.default.fileExists(atPath: sockURL.path) == false)
    }

    // MARK: - 3. Rapid Crash Circuit Breaker -> diagnosticSafeMode

    @Test("DaemonSupervisor enters diagnosticSafeMode after 3 rapid crashes within 10 seconds and halts restarts")
    func rapidCrashLoopCircuitBreaker() async throws {
        let dir = try makeShortDaemonDir()
        defer { cleanup(dir) }

        let paths = KithPaths(rootURL: dir.appendingPathComponent("r", isDirectory: true))
        try paths.ensureCoreDirectories()
        let env = try SubprocessEnvironment(paths: paths)

        let supervisor = DaemonSupervisor(
            executableURL: URL(fileURLWithPath: "/usr/bin/false"),
            arguments: [],
            environment: env,
            policy: DaemonSupervisorPolicy(
                maxRapidCrashes: 3,
                rapidCrashWindowSeconds: 10,
                backoffIntervalsNanoseconds: [0]
            ),
            readinessMarker: nil
        )

        var stateIterator = supervisor.states.makeAsyncIterator()
        try await supervisor.start()

        var enteredSafeMode = false
        var observedCrashCount = 0
        while let state = await stateIterator.next() {
            if case .diagnosticSafeMode(let recentCrashCount) = state {
                enteredSafeMode = true
                observedCrashCount = recentCrashCount
                break
            }
        }

        #expect(enteredSafeMode == true)
        #expect(observedCrashCount == 3)
        #expect(await supervisor.state() == .diagnosticSafeMode(recentCrashCount: 3))

        await supervisor.stop()
    }

    @Test("DaemonSupervisor resets restartAttempt to 0 after running cleanly beyond rapidCrashWindowSeconds")
    func restartAttemptResetsAfterHealthyWindow() async throws {
        let dir = try makeShortDaemonDir()
        defer { cleanup(dir) }

        let daemonBinary = try locateCompiledDaemonBinary()
        let rootDir = dir.appendingPathComponent("r", isDirectory: true)
        let sockURL = dir.appendingPathComponent("kithd.sock")
        let pidURL = dir.appendingPathComponent("kithd.pid")
        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()

        let baseDate = Date(timeIntervalSince1970: 1_798_000_000)
        let mockClock = OSAllocatedUnfairLock(initialState: baseDate)
        let env = try SubprocessEnvironment(paths: paths)
        let supervisor = DaemonSupervisor(
            executableURL: daemonBinary,
            arguments: ["--root", rootDir.path, "--socket", sockURL.path, "--pid", pidURL.path],
            environment: env,
            policy: DaemonSupervisorPolicy(
                maxRapidCrashes: 3,
                rapidCrashWindowSeconds: 10,
                backoffIntervalsNanoseconds: [0]
            ),
            readinessMarker: KithDaemonEntry.readinessMarker,
            nowProvider: { mockClock.withLock { $0 } }
        )

        var iterator = supervisor.states.makeAsyncIterator()
        try await supervisor.start()

        func nextRunningPID() async -> Int32 {
            while let st = await iterator.next() {
                if case .running(let pid) = st { return pid }
            }
            return 0
        }

        func nextRestartAttempt() async -> Int? {
            while let st = await iterator.next() {
                if case .restarting(let attempt) = st { return attempt }
                if case .diagnosticSafeMode = st { return nil }
            }
            return nil
        }

        let pid1 = await nextRunningPID()
        #expect(pid1 > 0)
        #expect(Darwin.kill(pid1, SIGKILL) == 0)
        #expect(await nextRestartAttempt() == 1)

        let pid2 = await nextRunningPID()
        mockClock.withLock { $0 = baseDate.addingTimeInterval(2) }
        #expect(Darwin.kill(pid2, SIGKILL) == 0)
        #expect(await nextRestartAttempt() == 2)

        let pid3 = await nextRunningPID()
        // Advance simulated clock past rapidCrashWindowSeconds (10s) -> restartAttempt MUST reset to 0 (next = 1).
        mockClock.withLock { $0 = baseDate.addingTimeInterval(30) }
        #expect(Darwin.kill(pid3, SIGKILL) == 0)
        #expect(await nextRestartAttempt() == 1)

        let pid4 = await nextRunningPID()
        #expect(pid4 > 0)
        await supervisor.stop()
    }
}
