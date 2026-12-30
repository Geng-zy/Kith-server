// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Supported cloud image generation wire protocols.
public enum CloudImageProviderKind: String, Sendable, Equatable, Codable {
    case openAICompatible = "openai_compatible"
    case geminiNative = "gemini_native"
    case seedream
}

/// Configuration for a single cloud image generation provider endpoint.
public struct CloudImageProviderConfig: Sendable, Equatable {
    public let kind: CloudImageProviderKind
    public let endpointURL: URL
    public let apiKey: String
    public let model: String
    public let optionalQuality: String?
    public let optionalStyle: String?
    public let cdnTimeoutSeconds: TimeInterval

    public init(
        kind: CloudImageProviderKind,
        endpointURL: URL,
        apiKey: String,
        model: String,
        optionalQuality: String? = nil,
        optionalStyle: String? = nil,
        cdnTimeoutSeconds: TimeInterval = 120,
    ) {
        self.kind = kind
        self.endpointURL = endpointURL
        self.apiKey = apiKey
        self.model = model
        self.optionalQuality = optionalQuality
        self.optionalStyle = optionalStyle
        let safeTimeout = cdnTimeoutSeconds.isFinite ? cdnTimeoutSeconds : 120
        self.cdnTimeoutSeconds = min(120, max(5, safeTimeout))
    }
}

/// Structured cloud image error carrying an explicit `fallbackable` flag
/// (content moderation refusals strictly set `fallbackable == false`).
public struct CloudImageBackendError: Error, Sendable, Equatable {
    public let domainError: KithDomainError
    public let httpStatusCode: Int?
    public let fallbackable: Bool

    public init(domainError: KithDomainError, httpStatusCode: Int? = nil, fallbackable: Bool) {
        self.domainError = domainError
        self.httpStatusCode = httpStatusCode
        self.fallbackable = fallbackable
    }
}

/// HTTP response returned by `CloudImageHTTPTransport`.
public struct CloudImageHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public func headerValue(named name: String) -> String? {
        let target = name.lowercased()
        return headers.first { $0.key.lowercased() == target }?.value
    }
}

/// Injectable HTTP transport enabling 100% offline deterministic cloud & CDN testing.
public protocol CloudImageHTTPTransport: Sendable {
    func send(
        _ request: URLRequest,
        timeoutSeconds: TimeInterval,
        maxResponseBytes: Int,
    ) async throws -> CloudImageHTTPResponse
}

/// Production `URLSession` transport enforcing hard byte ceilings and manual redirect handling
/// so every hop undergoes `SSRFGuard.validateResolvedEndpoint`.
public struct URLSessionCloudImageHTTPTransport: CloudImageHTTPTransport {
    public init() {}

    public func send(
        _ request: URLRequest,
        timeoutSeconds: TimeInterval,
        maxResponseBytes: Int,
    ) async throws -> CloudImageHTTPResponse {
        var timedRequest = request
        timedRequest.timeoutInterval = timeoutSeconds
        let delegate = NoAutoRedirectDelegate()
        let (bytes, response) = try await URLSession.shared.bytes(for: timedRequest, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Cloud image transport received a non-HTTP response.",
            )
        }

        var buffer = Data()
        for try await byte in bytes {
            if buffer.count >= maxResponseBytes {
                throw KithDomainError(
                    code: .invalidContractFormat,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Cloud image response exceeded \(maxResponseBytes)-byte safety ceiling.",
                )
            }
            buffer.append(byte)
        }

        var normalizedHeaders: [String: String] = [:]
        for (rawKey, rawVal) in http.allHeaderFields {
            if let k = rawKey as? String, let v = rawVal as? String {
                normalizedHeaders[k] = v
            }
        }
        return CloudImageHTTPResponse(statusCode: http.statusCode, headers: normalizedHeaders, body: buffer)
    }
}

private final class NoAutoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
    ) async -> URLRequest? {
        nil
    }
}
