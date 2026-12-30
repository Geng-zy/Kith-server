// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import KithContracts
import Metal
import Vision

/// Deterministic per-pixel exponential moving average (EMA) alpha mask smoother suppressing frame-to-frame flicker.
public struct AlphaMaskTemporalSmoother: Sendable, Equatable {
    public static let minSmoothingFactor: Float = 0.05
    public static let maxSmoothingFactor: Float = 1.0
    public static let defaultSmoothingFactor: Float = 0.65

    public let smoothingFactor: Float
    public private(set) var width: Int = 0
    public private(set) var height: Int = 0
    private var previousAlpha: [Float] = []

    public init(smoothingFactor: Float = AlphaMaskTemporalSmoother.defaultSmoothingFactor) {
        if smoothingFactor.isFinite {
            self.smoothingFactor = min(Self.maxSmoothingFactor, max(Self.minSmoothingFactor, smoothingFactor))
        } else {
            self.smoothingFactor = Self.defaultSmoothingFactor
        }
    }

    public mutating func reset() {
        width = 0
        height = 0
        previousAlpha.removeAll(keepingCapacity: false)
    }

    /// Applies `alpha_t = beta * raw_t + (1 - beta) * alpha_{t-1}` across normalized `[0.0, 1.0]` mask samples.
    /// Automatically resets state cleanly when frame dimensions change.
    public mutating func smoothNormalizedMask(_ rawMask: [Float], width: Int, height: Int) throws -> [Float] {
        guard width > 0, height > 0, rawMask.count == width * height else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Invalid alpha mask dimensions (\(width)x\(height)) for \(rawMask.count) samples.",
                isRetryable: false,
            )
        }

        let count = rawMask.count
        var result = [Float](repeating: 0.0, count: count)

        if self.width != width || self.height != height || previousAlpha.count != count {
            for i in 0 ..< count {
                let raw = rawMask[i]
                result[i] = raw.isFinite ? min(1.0, max(0.0, raw)) : 0.0
            }
            self.width = width
            self.height = height
            previousAlpha = result
            return result
        }

        let beta = smoothingFactor
        let oneMinusBeta = 1.0 - beta
        for i in 0 ..< count {
            let raw = rawMask[i]
            let clampedRaw = raw.isFinite ? min(1.0, max(0.0, raw)) : 0.0
            let blended = beta * clampedRaw + oneMinusBeta * previousAlpha[i]
            result[i] = min(1.0, max(0.0, blended))
        }
        previousAlpha = result
        return result
    }

    /// Reads an 8-bit grayscale `CVPixelBuffer` (`kCVPixelFormatType_OneComponent8`), applies temporal EMA,
    /// and returns a newly allocated 8-bit grayscale `CVPixelBuffer` with identical dimensions.
    public mutating func smoothPixelBuffer(_ maskBuffer: CVPixelBuffer) throws -> CVPixelBuffer {
        let format = CVPixelBufferGetPixelFormatType(maskBuffer)
        guard format == kCVPixelFormatType_OneComponent8 else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Expected kCVPixelFormatType_OneComponent8 mask pixel buffer (got \(format)).",
                isRetryable: false,
            )
        }

        let bufWidth = CVPixelBufferGetWidth(maskBuffer)
        let bufHeight = CVPixelBufferGetHeight(maskBuffer)
        guard bufWidth > 0, bufHeight > 0 else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Mask pixel buffer has empty dimensions.",
                isRetryable: false,
            )
        }

        let lockRC = CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
        guard lockRC == kCVReturnSuccess else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to lock input mask CVPixelBuffer (code=\(lockRC)).",
            )
        }
        defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }

        guard let baseAddr = CVPixelBufferGetBaseAddress(maskBuffer) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Input mask CVPixelBuffer base address is nil.",
            )
        }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(maskBuffer)
        let rawPtr = baseAddr.assumingMemoryBound(to: UInt8.self)
        var normalized = [Float](repeating: 0.0, count: bufWidth * bufHeight)
        for y in 0 ..< bufHeight {
            let srcRow = rawPtr.advanced(by: y * bytesPerRow)
            let dstOffset = y * bufWidth
            for x in 0 ..< bufWidth {
                normalized[dstOffset + x] = Float(srcRow[x]) / 255.0
            }
        }

        let smoothed = try smoothNormalizedMask(normalized, width: bufWidth, height: bufHeight)
        return try Self.makeOneComponent8Buffer(from: smoothed, width: bufWidth, height: bufHeight)
    }

    /// Allocates an 8-bit grayscale `CVPixelBuffer` from normalized `[0.0, 1.0]` samples.
    public static func makeOneComponent8Buffer(from samples: [Float], width: Int, height: Int) throws -> CVPixelBuffer {
        guard width > 0, height > 0, samples.count == width * height else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Invalid dimensions for OneComponent8 buffer allocation.",
                isRetryable: false,
            )
        }

        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_OneComponent8,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &pixelBuffer,
        )
        guard status == kCVReturnSuccess, let output = pixelBuffer else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "CVPixelBufferCreate failed (status=\(status)).",
            )
        }

        let lockRC = CVPixelBufferLockBaseAddress(output, [])
        guard lockRC == kCVReturnSuccess else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to lock output mask CVPixelBuffer (code=\(lockRC)).",
            )
        }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }

        guard let outBase = CVPixelBufferGetBaseAddress(output) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Output mask CVPixelBuffer base address is nil.",
            )
        }

        let outBytesPerRow = CVPixelBufferGetBytesPerRow(output)
        let dstPtr = outBase.assumingMemoryBound(to: UInt8.self)
        for y in 0 ..< height {
            let dstRow = dstPtr.advanced(by: y * outBytesPerRow)
            let srcOffset = y * width
            for x in 0 ..< width {
                let value = samples[srcOffset + x]
                let clamped = value.isFinite ? min(1.0, max(0.0, value)) : 0.0
                dstRow[x] = UInt8((clamped * 255.0).rounded())
            }
        }
        return output
    }
}

/// Injectable mask extraction closure producing a `kCVPixelFormatType_OneComponent8` mask for a source frame.
public typealias AlphaMaskExtractor = @Sendable (CGImage) throws -> CVPixelBuffer

/// Zero-download native macOS Apple `Vision` foreground mask extractor (with person segmentation fallback).
public enum AppleVisionMaskExtractor: Sendable {
    public static func extractMask(from image: CGImage) throws -> CVPixelBuffer {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let fgRequest = VNGenerateForegroundInstanceMaskRequest()
        var fgDiagnostic = "no foreground instances"
        do {
            try handler.perform([fgRequest])
            if let observation = fgRequest.results?.first, !observation.allInstances.isEmpty {
                let rawMask = try observation.generateScaledMaskForImage(
                    forInstances: observation.allInstances,
                    from: handler,
                )
                return try normalizeToOneComponent8(rawMask, targetWidth: image.width, targetHeight: image.height)
            }
        } catch {
            fgDiagnostic = error.localizedDescription
        }

        let personRequest = VNGeneratePersonSegmentationRequest()
        personRequest.qualityLevel = .balanced
        personRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try handler.perform([personRequest])
        guard let personMask = personRequest.results?.first?.pixelBuffer else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Apple Vision produced no foreground (\(fgDiagnostic)) or person mask.",
            )
        }
        return try normalizeToOneComponent8(personMask, targetWidth: image.width, targetHeight: image.height)
    }

    static func normalizeToOneComponent8(
        _ source: CVPixelBuffer,
        targetWidth: Int,
        targetHeight: Int,
        ciContext: CIContext? = nil,
    ) throws -> CVPixelBuffer {
        let srcWidth = CVPixelBufferGetWidth(source)
        let srcHeight = CVPixelBufferGetHeight(source)
        let format = CVPixelBufferGetPixelFormatType(source)
        if format == kCVPixelFormatType_OneComponent8, srcWidth == targetWidth, srcHeight == targetHeight {
            return source
        }

        var ciMask = CIImage(cvPixelBuffer: source, options: [.colorSpace: NSNull()])
        if srcWidth > 0, srcHeight > 0, srcWidth != targetWidth || srcHeight != targetHeight {
            let scaleX = CGFloat(targetWidth) / CGFloat(srcWidth)
            let scaleY = CGFloat(targetHeight) / CGFloat(srcHeight)
            ciMask = ciMask.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }

        let context = ciContext ?? VisionAlphaMattingPipeline.makeDefaultCIContext()
        var outputBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            targetWidth,
            targetHeight,
            kCVPixelFormatType_OneComponent8,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &outputBuffer,
        )
        guard status == kCVReturnSuccess, let dst = outputBuffer else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to allocate normalized OneComponent8 mask buffer (status=\(status)).",
            )
        }
        let linearGray = CGColorSpace(name: CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceGray()
        context.render(
            ciMask,
            to: dst,
            bounds: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight),
            colorSpace: linearGray,
        )
        return dst
    }
}

/// Zero-download native `Vision` + `CoreImage`/`Metal` video matting pipeline producing true-alpha `CGImage` frames.
public struct VisionAlphaMattingPipeline: Sendable {
    private let ciContext: CIContext
    private let maskExtractor: AlphaMaskExtractor

    public init(
        ciContext: CIContext? = nil,
        maskExtractor: @escaping AlphaMaskExtractor = AppleVisionMaskExtractor.extractMask,
    ) {
        self.ciContext = ciContext ?? Self.makeDefaultCIContext()
        self.maskExtractor = maskExtractor
    }

    public static func makeDefaultCIContext() -> CIContext {
        if let metalDevice = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: metalDevice)
        }
        return CIContext()
    }

    /// Extracts foreground mask, applies temporal EMA smoothing, and composites onto a transparent background.
    public func matteFrame(_ frame: CGImage, smoother: inout AlphaMaskTemporalSmoother) throws -> CGImage {
        let rawMask = try maskExtractor(frame)
        let normalizedMask = try AppleVisionMaskExtractor.normalizeToOneComponent8(
            rawMask,
            targetWidth: frame.width,
            targetHeight: frame.height,
            ciContext: ciContext,
        )
        let smoothedMask = try smoother.smoothPixelBuffer(normalizedMask)

        let extent = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        let foregroundCI = CIImage(cgImage: frame)
        let maskCI = CIImage(cvPixelBuffer: smoothedMask, options: [.colorSpace: NSNull()])
        let transparentBG = CIImage.clear.cropped(to: extent)

        guard let blendFilter = CIFilter(name: "CIBlendWithMask") else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "CoreImage filter CIBlendWithMask is unavailable.",
            )
        }
        blendFilter.setValue(foregroundCI, forKey: kCIInputImageKey)
        blendFilter.setValue(transparentBG, forKey: kCIInputBackgroundImageKey)
        blendFilter.setValue(maskCI, forKey: kCIInputMaskImageKey)

        guard let outputCI = blendFilter.outputImage?.cropped(to: extent) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "CIBlendWithMask produced no output image.",
            )
        }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let rendered = ciContext.createCGImage(outputCI, from: extent, format: .RGBA8, colorSpace: srgb) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to render matted RGBA8 CGImage.",
            )
        }
        return rendered
    }

    /// Mattes an ordered frame sequence with shared temporal EMA state for smooth alpha edges.
    public func matteFrameSequence(
        _ frames: [CGImage],
        smoothingFactor: Float = AlphaMaskTemporalSmoother.defaultSmoothingFactor,
    ) throws -> [CGImage] {
        var smoother = AlphaMaskTemporalSmoother(smoothingFactor: smoothingFactor)
        var outputs: [CGImage] = []
        outputs.reserveCapacity(frames.count)
        for frame in frames {
            try outputs.append(matteFrame(frame, smoother: &smoother))
        }
        return outputs
    }
}
