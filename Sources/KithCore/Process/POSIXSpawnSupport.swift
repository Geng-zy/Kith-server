// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts

/// Internal POSIX spawn, pipe draining, and process-group signal helpers for `ProcessGroupRunner`.
enum POSIXSpawnSupport: Sendable {
    struct SpawnedProcess: Sendable {
        let pid: pid_t
        let stdoutReadFD: Int32
        let stderrReadFD: Int32
    }

    struct PipeCapture: Sendable {
        var data = Data()
        var truncated = false
    }

    static func validateLaunchInputs(
        executableURL: URL,
        arguments: [String],
        workingDirectory: URL?,
    ) throws {
        guard executableURL.isFileURL, !executableURL.path.isEmpty else {
            throw launchError("Executable URL must be a non-empty file URL.")
        }
        guard !executableURL.path.utf8.contains(0) else {
            throw launchError("Executable path contains NUL byte.")
        }
        for arg in arguments where arg.utf8.contains(0) {
            throw launchError("Subprocess argument contains forbidden NUL byte.")
        }
        if let workingDirectory {
            guard workingDirectory.isFileURL, !workingDirectory.path.utf8.contains(0) else {
                throw launchError("Working directory must be a valid file URL without NUL bytes.")
            }
        }
    }

    static func spawnInProcessGroup(
        executablePath: String,
        arguments: [String],
        environmentEntries: [String],
        workingDirectoryPath: String?,
    ) throws -> SpawnedProcess {
        var stdoutFDs: [Int32] = [-1, -1]
        var stderrFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&stdoutFDs) == 0 else {
            throw launchError("Failed to create stdout pipe (errno=\(errno)).")
        }
        guard Darwin.pipe(&stderrFDs) == 0 else {
            Darwin.close(stdoutFDs[0])
            Darwin.close(stdoutFDs[1])
            throw launchError("Failed to create stderr pipe (errno=\(errno)).")
        }

        let devNullFD = Darwin.open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard devNullFD >= 0 else {
            closePipes(stdoutFDs, stderrFDs)
            throw launchError("Failed to open /dev/null for stdin (errno=\(errno)).")
        }

        _ = Darwin.fcntl(stdoutFDs[0], F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(stderrFDs[0], F_SETFD, FD_CLOEXEC)

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            Darwin.close(devNullFD)
            closePipes(stdoutFDs, stderrFDs)
            throw launchError("Failed to initialize posix_spawn_file_actions.")
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_adddup2(&fileActions, devNullFD, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stdoutFDs[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrFDs[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, stdoutFDs[0])
        posix_spawn_file_actions_addclose(&fileActions, stdoutFDs[1])
        posix_spawn_file_actions_addclose(&fileActions, stderrFDs[0])
        posix_spawn_file_actions_addclose(&fileActions, stderrFDs[1])
        posix_spawn_file_actions_addclose(&fileActions, devNullFD)

        if let workingDirectoryPath {
            posix_spawn_file_actions_addchdir_np(&fileActions, workingDirectoryPath)
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            Darwin.close(devNullFD)
            closePipes(stdoutFDs, stderrFDs)
            throw launchError("Failed to initialize posix_spawnattr.")
        }
        defer { posix_spawnattr_destroy(&attr) }

        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let argvStrings = [executablePath] + arguments
        var cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        var cEnvp: [UnsafeMutablePointer<CChar>?] = environmentEntries.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv { free(ptr) }
            for ptr in cEnvp { free(ptr) }
        }

        var childPID: pid_t = 0
        let spawnRC = Darwin.posix_spawn(
            &childPID,
            executablePath,
            &fileActions,
            &attr,
            &cArgv,
            &cEnvp,
        )

        Darwin.close(devNullFD)
        Darwin.close(stdoutFDs[1])
        Darwin.close(stderrFDs[1])

        guard spawnRC == 0 else {
            Darwin.close(stdoutFDs[0])
            Darwin.close(stderrFDs[0])
            throw launchError("posix_spawn failed for '\(executablePath)' (rc=\(spawnRC)).")
        }

        return SpawnedProcess(
            pid: childPID,
            stdoutReadFD: stdoutFDs[0],
            stderrReadFD: stderrFDs[0],
        )
    }

    static func drainPipe(
        fd: Int32,
        maxBytes: Int,
        onChunk: (@Sendable (Data) -> Void)?,
    ) -> PipeCapture {
        defer { Darwin.close(fd) }
        var capture = PipeCapture()
        var buffer = [UInt8](repeating: 0, count: 16384)

        while true {
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                let chunk = Data(buffer[0 ..< bytesRead])
                onChunk?(chunk)

                if capture.data.count < maxBytes {
                    let remaining = maxBytes - capture.data.count
                    if bytesRead <= remaining {
                        capture.data.append(chunk)
                    } else {
                        capture.data.append(contentsOf: buffer[0 ..< remaining])
                        capture.truncated = true
                    }
                } else {
                    capture.truncated = true
                }
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        return capture
    }

    static func reapChild(pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while true {
            let rc = Darwin.waitpid(pid, &status, 0)
            if rc == pid {
                return status
            }
            if rc == -1, errno == EINTR {
                continue
            }
            return status
        }
    }

    static func terminateGroupSynchronously(pgid: pid_t, gracePeriod: Duration) {
        _ = Darwin.kill(-pgid, SIGTERM)
        ensureGroupEliminated(pgid: pgid, gracePeriod: gracePeriod)
    }

    static func ensureGroupEliminated(pgid: pid_t, gracePeriod: Duration) {
        let deadline = ContinuousClock.now + gracePeriod
        while ContinuousClock.now < deadline {
            if !isProcessGroupAlive(pgid) {
                return
            }
            Darwin.usleep(10000)
        }

        if isProcessGroupAlive(pgid) {
            _ = Darwin.kill(-pgid, SIGKILL)
            let killDeadline = ContinuousClock.now + .milliseconds(500)
            while ContinuousClock.now < killDeadline {
                if !isProcessGroupAlive(pgid) {
                    return
                }
                Darwin.usleep(10000)
            }
        }
    }

    static func isProcessGroupAlive(_ pgid: pid_t) -> Bool {
        if Darwin.kill(-pgid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }

    static func decodeWaitStatus(_ status: Int32) -> (exitCode: Int32, signal: Int32?) {
        let signalBits = status & 0x7F
        if signalBits == 0 {
            let code = (status >> 8) & 0xFF
            return (code, nil)
        }
        return (-1, signalBits)
    }

    static func dispatchInterval(from duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        let millis = seconds * 1000 + attoseconds / 1_000_000_000_000_000
        return .milliseconds(Int(max(1, millis)))
    }

    private static func closePipes(_ stdoutFDs: [Int32], _ stderrFDs: [Int32]) {
        for fd in stdoutFDs + stderrFDs where fd >= 0 {
            Darwin.close(fd)
        }
    }

    private static func launchError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .subprocessFailed,
            userFacingSummaryKey: "error.subprocess.launch_failed",
            diagnosticDetail: detail,
        )
    }
}
