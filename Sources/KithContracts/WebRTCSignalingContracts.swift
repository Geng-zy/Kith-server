// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Forward-compatible schema version for WebRTC audio-track signaling payloads.
public enum WebRTCSignalingSchemaVersion: Int, Sendable, Equatable, Hashable, Codable {
    case v1 = 1
}

/// Standard RFC 8829 / JSEP session description types for WebRTC negotiation.
public enum WebRTCSDPType: String, Sendable, Equatable, Hashable, Codable {
    case offer
    case answer
    case pranswer
    case rollback
}

/// SDP offer/answer payload reserved for future remote/local WebRTC voice audio tracks.
public struct WebRTCSessionDescription: Sendable, Equatable, Codable {
    public let type: WebRTCSDPType
    public let sdp: String
    public let preferredAudioCodecs: [String]

    public init(
        type: WebRTCSDPType,
        sdp: String,
        preferredAudioCodecs: [String] = ["opus"]
    ) {
        self.type = type
        self.sdp = sdp
        self.preferredAudioCodecs = preferredAudioCodecs
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case sdp
        case preferredAudioCodecs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try container.decode(WebRTCSDPType.self, forKey: .type)
        self.sdp = try container.decode(String.self, forKey: .sdp)
        self.preferredAudioCodecs = try container.decodeIfPresent([String].self, forKey: .preferredAudioCodecs)
            ?? ["opus"]
    }
}

/// Trickle ICE candidate descriptor for WebRTC peer connectivity establishment.
public struct WebRTCICECandidate: Sendable, Equatable, Codable {
    public let candidate: String
    public let sdpMid: String?
    public let sdpMLineIndex: Int32?

    public init(
        candidate: String,
        sdpMid: String? = nil,
        sdpMLineIndex: Int32? = nil
    ) {
        self.candidate = candidate
        self.sdpMid = sdpMid
        self.sdpMLineIndex = sdpMLineIndex
    }
}

/// Discriminated WebRTC signaling message variants for audio-only voice call sessions.
public enum WebRTCSignalPayload: Sendable, Equatable, Codable {
    case offer(WebRTCSessionDescription)
    case answer(WebRTCSessionDescription)
    case iceCandidate(WebRTCICECandidate)
    case hangup(reason: String?)
}

/// Versioned WebRTC audio-track signaling envelope carried over local UDS IPC.
/// Unknown optional JSON keys are safely ignored by Codable for forward compatibility,
/// while `schemaVersion` and non-empty `sessionID` are explicitly validated on decode.
public struct WebRTCAudioTrackSignal: Sendable, Equatable, Codable {
    public let sessionID: String
    public let schemaVersion: WebRTCSignalingSchemaVersion
    public let payload: WebRTCSignalPayload

    public init(
        sessionID: String,
        schemaVersion: WebRTCSignalingSchemaVersion = .v1,
        payload: WebRTCSignalPayload
    ) {
        self.sessionID = sessionID
        self.schemaVersion = schemaVersion
        self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID
        case schemaVersion
        case payload
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawVersion = try container.decode(Int.self, forKey: .schemaVersion)
        guard let parsedVersion = WebRTCSignalingSchemaVersion(rawValue: rawVersion) else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion,
                in: container,
                debugDescription: "Unsupported WebRTCSignalingSchemaVersion: \(rawVersion)."
            )
        }

        let rawSessionID = try container.decode(String.self, forKey: .sessionID)
        guard !rawSessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .sessionID,
                in: container,
                debugDescription: "WebRTCAudioTrackSignal.sessionID must not be empty."
            )
        }

        self.sessionID = rawSessionID
        self.schemaVersion = parsedVersion
        self.payload = try container.decode(WebRTCSignalPayload.self, forKey: .payload)
    }
}
