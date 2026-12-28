// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore

/// Configuration for local-loopback `OllamaProvider` (`http://127.0.0.1:11434` by default).
public struct OllamaConfig: Sendable, Equatable {
    public let id: String
    public let baseURL: URL
    public let allowLocalLoopback: Bool
    public let capabilities: LLMCapabilities

    public init(
        id: String = "ollama-local",
        baseURL: URL = URL(string: "http://127.0.0.1:11434")!,
        allowLocalLoopback: Bool = true,
        capabilities: LLMCapabilities = LLMCapabilities(
            supportsVision: true,
            supportsStreaming: true,
            supportsReasoningEffort: false,
            supportsStructuredOutput: true,
            maxContextTokens: 32768,
            maxOutputTokens: 4096,
        ),
    ) {
        self.id = id
        self.baseURL = baseURL
        self.allowLocalLoopback = allowLocalLoopback
        self.capabilities = capabilities
    }
}

/// Local-only NDJSON streaming `LLMProvider` for Ollama (`/api/chat`).
/// Strictly enforces loopback hosts (`127.0.0.1` / `localhost` / `::1`) and refuses remote endpoints.
public struct OllamaProvider: LLMProvider, Sendable {
    public let config: OllamaConfig
    public let transport: any LLMHTTPTransport
    public let imageLoader: LLMImageDataLoader?

    public var id: String { config.id }
    public var capabilities: LLMCapabilities { config.capabilities }

    public init(
        config: OllamaConfig = OllamaConfig(),
        transport: any LLMHTTPTransport = URLSessionLLMHTTPTransport(allowLoopbackOnly: true),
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

    // MARK: - Loopback Enforcement & NDJSON Decoding

    private func executeStream(
        _ request: LLMRequest,
        continuation: AsyncThrowingStream<LLMChunk, Error>.Continuation,
    ) async throws {
        guard config.allowLocalLoopback else {
            throw KithDomainError(
                code: .securitySSRFBlocked, userFacingSummaryKey: "error.security.ssrf_blocked",
                diagnosticDetail: "Ollama local loopback access is explicitly disabled.",
            )
        }
        let endpoint = config.baseURL.appendingPathComponent("api/chat")
        try LLMProviderSupport.validateLoopbackOnlyURL(endpoint)

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try buildBody(for: request)

        let (http, byteStream) = try await transport.openByteStream(for: req)
        guard (200 ... 299).contains(http.statusCode) else {
            let errBody = try await LLMProviderSupport.readBoundedBody(from: byteStream)
            throw LLMProviderSupport.classifyHTTPFailure(statusCode: http.statusCode, body: errBody).toDomainError()
        }

        var lineBuffer = IncrementalLineBuffer()
        var callCounter = 0
        var completedEmitted = false

        for try await chunk in byteStream {
            for line in lineBuffer.append(chunk) {
                let done = try parseNDJSONLine(line, callCounter: &callCounter, continuation: continuation)
                if done { completedEmitted = true }
            }
        }
        if let tail = lineBuffer.finish(),
           try parseNDJSONLine(tail, callCounter: &callCounter, continuation: continuation) {
            completedEmitted = true
        }
        if !completedEmitted {
            continuation.yield(.completed(finishReason: "stop", usage: nil))
        }
    }

    private func buildBody(for request: LLMRequest) throws -> Data {
        let encodedMessages: [[String: Any]] = try request.messages.map { msg in
            var texts: [String] = []
            var images: [String] = []
            for part in msg.parts {
                switch part {
                case let .text(t): texts.append(t)
                case let .image(relPath, _):
                    guard let loader = imageLoader else {
                        throw LLMProviderFailure(
                            kind: .invalidResponse,
                            statusCode: nil,
                            detail: "Image loader unavailable.",
                        )
                        .toDomainError()
                    }
                    try images.append(loader(relPath).base64EncodedString())
                }
            }
            var dict: [String: Any] = ["role": msg.role.rawValue, "content": texts.joined()]
            if !images.isEmpty { dict["images"] = images }
            return dict
        }
        var body: [String: Any] = ["model": request.modelID, "messages": encodedMessages, "stream": true]
        var opts: [String: Any] = [:]
        if let temp = request.temperature { opts["temperature"] = temp }
        if let maxTok = request.maxOutputTokens { opts["num_predict"] = maxTok }
        if !opts.isEmpty { body["options"] = opts }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    private func parseNDJSONLine(
        _ rawLine: String,
        callCounter: inout Int,
        continuation: AsyncThrowingStream<LLMChunk, Error>.Continuation,
    ) throws -> Bool {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty,
              let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return false }

        if let msg = obj["message"] as? [String: Any] {
            if let thinking = msg["thinking"] as? String, !thinking.isEmpty {
                continuation.yield(.reasoningDelta(thinking))
            }
            if let content = msg["content"] as? String, !content.isEmpty {
                continuation.yield(.textDelta(content))
            }
            if let calls = msg["tool_calls"] as? [[String: Any]] {
                for call in calls {
                    guard let fn = call["function"] as? [String: Any],
                          let name = fn["name"] as? String else { continue }
                    callCounter += 1
                    let argsObj = fn["arguments"] ?? [String: Any]()
                    let argsData = try JSONSerialization.data(withJSONObject: argsObj, options: [.sortedKeys])
                    let argsJSON = String(bytes: argsData, encoding: .utf8) ?? "{}"
                    continuation.yield(.toolCall(id: "ollama-call-\(callCounter)", name: name, argumentsJSON: argsJSON))
                }
            }
        }

        if obj["done"] as? Bool == true {
            let usage = LLMTokenUsage(
                promptTokens: obj["prompt_eval_count"] as? Int ?? 0,
                cachedPromptTokens: 0,
                completionTokens: obj["eval_count"] as? Int ?? 0,
            )
            continuation.yield(.completed(finishReason: (obj["done_reason"] as? String) ?? "stop", usage: usage))
            return true
        }
        return false
    }
}
