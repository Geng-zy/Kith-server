// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import os

/// Full-duplex local Unix Domain Socket IPC client supporting multiplexed concurrent requests
/// correlated by `request.id` and an `AsyncStream<DaemonServerEvent>` for server push events.
public final class LocalUDSClient: Sendable {
    private struct ConnectionState: Sendable {
        var fd: Int32?
        var wakeWriteFD: Int32?
        var isConnected = false
        var pendingResponses: [String: CheckedContinuation<DaemonResponse, Error>] = [:]
        var readerGroup: DispatchGroup?
    }

    public let socketURL: URL
    public let maxFrameBytes: Int
    public let events: AsyncStream<DaemonServerEvent>

    private let eventContinuation: AsyncStream<DaemonServerEvent>.Continuation
    private let state = OSAllocatedUnfairLock(initialState: ConnectionState())
    private let writeLock = OSAllocatedUnfairLock(initialState: ())
    private let readerQueue = DispatchQueue(label: "kith.uds.client.reader", qos: .userInitiated)

    public init(socketURL: URL, maxFrameBytes: Int = UDSFrameCodec.defaultMaxFrameBytes) {
        self.socketURL = socketURL.standardizedFileURL
        self.maxFrameBytes = maxFrameBytes
        let (stream, continuation) = AsyncStream.makeStream(of: DaemonServerEvent.self)
        self.events = stream
        self.eventContinuation = continuation
    }

    deinit {
        let shouldWake = state.withLock { current -> (Int32?, Int32?) in
            let fd = current.fd
            let wake = current.wakeWriteFD
            current.isConnected = false
            return (fd, wake)
        }
        if let fd = shouldWake.0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
        }
        if let wake = shouldWake.1 {
            UDSSocketSupport.signalWakeup(writeFD: wake)
        }
        eventContinuation.finish()
    }

    /// Connects to the local `AF_UNIX` daemon socket and starts the background frame reader.
    public func connect() throws {
        var (addr, addrLen) = try UDSSocketSupport.makeUnixAddress(for: socketURL)

        let alreadyConnected = state.withLock { $0.isConnected }
        guard !alreadyConnected else { return }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw clientError("Failed to create AF_UNIX client socket (errno=\(errno)).")
        }
        UDSSocketSupport.configureSocketOptions(fd: fd)

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard rc == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw clientError("Failed to connect to local UDS socket (errno=\(err)).")
        }

        let wakePipe: (readFD: Int32, writeFD: Int32)
        do {
            wakePipe = try UDSSocketSupport.makeWakeupPipe()
        } catch {
            _ = Darwin.close(fd)
            throw error
        }

        let group = DispatchGroup()
        group.enter()

        state.withLock { current in
            current.fd = fd
            current.wakeWriteFD = wakePipe.writeFD
            current.isConnected = true
            current.readerGroup = group
        }

        let maxBytes = maxFrameBytes
        readerQueue.async { [weak self] in
            defer {
                _ = Darwin.close(fd)
                _ = Darwin.close(wakePipe.readFD)
                _ = Darwin.close(wakePipe.writeFD)
                self?.handleDisconnected(reason: "Local UDS connection closed.")
                group.leave()
            }

            var decoderBuffer = UDSFrameDecoderBuffer(maxFrameBytes: maxBytes)
            var readBuf = [UInt8](repeating: 0, count: 16_384)
            var pollFDs = [
                pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakePipe.readFD, events: Int16(POLLIN), revents: 0),
            ]

            while true {
                pollFDs[0].revents = 0
                pollFDs[1].revents = 0
                let ready = Darwin.poll(&pollFDs, nfds_t(pollFDs.count), -1)
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if (pollFDs[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                    break
                }
                if (pollFDs[0].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                    let count = Darwin.read(fd, &readBuf, readBuf.count)
                    if count > 0 {
                        let chunk = Data(readBuf[0..<count])
                        do {
                            let frames = try decoderBuffer.append(chunk)
                            for frame in frames {
                                self?.dispatchInboundFrame(frame)
                            }
                        } catch {
                            break
                        }
                    } else if count == 0 {
                        break
                    } else if errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
            }
        }
    }

    /// Sends a `DaemonRequest` and awaits its correlated `DaemonResponse` by `request.id`.
    /// Immediately fails with `.daemonUnavailable` if the socket closes while awaiting a reply.
    public func send(_ request: DaemonRequest) async throws -> DaemonResponse {
        let encoded = try UDSFrameCodec.encode(.request(request), maxFrameBytes: maxFrameBytes)
        let requestID = request.id

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                let activeFD: Int32? = state.withLock { current in
                    if Task.isCancelled {
                        return -3
                    }
                    guard current.isConnected, let fd = current.fd else {
                        return nil
                    }
                    guard current.pendingResponses[requestID] == nil else {
                        return -2
                    }
                    current.pendingResponses[requestID] = continuation
                    return fd
                }

                if activeFD == -3 {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard let fd = activeFD else {
                    continuation.resume(throwing: clientError("Client is not connected to local UDS daemon."))
                    return
                }
                if fd == -2 {
                    continuation.resume(
                        throwing: KithDomainError(
                            code: .invalidContractFormat,
                            userFacingSummaryKey: "error.ipc.duplicate_request_id",
                            diagnosticDetail: "Duplicate in-flight DaemonRequest ID '\(requestID)'."
                        )
                    )
                    return
                }

                let wroteOK = writeLock.withLock { _ in
                    UDSSocketSupport.writeAll(fd: fd, data: encoded)
                }

                if !wroteOK {
                    let popped = state.withLock { $0.pendingResponses.removeValue(forKey: requestID) }
                    popped?.resume(throwing: clientError("Write failed on local UDS connection."))
                }
            }
        } onCancel: {
            let popped = state.withLock { $0.pendingResponses.removeValue(forKey: requestID) }
            popped?.resume(throwing: CancellationError())
        }
    }

    /// Idempotently closes the client connection and wakes all pending requests without deadlocking.
    public func disconnect() async {
        let snapshot = state.withLock { current -> (Int32?, Int32?, DispatchGroup?) in
            let fd = current.fd
            let wake = current.wakeWriteFD
            let group = current.readerGroup
            current.isConnected = false
            return (fd, wake, group)
        }

        if let fd = snapshot.0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
        }
        if let wake = snapshot.1 {
            UDSSocketSupport.signalWakeup(writeFD: wake)
        }
        if let group = snapshot.2 {
            await withCheckedContinuation { continuation in
                group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    continuation.resume()
                }
            }
        }
        handleDisconnected(reason: "Local UDS client disconnected.")
    }

    // MARK: - Dispatch Helpers

    private func dispatchInboundFrame(_ frame: DaemonIPCFrame) {
        switch frame {
        case .response(let response):
            let pending = state.withLock { $0.pendingResponses.removeValue(forKey: response.requestID) }
            pending?.resume(returning: response)
        case .event(let event):
            eventContinuation.yield(event)
        case .request:
            break
        }
    }

    private func handleDisconnected(reason: String) {
        let failedContinuations: [CheckedContinuation<DaemonResponse, Error>] = state.withLock { current in
            current.isConnected = false
            current.fd = nil
            current.wakeWriteFD = nil
            current.readerGroup = nil
            let pending = Array(current.pendingResponses.values)
            current.pendingResponses.removeAll()
            return pending
        }

        let err = clientError(reason)
        for continuation in failedContinuations {
            continuation.resume(throwing: err)
        }
        eventContinuation.finish()
    }

    private func clientError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .daemonUnavailable,
            userFacingSummaryKey: "error.daemon.unavailable",
            diagnosticDetail: detail
        )
    }
}
