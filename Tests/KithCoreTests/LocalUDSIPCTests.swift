// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore
import os
import Testing

/// Deterministic one-shot async gate for zero-sleep IPC shutdown tests.
private actor IPCAsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !opened else { return }
        opened = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation in
            if opened {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }
}

@Suite("Local UDS IPC Framing, PID Lock & Full-Duplex Server/Client")
struct LocalUDSIPCTests {
    private func makeShortSocketDir() throws -> URL {
        let shortHex = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        let dir = URL(fileURLWithPath: "/tmp/kith-uds-\(shortHex)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Issue.record("Failed to clean up temporary socket directory: \(error)")
            }
        }
    }

    // MARK: - 1. UDSFrameCodec Sticky/Partial Packets & Oversized Rejection

    @Test("UDSFrameDecoderBuffer reassembles sticky and byte-by-byte fragmented frames and rejects >4MiB or 0-byte headers")
    func frameCodecStickyPartialAndOversized() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_798_000_000)
        let originalFrames: [DaemonIPCFrame] = [
            .request(DaemonRequest(id: "r1", payload: .ping)),
            .response(DaemonResponse(requestID: "r1", result: .ok(.pong(timestamp: fixedDate)))),
            .event(.heartbeat(timestamp: fixedDate, uptimeSeconds: 99, memoryTier: .balanced24To36GB)),
        ]

        var combined = Data()
        for frame in originalFrames {
            combined.append(try UDSFrameCodec.encode(frame))
        }

        // Feed byte-by-byte to simulate extreme fragmentation.
        var byteDecoder = UDSFrameDecoderBuffer()
        var decodedByByte: [DaemonIPCFrame] = []
        for byte in combined {
            decodedByByte.append(contentsOf: try byteDecoder.append(Data([byte])))
        }
        #expect(decodedByByte == originalFrames)
        #expect(byteDecoder.bufferedByteCount == 0)

        // Feed irregular chunk splits (sticky + partial simultaneously).
        var chunkDecoder = UDSFrameDecoderBuffer()
        var decodedByChunks: [DaemonIPCFrame] = []
        let chunkSizes = [2, 7, 41, 13, 1024]
        var offset = 0
        var sizeIdx = 0
        while offset < combined.count {
            let step = min(chunkSizes[sizeIdx % chunkSizes.count], combined.count - offset)
            let slice = combined.subdata(in: offset..<(offset + step))
            decodedByChunks.append(contentsOf: try chunkDecoder.append(slice))
            offset += step
            sizeIdx += 1
        }
        #expect(decodedByChunks == originalFrames)

        // Reject 0-byte empty frame header.
        var zeroDecoder = UDSFrameDecoderBuffer()
        #expect(throws: KithDomainError.self) {
            _ = try zeroDecoder.append(Data([0x00, 0x00, 0x00, 0x00]))
        }

        // Reject oversized frame header declaring > 4 MiB without allocating payload.
        var oversizedDecoder = UDSFrameDecoderBuffer()
        let hugeLength = UInt32(UDSFrameCodec.defaultMaxFrameBytes + 1)
        let maliciousHeader = Data([
            UInt8((hugeLength >> 24) & 0xFF),
            UInt8((hugeLength >> 16) & 0xFF),
            UInt8((hugeLength >> 8) & 0xFF),
            UInt8(hugeLength & 0xFF),
        ])
        #expect(throws: KithDomainError.self) {
            _ = try oversizedDecoder.append(maliciousHeader)
        }
    }

    // MARK: - 2. DaemonPIDLock Exclusive Flock & Stale Socket Cleanup

    @Test("DaemonPIDLock blocks concurrent acquisition with daemonAlreadyRunning and cleans stale unlocked sockets")
    func daemonPIDLockExclusivityAndStaleCleanup() throws {
        let dir = try makeShortSocketDir()
        defer { cleanup(dir) }

        let pidFile = dir.appendingPathComponent("kithd.pid")
        let sockFile = dir.appendingPathComponent("kithd.sock")
        let fm = FileManager.default

        // Simulate a stale leftover .sock file from a prior crash (no lock held).
        try Data("stale".utf8).write(to: sockFile)
        #expect(fm.fileExists(atPath: sockFile.path) == true)

        // Acquiring lock MUST safely unlink the stale .sock file.
        let lock = try DaemonPIDLock.acquire(pidFile: pidFile, socketFile: sockFile)
        #expect(fm.fileExists(atPath: sockFile.path) == false)
        #expect(fm.fileExists(atPath: pidFile.path) == true)

        // Recreate a mock live socket file, then verify a second acquire fails WITHOUT deleting it.
        try Data("active-socket".utf8).write(to: sockFile)
        do {
            _ = try DaemonPIDLock.acquire(pidFile: pidFile, socketFile: sockFile)
            Issue.record("Expected second DaemonPIDLock.acquire to throw daemonAlreadyRunning.")
        } catch let error as KithDomainError {
            #expect(error.code == .daemonAlreadyRunning)
        }
        #expect(fm.fileExists(atPath: sockFile.path) == true)

        // Releasing cleans both .sock and .pid, allowing clean re-acquisition.
        lock.release()
        #expect(fm.fileExists(atPath: sockFile.path) == false)
        #expect(fm.fileExists(atPath: pidFile.path) == false)

        let reacquired = try DaemonPIDLock.acquire(pidFile: pidFile, socketFile: sockFile)
        reacquired.release()
    }

    // MARK: - 3. Real Full-Duplex LocalUDSServer <-> LocalUDSClient Integration

    @Test("LocalUDSServer and LocalUDSClient enforce 0600 socket, handle 10 concurrent requests, broadcast events, and stop cleanly")
    func realFullDuplexUDSMultiplexingBroadcastAndShutdown() async throws {
        let dir = try makeShortSocketDir()
        defer { cleanup(dir) }

        let pidFile = dir.appendingPathComponent("kithd.pid")
        let sockFile = dir.appendingPathComponent("kithd.sock")
        let fm = FileManager.default

        let blockGate = IPCAsyncGate()
        let blockedRequestArrived = IPCAsyncGate()

        let server = LocalUDSServer(socketURL: sockFile, pidFileURL: pidFile)
        try await server.start { request in
            switch request.payload {
            case .ping:
                return DaemonResponse(
                    requestID: request.id,
                    result: .ok(.pong(timestamp: Date(timeIntervalSince1970: 1_798_000_000)))
                )
            case .getStatus:
                return DaemonResponse(
                    requestID: request.id,
                    result: .ok(
                        .status(
                            DaemonStatusSnapshot(
                                uptimeSeconds: 120,
                                memoryTier: .balanced24To36GB,
                                volumeStatus: .internalStorage,
                                activeTaskCount: 0
                            )
                        )
                    )
                )
            case .cancelTask:
                // Hold this request open so we can verify client fails cleanly without deadlock on server.stop().
                await blockedRequestArrived.open()
                await blockGate.wait()
                return DaemonResponse(requestID: request.id, result: .ok(.acknowledged))
            default:
                return DaemonResponse(requestID: request.id, result: .ok(.acknowledged))
            }
        }

        // Verify socket file exists with strict POSIX 0600 permissions.
        let attrs = try fm.attributesOfItem(atPath: sockFile.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let client = LocalUDSClient(socketURL: sockFile)
        try client.connect()

        // 1. Send 10 concurrent multiplexed requests over a single UDS connection and verify exact ID matching.
        let responses: [DaemonResponse] = try await withThrowingTaskGroup(of: DaemonResponse.self) { group in
            for idx in 1...10 {
                let reqID = "req-\(idx)"
                let payload: DaemonRequestPayload = (idx % 2 == 0) ? .getStatus : .ping
                group.addTask {
                    try await client.send(DaemonRequest(id: reqID, payload: payload))
                }
            }
            var collected: [DaemonResponse] = []
            for try await resp in group {
                collected.append(resp)
            }
            return collected
        }

        #expect(responses.count == 10)
        let responseIDs = Set(responses.map(\.requestID))
        #expect(responseIDs == Set((1...10).map { "req-\($0)" }))

        // 2. Broadcast 2 ordered DaemonServerEvent frames and verify client receives both in order.
        let event1 = DaemonServerEvent.heartbeat(
            timestamp: Date(timeIntervalSince1970: 1_798_000_100),
            uptimeSeconds: 10,
            memoryTier: .compact16GB
        )
        let event2 = DaemonServerEvent.storageAndMemoryChanged(
            memoryTier: .abundant48GBPlus,
            volumeStatus: .mounted(volumeID: "ssd-01")
        )

        let eventCollector = Task<[DaemonServerEvent], Never> {
            var received: [DaemonServerEvent] = []
            for await event in client.events {
                received.append(event)
                if received.count == 2 {
                    break
                }
            }
            return received
        }

        try await server.broadcast(event1)
        try await server.broadcast(event2)

        let receivedEvents = await eventCollector.value
        #expect(receivedEvents == [event1, event2])

        // 3. Start an in-flight request, stop server, and confirm client fails cleanly (no hang) + .sock removed.
        let hangingRequestTask = Task {
            try await client.send(DaemonRequest(id: "hang-1", payload: .cancelTask(taskID: "t-1")))
        }
        await blockedRequestArrived.wait()

        await server.stop()
        await blockGate.open()

        await #expect(throws: KithDomainError.self) {
            _ = try await hangingRequestTask.value
        }

        await client.disconnect()
        #expect(fm.fileExists(atPath: sockFile.path) == false)
    }

    @Test("LocalUDSServer and LocalUDSClient reject socket paths exceeding macOS 104-byte sun_path limit")
    func rejectsOverlongSunPathGracefully() async {
        let longComponent = String(repeating: "a", count: 110)
        let overlongSocket = URL(fileURLWithPath: "/tmp/\(longComponent)/kithd.sock")
        let pidFile = URL(fileURLWithPath: "/tmp/kith-unused.pid")

        let server = LocalUDSServer(socketURL: overlongSocket, pidFileURL: pidFile)
        await #expect(throws: KithDomainError.self) {
            try await server.start { req in
                DaemonResponse(requestID: req.id, result: .ok(.acknowledged))
            }
        }

        let client = LocalUDSClient(socketURL: overlongSocket)
        #expect(throws: KithDomainError.self) {
            try client.connect()
        }
    }

    @Test("LocalUDSClient send() immediately throws CancellationError without writing when Task is pre-cancelled")
    func preCancelledSendThrowsWithoutWritingToSocket() async throws {
        let dir = try makeShortSocketDir()
        defer { cleanup(dir) }

        let pidFile = dir.appendingPathComponent("kithd.pid")
        let sockFile = dir.appendingPathComponent("kithd.sock")
        let receivedIDs = OSAllocatedUnfairLock(initialState: [String]())

        let server = LocalUDSServer(socketURL: sockFile, pidFileURL: pidFile)
        try await server.start { request in
            receivedIDs.withLock { $0.append(request.id) }
            return DaemonResponse(requestID: request.id, result: .ok(.acknowledged))
        }

        let client = LocalUDSClient(socketURL: sockFile)
        try client.connect()

        let taskStarted = IPCAsyncGate()
        let cancelledGate = IPCAsyncGate()
        let cancelledTask = Task {
            await taskStarted.open()
            await cancelledGate.wait()
            return try await client.send(DaemonRequest(id: "pre-cancelled-req", payload: .ping))
        }
        await taskStarted.wait()
        cancelledTask.cancel()
        await cancelledGate.open()

        await #expect(throws: CancellationError.self) {
            _ = try await cancelledTask.value
        }

        // Send a healthy follow-up request to flush the pipe and prove the cancelled request never reached server.
        let followUp = try await client.send(DaemonRequest(id: "healthy-ping", payload: .ping))
        #expect(followUp.requestID == "healthy-ping")
        #expect(receivedIDs.withLock { $0 } == ["healthy-ping"])

        await client.disconnect()
        await server.stop()
    }
}
