// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Target model pixel & aspect-ratio budget governing native `ImageIO` scaling and tall-screenshot tiling.
public struct VisionPixelBudget: Sendable, Equatable {
    public let maxTotalPixels: Int
    public let maxDimension: Int
    public let maxAspectRatio: Double
    public let maxTiles: Int
    public let overlapRatio: Double

    public static let deepSeekLowBudget = VisionPixelBudget(
        maxTotalPixels: 1_048_576, maxDimension: 1568, maxAspectRatio: 2.5, maxTiles: 6, overlapRatio: 0.12,
    )

    public static let standardHighBudget = VisionPixelBudget(
        maxTotalPixels: 2_359_296, maxDimension: 2048, maxAspectRatio: 2.5, maxTiles: 6, overlapRatio: 0.12,
    )

    public static func custom(
        maxTotalPixels: Int,
        maxDimension: Int,
        maxAspectRatio: Double = 2.5,
        maxTiles: Int = 6,
        overlapRatio: Double = 0.12,
    ) -> VisionPixelBudget {
        VisionPixelBudget(
            maxTotalPixels: max(65536, maxTotalPixels),
            maxDimension: max(256, maxDimension),
            maxAspectRatio: max(1.2, maxAspectRatio),
            maxTiles: max(1, maxTiles),
            overlapRatio: min(0.4, max(0.0, overlapRatio)),
        )
    }
}

/// One preprocessed image or tall-screenshot tile ready for multimodal LLM delivery.
public struct ProcessedVisionImage: Sendable, Equatable {
    public let data: Data
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let estimatedTokens: Int
    public let tileIndex: Int?
    public let totalTiles: Int?
}

/// Aggregated result of native `ImageIO` preprocessing across all images in a turn.
public struct VisionPreprocessResult: Sendable, Equatable {
    public let images: [ProcessedVisionImage]
    public let totalEstimatedTokens: Int
    public let animatedFrameCount: Int
    public let fallbackNotice: String?
}

/// Zero-full-decode Apple `ImageIO` vision preprocessor preserving small images verbatim,
/// scaling oversized images precisely to budget with EXIF transform, and slicing tall screenshots
/// with configurable overlap bands.
public enum NativeVisionImagePreprocessor: Sendable {
    public static func estimateVisionTokens(width: Int, height: Int) -> Int {
        let wPatches = Int(ceil(Double(max(1, width)) / 28.0))
        let hPatches = Int(ceil(Double(max(1, height)) / 28.0))
        return max(85, wPatches * hPatches)
    }

    public static func preprocess(
        rawImages: [Data],
        budget: VisionPixelBudget = .deepSeekLowBudget,
        maxImagesPerTurn: Int = 4,
    ) -> VisionPreprocessResult {
        guard !rawImages.isEmpty else {
            return VisionPreprocessResult(
                images: [],
                totalEstimatedTokens: 0,
                animatedFrameCount: 0,
                fallbackNotice: nil,
            )
        }
        let cappedMax = max(1, maxImagesPerTurn)
        var notices: [String] = []
        let admitted = Array(rawImages.prefix(cappedMax))
        if rawImages.count > cappedMax {
            notices.append("图片数量超出单轮上限，已优先保留前 \(cappedMax) 张。")
        }

        var processed: [ProcessedVisionImage] = []
        var maxAnimatedFrames = 0
        var skippedCorruptCount = 0

        for raw in admitted {
            guard let source = CGImageSourceCreateWithData(raw as CFData, nil) else {
                skippedCorruptCount += 1; continue
            }
            let frameCount = CGImageSourceGetCount(source)
            guard frameCount > 0, let dims = readEXIFDimensions(from: source) else {
                skippedCorruptCount += 1; continue
            }
            if frameCount > 1 {
                maxAnimatedFrames = max(maxAnimatedFrames, frameCount)
                notices.append("检测到动图（共 \(frameCount) 帧），以下仅提供首帧预览，请勿误判为静态图。")
            }

            let aspect = Double(dims.height) / Double(dims.width)
            if dims.height > dims.width, aspect > budget.maxAspectRatio {
                let tiles = sliceTallScreenshot(source: source, dims: dims, budget: budget)
                if tiles.isEmpty { skippedCorruptCount += 1 } else { processed.append(contentsOf: tiles) }
                continue
            }

            let totalPixels = dims.width * dims.height
            let withinBudget = totalPixels <= budget.maxTotalPixels
                && max(dims.width, dims.height) <= budget.maxDimension
                && dims.orientation == 1 && frameCount == 1
            if withinBudget {
                processed.append(ProcessedVisionImage(
                    data: raw, mimeType: detectMimeType(source: source), width: dims.width, height: dims.height,
                    estimatedTokens: estimateVisionTokens(width: dims.width, height: dims.height),
                    tileIndex: nil, totalTiles: nil,
                ))
            } else if let scaled = downscaleWithinBudget(source: source, dims: dims, budget: budget) {
                processed.append(scaled)
            } else {
                skippedCorruptCount += 1
            }
        }

        if processed.isEmpty, skippedCorruptCount > 0 {
            notices.append("图片损坏或格式无法解码，已安全退回纯文字继续交流。")
        } else if skippedCorruptCount > 0 {
            notices.append("有 \(skippedCorruptCount) 张图片无法解码已自动跳过。")
        }

        let totalTokens = processed.reduce(0) { $0 + $1.estimatedTokens }
        let notice = notices.isEmpty ? nil : notices.joined(separator: " ")
        return VisionPreprocessResult(
            images: processed, totalEstimatedTokens: totalTokens,
            animatedFrameCount: maxAnimatedFrames, fallbackNotice: notice,
        )
    }

    // MARK: - ImageIO Primitives

    private struct ImageDimensions {
        let width: Int
        let height: Int
        let orientation: Int
    }

    private static func readEXIFDimensions(from source: CGImageSource) -> ImageDimensions? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawW = props[kCGImagePropertyPixelWidth] as? Int,
              let rawH = props[kCGImagePropertyPixelHeight] as? Int,
              rawW > 0, rawH > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let swapped = (5 ... 8).contains(orientation)
        return ImageDimensions(width: swapped ? rawH : rawW, height: swapped ? rawW : rawH, orientation: orientation)
    }

    private static func downscaleWithinBudget(
        source: CGImageSource, dims: ImageDimensions, budget: VisionPixelBudget,
    ) -> ProcessedVisionImage? {
        let totalPixels = dims.width * dims.height
        let areaScale = totalPixels > budget.maxTotalPixels
            ? sqrt(Double(budget.maxTotalPixels) / Double(totalPixels)) : 1.0
        let dimScale = max(dims.width, dims.height) > budget.maxDimension
            ? Double(budget.maxDimension) / Double(max(dims.width, dims.height)) : 1.0
        let scale = min(1.0, min(areaScale, dimScale))
        let maxPixel = max(1, Int(floor(Double(max(dims.width, dims.height)) * scale)))

        guard let cgImg = makeThumbnail(from: source, maxPixelSize: maxPixel),
              let encoded = encodeJPEG(cgImg) else { return nil }
        return ProcessedVisionImage(
            data: encoded, mimeType: "image/jpeg", width: cgImg.width, height: cgImg.height,
            estimatedTokens: estimateVisionTokens(width: cgImg.width, height: cgImg.height),
            tileIndex: nil, totalTiles: nil,
        )
    }

    private static func sliceTallScreenshot(
        source: CGImageSource, dims: ImageDimensions, budget: VisionPixelBudget,
    ) -> [ProcessedVisionImage] {
        let targetW = min(dims.width, budget.maxDimension)
        let scaledMaxSide = Int(ceil(Double(dims.height) * Double(targetW) / Double(dims.width)))
        guard let full = makeThumbnail(from: source, maxPixelSize: max(targetW, scaledMaxSide)) else { return [] }

        let imgW = full.width
        let imgH = full.height
        let maxTileHByAspect = Int(floor(Double(imgW) * min(budget.maxAspectRatio, 1.8)))
        let maxTileHByPixels = max(64, budget.maxTotalPixels / max(1, imgW))
        let tileH = max(64, min(budget.maxDimension, min(maxTileHByAspect, maxTileHByPixels)))
        let overlapPx = Int(round(Double(tileH) * budget.overlapRatio))
        let stride = max(1, tileH - overlapPx)

        var ranges: [Range<Int>] = []
        var y = 0
        while y < imgH, ranges.count < budget.maxTiles {
            let end = min(y + tileH, imgH)
            ranges.append(y ..< end)
            if end >= imgH { break }
            y += stride
        }

        var tiles: [ProcessedVisionImage] = []
        let total = ranges.count
        for (idx, range) in ranges.enumerated() {
            let rect = CGRect(x: 0, y: range.lowerBound, width: imgW, height: range.count)
            guard let cropped = full.cropping(to: rect), let encoded = encodeJPEG(cropped) else { continue }
            tiles.append(ProcessedVisionImage(
                data: encoded, mimeType: "image/jpeg", width: cropped.width, height: cropped.height,
                estimatedTokens: estimateVisionTokens(width: cropped.width, height: cropped.height),
                tileIndex: idx, totalTiles: total,
            ))
        }
        return tiles
    }

    private static func makeThumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat = 0.85) -> Data? {
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }

    private static func detectMimeType(source: CGImageSource) -> String {
        guard let uti = CGImageSourceGetType(source) as String?,
              let utType = UTType(uti),
              let mime = utType.preferredMIMEType else { return "image/jpeg" }
        return mime
    }
}
