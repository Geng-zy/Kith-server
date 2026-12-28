// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import Testing

private struct StubHTTPResponse: Sendable {
    let statusCode: Int
    let chunks: [Data]
}

private actor StubLLMTransport: LLMHTTPTransport {
    private var streamQueue: [StubHTTPResponse]
    private var dataQueue: [(Int, Data)]
    private(set) var recordedRequests: [URLRequest] = []

    init(streamQueue: [StubHTTPResponse] = [], dataQueue: [(Int, Data)] = []) {
        self.streamQueue = streamQueue
        self.dataQueue = dataQueue
    }

    func openByteStream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        recordedRequests.append(request)
        let next = streamQueue.isEmpty ? StubHTTPResponse(statusCode: 500, chunks: []) : streamQueue.removeFirst()
        let url = request.url ?? URL(string: "https://example.invalid")!
        let http = try #require(HTTPURLResponse(
            url: url,
            statusCode: next.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil,
        ))
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            for chunk in next.chunks { continuation.yield(chunk) }
            continuation.finish()
        }
        return (http, stream)
    }

    func data(for request: URLRequest) async throws -> (HTTPURLResponse, Data) {
        recordedRequests.append(request)
        let (code, payload) = dataQueue.isEmpty ? (500, Data()) : dataQueue.removeFirst()
        let url = request.url ?? URL(string: "https://example.invalid")!
        let http = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil))
        return (http, payload)
    }
}

@Suite("Three-Protocol Streaming LLMProviders (OpenAI / Gemini / Ollama)")
struct LLMProvidersTests {
    /// Splits `text` intentionally mid-character across multi-byte UTF-8 boundaries to verify `IncrementalLineBuffer`.
    private func splitMidUTF8(_ text: String, step: Int = 7) -> [Data] {
        let raw = Data(text.utf8)
        var chunks: [Data] = []
        var idx = 0
        while idx < raw.count {
            let end = min(idx + step, raw.count)
            chunks.append(raw.subdata(in: idx ..< end))
            idx = end
        }
        return chunks
    }

    // MARK: - 1. OpenAICompatibleProvider: Mid-UTF8 SSE, 400 Strip-Retry & /models Probe

    @Test
    func `OpenAICompatibleProvider decodes mid-UTF8 SSE reasoning, text, toolCall, cache usage, retries 400, and probes models`(
    ) async throws {
        let tc1 = "{\"choices\":[{\"delta\":{\"tool_calls\":["
            + "{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"set_reminder\",\"arguments\":\"{\\\"text\\\":\"}}]}}]}"
        let tc2 = "{\"choices\":[{\"delta\":{\"tool_calls\":["
            + "{\"index\":0,\"function\":{\"arguments\":\"\\\"吃拉面\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}"
        let sse = [
            "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"思考一下晚饭\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"今晚吃拉面吧🍜\"}}]}\n\n",
            "data: \(tc1)\n\n",
            "data: \(tc2)\n\n",
            "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":120,\"prompt_cache_hit_tokens\":80,\"completion_tokens\":25}}\n\n",
            "data: [DONE]\n\n",
        ].joined()

        let modelsJSON = Data("""
        {"data":[{"id":"deepseek-chat"},{"id":"deepseek-reasoner"}]}
        """.utf8)

        let transport = StubLLMTransport(
            streamQueue: [
                StubHTTPResponse(
                    statusCode: 400,
                    chunks: [Data("{\"error\":\"Unknown parameter: reasoning_effort\"}".utf8)],
                ),
                StubHTTPResponse(statusCode: 200, chunks: splitMidUTF8(sse, step: 5)),
            ],
            dataQueue: [(200, modelsJSON)],
        )

        let provider = try OpenAICompatibleProvider(
            config: OpenAICompatibleConfig(
                id: "deepseek", baseURL: #require(URL(string: "https://api.deepseek.com/v1")),
                apiKeyProvider: { "sk-test-token" }, isDeepSeekPreset: true,
            ),
            transport: transport,
        )

        let req = LLMRequest(
            requestID: "req-1", modelID: "deepseek-reasoner",
            messages: [LLMMessage(role: .user, parts: [.text("今晚吃什么")])],
            reasoningEffort: .medium,
        )
        var chunks: [LLMChunk] = []
        for try await chunk in provider.streamCompletion(req) { chunks.append(chunk) }

        #expect(chunks.contains(.reasoningDelta("思考一下晚饭")))
        #expect(chunks.contains(.textDelta("今晚吃拉面吧🍜")))
        #expect(chunks.contains(.toolCall(id: "call_1", name: "set_reminder", argumentsJSON: "{\"text\":\"吃拉面\"}")))
        #expect(chunks.contains(.completed(
            finishReason: "tool_calls",
            usage: LLMTokenUsage(promptTokens: 120, cachedPromptTokens: 80, completionTokens: 25),
        )))

        // Confirm first attempt carried reasoning_effort and second attempt stripped optional params on 400.
        let recorded = await transport.recordedRequests
        #expect(recorded.count == 2)
        let firstBody = try #require(recorded[0].httpBody.flatMap { String(bytes: $0, encoding: .utf8) })
        let secondBody = try #require(recorded[1].httpBody.flatMap { String(bytes: $0, encoding: .utf8) })
        #expect(firstBody.contains("reasoning_effort"))
        #expect(!secondBody.contains("reasoning_effort") && !secondBody.contains("stream_options"))
        #expect(recorded[0].value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-token")

        let probed = try await provider.probeModels()
        #expect(probed.map(\.id) == ["deepseek-chat", "deepseek-reasoner"])
        #expect(probed[0].supportsVision == true && probed[1].supportsReasoningEffort == true)
    }

    // MARK: - 2. GeminiNativeProvider: Header-Only Key Security & SSE Decoding

    @Test
    func `GeminiNativeProvider sends key strictly in x-goog-api-key header with zero URL query key and decodes SSE`(
    ) async throws {
        let gemChunk2 = "{\"candidates\":[{\"content\":{\"parts\":["
            + "{\"text\":\"好的，我记下来啦\"},"
            + "{\"functionCall\":{\"name\":\"set_reminder\",\"args\":{\"when\":\"+15m\"}}}]},"
            + "\"finishReason\":\"STOP\"}],"
            + "\"usageMetadata\":{\"promptTokenCount\":200,\"cachedContentTokenCount\":150,\"candidatesTokenCount\":30}}"
        let geminiSSE = [
            "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"先分析意图\",\"thought\":true}]}}]}\n\n",
            "data: \(gemChunk2)\n\n",
        ].joined()

        let transport = StubLLMTransport(streamQueue: [
            StubHTTPResponse(statusCode: 200, chunks: splitMidUTF8(geminiSSE, step: 9)),
        ])
        let provider = GeminiNativeProvider(
            config: GeminiNativeConfig(apiKeyProvider: { "AIza-secret-header-key" }),
            transport: transport,
        )

        var chunks: [LLMChunk] = []
        for try await chunk in provider.streamCompletion(LLMRequest(
            requestID: "g-1", modelID: "gemini-2.5-flash",
            messages: [
                LLMMessage(role: .system, parts: [.text("你是温柔的伴侣")]),
                LLMMessage(role: .user, parts: [.text("十五分钟后提醒我")]),
            ],
        )) { chunks.append(chunk) }

        let req = try #require(await transport.recordedRequests.first)
        let urlString = req.url?.absoluteString ?? ""
        #expect(!urlString.contains("key="))
        #expect(urlString.contains("alt=sse"))
        #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "AIza-secret-header-key")

        #expect(chunks.contains(.reasoningDelta("先分析意图")))
        #expect(chunks.contains(.textDelta("好的，我记下来啦")))
        #expect(chunks.contains(.toolCall(
            id: "gemini-call-1",
            name: "set_reminder",
            argumentsJSON: "{\"when\":\"+15m\"}",
        )))
        #expect(chunks.contains(.completed(
            finishReason: "STOP",
            usage: LLMTokenUsage(promptTokens: 200, cachedPromptTokens: 150, completionTokens: 30),
        )))
    }

    // MARK: - 3. OllamaProvider: Loopback Guard & NDJSON Streaming

    @Test
    func `OllamaProvider decodes NDJSON streaming chunks and blocks non-loopback remote or LAN hosts`(
    ) async throws {
        let ndjson = [
            "{\"message\":{\"role\":\"assistant\",\"thinking\":\"本机推理中\",\"content\":\"\"},\"done\":false}\n",
            "{\"message\":{\"role\":\"assistant\",\"content\":\"本机回复你好呀\"},\"done\":false}\n",
            "{\"message\":{\"role\":\"assistant\",\"content\":\"\"},\"done\":true,\"done_reason\":\"stop\",\"prompt_eval_count\":64,\"eval_count\":18}\n",
        ].joined()

        let transport = StubLLMTransport(streamQueue: [
            StubHTTPResponse(statusCode: 200, chunks: splitMidUTF8(ndjson, step: 6)),
        ])
        let localProvider = OllamaProvider(transport: transport)
        var chunks: [LLMChunk] = []
        for try await chunk in localProvider.streamCompletion(LLMRequest(
            requestID: "o-1", modelID: "qwen3:8b",
            messages: [LLMMessage(role: .user, parts: [.text("你好")])],
        )) { chunks.append(chunk) }

        #expect(chunks.contains(.reasoningDelta("本机推理中")))
        #expect(chunks.contains(.textDelta("本机回复你好呀")))
        #expect(chunks.contains(.completed(
            finishReason: "stop",
            usage: LLMTokenUsage(promptTokens: 64, cachedPromptTokens: 0, completionTokens: 18),
        )))

        // Non-loopback LAN or public host MUST be rejected with .securitySSRFBlocked before sending.
        for badHost in ["http://192.168.1.50:11434", "http://example.com:11434"] {
            let badTransport = StubLLMTransport()
            let badProvider = try OllamaProvider(
                config: OllamaConfig(baseURL: #require(URL(string: badHost))),
                transport: badTransport,
            )
            do {
                for try await _ in badProvider.streamCompletion(LLMRequest(
                    requestID: "o-bad", modelID: "qwen3:8b",
                    messages: [LLMMessage(role: .user, parts: [.text("ping")])],
                )) {}
                Issue.record("Expected SSRF block for non-loopback Ollama host \(badHost)")
            } catch let err as KithDomainError {
                #expect(err.code == .securitySSRFBlocked)
            }
            #expect(await badTransport.recordedRequests.isEmpty)
        }
    }
}
