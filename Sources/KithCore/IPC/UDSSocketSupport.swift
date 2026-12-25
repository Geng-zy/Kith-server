// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts

/// Shared POSIX Unix Domain Socket address, `SO_NOSIGPIPE`, wakeup-pipe, and full-write helpers.
enum UDSSocketSupport: Sendable {
    static let maxSunPathUTF8Bytes = 103 // macOS sockaddr_un.sun_path is 104 bytes including NUL

    static func makeUnixAddress(for socketURL: URL) throws -> (sockaddr_un, socklen_t) {
        guard socketURL.isFileURL else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.ipc.invalid_socket_url",
                diagnosticDetail: "UDS socket URL must be a file URL.",
            )
        }
        let path = socketURL.standardizedFileURL.path
        let utf8 = Array(path.utf8)
        guard !utf8.isEmpty, utf8.count <= maxSunPathUTF8Bytes else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.ipc.socket_path_too_long",
                diagnosticDetail: "UDS path UTF-8 length \(utf8.count) exceeds macOS limit of \(maxSunPathUTF8Bytes) bytes.",
            )
        }

        var addr = sockaddr_un()
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                rawBuffer[index] = byte
            }
        }
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    static func configureSocketOptions(fd: Int32) {
        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    static func makeWakeupPipe() throws -> (readFD: Int32, writeFD: Int32) {
        var fds: [Int32] = [-1, -1]
        guard Darwin.pipe(&fds) == 0 else {
            throw KithDomainError(
                code: .daemonUnavailable,
                userFacingSummaryKey: "error.ipc.pipe_failed",
                diagnosticDetail: "Failed to create UDS wakeup pipe (errno=\(errno)).",
            )
        }
        _ = Darwin.fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        return (fds[0], fds[1])
    }

    static func signalWakeup(writeFD: Int32) {
        var byte: UInt8 = 1
        _ = Darwin.write(writeFD, &byte, 1)
    }

    static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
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
    }
}
