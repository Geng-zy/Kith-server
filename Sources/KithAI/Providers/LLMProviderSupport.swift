// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore

/// Pure `Sendable` streaming HTTP transport abstraction for deterministic testing and SSRF-guarded production I/O.
public protocol LLMHTTPTransport: Sendable {
    func openByteStream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>)
    func data(for request: URLRequest) async throws -> (HTTPURLResponse, Data)
}

/// Safe loader for image attachments referenced by `LLMContentPart.image(relativePath:mimeType:)`.
public typealias LLMImageDataLoader = @Sendable (String) throws -> Data

/// Model capability metadata discovered via `GET /models`.
public struct ProbedModelDescriptor: Sendable, Equatable, Codable {
    public let id: String
    public let supportsVision: Bool
    public let supportsReasoningEffort: Bool

    public init(id: String, supportsVision: Bool, supportsReasoningEffort: Bool) {
        self.id = id
        self.supportsVision = supportsVision
        self.supportsReasoningEffort = supportsReasoningEffort
    }
}

/// Structured classification of provider failures for deterministic routing and fallback handling.
public enum LLMProviderFailureKind: String, Sendable, Equatable, Codable {
    case unsupportedParameter
    case sensitiveImageRejected
    case textContentRefused
    case contextLengthExceeded
    case rateLimited
    case authFailed
    case transientNetwork
    case invalidResponse
}

/// Classified HTTP/protocol failure mapped cleanly onto `KithDomainError`.
public struct LLMProviderFailure: Sendable, Equatable {
    public let kind: LLMProviderFailureKind
    public let statusCode: Int?
    public let detail: String

    public init(kind: LLMProviderFailureKind, statusCode: Int?, detail: String) {
        self.kind = kind
        self.statusCode = statusCode
        self.detail = detail
    }

    public func toDomainError() -> KithDomainError {
        switch kind {
        case .authFailed:
            KithDomainError(
                code: .secretStoreFailure,
                userFacingSummaryKey: "ai.error.auth_failed",
                diagnosticDetail: detail,
            )
        case .rateLimited:
            KithDomainError(
                code: .providerUnavailable, userFacingSummaryKey: "ai.error.rate_limited",
                diagnosticDetail: detail, isRetryable: true,
            )
        case .transientNetwork:
            KithDomainError(
                code: .providerUnavailable, userFacingSummaryKey: "ai.error.transient_network",
                diagnosticDetail: detail, isRetryable: true,
            )
        case .sensitiveImageRejected:
            KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "ai.error.sensitive_image_rejected",
                diagnosticDetail: detail,
            )
        case .textContentRefused:
            KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "ai.error.text_content_refused",
                diagnosticDetail: detail,
            )
        case .contextLengthExceeded:
            KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "ai.error.context_length_exceeded",
                diagnosticDetail: detail,
            )
        case .unsupportedParameter:
            KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "ai.error.unsupported_parameter",
                diagnosticDetail: detail,
            )
        case .invalidResponse:
            KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "ai.error.invalid_response",
                diagnosticDetail: detail,
            )
        }
    }
}

/// Incremental UTF-8 byte line splitter safe across arbitrary multi-byte chunk boundaries and `\r\n`/`\n`.
public struct IncrementalLineBuffer: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ chunk: Data) -> [String] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var lines: [String] = []
        while let newlineIdx = buffer.firstIndex(of: 0x0A) {
            var lineBytes = buffer[buffer.startIndex ..< newlineIdx]
            if lineBytes.last == 0x0D { lineBytes = lineBytes.dropLast() }
            lines.append(Self.decodeUTF8(Data(lineBytes)))
            buffer.removeSubrange(buffer.startIndex ... newlineIdx)
        }
        return lines
    }

    public mutating func finish() -> String? {
        guard !buffer.isEmpty else { return nil }
        var remaining = buffer
        buffer.removeAll(keepingCapacity: false)
        if remaining.last == 0x0D { remaining.removeLast() }
        return Self.decodeUTF8(remaining)
    }

    private static func decodeUTF8(_ data: Data) -> String {
        if let valid = String(bytes: data, encoding: .utf8) { return valid }
        return data.map { $0 < 0x80 ? String(UnicodeScalar($0)) : "\u{FFFD}" }.joined()
    }
}

/// Shared security, error classification, and bounded stream-reading helpers for all LLM providers.
public enum LLMProviderSupport: Sendable {
    private static let allowedLoopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    public static func makeScopedImageLoader(attachmentsRootURL: URL) -> LLMImageDataLoader {
        { relativePath in
            let candidate = attachmentsRootURL.appendingPathComponent(relativePath, isDirectory: false)
            let validated = try PathGuard.validateContainedURL(
                candidate, within: attachmentsRootURL, allowNonexistentLeaf: false,
            )
            return try Data(contentsOf: validated)
        }
    }

    public static func validateLoopbackOnlyURL(_ url: URL) throws {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              comps.user == nil, comps.password == nil,
              let rawHost = comps.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              allowedLoopbackHosts.contains(rawHost) else {
            throw KithDomainError(
                code: .securitySSRFBlocked, userFacingSummaryKey: "error.security.ssrf_blocked",
                diagnosticDetail: "Local Ollama provider strictly allows loopback hosts (127.0.0.1/localhost/::1) only.",
            )
        }
    }

    public static func readBoundedBody(
        from stream: AsyncThrowingStream<Data, Error>, maxBytes: Int = 64 * 1024,
    ) async throws -> Data {
        var data = Data()
        for try await chunk in stream {
            let remaining = maxBytes - data.count
            if remaining <= 0 { break }
            data.append(chunk.prefix(remaining))
        }
        return data
    }

    public static func classifyHTTPFailure(statusCode: Int, body: Data) -> LLMProviderFailure {
        let rawText = String(bytes: body, encoding: .utf8) ?? ""
        let lower = rawText.lowercased()
        let safeDetail = "HTTP \(statusCode): \(LogRedactor.redact(String(rawText.prefix(240))))"

        if statusCode == 401 || statusCode == 403 {
            return LLMProviderFailure(kind: .authFailed, statusCode: statusCode, detail: safeDetail)
        }
        if statusCode == 429 {
            return LLMProviderFailure(kind: .rateLimited, statusCode: statusCode, detail: safeDetail)
        }
        if (500 ... 599).contains(statusCode) {
            return LLMProviderFailure(kind: .transientNetwork, statusCode: statusCode, detail: safeDetail)
        }
        if statusCode == 400 || statusCode == 422 {
            let hasPolicy = lower.contains("safety") || lower.contains("sensitive") || lower.contains("content_filter")
                || lower.contains("content exists risk") || lower.contains("moderation") || lower.contains("policy")
            if hasPolicy, lower.contains("image") || lower.contains("vision") || lower.contains("picture") {
                return LLMProviderFailure(kind: .sensitiveImageRejected, statusCode: statusCode, detail: safeDetail)
            }
            if hasPolicy {
                return LLMProviderFailure(kind: .textContentRefused, statusCode: statusCode, detail: safeDetail)
            }
            if lower.contains("context_length") || lower.contains("maximum context")
                || lower.contains("too many tokens") || lower.contains("token limit") {
                return LLMProviderFailure(kind: .contextLengthExceeded, statusCode: statusCode, detail: safeDetail)
            }
            if lower.contains("reasoning_effort") || lower.contains("stream_options")
                || lower.contains("unknown parameter") || lower.contains("unrecognized")
                || lower.contains("unsupported") {
                return LLMProviderFailure(kind: .unsupportedParameter, statusCode: statusCode, detail: safeDetail)
            }
        }
        return LLMProviderFailure(kind: .invalidResponse, statusCode: statusCode, detail: safeDetail)
    }
}
