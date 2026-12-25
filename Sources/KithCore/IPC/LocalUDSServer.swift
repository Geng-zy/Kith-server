// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import os

/// 100% local-only Unix Domain Socket (`AF_UNIX`, `SOCK_STREAM`, mode `0600`) full-duplex IPC server.
/// Zero TCP/UDP/HTTP listeners; uses `DaemonPIDLock` and self-pipe `poll()` for deterministic shutdown.
public actor LocalUDSServer {
    public typealias RequestHandler = @Sendable (DaemonRequest) async -> DaemonResponse
    public typealias PostResponseHook = @Sendable (DaemonRequest) async -> Void

    private final class ClientSession: Sendable {
        struct IOState: Sendable {
            var isClosed = false
        }

        let id: UUID
        let fd: Int32
        let wakeReadFD: Int32
        let wakeWriteFD: Int32
        private let lock = OSAllocatedUnfairLock(initialState: IOState())

        init(id: UUID, fd: Int32, wakeReadFD: Int32, wakeWriteFD: Int32) {
            self.id = id
            self.fd = fd
            self.wakeReadFD = wakeReadFD
            self.wakeWriteFD = wakeWriteFD
        }

        @discardableResult
        func writeFrame(_ data: Data) -> Bool {
            lock.withLock { state in
                guard !state.isClosed else { return false }
                return UDSSocketSupport.writeAll(fd: fd, data: data)
            }
        }

        func requestClose() {
            let shouldSignal = lock.withLock { state -> Bool in
                if state.isClosed { return false }
                state.isClosed = true
                return true
            }
            guard shouldSignal else { return }
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            UDSSocketSupport.signalWakeup(writeFD: wakeWriteFD)
        }

        func finalizeClose() {
            lock.withLock { $0.isClosed = true }
            _ = Darwin.close(fd)
            _ = Darwin.close(wakeReadFD)
            _ = Darwin.close(wakeWriteFD)
        }
    }

    public let socketURL: URL
    public let pidFileURL: URL
    public let maxFrameBytes: Int

    private let acceptQueue = DispatchQueue(label: "kith.uds.server.accept", qos: .userInitiated)
    private let clientIOQueue = DispatchQueue(
        label: "kith.uds.server.client-io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private var pidLock: AcquiredPIDLock?
    private var listenFD: Int32?
    private var acceptWakeWriteFD: Int32?
    private var acceptGroup: DispatchGroup?
    private var clients: [UUID: ClientSession] = [:]
    private var clientGroups: [UUID: DispatchGroup] = [:]
    private var isRunning = false

    public init(
        socketURL: URL,
        pidFileURL: URL,
        maxFrameBytes: Int = UDSFrameCodec.defaultMaxFrameBytes
    ) {
        self.socketURL = socketURL.standardizedFileURL
        self.pidFileURL = pidFileURL.standardizedFileURL
        self.maxFrameBytes = maxFrameBytes
    }

    /// Acquires `DaemonPIDLock`, binds `AF_UNIX` socket with POSIX `0600`, and begins accepting clients.
    public func start(
        handler: @escaping RequestHandler,
        onAfterResponseSent: PostResponseHook? = nil
    ) throws {
        guard !isRunning else { return }

        var (addr, addrLen) = try UDSSocketSupport.makeUnixAddress(for: socketURL)
        let acquiredLock = try DaemonPIDLock.acquire(pidFile: pidFileURL, socketFile: socketURL)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            acquiredLock.release()
            throw serverError("Failed to create AF_UNIX socket (errno=\(errno)).")
        }
        UDSSocketSupport.configureSocketOptions(fd: fd)

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, addrLen)
            }
        }
        guard bindRC == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            acquiredLock.release()
            throw serverError("Failed to bind UDS socket (errno=\(err)).")
        }

        guard Darwin.chmod(socketURL.path, mode_t(0o600)) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            acquiredLock.release()
            throw serverError("Failed to set 0600 permissions on UDS socket (errno=\(err)).")
        }

        guard Darwin.listen(fd, SOMAXCONN) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            acquiredLock.release()
            throw serverError("Failed to listen on UDS socket (errno=\(err)).")
        }

        let wakePipe: (readFD: Int32, writeFD: Int32)
        do {
            wakePipe = try UDSSocketSupport.makeWakeupPipe()
        } catch {
            _ = Darwin.close(fd)
            acquiredLock.release()
            throw error
        }

        self.pidLock = acquiredLock
        self.listenFD = fd
        self.acceptWakeWriteFD = wakePipe.writeFD
        self.isRunning = true

        let group = DispatchGroup()
        self.acceptGroup = group
        group.enter()

        acceptQueue.async { [weak self] in
            defer {
                _ = Darwin.close(fd)
                _ = Darwin.close(wakePipe.readFD)
                _ = Darwin.close(wakePipe.writeFD)
                group.leave()
            }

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
                if (pollFDs[0].revents & Int16(POLLIN)) != 0 {
                    let clientFD = Darwin.accept(fd, nil, nil)
                    if clientFD >= 0 {
                        UDSSocketSupport.configureSocketOptions(fd: clientFD)
                        Task { [weak self] in
                            await self?.attachClient(
                                fd: clientFD,
                                handler: handler,
                                onAfterResponseSent: onAfterResponseSent
                            )
                        }
                    }
                }
            }
        }
    }

    /// Broadcasts a `DaemonServerEvent` to all currently connected local clients.
    public func broadcast(_ event: DaemonServerEvent) throws {
        let encoded = try UDSFrameCodec.encode(.event(event), maxFrameBytes: maxFrameBytes)
        for session in clients.values {
            if !session.writeFrame(encoded) {
                session.requestClose()
            }
        }
    }

    /// Returns count of currently attached client connections.
    public func connectedClientCount() -> Int {
        clients.count
    }

    /// Idempotently shuts down listener, disconnects all clients, and releases `DaemonPIDLock` + `.sock`.
    public func stop() async {
        guard isRunning else { return }
        isRunning = false

        if let wakeWriteFD = acceptWakeWriteFD {
            UDSSocketSupport.signalWakeup(writeFD: wakeWriteFD)
            acceptWakeWriteFD = nil
        }

        let activeSessions = Array(clients.values)
        let activeGroups = Array(clientGroups.values)
        clients.removeAll()
        clientGroups.removeAll()
        for session in activeSessions {
            session.requestClose()
        }

        if let acceptGroup {
            await Self.waitForDispatchGroup(acceptGroup)
            self.acceptGroup = nil
        }
        for group in activeGroups {
            await Self.waitForDispatchGroup(group)
        }

        listenFD = nil
        pidLock?.release()
        pidLock = nil
    }

    // MARK: - Client Lifecycle

    private func attachClient(
        fd clientFD: Int32,
        handler: @escaping RequestHandler,
        onAfterResponseSent: PostResponseHook?
    ) {
        guard isRunning else {
            _ = Darwin.close(clientFD)
            return
        }

        let wakePipe: (readFD: Int32, writeFD: Int32)
        do {
            wakePipe = try UDSSocketSupport.makeWakeupPipe()
        } catch {
            _ = Darwin.close(clientFD)
            return
        }

        let sessionID = UUID()
        let session = ClientSession(
            id: sessionID,
            fd: clientFD,
            wakeReadFD: wakePipe.readFD,
            wakeWriteFD: wakePipe.writeFD
        )
        let group = DispatchGroup()
        clients[sessionID] = session
        clientGroups[sessionID] = group
        group.enter()

        let maxBytes = maxFrameBytes
        clientIOQueue.async { [weak self] in
            defer {
                session.finalizeClose()
                Task { [weak self] in
                    await self?.removeClient(id: sessionID)
                }
                group.leave()
            }

            var decoderBuffer = UDSFrameDecoderBuffer(maxFrameBytes: maxBytes)
            var readBuf = [UInt8](repeating: 0, count: 16_384)
            var pollFDs = [
                pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0),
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
                    let count = Darwin.read(clientFD, &readBuf, readBuf.count)
                    if count > 0 {
                        let chunk = Data(readBuf[0..<count])
                        do {
                            let frames = try decoderBuffer.append(chunk)
                            for frame in frames {
                                guard case .request(let request) = frame else { continue }
                                Task {
                                    let response = await handler(request)
                                    do {
                                        let encoded = try UDSFrameCodec.encode(
                                            .response(response),
                                            maxFrameBytes: maxBytes
                                        )
                                        let wrote = session.writeFrame(encoded)
                                        if wrote, let onAfterResponseSent {
                                            await onAfterResponseSent(request)
                                        }
                                    } catch {
                                        session.requestClose()
                                    }
                                }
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

    private func removeClient(id: UUID) {
        clients.removeValue(forKey: id)
        clientGroups.removeValue(forKey: id)
    }

    private static func waitForDispatchGroup(_ group: DispatchGroup) async {
        await withCheckedContinuation { continuation in
            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                continuation.resume()
            }
        }
    }

    private func serverError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .daemonUnavailable,
            userFacingSummaryKey: "error.daemon.uds_server_failed",
            diagnosticDetail: detail
        )
    }
}
