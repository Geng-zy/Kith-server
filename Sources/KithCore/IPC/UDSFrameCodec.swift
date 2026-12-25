// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts

/// Wire codec for local-only UDS IPC: 4-byte big-endian UInt32 length prefix + UTF-8 JSON `DaemonIPCFrame`.
public enum UDSFrameCodec: Sendable {
    public static let headerByteCount = 4
    public static let defaultMaxFrameBytes = 4 * 1024 * 1024 // 4 MiB hard cap

    public static func encode(
        _ frame: DaemonIPCFrame,
        maxFrameBytes: Int = defaultMaxFrameBytes,
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(frame)
        guard !payload.isEmpty, payload.count <= maxFrameBytes else {
            throw protocolError(
                "Encoded UDS frame size \(payload.count) is outside allowed range 1...\(maxFrameBytes).",
            )
        }

        let length = UInt32(payload.count)
        var wire = Data(capacity: headerByteCount + payload.count)
        wire.append(UInt8((length >> 24) & 0xFF))
        wire.append(UInt8((length >> 16) & 0xFF))
        wire.append(UInt8((length >> 8) & 0xFF))
        wire.append(UInt8(length & 0xFF))
        wire.append(payload)
        return wire
    }

    public static func decodePayload(_ payload: Data) throws -> DaemonIPCFrame {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(DaemonIPCFrame.self, from: payload)
        } catch {
            throw protocolError("Failed to decode DaemonIPCFrame JSON payload: \(error).")
        }
    }

    static func protocolError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .daemonIPCProtocolMismatch,
            userFacingSummaryKey: "error.ipc.protocol_mismatch",
            diagnosticDetail: detail,
        )
    }
}

/// Streaming incremental frame reassembler handling arbitrary UDS sticky packets and partial reads.
public struct UDSFrameDecoderBuffer: Sendable {
    public let maxFrameBytes: Int
    private var buffer = Data()

    public init(maxFrameBytes: Int = UDSFrameCodec.defaultMaxFrameBytes) {
        self.maxFrameBytes = max(1, maxFrameBytes)
    }

    public var bufferedByteCount: Int {
        buffer.count
    }

    /// Appends raw stream bytes and returns all complete `DaemonIPCFrame` messages decoded so far.
    public mutating func append(_ chunk: Data) throws -> [DaemonIPCFrame] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        var frames: [DaemonIPCFrame] = []
        while buffer.count >= UDSFrameCodec.headerByteCount {
            let start = buffer.startIndex
            let b0 = UInt32(buffer[start])
            let b1 = UInt32(buffer[buffer.index(start, offsetBy: 1)])
            let b2 = UInt32(buffer[buffer.index(start, offsetBy: 2)])
            let b3 = UInt32(buffer[buffer.index(start, offsetBy: 3)])
            let declaredLength = Int((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)

            guard declaredLength > 0 else {
                buffer.removeAll(keepingCapacity: false)
                throw UDSFrameCodec.protocolError("Rejected 0-byte empty UDS frame.")
            }
            guard declaredLength <= maxFrameBytes else {
                buffer.removeAll(keepingCapacity: false)
                throw UDSFrameCodec.protocolError(
                    "Rejected oversized UDS frame declaring \(declaredLength) bytes (max \(maxFrameBytes)).",
                )
            }

            let totalNeeded = UDSFrameCodec.headerByteCount + declaredLength
            guard buffer.count >= totalNeeded else {
                break
            }

            let payloadStart = buffer.index(start, offsetBy: UDSFrameCodec.headerByteCount)
            let payloadEnd = buffer.index(start, offsetBy: totalNeeded)
            let payload = Data(buffer[payloadStart ..< payloadEnd])
            buffer.removeSubrange(start ..< payloadEnd)

            let frame = try UDSFrameCodec.decodePayload(payload)
            frames.append(frame)
        }
        return frames
    }
}
