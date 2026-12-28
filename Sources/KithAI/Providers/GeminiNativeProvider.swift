// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore

/// Configuration for native Google Gemini streaming API (`x-goog-api-key` header only, zero URL query keys).
public struct GeminiNativeConfig: Sendable, Equatable {
    public let id: String
    public let baseURL: URL
    public let apiKeyProvider: @Sendable () async throws -> String
    public let capabilities: LLMCapabilities

    public init(
        id: String = "gemini-native",
        baseURL: URL = URL(string: "https://generativelanguage.googleapis.com")!,
        apiKeyProvider: @escaping @Sendable () async throws -> String,
        capabilities: LLMCapabilities = LLMCapabilities(
            supportsVision: true,
            supportsStreaming: true,
            supportsReasoningEffort: true,
            supportsStructuredOutput: true,
            maxContextTokens: 1_000_000,
            maxOutputTokens: 8192,
        ),
    ) {
        self.id = id
        self.baseURL = baseURL
        self.apiKeyProvider = apiKeyProvider
        self.capabilities = capabilities
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.baseURL == rhs.baseURL && lhs.capabilities == rhs.capabilities
    }
}

/// Native Google Gemini streaming `LLMProvider` authenticating strictly via `x-goog-api-key` header.
public struct GeminiNativeProvider: LLMProvider, Sendable {
    public let config: GeminiNativeConfig
    public let transport: any LLMHTTPTransport
    public let imageLoader: LLMImageDataLoader?

    public var id: String { config.id }
    public var capabilities: LLMCapabilities { config.capabilities }

    public init(
        config: GeminiNativeConfig,
        transport: any LLMHTTPTransport = URLSessionLLMHTTPTransport(),
        imageLoader: LLMImageDataLoader? = nil,
    ) {
        self.config = config
        self.transport = transport
        self.imageLoader = imageLoader
    }

    public func streamCompletion(_ request: LLMRequest) -> AsyncThrowingStream<LLMChunk, Error> {
        let provider = self
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await provider.executeStream(request, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Request Building & SSE Decoding

    private func executeStream(
        _ request: LLMRequest,
        continuation: AsyncThrowingStream<LLMChunk, Error>.Continuation,
    ) async throws {
        guard var comps = URLComponents(url: config.baseURL, resolvingAgainstBaseURL: true) else {
            throw KithDomainError(
                code: .securitySSRFBlocked, userFacingSummaryKey: "error.security.ssrf_blocked",
                diagnosticDetail: "Invalid Gemini baseURL.",
            )
        }
        let encodedModel = request.modelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? request
            .modelID
        let basePath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        comps.path = "\(basePath)/v1beta/models/\(encodedModel):streamGenerateContent"
        comps.queryItems = [URLQueryItem(name: "alt", value: "sse")]

        guard let endpoint = comps.url else {
            throw KithDomainError(
                code: .securitySSRFBlocked, userFacingSummaryKey: "error.security.ssrf_blocked",
                diagnosticDetail: "Failed to construct Gemini endpoint URL.",
            )
        }
        _ = try SSRFGuard.validateURLSyntax(endpoint)

        let apiKey = try await config.apiKeyProvider()
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        urlRequest.httpBody = try buildBody(for: request)

        let (http, byteStream) = try await transport.openByteStream(for: urlRequest)
        guard (200 ... 299).contains(http.statusCode) else {
            let errBody = try await LLMProviderSupport.readBoundedBody(from: byteStream)
            throw LLMProviderSupport.classifyHTTPFailure(statusCode: http.statusCode, body: errBody).toDomainError()
        }

        var lineBuffer = IncrementalLineBuffer()
        var finishReason = "STOP"
        var lastUsage: LLMTokenUsage?
        var callCounter = 0

        for try await chunk in byteStream {
            for line in lineBuffer.append(chunk) {
                try parseSSELine(
                    line, callCounter: &callCounter, finishReason: &finishReason,
                    lastUsage: &lastUsage, continuation: continuation,
                )
            }
        }
        if let tail = lineBuffer.finish() {
            try parseSSELine(
                tail, callCounter: &callCounter, finishReason: &finishReason,
                lastUsage: &lastUsage, continuation: continuation,
            )
        }
        continuation.yield(.completed(finishReason: finishReason, usage: lastUsage))
    }

    private func buildBody(for request: LLMRequest) throws -> Data {
        var systemParts: [[String: Any]] = []
        var contents: [[String: Any]] = []

        for msg in request.messages {
            if msg.role == .system {
                for part in msg.parts {
                    if case let .text(text) = part, !text.isEmpty { systemParts.append(["text": text]) }
                }
                continue
            }
            let geminiRole = (msg.role == .assistant) ? "model" : "user"
            var encodedParts: [[String: Any]] = []
            for part in msg.parts {
                switch part {
                case let .text(text): encodedParts.append(["text": text])
                case let .image(relPath, mime):
                    guard let loader = imageLoader else {
                        throw LLMProviderFailure(
                            kind: .invalidResponse,
                            statusCode: nil,
                            detail: "Image loader unavailable.",
                        )
                        .toDomainError()
                    }
                    let b64 = try loader(relPath).base64EncodedString()
                    encodedParts.append(["inlineData": ["mimeType": mime, "data": b64]])
                }
            }
            contents.append(["role": geminiRole, "parts": encodedParts])
        }

        var body: [String: Any] = ["contents": contents]
        if !systemParts.isEmpty { body["systemInstruction"] = ["parts": systemParts] }
        var genConfig: [String: Any] = [:]
        if let temp = request.temperature { genConfig["temperature"] = temp }
        if let maxTok = request.maxOutputTokens { genConfig["maxOutputTokens"] = maxTok }
        if !genConfig.isEmpty { body["generationConfig"] = genConfig }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    private func parseSSELine(
        _ rawLine: String,
        callCounter: inout Int,
        finishReason: inout String,
        lastUsage: inout LLMTokenUsage?,
        continuation: AsyncThrowingStream<LLMChunk, Error>.Continuation,
    ) throws {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty,
              let obj = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return }

        if let meta = obj["usageMetadata"] as? [String: Any] {
            lastUsage = LLMTokenUsage(
                promptTokens: meta["promptTokenCount"] as? Int ?? 0,
                cachedPromptTokens: meta["cachedContentTokenCount"] as? Int ?? 0,
                completionTokens: meta["candidatesTokenCount"] as? Int ?? 0,
            )
        }
        guard let candidates = obj["candidates"] as? [[String: Any]], let first = candidates.first else { return }
        if let reason = first["finishReason"] as? String, !reason.isEmpty { finishReason = reason }
        guard let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return }

        for part in parts {
            if let text = part["text"] as? String, !text.isEmpty {
                if part["thought"] as? Bool == true {
                    continuation.yield(.reasoningDelta(text))
                } else {
                    continuation.yield(.textDelta(text))
                }
            }
            if let fn = part["functionCall"] as? [String: Any], let name = fn["name"] as? String {
                callCounter += 1
                let callID = (fn["id"] as? String) ?? "gemini-call-\(callCounter)"
                let argsObj = fn["args"] ?? [String: Any]()
                let argsData = try JSONSerialization.data(withJSONObject: argsObj, options: [.sortedKeys])
                let argsJSON = String(bytes: argsData, encoding: .utf8) ?? "{}"
                continuation.yield(.toolCall(id: callID, name: name, argumentsJSON: argsJSON))
            }
        }
    }
}
