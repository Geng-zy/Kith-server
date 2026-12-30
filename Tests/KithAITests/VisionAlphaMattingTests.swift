// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreGraphics
import CoreVideo
import Foundation
@testable import KithAI
import KithContracts
import KithCore
import os
import Testing

@Suite("Phase 7 Step 35b — Vision+Metal Alpha Matting, EMA Smoother & HEVC Alpha Transcoder Tests")
struct VisionAlphaMattingTests {
    @Test
    func `AlphaMaskTemporalSmoother suppresses single-frame flicker, clamps beta, and resets on resize or reset()`(
    ) throws {
        // Extreme smoothingFactor clamping & NaN fallback
        #expect(AlphaMaskTemporalSmoother(smoothingFactor: 0.001).smoothingFactor == AlphaMaskTemporalSmoother
            .minSmoothingFactor)
        #expect(AlphaMaskTemporalSmoother(smoothingFactor: 5.0).smoothingFactor == AlphaMaskTemporalSmoother
            .maxSmoothingFactor)
        #expect(AlphaMaskTemporalSmoother(smoothingFactor: .nan).smoothingFactor == AlphaMaskTemporalSmoother
            .defaultSmoothingFactor)

        var smoother = AlphaMaskTemporalSmoother(smoothingFactor: 0.5)
        let frame1 = try makeUniformMaskBuffer(width: 16, height: 16, value: 255)
        let frame2Flicker = try makeUniformMaskBuffer(width: 16, height: 16, value: 0)
        let frame3Recover = try makeUniformMaskBuffer(width: 16, height: 16, value: 255)

        let out1 = try smoother.smoothPixelBuffer(frame1)
        let out2 = try smoother.smoothPixelBuffer(frame2Flicker)
        let out3 = try smoother.smoothPixelBuffer(frame3Recover)

        #expect(try readGrayPixel(out1, x: 8, y: 8) == 255)
        let mid = try readGrayPixel(out2, x: 8, y: 8)
        #expect(mid >= 126 && mid <= 129) // 0.5 * 0 + 0.5 * 255 = 127.5 -> 128
        let recovered = try readGrayPixel(out3, x: 8, y: 8)
        #expect(recovered >= 190 && recovered <= 193) // 0.5 * 255 + 0.5 * 127.5 = 191.25 -> 191

        // Dimension change resets state cleanly without out-of-bounds crash
        let resized = try makeUniformMaskBuffer(width: 8, height: 8, value: 40)
        let outResized = try smoother.smoothPixelBuffer(resized)
        #expect(CVPixelBufferGetWidth(outResized) == 8)
        #expect(try readGrayPixel(outResized, x: 4, y: 4) == 40)

        // Explicit reset() ensures zero residue on next frame
        smoother.reset()
        let freshZero = try makeUniformMaskBuffer(width: 8, height: 8, value: 0)
        let outFresh = try smoother.smoothPixelBuffer(freshZero)
        #expect(try readGrayPixel(outFresh, x: 4, y: 4) == 0)
    }

    @Test
    func `VisionAlphaMattingPipeline composites real CoreImage CIBlendWithMask RGBA with alpha 255 foreground and 0 background`(
    ) throws {
        let sourceImage = try makeSolidColorImage(width: 8, height: 8, r: 220, g: 80, b: 140, a: 255)

        // Left half opaque (255), right half fully transparent (0)
        var mutableSplitSamples = [Float](repeating: 0.0, count: 64)
        for y in 0 ..< 8 {
            for x in 0 ..< 4 {
                mutableSplitSamples[y * 8 + x] = 1.0
            }
        }
        let splitSamples = mutableSplitSamples

        let pipeline = VisionAlphaMattingPipeline(maskExtractor: { _ in
            try AlphaMaskTemporalSmoother.makeOneComponent8Buffer(from: splitSamples, width: 8, height: 8)
        })
        var smoother = AlphaMaskTemporalSmoother(smoothingFactor: 1.0)
        let matted = try pipeline.matteFrame(sourceImage, smoother: &smoother)

        let pixels = try readRGBAPixels(from: matted)
        // Left foreground pixel (x=1, y=4): opaque alpha == 255 and RGB preserved
        let fgOffset = (4 * 8 + 1) * 4
        #expect(pixels[fgOffset + 3] == 255)
        #expect(abs(Int(pixels[fgOffset]) - 220) <= 3)
        #expect(abs(Int(pixels[fgOffset + 1]) - 80) <= 3)
        #expect(abs(Int(pixels[fgOffset + 2]) - 140) <= 3)

        // Right background pixel (x=6, y=4): fully transparent alpha == 0
        let bgOffset = (4 * 8 + 6) * 4
        #expect(pixels[bgOffset + 3] == 0)

        // Batch sequence convenience
        let sequence = try pipeline.matteFrameSequence([sourceImage, sourceImage], smoothingFactor: 0.65)
        #expect(sequence.count == 2)
    }

    @Test
    func `AvatarMotionPromptTemplates covers all 5 slots with distinct seamless loop and chroma backdrop guidance`() {
        var prompts: Set<String> = []
        for slot in AvatarSlot.allCases {
            let generated = AvatarMotionPromptTemplates.prompt(
                for: slot,
                characterSummary: "  warm pastel anime companion wearing cozy cardigan  ",
            )
            #expect(generated.slot == slot)
            #expect(generated.promptText.contains("seamless first-frame-to-last-frame loop"))
            #expect(generated.promptText.contains("chroma green"))
            #expect(generated.negativePrompt.contains("watermark"))
            #expect(generated.recommendedLoopSeconds >= 4)
            prompts.insert(generated.promptText)
        }
        #expect(prompts.count == AvatarSlot.allCases.count)
    }

    @Test
    func `AvatarHEVCAlphaTranscoder enforces safe ffmpeg arguments, 0600 permissions, and blocks traversal before spawn`(
    ) async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step35b-\(UUID().uuidString)", isDirectory: true)
        defer {
            do { try FileManager.default.removeItem(at: tempRoot) } catch {}
        }
        let paths = KithPaths(rootURL: tempRoot)
        try paths.ensureCoreDirectories()

        let framesDir = paths.tmpDir.appendingPathComponent("avatar-frames", isDirectory: true)
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)

        let captured = OSAllocatedUnfairLock(initialState: (calls: 0, args: [String]()))
        let transcoder = AvatarHEVCAlphaTranscoder(paths: paths) { _, args, _ in
            captured.withLock { state in
                state.calls += 1
                state.args = args
            }
            if let outPath = args.last {
                try Data("fake-hevc-alpha-mov".utf8).write(to: URL(fileURLWithPath: outPath))
            }
            return FFmpegExecutionOutcome(exitCode: 0)
        }

        // 1. Reject malicious characterIDs & out-of-avatars output paths with ZERO runner invocations
        for badID in ["../escape", "foo/bar", "-flag", ""] {
            let badReq = AvatarHEVCEncodeRequest(
                characterID: badID,
                slot: .idle,
                inputFramesDirectory: framesDir,
                frameCount: 30,
            )
            do {
                _ = try await transcoder.transcodeToHEVCAlpha(request: badReq)
                Issue.record("Expected securityPathTraversal for characterID '\(badID)'")
            } catch let error as KithDomainError {
                #expect(error.code == .securityPathTraversal)
            }
        }

        let escapedOutput = paths.tmpDir.appendingPathComponent("evil.mov", isDirectory: false)
        let escapedReq = AvatarHEVCEncodeRequest(
            characterID: "char-kith",
            slot: .idle,
            inputFramesDirectory: framesDir,
            frameCount: 30,
            customOutputURL: escapedOutput,
        )
        do {
            _ = try await transcoder.transcodeToHEVCAlpha(request: escapedReq)
            Issue.record("Expected securityPathTraversal for output escaping avatars/")
        } catch let error as KithDomainError {
            #expect(error.code == .securityPathTraversal)
        }
        #expect(captured.withLock { $0.calls } == 0)

        // 2. Valid transcode emits exact safe HEVC-with-Alpha ffmpeg arguments and tightens mode 0600
        let validReq = AvatarHEVCEncodeRequest(
            characterID: "char-kith",
            slot: .speaking,
            inputFramesDirectory: framesDir,
            frameCount: 60,
            frameRate: 30,
            alphaQuality: 0.75,
        )
        let result = try await transcoder.transcodeToHEVCAlpha(request: validReq)
        #expect(captured.withLock { $0.calls } == 1)
        #expect(result.slot == .speaking)
        #expect(result.fileSizeBytes > 0)
        #expect(result.outputURL.lastPathComponent == "speaking.mov")

        let args = captured.withLock { $0.args }
        #expect(args.contains("-protocol_whitelist"))
        #expect(args.contains("file,pipe"))
        #expect(args.contains("hevc_videotoolbox"))
        #expect(args.contains("-alpha_quality"))
        #expect(args.contains("0.75"))
        #expect(args.contains("-tag:v"))
        #expect(args.contains("hvc1"))
        #expect(args.contains("-movflags"))
        #expect(args.contains("+faststart"))

        let attrs = try FileManager.default.attributesOfItem(atPath: result.outputURL.path)
        let posixMode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((posixMode & 0o777) == 0o600)
    }

    // MARK: - Helpers

    private func makeUniformMaskBuffer(width: Int, height: Int, value: UInt8) throws -> CVPixelBuffer {
        let normalized = Float(value) / 255.0
        return try AlphaMaskTemporalSmoother.makeOneComponent8Buffer(
            from: [Float](repeating: normalized, count: width * height),
            width: width,
            height: height,
        )
    }

    private func readGrayPixel(_ buffer: CVPixelBuffer, x: Int, y: Int) throws -> UInt8 {
        let rc = CVPixelBufferLockBaseAddress(buffer, .readOnly)
        #expect(rc == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        return base.assumingMemoryBound(to: UInt8.self)[y * rowBytes + x]
    }

    private func makeSolidColorImage(
        width: Int,
        height: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        a: UInt8,
    ) throws -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = a
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try #require(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
            ),
        )
        return try #require(ctx.makeImage())
    }

    private func readRGBAPixels(from image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try #require(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
            ),
        )
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }
}
