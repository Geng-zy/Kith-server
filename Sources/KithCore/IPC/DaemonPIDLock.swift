// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import os

/// Disambiguates POSIX `flock(2)` from Darwin's `struct flock` in Swift.
@_silgen_name("flock")
private func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

/// Exclusive POSIX `flock` guard guaranteeing a single active local `KithCoreDaemon` instance
/// and safe cleanup of stale `.sock` files without ever disturbing a live daemon.
public final class AcquiredPIDLock: Sendable {
    private struct LockState: Sendable {
        var fd: Int32?
    }

    public let pid: pid_t
    public let pidFileURL: URL
    public let socketFileURL: URL
    private let state: OSAllocatedUnfairLock<LockState>

    init(fd: Int32, pid: pid_t, pidFileURL: URL, socketFileURL: URL) {
        self.pid = pid
        self.pidFileURL = pidFileURL
        self.socketFileURL = socketFileURL
        state = OSAllocatedUnfairLock(initialState: LockState(fd: fd))
    }

    deinit {
        release()
    }

    /// Idempotently removes `.sock`, releases `flock`, removes `.pid`, and closes the file descriptor.
    public func release() {
        let existingFD: Int32? = state.withLock { current in
            let fd = current.fd
            current.fd = nil
            return fd
        }
        guard let fd = existingFD else { return }

        var st = stat()
        if Darwin.lstat(socketFileURL.path, &st) == 0 {
            _ = Darwin.unlink(socketFileURL.path)
        }
        if Darwin.lstat(pidFileURL.path, &st) == 0 {
            _ = Darwin.unlink(pidFileURL.path)
        }
        _ = posixFlock(fd, LOCK_UN)
        _ = Darwin.close(fd)
    }
}

/// Acquires an atomic per-open-file-description `flock(LOCK_EX | LOCK_NB)` on `kithd.pid`.
public enum DaemonPIDLock: Sendable {
    public static func acquire(
        pidFile: URL,
        socketFile: URL,
        fileManager: FileManager = .default,
    ) throws -> AcquiredPIDLock {
        let normalizedPID = pidFile.standardizedFileURL
        let normalizedSock = socketFile.standardizedFileURL

        try fileManager.createDirectory(
            at: normalizedPID.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try fileManager.createDirectory(
            at: normalizedSock.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )

        let fd = Darwin.open(
            normalizedPID.path,
            O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC,
            mode_t(0o600),
        )
        guard fd >= 0 else {
            throw KithDomainError(
                code: .daemonUnavailable,
                userFacingSummaryKey: "error.daemon.pid_lock_open_failed",
                diagnosticDetail: "Failed to open PID lock file (errno=\(errno)).",
            )
        }

        _ = Darwin.fchmod(fd, mode_t(0o600))

        if posixFlock(fd, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            _ = Darwin.close(fd)
            if err == EWOULDBLOCK || err == EAGAIN {
                throw KithDomainError(
                    code: .daemonAlreadyRunning,
                    userFacingSummaryKey: "error.daemon.already_running",
                    diagnosticDetail: "Another KithCoreDaemon instance already holds the PID flock.",
                )
            }
            throw KithDomainError(
                code: .daemonUnavailable,
                userFacingSummaryKey: "error.daemon.pid_lock_failed",
                diagnosticDetail: "flock on PID file failed (errno=\(err)).",
            )
        }

        let currentPID = Darwin.getpid()
        let pidPayload = Data("\(currentPID)\n".utf8)
        guard Darwin.ftruncate(fd, 0) == 0, Darwin.lseek(fd, 0, SEEK_SET) == 0 else {
            let err = errno
            _ = posixFlock(fd, LOCK_UN)
            _ = Darwin.close(fd)
            throw KithDomainError(
                code: .daemonUnavailable,
                userFacingSummaryKey: "error.daemon.pid_write_failed",
                diagnosticDetail: "Failed to reset PID lock file (errno=\(err)).",
            )
        }

        let writeOK: Bool = pidPayload.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if n > 0 {
                    offset += n
                } else if n == -1, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard writeOK, Darwin.fsync(fd) == 0 else {
            let err = errno
            _ = posixFlock(fd, LOCK_UN)
            _ = Darwin.close(fd)
            throw KithDomainError(
                code: .daemonUnavailable,
                userFacingSummaryKey: "error.daemon.pid_write_failed",
                diagnosticDetail: "Failed to write/fsync PID lock file (errno=\(err)).",
            )
        }

        // We exclusively hold the PID lock, so any pre-existing socket file is guaranteed stale.
        var st = stat()
        if Darwin.lstat(normalizedSock.path, &st) == 0 {
            _ = Darwin.unlink(normalizedSock.path)
        }

        return AcquiredPIDLock(
            fd: fd,
            pid: currentPID,
            pidFileURL: normalizedPID,
            socketFileURL: normalizedSock,
        )
    }
}
