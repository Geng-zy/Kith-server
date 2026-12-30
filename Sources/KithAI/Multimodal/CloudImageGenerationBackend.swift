// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Full-protocol cloud image generation backend (`OpenAI-compatible` / `Gemini Native` / `Seedream`)
/// with hop-by-hop `SSRFGuard`, Gemini header-only auth, Seedream `watermark: false`,
/// OpenAI 400 strip-parameter single retry, non-fallbackable moderation refusal, and 20 MB/magic CDN validation.
public struct CloudImageGenerationBackend: Sendable {
    private static let maxAPIResponseBytes = 24 * 1024 * 1024
    private static let maxRedirectHops = 5
    private static let moderationTokens: [String] = [
        "content_policy_violation",
        "prohibited_content",
        "safety",
        "moderation",
        "sensitive",
        "policy_violation",
        "nsfw",
    ]
    private static let stripParamTokens: [String] = [
        "unknown parameter",
        "unsupported",
        "unrecognized",
        "unexpected parameter",
        "quality",
        "style",
        "response_format",
        "negative_prompt",
    ]

    private let paths: KithPaths
    private let transport: any CloudImageHTTPTransport
    private let resolver: any HostResolver

    public init(
        paths: KithPaths,
        transport: any CloudImageHTTPTransport = URLSessionCloudImageHTTPTransport(),
        resolver: any HostResolver = SystemDNSResolver(),
    ) {
        self.paths = paths
        self.transport = transport
        self.resolver = resolver
    }

    public func generate(
        request: ImageGenerationRequest,
        decision: MediaRouteDecision,
        provider: CloudImageProviderConfig,
        fileManager: FileManager = .default,
    ) async throws -> ImageGenerationOutput {
        guard decision.selectedTrack == .cloudAPI else {
            throw CloudImageBackendError(
                domainError: KithDomainError(
                    code: .invalidContractFormat,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "CloudImageGenerationBackend requires a .cloudAPI MediaRouteDecision.",
                ),
                fallbackable: false,
            )
        }

        let sanitizedEndpoint = try validateAndSanitizeAPIEndpoint(provider: provider)
        let firstReq = try buildAPIRequest(
            endpointURL: sanitizedEndpoint,
            request: request,
            decision: decision,
            provider: provider,
            includeOptionalParameters: true,
        )
        var response = try await executeWithSSRFRedirects(
            request: firstReq,
            timeoutSeconds: 60,
            maxResponseBytes: Self.maxAPIResponseBytes,
        )

        if provider.kind == .openAICompatible,
           response.statusCode == 400,
           !Self.isModerationRefusal(body: response.body),
           Self.isUnsupportedOptionalParamError(body: response.body) {
            let strippedReq = try buildAPIRequest(
                endpointURL: sanitizedEndpoint,
                request: request,
                decision: decision,
                provider: provider,
                includeOptionalParameters: false,
            )
            response = try await executeWithSSRFRedirects(
                request: strippedReq,
                timeoutSeconds: 60,
                maxResponseBytes: Self.maxAPIResponseBytes,
            )
        }

        if Self.isModerationRefusal(body: response.body, statusCode: response.statusCode) {
            throw CloudImageBackendError(
                domainError: KithDomainError(
                    code: .providerUnavailable,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Cloud image provider refused prompt due to content moderation policy.",
                    isRetryable: false,
                ),
                httpStatusCode: response.statusCode,
                fallbackable: false,
            )
        }

        guard (200 ... 299).contains(response.statusCode) else {
            let retryable = response.statusCode >= 500 || response.statusCode == 429
            throw CloudImageBackendError(
                domainError: KithDomainError(
                    code: .providerUnavailable,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Cloud image API failed with HTTP \(response.statusCode).",
                    isRetryable: retryable,
                ),
                httpStatusCode: response.statusCode,
                fallbackable: retryable,
            )
        }

        let imageData = try await extractImageBytes(from: response.body, provider: provider)
        let (savedURL, mimeType) = try ImageMagicValidator.writeValidatedImage(
            imageData,
            requestID: request.requestID,
            paths: paths,
            fileManager: fileManager,
        )
        return ImageGenerationOutput(
            imageURL: savedURL,
            mimeType: mimeType,
            byteCount: Int64(imageData.count),
            track: .cloudAPI,
            appliedArguments: [provider.kind.rawValue, provider.model],
            wasReferenceImageDegraded: false,
            blindVisionHallucinationGuardNote: decision.blindVisionHallucinationGuardNote,
        )
    }

    // MARK: - Request Construction & Protocol Specialization

    private func validateAndSanitizeAPIEndpoint(provider: CloudImageProviderConfig) throws -> URL {
        _ = try SSRFGuard.validateURLSyntax(provider.endpointURL)
        if provider.kind == .geminiNative,
           let components = URLComponents(url: provider.endpointURL, resolvingAgainstBaseURL: true),
           let items = components.queryItems,
           items.contains(where: { $0.name.lowercased() == "key" || $0.name.lowercased() == "api_key" }) {
            throw CloudImageBackendError(
                domainError: KithDomainError(
                    code: .invalidContractFormat,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Gemini endpoint must not place API keys in URL query parameters.",
                ),
                fallbackable: false,
            )
        }
        return provider.endpointURL
    }

    private func buildAPIRequest(
        endpointURL: URL,
        request: ImageGenerationRequest,
        decision: MediaRouteDecision,
        provider: CloudImageProviderConfig,
        includeOptionalParameters: Bool,
    ) throws -> URLRequest {
        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let sizeString = "\(decision.alignedWidth)x\(decision.alignedHeight)"
        var payload: [String: Any]

        switch provider.kind {
        case .openAICompatible:
            urlRequest.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
            payload = [
                "model": provider.model,
                "prompt": request.prompt,
                "n": 1,
                "size": sizeString,
            ]
            if includeOptionalParameters {
                payload["response_format"] = "b64_json"
                if let quality = provider.optionalQuality { payload["quality"] = quality }
                if let style = provider.optionalStyle { payload["style"] = style }
                if let neg = request.negativePrompt, !neg.isEmpty { payload["negative_prompt"] = neg }
            }

        case .seedream:
            urlRequest.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
            payload = [
                "model": provider.model,
                "prompt": request.prompt,
                "size": sizeString,
                "watermark": false,
                "response_format": "url",
            ]
            if let neg = request.negativePrompt, !neg.isEmpty { payload["negative_prompt"] = neg }

        case .geminiNative:
            // Strictly header-only authentication (`x-goog-api-key`), zero URL query leakage.
            urlRequest.setValue(provider.apiKey, forHTTPHeaderField: "x-goog-api-key")
            payload = [
                "contents": [
                    ["parts": [["text": request.prompt]]],
                ],
                "generationConfig": [
                    "responseModalities": ["IMAGE"],
                ],
            ]
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return urlRequest
    }

    // MARK: - SSRF Redirect Loop & CDN Download

    private func executeWithSSRFRedirects(
        request: URLRequest,
        timeoutSeconds: TimeInterval,
        maxResponseBytes: Int,
    ) async throws -> CloudImageHTTPResponse {
        var currentRequest = request
        for _ in 0 ... Self.maxRedirectHops {
            guard let url = currentRequest.url else {
                throw KithDomainError(
                    code: .securitySSRFBlocked,
                    userFacingSummaryKey: "error.security.ssrf_blocked",
                    diagnosticDetail: "Request URL is missing.",
                )
            }
            _ = try await SSRFGuard.validateResolvedEndpoint(for: url, resolver: resolver)
            let response = try await transport.send(
                currentRequest,
                timeoutSeconds: timeoutSeconds,
                maxResponseBytes: maxResponseBytes,
            )

            guard [301, 302, 303, 307, 308].contains(response.statusCode),
                  let location = response.headerValue(named: "Location"),
                  let nextURL = URL(string: location, relativeTo: url)?.absoluteURL
            else {
                return response
            }

            let sanitizedHeaders = SSRFGuard.sanitizeHeadersForRedirect(
                from: url,
                to: nextURL,
                headers: currentRequest.allHTTPHeaderFields ?? [:],
            )
            var nextRequest = URLRequest(url: nextURL)
            nextRequest.httpMethod = response.statusCode == 303 ? "GET" : currentRequest.httpMethod
            nextRequest.httpBody = response.statusCode == 303 ? nil : currentRequest.httpBody
            nextRequest.allHTTPHeaderFields = sanitizedHeaders
            currentRequest = nextRequest
        }

        throw KithDomainError(
            code: .securitySSRFBlocked,
            userFacingSummaryKey: "error.security.ssrf_blocked",
            diagnosticDetail: "Exceeded maximum HTTP redirect hops (\(Self.maxRedirectHops)).",
        )
    }

    private func extractImageBytes(from body: Data, provider: CloudImageProviderConfig) async throws -> Data {
        guard let root = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Cloud image response is not a JSON object.",
            )
        }

        if let b64 = Self.extractBase64Image(from: root) {
            guard let decoded = Data(base64Encoded: b64, options: [.ignoreUnknownCharacters]) else {
                throw KithDomainError(
                    code: .invalidContractFormat,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Cloud image base64 payload failed decoding.",
                )
            }
            _ = try ImageMagicValidator.validateImageData(decoded)
            return decoded
        }

        if let rawURL = Self.extractCDNURL(from: root) {
            guard let cdnURL = URL(string: rawURL) else {
                throw KithDomainError(
                    code: .securitySSRFBlocked,
                    userFacingSummaryKey: "error.security.ssrf_blocked",
                    diagnosticDetail: "Malformed CDN image URL returned by cloud provider.",
                )
            }
            // Reject file:// or any non-HTTP(S) scheme before hitting network.
            _ = try SSRFGuard.validateURLSyntax(cdnURL)
            var getRequest = URLRequest(url: cdnURL)
            getRequest.httpMethod = "GET"
            let cdnResponse = try await executeWithSSRFRedirects(
                request: getRequest,
                timeoutSeconds: provider.cdnTimeoutSeconds,
                maxResponseBytes: ImageMagicValidator.maxImageBytes,
            )
            guard (200 ... 299).contains(cdnResponse.statusCode) else {
                throw CloudImageBackendError(
                    domainError: KithDomainError(
                        code: .providerUnavailable,
                        userFacingSummaryKey: "error.gentle.title",
                        diagnosticDetail: "CDN image download failed with HTTP \(cdnResponse.statusCode).",
                        isRetryable: cdnResponse.statusCode >= 500,
                    ),
                    httpStatusCode: cdnResponse.statusCode,
                    fallbackable: cdnResponse.statusCode >= 500,
                )
            }
            _ = try ImageMagicValidator.validateImageData(cdnResponse.body)
            return cdnResponse.body
        }

        throw KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "error.gentle.title",
            diagnosticDetail: "Cloud image response contained neither base64 data nor a valid image URL.",
        )
    }

    private static func extractBase64Image(from root: [String: Any]) -> String? {
        if let dataArray = root["data"] as? [[String: Any]],
           let b64 = dataArray.first?["b64_json"] as? String, !b64.isEmpty {
            return b64
        }
        if let candidates = root["candidates"] as? [[String: Any]],
           let content = candidates.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]] {
            for part in parts {
                if let inlineData = part["inlineData"] as? [String: Any],
                   let dataStr = inlineData["data"] as? String, !dataStr.isEmpty {
                    return dataStr
                }
            }
        }
        if let predictions = root["predictions"] as? [[String: Any]],
           let b64 = predictions.first?["bytesBase64Encoded"] as? String, !b64.isEmpty {
            return b64
        }
        return nil
    }

    private static func extractCDNURL(from root: [String: Any]) -> String? {
        if let dataArray = root["data"] as? [[String: Any]],
           let url = dataArray.first?["url"] as? String, !url.isEmpty {
            return url
        }
        return nil
    }

    private static func isModerationRefusal(body: Data, statusCode: Int = 400) -> Bool {
        guard let text = String(bytes: body, encoding: .utf8)?.lowercased(), !text.isEmpty else {
            return false
        }
        if (200 ... 299).contains(statusCode) {
            return text.contains("\"blockreason\"")
                || text.contains("\"prohibited_content\"")
                || text.contains("\"finishreason\":\"safety\"")
                || text.contains("\"finishreason\": \"safety\"")
        }
        return moderationTokens.contains(where: { text.contains($0) })
    }

    private static func isUnsupportedOptionalParamError(body: Data) -> Bool {
        guard let text = String(bytes: body, encoding: .utf8)?.lowercased() else { return false }
        return stripParamTokens.contains(where: { text.contains($0) })
    }
}
