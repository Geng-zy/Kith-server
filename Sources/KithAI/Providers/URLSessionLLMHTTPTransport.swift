// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Production `URLSession`-backed streaming transport enforcing `SSRFGuard` and cross-origin header stripping.
public struct URLSessionLLMHTTPTransport: LLMHTTPTransport {
    public let allowLoopbackOnly: Bool
    public let resolver: any HostResolver

    public init(allowLoopbackOnly: Bool = false, resolver: any HostResolver = SystemDNSResolver()) {
        self.allowLoopbackOnly = allowLoopbackOnly
        self.resolver = resolver
    }

    public func openByteStream(
        for request: URLRequest,
    ) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        try await validateEndpoint(request.url)
        let delegate = SSRFRedirectGuardDelegate(allowLoopbackOnly: allowLoopbackOnly, resolver: resolver)
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw LLMProviderFailure(kind: .invalidResponse, statusCode: nil, detail: "Non-HTTP response.")
                .toDomainError()
        }
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                do {
                    var chunk = Data()
                    chunk.reserveCapacity(4096)
                    for try await byte in bytes {
                        chunk.append(byte)
                        if byte == 0x0A || chunk.count >= 4096 {
                            continuation.yield(chunk)
                            chunk.removeAll(keepingCapacity: true)
                        }
                    }
                    if !chunk.isEmpty { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http, stream)
    }

    public func data(for request: URLRequest) async throws -> (HTTPURLResponse, Data) {
        try await validateEndpoint(request.url)
        let delegate = SSRFRedirectGuardDelegate(allowLoopbackOnly: allowLoopbackOnly, resolver: resolver)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw LLMProviderFailure(kind: .invalidResponse, statusCode: nil, detail: "Non-HTTP response.")
                .toDomainError()
        }
        return (http, data)
    }

    private func validateEndpoint(_ url: URL?) async throws {
        guard let url else {
            throw KithDomainError(
                code: .securitySSRFBlocked, userFacingSummaryKey: "error.security.ssrf_blocked",
                diagnosticDetail: "Request URL is missing.",
            )
        }
        if allowLoopbackOnly {
            try LLMProviderSupport.validateLoopbackOnlyURL(url)
        } else {
            _ = try await SSRFGuard.validateResolvedEndpoint(for: url, resolver: resolver)
        }
    }
}

private final class SSRFRedirectGuardDelegate: NSObject, URLSessionTaskDelegate {
    let allowLoopbackOnly: Bool
    let resolver: any HostResolver

    init(allowLoopbackOnly: Bool, resolver: any HostResolver) {
        self.allowLoopbackOnly = allowLoopbackOnly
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
            if allowLoopbackOnly {
                try LLMProviderSupport.validateLoopbackOnlyURL(targetURL)
            } else {
                _ = try await SSRFGuard.validateResolvedEndpoint(for: targetURL, resolver: resolver)
            }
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
