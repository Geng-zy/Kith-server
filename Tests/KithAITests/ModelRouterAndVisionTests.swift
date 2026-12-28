// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreGraphics
import Foundation
import ImageIO
import KithAI
import KithContracts
import KithCore
import Testing
import UniformTypeIdentifiers

private actor ScriptedLLMProvider: LLMProvider {
    nonisolated let id: String
    nonisolated let capabilities: LLMCapabilities
    private var behaviors: [Result<[LLMChunk], Error>]
    private(set) var receivedRequests: [LLMRequest] = []

    init(id: String, behaviors: [Result<[LLMChunk], Error>]) {
        self.id = id
        capabilities = LLMCapabilities(supportsVision: true, maxContextTokens: 128_000, maxOutputTokens: 4096)
        self.behaviors = behaviors
    }

    private func nextOutcome(for request: LLMRequest) -> Result<[LLMChunk], Error> {
        receivedRequests.append(request)
        return behaviors.isEmpty ? .success([.completed(finishReason: "stop", usage: nil)]) : behaviors.removeFirst()
    }

    nonisolated func streamCompletion(_ request: LLMRequest) -> AsyncThrowingStream<LLMChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let outcome = await self.nextOutcome(for: request)
                switch outcome {
                case let .success(chunks):
                    for chunk in chunks { continuation.yield(chunk) }
                    continuation.finish()
                case let .failure(error):
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@Suite("SSRF Redirect Hardening, Four-Role ModelRouter & Native ImageIO Vision Suite")
struct ModelRouterAndVisionTests {
    private func makeSolidPNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ))
        ctx.setFillColor(red: 0.25, green: 0.55, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func makeAnimatedGIF(frameCount: Int, width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(
            data,
            UTType.gif.identifier as CFString,
            frameCount,
            nil,
        ))
        let gifProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
        CGImageDestinationSetProperties(dest, gifProps as CFDictionary)
        for idx in 0 ..< frameCount {
            let ctx = try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ))
            ctx.setFillColor(red: idx == 0 ? 0.9 : 0.2, green: 0.4, blue: 0.6, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let img = try #require(ctx.makeImage())
            let frameProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]]
            CGImageDestinationAddImage(dest, img, frameProps as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    // MARK: - 1. SSRF Redirect Cross-Origin x-goog-api-key Stripping

    @Test
    func `SSRFGuard strips x-goog-api-key on cross-origin redirect and preserves it on same-origin redirect`() throws {
        let origin = try #require(URL(string: "https://generativelanguage.googleapis.com/v1beta/models"))
        let sameOrigin = try #require(URL(string: "https://generativelanguage.googleapis.com/v1beta/other"))
        let crossOrigin = try #require(URL(string: "https://evil.example.com/steal"))
        let headers = ["x-goog-api-key": "AIza-secret", "Accept": "text/event-stream"]

        let sameSanitized = SSRFGuard.sanitizeHeadersForRedirect(from: origin, to: sameOrigin, headers: headers)
        #expect(sameSanitized["x-goog-api-key"] == "AIza-secret")

        let crossSanitized = SSRFGuard.sanitizeHeadersForRedirect(from: origin, to: crossOrigin, headers: headers)
        #expect(crossSanitized["x-goog-api-key"] == nil && crossSanitized["Accept"] == "text/event-stream")
    }

    // MARK: - 2. ModelRouter Four Roles, Image-Strip Retry, Text Refusal & Fallback

    @Test
    func `ModelRouter enforces desktop override isolation, group economy, sensitive image strip retry, text refusal halt, and transient fallback`(
    ) async throws {
        let sensitiveImgErr = LLMProviderFailure(kind: .sensitiveImageRejected, statusCode: 400, detail: "image policy")
            .toDomainError()
        let textRefusalErr = LLMProviderFailure(kind: .textContentRefused, statusCode: 400, detail: "text policy")
            .toDomainError()
        let transient503 = LLMProviderFailure(kind: .transientNetwork, statusCode: 503, detail: "upstream 503")
            .toDomainError()

        let primary = ScriptedLLMProvider(id: "primary", behaviors: [
            .failure(sensitiveImgErr),
            .success([.textDelta("剥图后正常回复"), .completed(finishReason: "stop", usage: nil)]),
            .failure(textRefusalErr),
            .failure(transient503),
        ])
        let economy = ScriptedLLMProvider(id: "economy", behaviors: [
            .success([.textDelta("群聊省钱脑回复"), .completed(finishReason: "stop", usage: nil)]),
        ])
        let fallback = ScriptedLLMProvider(id: "fallback", behaviors: [
            .success([.textDelta("备用引擎接管成功"), .completed(finishReason: "stop", usage: nil)]),
        ])
        let capsule = ScriptedLLMProvider(id: "capsule", behaviors: [
            .success([.textDelta("桌面临时胶囊回复"), .completed(finishReason: "stop", usage: nil)]),
        ])

        let router = ModelRouter(
            primary: ModelRouteTarget(role: .primary, provider: primary, modelID: "deepseek-chat"),
            groupEconomy: ModelRouteTarget(role: .groupEconomy, provider: economy, modelID: "deepseek-lite"),
            fallback: ModelRouteTarget(role: .fallback, provider: fallback, modelID: "gemini-flash"),
        )

        // Desktop capsule override only affects target desktop sessionID, never mutating primary or other sessions.
        await router.setDesktopSessionOverride(
            ModelRouteTarget(role: .desktopSessionOverride, provider: capsule, modelID: "deepseek-reasoner"),
            forSessionID: "desk-1",
        )
        let deskCtx = ModelRouteContext(sessionID: "desk-1", isDesktopSession: true, isGroupChat: false)
        let otherDeskCtx = ModelRouteContext(sessionID: "desk-2", isDesktopSession: true, isGroupChat: false)
        let groupCtx = ModelRouteContext(sessionID: "grp-1", isDesktopSession: false, isGroupChat: true)

        #expect(await router.resolveTarget(for: deskCtx).role == .desktopSessionOverride)
        #expect(await router.resolveTarget(for: otherDeskCtx).role == .primary)
        #expect(await router.resolveTarget(for: groupCtx).role == .groupEconomy)

        let groupRes = try await router.executeWithRouting(
            request: LLMRequest(
                requestID: "r-grp",
                modelID: "x",
                messages: [LLMMessage(role: .user, parts: [.text("hi")])],
            ),
            context: groupCtx,
        )
        #expect(groupRes.selection.role == .groupEconomy && groupRes.chunks.contains(.textDelta("群聊省钱脑回复")))

        // Sensitive image rejection -> strips images and retries once on SAME primary provider.
        let imgReq = LLMRequest(
            requestID: "r-img", modelID: "x",
            messages: [LLMMessage(
                role: .user,
                parts: [.text("看图"), .image(relativePath: "a.png", mimeType: "image/png")],
            )],
        )
        let strippedRes = try await router.executeWithRouting(request: imgReq, context: otherDeskCtx)
        #expect(strippedRes.strippedSensitiveImages == true && strippedRes.usedFallback == false)
        #expect(strippedRes.chunks.contains(.textDelta("剥图后正常回复")))

        // Text content refusal -> halts immediately with forbidMemoryIngestion == true and NEVER calls fallback.
        do {
            _ = try await router.executeWithRouting(
                request: LLMRequest(
                    requestID: "r-ref",
                    modelID: "x",
                    messages: [LLMMessage(role: .user, parts: [.text("bad")])],
                ),
                context: otherDeskCtx,
            )
            Issue.record("Expected ModelRouteRefusalError on text policy refusal")
        } catch let refusal as ModelRouteRefusalError {
            #expect(refusal.forbidMemoryIngestion == true)
        }
        #expect(await fallback.receivedRequests.isEmpty)

        // Retryable 503 -> switches seamlessly to fallback.
        let fbRes = try await router.executeWithRouting(
            request: LLMRequest(
                requestID: "r-503",
                modelID: "x",
                messages: [LLMMessage(role: .user, parts: [.text("hello")])],
            ),
            context: otherDeskCtx,
        )
        #expect(fbRes.usedFallback == true && fbRes.selection.role == .fallback)
        #expect(fbRes.chunks.contains(.textDelta("备用引擎接管成功")))
    }

    // MARK: - 3. Native ImageIO: Zero Unnecessary Shrink, Tall Screenshot Tiling & Animated/Corrupt Handling

    @Test
    func `NativeVisionImagePreprocessor preserves small images, tiles tall screenshots with overlap, and handles GIF and corrupt bytes`(
    ) throws {
        // 3a. Small 640x480 image under deepSeekLowBudget MUST stay verbatim (zero unnecessary downscale).
        let smallPNG = try makeSolidPNG(width: 640, height: 480)
        let smallRes = NativeVisionImagePreprocessor.preprocess(rawImages: [smallPNG], budget: .deepSeekLowBudget)
        #expect(smallRes.images.count == 1)
        #expect(smallRes.images[0].width == 640 && smallRes.images[0].height == 480)
        #expect(smallRes.images[0].data == smallPNG && smallRes.totalEstimatedTokens > 0)

        // 3b. Tall screenshot 800x3200 (aspect 4.0) MUST slice into >= 3 overlapping tiles with aspect <= 2.5.
        let tallPNG = try makeSolidPNG(width: 800, height: 3200)
        let tallRes = NativeVisionImagePreprocessor.preprocess(rawImages: [tallPNG], budget: .deepSeekLowBudget)
        #expect(tallRes.images.count >= 3)
        for (idx, tile) in tallRes.images.enumerated() {
            #expect(tile.tileIndex == idx && tile.totalTiles == tallRes.images.count)
            #expect(Double(tile.height) / Double(tile.width) <= 2.5)
            #expect(tile.estimatedTokens > 0)
            #expect(CGImageSourceCreateWithData(tile.data as CFData, nil) != nil)
        }

        // 3c. Animated 2-frame GIF detected + corrupt bytes handled gracefully without crash.
        let gif2 = try makeAnimatedGIF(frameCount: 2, width: 120, height: 120)
        let gifRes = NativeVisionImagePreprocessor.preprocess(rawImages: [gif2], budget: .deepSeekLowBudget)
        #expect(gifRes.animatedFrameCount == 2 && gifRes.images.count == 1 && gifRes.fallbackNotice != nil)

        let corruptRes = NativeVisionImagePreprocessor.preprocess(
            rawImages: [Data("not-an-image".utf8)], budget: .deepSeekLowBudget,
        )
        #expect(corruptRes.images.isEmpty && corruptRes.fallbackNotice != nil)
    }
}
