// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore

/// Configuration for `OpenAICompatibleProvider` (DeepSeek, OpenRouter, or custom OpenAI-compatible APIs).
public struct OpenAICompatibleConfig: Sendable, Equatable {
    public let id: String
    public let baseURL: URL
    public let apiKeyProvider: @Sendable () async throws -> String
    public let capabilities: LLMCapabilities
    public let isDeepSeekPreset: Bool
    public let customOffReasoningValue: String?

    public init(
        id: String,
        baseURL: URL,
        apiKeyProvider: @escaping @Sendable () async throws -> String,
        capabilities: LLMCapabilities = LLMCapabilities(
            supportsVision: true,
            supportsStreaming: true,
            supportsReasoningEffort: true,
            supportsStructuredOutput: true,
            maxContextTokens: 128_000,
            maxOutputTokens: 8192,
        ),
        isDeepSeekPreset: Bool = false,
        customOffReasoningValue: String? = nil,
    ) {
        self.id = id
        self.baseURL = baseURL
        self.apiKeyProvider = apiKeyProvider
        self.capabilities = capabilities
        self.isDeepSeekPreset = isDeepSeekPreset
        self.customOffReasoningValue = customOffReasoningValue
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.baseURL == rhs.baseURL
            && lhs.capabilities == rhs.capabilities
            && lhs.isDeepSeekPreset == rhs.isDeepSeekPreset
            && lhs.customOffReasoningValue == rhs.customOffReasoningValue
    }
}

/// Native Swift 6 streaming `LLMProvider` for OpenAI-compatible Chat Completions endpoints.
public struct OpenAICompatibleProvider: LLMProvider, Sendable {
    public let config: OpenAICompatibleConfig
    public let transport: any LLMHTTPTransport
    public let imageLoader: LLMImageDataLoader?

    public var id: String { config.id }
    public var capabilities: LLMCapabilities { config.capabilities }

    public init(
        config: OpenAICompatibleConfig,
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

    /// Queries `GET /models` and classifies discovered models for vision and reasoning-effort presets.
    public func probeModels() async throws -> [ProbedModelDescriptor] {
        let endpoint = config.baseURL.appendingPathComponent("models")
        _ = try SSRFGuard.validateURLSyntax(endpoint)
        let apiKey = try await config.apiKeyProvider()
        var req = URLRequest(url: endpoint)
        req.httpMethod = "GET"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (http, data) = try await transport.data(for: req)
        guard (200 ... 299).contains(http.statusCode) else {
            throw LLMProviderSupport.classifyHTTPFailure(statusCode: http.statusCode, body: data).toDomainError()
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            throw LLMProviderFailure(
                kind: .invalidResponse,
                statusCode: http.statusCode,
                detail: "Malformed /models response.",
            )
            .toDomainError()
        }
        return list.compactMap { item -> ProbedModelDescriptor? in
            guard let modelID = item["id"] as? String, !modelID.isEmpty else { return nil }
            let lower = modelID.lowercased()
            let vision = config.isDeepSeekPreset || lower.contains("vision") || lower.contains("-vl")
                || lower.contains("gpt-4o") || lower.contains("gpt-4.1") || lower.contains("gpt-5")
                || lower.contains("gemini") || lower.contains("deepseek")
            let reasoning = lower.contains("reasoner") || lower.contains("r1") || lower.contains("thinking")
                || lower.contains("o1") || lower.contains("o3") || lower.contains("o4") || lower.contains("gpt-5")
            return ProbedModelDescriptor(id: modelID, supportsVision: vision, supportsReasoningEffort: reasoning)
        }
    }

    // MARK: - Streaming Execution & 400 Strip-Parameter Retry

    private func executeStream(
        _ request: LLMRequest,
        continuation: AsyncThrowingStream<LLMChunk, Error>.Continuation,
    ) async throws {
        let endpoint = config.baseURL.appendingPathComponent("chat/completions")
        _ = try SSRFGuard.validateURLSyntax(endpoint)
        let apiKey = try await config.apiKeyProvider()

        let (initialReq, hadOptionalParams) = try buildURLRequest(
            endpoint: endpoint, apiKey: apiKey, request: request, includeOptionalParams: true,
        )
        var (http, byteStream) = try await transport.openByteStream(for: initialReq)

        if http.statusCode == 400, hadOptionalParams {
            let errBody = try await LLMProviderSupport.readBoundedBody(from: byteStream)
            let failure = LLMProviderSupport.classifyHTTPFailure(statusCode: http.statusCode, body: errBody)
            guard failure.kind == .unsupportedParameter else { throw failure.toDomainError() }
            let (retryReq, _) = try buildURLRequest(
                endpoint: endpoint, apiKey: apiKey, request: request, includeOptionalParams: false,
            )
            (http, byteStream) = try await transport.openByteStream(for: retryReq)
        }

        guard (200 ... 299).contains(http.statusCode) else {
            let errBody = try await LLMProviderSupport.readBoundedBody(from: byteStream)
            throw LLMProviderSupport.classifyHTTPFailure(statusCode: http.statusCode, body: errBody).toDomainError()
        }

        var lineBuffer = IncrementalLineBuffer()
        var pendingTools: [Int: (id: String, name: String, args: String)] = [:]
        var lastFinishReason = "stop"
        var lastUsage: LLMTokenUsage?

        var sawDone = false
        for try await chunk in byteStream {
            for line in lineBuffer.append(chunk) {
                let done = try parseSSELine(
                    line, pendingTools: &pendingTools, lastFinishReason: &lastFinishReason,
                    lastUsage: &lastUsage, continuation: continuation,
                )
                if done { sawDone = true; break }
            }
            if sawDone { break }
        }
        if !sawDone, let tail = lineBuffer.finish() {
            _ = try parseSSELine(
                tail, pendingTools: &pendingTools, lastFinishReason: &lastFinishReason,
                lastUsage: &lastUsage, continuation: continuation,
            )
        }
        for idx in pendingTools.keys.sorted() {
            if let call = pendingTools[idx], !call.name.isEmpty {
                continuation.yield(.toolCall(id: call.id, name: call.name, argumentsJSON: call.args))
            }
        }
        continuation.yield(.completed(finishReason: lastFinishReason, usage: lastUsage))
    }

    private func buildURLRequest(
        endpoint: URL, apiKey: String, request: LLMRequest, includeOptionalParams: Bool,
    ) throws -> (URLRequest, Bool) {
        var payload: [String: Any] = try [
            "model": request.modelID,
            "messages": encodeMessages(request.messages),
            "stream": true,
        ]
        var usedOptional = false
        if includeOptionalParams {
            payload["stream_options"] = ["include_usage": true]
            usedOptional = true
            if let effort = request.reasoningEffort, config.capabilities.supportsReasoningEffort {
                if effort == .none {
                    if let customOff = config.customOffReasoningValue, !customOff.isEmpty {
                        payload["reasoning_effort"] = customOff
                    }
                } else {
                    payload["reasoning_effort"] = effort.rawValue
                }
            }
        }
        if let temp = request.temperature { payload["temperature"] = temp }
        if let maxTok = request.maxOutputTokens { payload["max_tokens"] = maxTok }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return (req, usedOptional)
    }

    private func encodeMessages(_ messages: [LLMMessage]) throws -> [[String: Any]] {
        try messages.map { msg in
            var dict: [String: Any] = ["role": msg.role.rawValue]
            if let name = msg.name { dict["name"] = name }
            if let callID = msg.toolCallID { dict["tool_call_id"] = callID }
            let hasImage = msg.parts.contains { if case .image = $0 { return true }; return false }
            if !hasImage {
                dict["content"] = msg.parts.compactMap { if case let .text(t) = $0 { return t }; return nil }.joined()
            } else {
                var arr: [[String: Any]] = []
                for part in msg.parts {
                    switch part {
                    case let .text(t): arr.append(["type": "text", "text": t])
                    case let .image(relPath, mime):
                        guard let loader = imageLoader else {
                            throw LLMProviderFailure(
                                kind: .invalidResponse, statusCode: nil, detail: "Image loader unavailable.",
                            ).toDomainError()
                        }
                        let b64 = try loader(relPath).base64EncodedString()
                        arr.append(["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(b64)"]])
                    }
                }
                dict["content"] = arr
            }
            return dict
        }
    }

    private func parseSSELine(
        _ rawLine: String,
        pendingTools: inout [Int: (id: String, name: String, args: String)],
        lastFinishReason: inout String,
        lastUsage: inout LLMTokenUsage?,
        continuation: AsyncThrowingStream<LLMChunk, Error>.Continuation,
    ) throws -> Bool {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("data:") else { return false }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return true }
        guard !payload.isEmpty,
              let obj = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            return false
        }
        if let usageObj = obj["usage"] as? [String: Any] {
            let prompt = usageObj["prompt_tokens"] as? Int ?? 0
            let completion = usageObj["completion_tokens"] as? Int ?? 0
            let detailsCached = (usageObj["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
            let deepSeekCached = usageObj["prompt_cache_hit_tokens"] as? Int
            lastUsage = LLMTokenUsage(
                promptTokens: prompt, cachedPromptTokens: detailsCached ?? deepSeekCached ?? 0,
                completionTokens: completion,
            )
        }
        guard let choices = obj["choices"] as? [[String: Any]], let first = choices.first else { return false }
        if let reason = first["finish_reason"] as? String, !reason.isEmpty { lastFinishReason = reason }
        guard let delta = first["delta"] as? [String: Any] else { return false }
        if let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String),
           !reasoning.isEmpty {
            continuation.yield(.reasoningDelta(reasoning))
        }
        if let text = delta["content"] as? String, !text.isEmpty {
            continuation.yield(.textDelta(text))
        }
        if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
            for tc in toolCalls {
                let idx = tc["index"] as? Int ?? 0
                var entry = pendingTools[idx] ?? (id: "call-\(idx)", name: "", args: "")
                if let callID = tc["id"] as? String, !callID.isEmpty { entry.id = callID }
                if let fn = tc["function"] as? [String: Any] {
                    if let name = fn["name"] as? String { entry.name += name }
                    if let args = fn["arguments"] as? String { entry.args += args }
                }
                pendingTools[idx] = entry
            }
        }
        return false
    }
}
