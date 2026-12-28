// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Platform-neutral WebSocket frame exchanged over `ChannelWebSocketSession`.
public enum ChannelWebSocketFrame: Sendable, Equatable {
    case text(String)
    case binary(Data)
}

/// Pure `Sendable` WebSocket session abstraction enabling 100% offline deterministic channel tests.
public protocol ChannelWebSocketSession: Sendable {
    func send(_ frame: ChannelWebSocketFrame) async throws
    func receiveStream() -> AsyncThrowingStream<ChannelWebSocketFrame, Error>
    func sendPing() async throws
    func close(code: Int, reason: String?) async
}

/// Pure `Sendable` WebSocket dialer abstraction used by OneBot/Milky and future WS adapters.
public protocol ChannelWebSocketTransport: Sendable {
    func connect(request: URLRequest, allowLoopback: Bool) async throws -> any ChannelWebSocketSession
}

/// Pure `Sendable` HTTP transport abstraction with bounded streaming download protection against OOM.
public protocol ChannelHTTPTransport: Sendable {
    func data(for request: URLRequest, allowLoopback: Bool) async throws -> (HTTPURLResponse, Data)
    func downloadBounded(for request: URLRequest, allowLoopback: Bool, maxBytes: Int) async throws
        -> (HTTPURLResponse, Data)
}

/// Monotonic connection generation guard preventing stale disconnect callbacks from overwriting
/// newer active sessions, paired with macOS sleep/wake wall-clock jump detection.
public struct ConnectionGenerationGuard: Sendable, Equatable {
    public private(set) var currentGeneration: UInt64

    public init(initialGeneration: UInt64 = 0) {
        currentGeneration = initialGeneration
    }

    /// Advances to a fresh connection generation and returns its identifier.
    @discardableResult
    public mutating func beginNewGeneration() -> UInt64 {
        currentGeneration &+= 1
        if currentGeneration == 0 { currentGeneration = 1 }
        return currentGeneration
    }

    /// Returns `true` only when `generation` matches the latest active connection generation.
    public func isCurrent(_ generation: UInt64) -> Bool {
        generation != 0 && generation == currentGeneration
    }

    /// Detects macOS sleep/wake transitions where wall-clock time advanced far beyond monotonic elapsed time.
    public static func detectSleepWakeJump(
        previousWall: Date,
        currentWall: Date,
        monotonicElapsed: TimeInterval,
        thresholdSeconds: TimeInterval = 30,
    ) -> Bool {
        let wallDelta = currentWall.timeIntervalSince(previousWall)
        let drift = wallDelta - max(0, monotonicElapsed)
        return drift >= max(1, thresholdSeconds)
    }
}

/// Shared SSRF endpoint validator for all `KithChannels` HTTP/WebSocket connections.
/// Supports `http`/`https`/`ws`/`wss`, explicitly permits loopback (`127.0.0.1`/`localhost`/`::1`)
/// only when `allowLoopback == true`, and always blocks LAN/private/link-local/metadata ranges.
public enum ChannelEndpointValidator: Sendable {
    private static let allowedLoopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    public static func validate(
        _ url: URL,
        allowLoopback: Bool,
        resolver: any HostResolver = SystemDNSResolver(),
    ) async throws {
        let raw = url.absoluteString
        let hasControl = raw.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
        guard !hasControl else {
            throw ssrfError("Channel endpoint URL contains forbidden control characters.")
        }

        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss"
        else {
            throw ssrfError("Channel endpoint scheme must be http, https, ws, or wss.")
        }

        guard url.user == nil, url.password == nil, comps.user == nil, comps.password == nil else {
            throw ssrfError("Embedded credentials in channel endpoint URL are forbidden.")
        }

        guard let rawHost = comps.host?.trimmingCharacters(in: .whitespacesAndNewlines), !rawHost.isEmpty else {
            throw ssrfError("Channel endpoint host must not be empty.")
        }

        var normalizedHost = rawHost.lowercased()
        if normalizedHost.hasPrefix("["), normalizedHost.hasSuffix("]") {
            normalizedHost = String(normalizedHost.dropFirst().dropLast())
        }
        while normalizedHost.hasSuffix(".") { normalizedHost.removeLast() }

        if allowLoopback, allowedLoopbackHosts.contains(normalizedHost) {
            return
        }

        if scheme == "ws" { comps.scheme = "http" }
        if scheme == "wss" { comps.scheme = "https" }
        guard let httpEquivalent = comps.url else {
            throw ssrfError("Failed to normalize channel endpoint URL for SSRF inspection.")
        }
        _ = try await SSRFGuard.validateResolvedEndpoint(for: httpEquivalent, resolver: resolver)
    }

    private static func ssrfError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .securitySSRFBlocked,
            userFacingSummaryKey: "error.security.ssrf_blocked",
            diagnosticDetail: detail,
        )
    }
}
