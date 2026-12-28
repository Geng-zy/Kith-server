// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Production `URLSession` HTTP + WebSocket transport enforcing `ChannelEndpointValidator`
/// both pre-flight and across async redirects (stripping cross-origin sensitive headers).
public struct URLSessionChannelTransport: ChannelHTTPTransport, ChannelWebSocketTransport {
    public let resolver: any HostResolver

    public init(resolver: any HostResolver = SystemDNSResolver()) {
        self.resolver = resolver
    }

    public func data(for request: URLRequest, allowLoopback: Bool) async throws -> (HTTPURLResponse, Data) {
        try await validateRequestURL(request.url, allowLoopback: allowLoopback)
        let delegate = ChannelSSRFRedirectDelegate(allowLoopback: allowLoopback, resolver: resolver)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError("Non-HTTP response received from channel endpoint.")
        }
        return (http, data)
    }

    public func downloadBounded(
        for request: URLRequest,
        allowLoopback: Bool,
        maxBytes: Int,
    ) async throws -> (HTTPURLResponse, Data) {
        let limit = max(1, maxBytes)
        try await validateRequestURL(request.url, allowLoopback: allowLoopback)
        let delegate = ChannelSSRFRedirectDelegate(allowLoopback: allowLoopback, resolver: resolver)
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError("Non-HTTP response received during bounded media download.")
        }
        if http.expectedContentLength > Int64(limit) {
            throw invalidResponseError("Media payload exceeds maximum allowed size (\(limit) bytes).")
        }

        var buffer = Data()
        buffer.reserveCapacity(min(limit, 64 * 1024))
        for try await byte in bytes {
            if buffer.count >= limit {
                throw invalidResponseError("Streamed media payload exceeded maximum allowed size (\(limit) bytes).")
            }
            buffer.append(byte)
        }
        return (http, buffer)
    }

    public func connect(request: URLRequest, allowLoopback: Bool) async throws -> any ChannelWebSocketSession {
        try await validateRequestURL(request.url, allowLoopback: allowLoopback)
        let task = URLSession.shared.webSocketTask(with: request)
        task.delegate = ChannelSSRFRedirectDelegate(allowLoopback: allowLoopback, resolver: resolver)
        task.resume()
        return URLSessionChannelWebSocketSession(task: task)
    }

    private func validateRequestURL(_ url: URL?, allowLoopback: Bool) async throws {
        guard let url else {
            throw KithDomainError(
                code: .securitySSRFBlocked,
                userFacingSummaryKey: "error.security.ssrf_blocked",
                diagnosticDetail: "Channel transport request URL is missing.",
            )
        }
        try await ChannelEndpointValidator.validate(url, allowLoopback: allowLoopback, resolver: resolver)
    }

    private func invalidResponseError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "channel.error.invalid_response",
            diagnosticDetail: detail,
        )
    }
}

private final class URLSessionChannelWebSocketSession: ChannelWebSocketSession, Sendable {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    func send(_ frame: ChannelWebSocketFrame) async throws {
        switch frame {
        case let .text(text):
            try await task.send(.string(text))
        case let .binary(data):
            try await task.send(.data(data))
        }
    }

    func receiveStream() -> AsyncThrowingStream<ChannelWebSocketFrame, Error> {
        let wsTask = task
        return AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    while !Task.isCancelled {
                        let message = try await wsTask.receive()
                        switch message {
                        case let .string(text):
                            continuation.yield(.text(text))
                        case let .data(data):
                            continuation.yield(.binary(data))
                        @unknown default:
                            continue
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }

    func sendPing() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func close(code: Int, reason: String?) async {
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason.map { Data($0.utf8) })
    }
}

private final class ChannelSSRFRedirectDelegate: NSObject, URLSessionTaskDelegate {
    let allowLoopback: Bool
    let resolver: any HostResolver

    init(allowLoopback: Bool, resolver: any HostResolver) {
        self.allowLoopback = allowLoopback
        self.resolver = resolver
    }

    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
    ) async -> URLRequest? {
        guard let targetURL = request.url, let originalURL = task.originalRequest?.url else {
            return nil
        }
        do {
            try await ChannelEndpointValidator.validate(targetURL, allowLoopback: allowLoopback, resolver: resolver)
        } catch {
            return nil
        }
        var sanitized = request
        sanitized.allHTTPHeaderFields = SSRFGuard.sanitizeHeadersForRedirect(
            from: originalURL, to: targetURL, headers: request.allHTTPHeaderFields ?? [:],
        )
        return sanitized
    }
}
