// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Endpoint and credential configuration for an OpenAI-compatible or custom cloud streaming TTS provider.
public struct CloudTTSEndpointConfig: Sendable, Equatable, Codable {
    public let providerID: String
    public let baseURL: URL
    public let modelID: String
    public let defaultVoiceID: String
    public let responseFormat: String
    public let sampleRate: Int
    public let secretKey: String
    public let allowLoopback: Bool

    public init(
        providerID: String,
        baseURL: URL,
        modelID: String,
        defaultVoiceID: String,
        responseFormat: String = "pcm",
        sampleRate: Int = 24000,
        secretKey: String,
        allowLoopback: Bool = false,
    ) {
        self.providerID = providerID
        self.baseURL = baseURL
        self.modelID = modelID
        self.defaultVoiceID = defaultVoiceID
        self.responseFormat = responseFormat
        self.sampleRate = max(8000, sampleRate)
        self.secretKey = secretKey
        self.allowLoopback = allowLoopback
    }

    public var endpointDescriptor: EndpointDescriptor {
        EndpointDescriptor(provider: providerID, baseURL: baseURL.absoluteString)
    }

    public var speechEndpointURL: URL {
        if baseURL.path.lowercased().hasSuffix("/audio/speech") {
            return baseURL
        }
        return baseURL.appendingPathComponent("audio/speech")
    }
}

/// Enforces endpoint-change secret isolation during unsaved draft TTS preview tests.
public enum CloudTTSSecretResolver: Sendable {
    /// Resolves the credential for a draft TTS preview call.
    /// Hard-rejects `.unchanged` whenever `draftEndpoint` differs from `savedEndpoint` so old keys
    /// are never leaked to a newly typed endpoint before saving.
    public static func resolveSecretForPreview(
        savedEndpoint: EndpointDescriptor?,
        draftEndpoint: EndpointDescriptor,
        patch: SecretPatchValue,
        secretKey: String,
        store: any SecretStore,
    ) async throws -> String? {
        let endpointChanged = savedEndpoint.map { !$0.isEquivalent(to: draftEndpoint) } ?? false

        switch patch {
        case let .set(newSecret):
            return newSecret
        case .clear:
            return nil
        case .unchanged:
            if endpointChanged {
                throw KithDomainError(
                    code: .invalidContractFormat,
                    userFacingSummaryKey: "voice.tts.endpoint_secret_required",
                    diagnosticDetail: "Refusing to reuse saved secret after changing TTS endpoint.",
                )
            }
            return try await store.get(forKey: secretKey)
        }
    }
}

/// Injectable HTTP transport protocol enabling 100% offline deterministic testing of CloudStreamingTTSEngine.
public protocol CloudTTSHTTPTransport: Sendable {
    func sendSpeechRequest(_ request: URLRequest) async throws -> (HTTPURLResponse, Data)
}

/// Production URLSession cloud TTS transport enforcing redirect SSRF validation and credential stripping.
public struct URLSessionCloudTTSHTTPTransport: CloudTTSHTTPTransport, Sendable {
    private let allowLoopback: Bool
    private let hostResolver: any HostResolver

    public init(allowLoopback: Bool = false, hostResolver: any HostResolver = SystemDNSResolver()) {
        self.allowLoopback = allowLoopback
        self.hostResolver = hostResolver
    }

    public func sendSpeechRequest(_ request: URLRequest) async throws -> (HTTPURLResponse, Data) {
        let delegate = CloudTTSRedirectGuardDelegate(allowLoopback: allowLoopback, resolver: hostResolver)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.tts.network_error",
                diagnosticDetail: "Cloud TTS returned non-HTTP response.",
            )
        }
        return (http, data)
    }
}

/// SSRF-hardened cloud streaming TTS engine supporting draft preview key isolation and WAV/PCM16 decoding.
public actor CloudStreamingTTSEngine: StreamingTTSEngine {
    public nonisolated let engineID: String
    public nonisolated let kind: VoiceEngineKind = .cloudStreamingTTS

    private var config: CloudTTSEndpointConfig
    private let secretStore: any SecretStore
    private let customTransport: (any CloudTTSHTTPTransport)?
    private let hostResolver: any HostResolver
    private let chunkFrameCount: Int

    public init(
        config: CloudTTSEndpointConfig,
        secretStore: any SecretStore,
        transport: (any CloudTTSHTTPTransport)? = nil,
        hostResolver: any HostResolver = SystemDNSResolver(),
        chunkFrameCount: Int = 4800,
    ) {
        engineID = config.providerID
        self.config = config
        self.secretStore = secretStore
        customTransport = transport
        self.hostResolver = hostResolver
        self.chunkFrameCount = max(256, chunkFrameCount)
    }

    public func updateConfig(_ newConfig: CloudTTSEndpointConfig) {
        config = newConfig
    }

    public nonisolated func synthesizeStream(_ request: TTSSynthesisRequest)
        -> AsyncThrowingStream<TTSAudioChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let chunks = try await self.synthesizeSavedConfig(request: request)
                    for chunk in chunks {
                        try Task.checkCancellation()
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Executes an unsaved draft TTS preview strictly enforcing `CloudTTSSecretResolver` endpoint isolation.
    public func previewWithDraft(
        config draftConfig: CloudTTSEndpointConfig,
        savedEndpoint: EndpointDescriptor?,
        draftPatch: SecretPatchValue,
        request: TTSSynthesisRequest,
        store: any SecretStore,
    ) async throws -> [TTSAudioChunk] {
        let resolvedKey = try await CloudTTSSecretResolver.resolveSecretForPreview(
            savedEndpoint: savedEndpoint,
            draftEndpoint: draftConfig.endpointDescriptor,
            patch: draftPatch,
            secretKey: draftConfig.secretKey,
            store: store,
        )
        return try await executeSpeechSynthesis(config: draftConfig, apiKey: resolvedKey, request: request)
    }

    public func unload() async {}

    // MARK: - Execution Helpers

    private func synthesizeSavedConfig(request: TTSSynthesisRequest) async throws -> [TTSAudioChunk] {
        let activeConfig = config
        let apiKey = try await secretStore.get(forKey: activeConfig.secretKey)
        return try await executeSpeechSynthesis(config: activeConfig, apiKey: apiKey, request: request)
    }

    private func executeSpeechSynthesis(
        config activeConfig: CloudTTSEndpointConfig,
        apiKey: String?,
        request: TTSSynthesisRequest,
    ) async throws -> [TTSAudioChunk] {
        let speechURL = activeConfig.speechEndpointURL
        try await Self.validateSpeechURL(
            speechURL,
            allowLoopback: activeConfig.allowLoopback,
            resolver: hostResolver,
        )

        var httpRequest = URLRequest(url: speechURL)
        httpRequest.httpMethod = "POST"
        httpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            httpRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let body = CloudTTSSpeechPayload(
            model: activeConfig.modelID,
            input: request.text,
            voice: request.voiceID ?? activeConfig.defaultVoiceID,
            responseFormat: activeConfig.responseFormat,
            speed: request.speedMultiplier,
        )
        httpRequest.httpBody = try JSONEncoder().encode(body)

        let activeTransport = customTransport ?? URLSessionCloudTTSHTTPTransport(
            allowLoopback: activeConfig.allowLoopback,
            hostResolver: hostResolver,
        )
        let (response, data) = try await activeTransport.sendSpeechRequest(httpRequest)
        guard (200 ... 299).contains(response.statusCode) else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.tts.http_error",
                diagnosticDetail: "Cloud TTS endpoint returned HTTP \(response.statusCode).",
                isRetryable: response.statusCode >= 500 || response.statusCode == 429,
            )
        }
        try VoiceAudioPayloadDecoder.assertNotDisguisedHTML(
            data: data,
            contentType: response.value(forHTTPHeaderField: "Content-Type"),
        )
        return try VoiceAudioPayloadDecoder.decodeToPCMChunks(
            data: data,
            format: activeConfig.responseFormat,
            fallbackSampleRate: activeConfig.sampleRate,
            sentenceIndex: request.sentenceIndex,
            providerID: activeConfig.providerID,
            chunkFrameCount: chunkFrameCount,
        )
    }

    static func validateSpeechURL(
        _ url: URL,
        allowLoopback: Bool,
        resolver: any HostResolver,
    ) async throws {
        if allowLoopback, isExplicitLoopbackURL(url) {
            return
        }
        _ = try await SSRFGuard.validateResolvedEndpoint(for: url, resolver: resolver)
    }

    private static func isExplicitLoopbackURL(_ url: URL) -> Bool {
        let raw = url.absoluteString
        let hasControl = raw.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || (0x80 ... 0x9F).contains(scalar.value)
        }
        guard !hasControl, url.user == nil, url.password == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil, components.password == nil,
              let host = components.host?.lowercased()
        else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }
}

private struct CloudTTSSpeechPayload: Encodable {
    let model: String
    let input: String
    let voice: String
    let responseFormat: String
    let speed: Double

    enum CodingKeys: String, CodingKey {
        case model, input, voice, speed
        case responseFormat = "response_format"
    }
}

private final class CloudTTSRedirectGuardDelegate: NSObject, URLSessionTaskDelegate {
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
            try await CloudStreamingTTSEngine.validateSpeechURL(
                targetURL,
                allowLoopback: allowLoopback,
                resolver: resolver,
            )
        } catch {
            return nil
        }
        var sanitized = request
        sanitized.allHTTPHeaderFields = SSRFGuard.sanitizeHeadersForRedirect(
            from: originalURL,
            to: targetURL,
            headers: request.allHTTPHeaderFields ?? [:],
        )
        return sanitized
    }
}
