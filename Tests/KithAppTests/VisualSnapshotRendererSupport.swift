// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AppKit
import CoreGraphics
import Foundation
import KithContracts
import SwiftUI
import Testing

struct VisualSnapshotMetrics {
    let byteCount: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let luminanceSpread: Double
    let distinctBuckets: Int
}

enum VisualSnapshotRendererSupport {
    private final class BundleAnchor {}

    @MainActor
    static func renderInMemory(view: some View, size: CGSize, isDark: Bool) throws -> Data {
        let rooted = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, isDark ? .dark : .light)
        let renderer = ImageRenderer(content: rooted)
        renderer.scale = 2.0
        guard let cgImage = renderer.cgImage,
              let pngData = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
        else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "In-memory ImageRenderer failed to produce PNG data.",
            )
        }
        return pngData
    }

    static func locateBuiltKithAppExecutable() throws -> URL {
        let testBundleURL = Bundle(for: BundleAnchor.self).bundleURL
        let candidate = testBundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("KithApp")
        guard FileManager.default.isExecutableFile(atPath: candidate.path) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Built KithApp executable not found next to test bundle.",
            )
        }
        return candidate
    }

    static func inspectPNGData(_ data: Data) throws -> VisualSnapshotMetrics {
        guard let rep = NSBitmapImageRep(data: data) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Invalid PNG image data.",
            )
        }
        var minLum = 1.0
        var maxLum = 0.0
        var buckets: Set<Int> = []
        let stepX = max(1, rep.pixelsWide / 24)
        let stepY = max(1, rep.pixelsHigh / 24)
        for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) {
            for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let lum = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                minLum = min(minLum, lum)
                maxLum = max(maxLum, lum)
                let key = (Int(color.redComponent * 15) << 8)
                    | (Int(color.greenComponent * 15) << 4)
                    | Int(color.blueComponent * 15)
                buckets.insert(key)
            }
        }
        return VisualSnapshotMetrics(
            byteCount: data.count,
            pixelWidth: rep.pixelsWide,
            pixelHeight: rep.pixelsHigh,
            luminanceSpread: maxLum - minLum,
            distinctBuckets: buckets.count,
        )
    }

    static func assertQuality(
        _ data: Data,
        expectedWidth: Int,
        expectedHeight: Int,
        minBytes: Int = 4096,
    ) throws {
        let metrics = try inspectPNGData(data)
        #expect(metrics.byteCount > minBytes)
        #expect(metrics.pixelWidth == expectedWidth)
        #expect(metrics.pixelHeight == expectedHeight)
        #expect(metrics.luminanceSpread > 0.05)
        #expect(metrics.distinctBuckets >= 6)
    }
}
