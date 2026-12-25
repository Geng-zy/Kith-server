// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import os

/// Memory and termination limits for a managed subprocess execution.
public struct SubprocessLimits: Sendable, Equatable {
    public let maxStdoutBytes: Int
    public let maxStderrBytes: Int
    public let terminationGracePeriod: Duration

    public static let `default` = SubprocessLimits(
        maxStdoutBytes: 4 * 1024 * 1024,
        maxStderrBytes: 256 * 1024,
        terminationGracePeriod: .milliseconds(250),
    )

    public init(
        maxStdoutBytes: Int = 4 * 1024 * 1024,
        maxStderrBytes: Int = 256 * 1024,
        terminationGracePeriod: Duration = .milliseconds(250),
    ) {
        self.maxStdoutBytes = max(0, maxStdoutBytes)
        self.maxStderrBytes = max(0, maxStderrBytes)
        self.terminationGracePeriod = terminationGracePeriod
    }
}

/// Completed subprocess execution result with deterministic truncation and termination metadata.
public struct SubprocessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let terminatingSignal: Int32?
    public let stdout: Data
    public let stderr: Data
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public let wasTimedOut: Bool
    public let wasCancelled: Bool

    public var stdoutUTF8: String {
        String(bytes: stdout, encoding: .utf8) ?? ""
    }

    public var stderrUTF8: String {
        String(bytes: stderr, encoding: .utf8) ?? ""
    }
}

/// Spawns external executables in isolated POSIX process groups (`POSIX_SPAWN_SETPGROUP`),
/// drains pipes without deadlock under strict memory caps, and reaps entire `-pgid` trees on cancel/timeout/shutdown.
public final class ProcessGroupRunner: Sendable {
    private struct RunTerminationState: Sendable {
        var wasTimedOut = false
        var wasCancelled = false
        var terminationDispatched = false
    }

    private let activeGroups = OSAllocatedUnfairLock(initialState: Set<pid_t>())

    public init() {}

    /// Executes an executable directly via `posix_spawn` (never `/bin/sh -c`) inside its own process group.
    public func run(
        executableURL: URL,
        arguments: [String],
        environment: SubprocessEnvironment,
        workingDirectory: URL? = nil,
        timeout: Duration? = nil,
        limits: SubprocessLimits = .default,
        onStdoutChunk: (@Sendable (Data) -> Void)? = nil,
        onStderrChunk: (@Sendable (Data) -> Void)? = nil,
    ) async throws -> SubprocessResult {
        try POSIXSpawnSupport.validateLaunchInputs(
            executableURL: executableURL,
            arguments: arguments,
            workingDirectory: workingDirectory,
        )

        let spawned = try POSIXSpawnSupport.spawnInProcessGroup(
            executablePath: executableURL.path,
            arguments: arguments,
            environmentEntries: environment.formattedEntries(),
            workingDirectoryPath: workingDirectory?.path,
        )

        let pgid = spawned.pid
        activeGroups.withLock { _ = $0.insert(pgid) }

        let runState = OSAllocatedUnfairLock(initialState: RunTerminationState())
        let terminationQueue = DispatchQueue(label: "kith.subprocess.terminator", qos: .userInitiated)
        let ioQueue = DispatchQueue(label: "kith.subprocess.io", qos: .userInitiated, attributes: .concurrent)

        let triggerTermination: @Sendable (Bool, Bool) -> Void = { timedOut, cancelled in
            let shouldTerminate = runState.withLock { state -> Bool in
                if timedOut { state.wasTimedOut = true }
                if cancelled { state.wasCancelled = true }
                if state.terminationDispatched { return false }
                state.terminationDispatched = true
                return true
            }
            guard shouldTerminate else { return }
            terminationQueue.async {
                POSIXSpawnSupport.terminateGroupSynchronously(
                    pgid: pgid,
                    gracePeriod: limits.terminationGracePeriod,
                )
            }
        }

        let timerSource: DispatchSourceTimer?
        if let timeout {
            let timer = DispatchSource.makeTimerSource(queue: terminationQueue)
            timer.schedule(deadline: .now() + POSIXSpawnSupport.dispatchInterval(from: timeout))
            timer.setEventHandler {
                triggerTermination(true, false)
            }
            timer.resume()
            timerSource = timer
        } else {
            timerSource = nil
        }

        if Task.isCancelled {
            triggerTermination(false, true)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let group = DispatchGroup()
                let stdoutBox = OSAllocatedUnfairLock(initialState: POSIXSpawnSupport.PipeCapture())
                let stderrBox = OSAllocatedUnfairLock(initialState: POSIXSpawnSupport.PipeCapture())
                let waitStatusBox = OSAllocatedUnfairLock(initialState: Int32(0))

                group.enter()
                ioQueue.async {
                    let captured = POSIXSpawnSupport.drainPipe(
                        fd: spawned.stdoutReadFD,
                        maxBytes: limits.maxStdoutBytes,
                        onChunk: onStdoutChunk,
                    )
                    stdoutBox.withLock { $0 = captured }
                    group.leave()
                }

                group.enter()
                ioQueue.async {
                    let captured = POSIXSpawnSupport.drainPipe(
                        fd: spawned.stderrReadFD,
                        maxBytes: limits.maxStderrBytes,
                        onChunk: onStderrChunk,
                    )
                    stderrBox.withLock { $0 = captured }
                    group.leave()
                }

                group.enter()
                ioQueue.async {
                    let status = POSIXSpawnSupport.reapChild(pid: pgid)
                    waitStatusBox.withLock { $0 = status }
                    group.leave()
                }

                group.notify(queue: terminationQueue) {
                    timerSource?.cancel()
                    let flags = runState.withLock { $0 }
                    if flags.wasCancelled || flags.wasTimedOut {
                        POSIXSpawnSupport.ensureGroupEliminated(
                            pgid: pgid,
                            gracePeriod: limits.terminationGracePeriod,
                        )
                    }
                    self.activeGroups.withLock { _ = $0.remove(pgid) }

                    let rawStatus = waitStatusBox.withLock { $0 }
                    let (exitCode, signal) = POSIXSpawnSupport.decodeWaitStatus(rawStatus)
                    let out = stdoutBox.withLock { $0 }
                    let err = stderrBox.withLock { $0 }

                    continuation.resume(
                        returning: SubprocessResult(
                            exitCode: exitCode,
                            terminatingSignal: signal,
                            stdout: out.data,
                            stderr: err.data,
                            stdoutTruncated: out.truncated,
                            stderrTruncated: err.truncated,
                            wasTimedOut: flags.wasTimedOut,
                            wasCancelled: flags.wasCancelled,
                        ),
                    )
                }
            }
        } onCancel: {
            triggerTermination(false, true)
        }
    }

    /// Terminates every active managed process group (SIGTERM -> grace period -> SIGKILL).
    public func terminateAllActiveGroups(gracePeriod: Duration = .milliseconds(250)) {
        let groups = activeGroups.withLock { Array($0) }
        guard !groups.isEmpty else { return }

        for pgid in groups {
            _ = Darwin.kill(-pgid, SIGTERM)
        }

        let deadline = ContinuousClock.now + gracePeriod
        while ContinuousClock.now < deadline {
            if !groups.contains(where: { POSIXSpawnSupport.isProcessGroupAlive($0) }) {
                break
            }
            Darwin.usleep(10000)
        }

        for pgid in groups where POSIXSpawnSupport.isProcessGroupAlive(pgid) {
            _ = Darwin.kill(-pgid, SIGKILL)
        }

        let killDeadline = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < killDeadline {
            if !groups.contains(where: { POSIXSpawnSupport.isProcessGroupAlive($0) }) {
                break
            }
            Darwin.usleep(10000)
        }
    }
}
