// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import os

/// Lifecycle state machine emitted by `DaemonSupervisor`.
public enum DaemonSupervisorState: Sendable, Equatable {
    case stopped
    case starting
    case running(pid: Int32)
    case restarting(attempt: Int)
    case diagnosticSafeMode(recentCrashCount: Int)
}

/// Crash-loop circuit breaker and exponential backoff policy for `DaemonSupervisor`.
public struct DaemonSupervisorPolicy: Sendable, Equatable {
    public let maxRapidCrashes: Int
    public let rapidCrashWindowSeconds: TimeInterval
    public let backoffIntervalsNanoseconds: [UInt64]
    public let stopGracePeriod: Duration

    public static let `default` = DaemonSupervisorPolicy(
        maxRapidCrashes: 3,
        rapidCrashWindowSeconds: 10,
        backoffIntervalsNanoseconds: [200_000_000, 500_000_000, 1_000_000_000],
        stopGracePeriod: .milliseconds(500),
    )

    public init(
        maxRapidCrashes: Int = 3,
        rapidCrashWindowSeconds: TimeInterval = 10,
        backoffIntervalsNanoseconds: [UInt64] = [200_000_000, 500_000_000, 1_000_000_000],
        stopGracePeriod: Duration = .milliseconds(500),
    ) {
        self.maxRapidCrashes = max(1, maxRapidCrashes)
        self.rapidCrashWindowSeconds = max(0.1, rapidCrashWindowSeconds)
        self.backoffIntervalsNanoseconds = backoffIntervalsNanoseconds
        self.stopGracePeriod = stopGracePeriod
    }

    func backoffNanoseconds(forAttempt attempt: Int) -> UInt64 {
        guard !backoffIntervalsNanoseconds.isEmpty else { return 0 }
        let idx = min(max(0, attempt - 1), backoffIntervalsNanoseconds.count - 1)
        return backoffIntervalsNanoseconds[idx]
    }
}

/// Supervises the standalone local-UDS `KithDaemon` executable via `posix_spawn` in its own process group.
/// Automatically recovers from unexpected crashes (e.g. `SIGKILL`) and trips `.diagnosticSafeMode`
/// when rapid crashes exceed `policy.maxRapidCrashes` within `policy.rapidCrashWindowSeconds`.
public actor DaemonSupervisor {
    public let executableURL: URL
    public let arguments: [String]
    public let environment: SubprocessEnvironment
    public let policy: DaemonSupervisorPolicy
    public let readinessMarker: String?
    public nonisolated let states: AsyncStream<DaemonSupervisorState>

    private let stateContinuation: AsyncStream<DaemonSupervisorState>.Continuation
    private let nowProvider: @Sendable () -> Date
    private let monitorQueue = DispatchQueue(
        label: "kith.supervisor.monitor",
        qos: .userInitiated,
        attributes: .concurrent,
    )

    private var currentState: DaemonSupervisorState = .stopped
    private var activeChildPID: pid_t?
    private var stopRequested = false
    private var restartAttempt = 0
    private var recentCrashTimestamps: [Date] = []
    private var pendingBackoffTask: Task<Void, Never>?
    private var childExitGroup: DispatchGroup?

    public init(
        executableURL: URL,
        arguments: [String] = [],
        environment: SubprocessEnvironment,
        policy: DaemonSupervisorPolicy = .default,
        readinessMarker: String? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.executableURL = executableURL.standardizedFileURL
        self.arguments = arguments
        self.environment = environment
        self.policy = policy
        self.readinessMarker = readinessMarker
        self.nowProvider = nowProvider
        let (stream, continuation) = AsyncStream.makeStream(of: DaemonSupervisorState.self)
        states = stream
        stateContinuation = continuation
    }

    deinit {
        stateContinuation.finish()
    }

    public func state() -> DaemonSupervisorState {
        currentState
    }

    /// Starts supervising the daemon process if not already running.
    public func start() throws {
        guard activeChildPID == nil else { return }
        stopRequested = false
        restartAttempt = 0
        recentCrashTimestamps.removeAll()
        try launchChild()
    }

    /// Gracefully stops the supervised daemon process group (`SIGTERM` -> grace -> `SIGKILL`),
    /// prevents auto-restart, and guarantees full child reaping before returning.
    public func stop() async {
        stopRequested = true
        pendingBackoffTask?.cancel()
        pendingBackoffTask = nil

        if let pid = activeChildPID {
            let grace = policy.stopGracePeriod
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                monitorQueue.async {
                    POSIXSpawnSupport.terminateGroupSynchronously(pgid: pid, gracePeriod: grace)
                    continuation.resume()
                }
            }
        }

        if let exitGroup = childExitGroup {
            await Self.waitForGroup(exitGroup)
            childExitGroup = nil
        }

        activeChildPID = nil
        transition(to: .stopped)
    }

    // MARK: - Spawn & Crash Recovery Loop

    private func launchChild() throws {
        guard !stopRequested else {
            transition(to: .stopped)
            return
        }

        try POSIXSpawnSupport.validateLaunchInputs(
            executableURL: executableURL,
            arguments: arguments,
            workingDirectory: nil,
        )

        transition(to: .starting)

        let spawned = try POSIXSpawnSupport.spawnInProcessGroup(
            executablePath: executableURL.path,
            arguments: arguments,
            environmentEntries: environment.formattedEntries(),
            workingDirectoryPath: nil,
        )

        let childPID = spawned.pid
        activeChildPID = childPID

        let group = DispatchGroup()
        childExitGroup = group

        let marker = readinessMarker
        if marker == nil {
            transition(to: .running(pid: childPID))
        }

        let readinessBox = OSAllocatedUnfairLock(initialState: (buffer: "", signaled: marker == nil))

        group.enter()
        monitorQueue.async { [weak self] in
            let weakSupervisor = self
            _ = POSIXSpawnSupport.drainPipe(
                fd: spawned.stdoutReadFD,
                maxBytes: 64 * 1024,
                onChunk: { chunk in
                    guard let marker else { return }
                    let piece = String(bytes: chunk, encoding: .utf8) ?? ""
                    let shouldSignal = readinessBox.withLock { state -> Bool in
                        guard !state.signaled else { return false }
                        state.buffer += piece
                        if state.buffer.contains(marker) {
                            state.signaled = true
                            return true
                        }
                        if state.buffer.count > 4096 {
                            state.buffer = String(state.buffer.suffix(1024))
                        }
                        return false
                    }
                    if shouldSignal, let supervisor = weakSupervisor {
                        Task {
                            await supervisor.markChildReady(pid: childPID)
                        }
                    }
                },
            )
            group.leave()
        }

        group.enter()
        monitorQueue.async {
            _ = POSIXSpawnSupport.drainPipe(
                fd: spawned.stderrReadFD,
                maxBytes: 64 * 1024,
                onChunk: nil,
            )
            group.leave()
        }

        group.enter()
        monitorQueue.async { [weak self] in
            let rawStatus = POSIXSpawnSupport.reapChild(pid: childPID)
            let (exitCode, signal) = POSIXSpawnSupport.decodeWaitStatus(rawStatus)
            group.leave()
            Task { [weak self] in
                await self?.handleChildExit(pid: childPID, exitCode: exitCode, signal: signal)
            }
        }
    }

    private func markChildReady(pid: pid_t) {
        guard !stopRequested, activeChildPID == pid else { return }
        transition(to: .running(pid: pid))
    }

    private func handleChildExit(pid: pid_t, exitCode: Int32, signal: Int32?) {
        guard activeChildPID == pid else { return }
        activeChildPID = nil

        if stopRequested {
            transition(to: .stopped)
            return
        }

        let now = nowProvider()
        let cutoff = now.addingTimeInterval(-policy.rapidCrashWindowSeconds)
        recentCrashTimestamps.removeAll { $0 < cutoff }
        if recentCrashTimestamps.isEmpty {
            restartAttempt = 0
        }
        recentCrashTimestamps.append(now)

        if recentCrashTimestamps.count >= policy.maxRapidCrashes {
            transition(to: .diagnosticSafeMode(recentCrashCount: recentCrashTimestamps.count))
            return
        }

        restartAttempt += 1
        transition(to: .restarting(attempt: restartAttempt))

        let backoffNs = policy.backoffNanoseconds(forAttempt: restartAttempt)
        if backoffNs == 0 {
            attemptRespawn()
            return
        }

        pendingBackoffTask?.cancel()
        pendingBackoffTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: backoffNs)
            } catch {
                return
            }
            await self?.attemptRespawn()
        }
    }

    private func attemptRespawn() {
        guard !stopRequested else {
            transition(to: .stopped)
            return
        }
        do {
            try launchChild()
        } catch {
            let now = nowProvider()
            let cutoff = now.addingTimeInterval(-policy.rapidCrashWindowSeconds)
            recentCrashTimestamps.removeAll { $0 < cutoff }
            if recentCrashTimestamps.isEmpty {
                restartAttempt = 0
            }
            recentCrashTimestamps.append(now)
            transition(to: .diagnosticSafeMode(recentCrashCount: recentCrashTimestamps.count))
        }
    }

    private func transition(to newState: DaemonSupervisorState) {
        guard currentState != newState else { return }
        currentState = newState
        stateContinuation.yield(newState)
    }

    private static func waitForGroup(_ group: DispatchGroup) async {
        await withCheckedContinuation { continuation in
            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                continuation.resume()
            }
        }
    }
}
