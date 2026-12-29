// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AppKit
import CoreGraphics
import CoreText
import Foundation
import KithContracts
import QuartzCore
import SwiftUI

struct ExportedSnapshotFrame {
    let label: String
    let fileName: String
    let pngData: Data
    let image: CGImage
    let pixelWidth: Int
    let pixelHeight: Int
}

private final class SnapshotCanvasWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Real-window visual snapshot exporter invoked only when `KITH_CAPTURE_UI_SCREENSHOTS_DIR` is explicitly set.
enum KithVisualSnapshotExporter {
    @MainActor
    static func runAndExit(outputDirectory: String, roundName: String) -> Never {
        do {
            try exportAll(outputDirectory: outputDirectory, roundName: roundName)
            exit(0)
        } catch {
            let msg = "KithVisualSnapshotExporter failed: \(error)\n"
            FileHandle.standardError.write(Data(msg.utf8))
            exit(1)
        }
    }

    @MainActor
    private static func exportAll(outputDirectory: String, roundName: String) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        let outDir = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        for isDark in [false, true] {
            let suffix = isDark ? "dark" : "light"
            let preset: ThemePresetID = isDark ? .midnightVelvet : .auroraMist
            let shots = try KithVisualSnapshotFixtures.renderSevenCoreViews(
                preset: preset,
                isDark: isDark,
                suffix: suffix,
            )
            for shot in shots {
                try shot.pngData.write(to: outDir.appendingPathComponent(shot.fileName), options: .atomic)
            }
            let overviewName = "\(roundName.uppercased())_\(suffix.uppercased())_OVERVIEW.png"
            let overviewData = try composeOverviewGrid(shots: shots, isDark: isDark)
            try overviewData.write(to: outDir.appendingPathComponent(overviewName), options: .atomic)
        }
    }

    @MainActor
    static func pumpAsyncOnMainActor(_ operation: @escaping @MainActor () async -> Void) {
        var finished = false
        Task { @MainActor in
            await operation()
            finished = true
        }
        while !finished {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    @MainActor
    static func captureWindow(
        view: some View,
        size: CGSize,
        isDark: Bool,
        label: String,
        fileName: String,
    ) throws -> ExportedSnapshotFrame {
        let pxW = Int(size.width * 2)
        let pxH = Int(size.height * 2)
        let rect = CGRect(origin: .zero, size: size)
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        let rooted = view
            .frame(width: size.width, height: size.height)
            .clipped()
            .ignoresSafeArea()
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .environment(\.kithPreferMaterialSnapshotFallback, true)

        let window = SnapshotCanvasWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.appearance = appearance
        window.isOpaque = true
        window.backgroundColor = isDark
            ? NSColor(red: 0.08, green: 0.09, blue: 0.14, alpha: 1)
            : NSColor(red: 0.94, green: 0.96, blue: 0.99, alpha: 1)
        window.setFrameOrigin(NSPoint(x: 40, y: 40))

        let hosted = NSHostingView(rootView: rooted)
        hosted.sizingOptions = []
        hosted.frame = rect
        hosted.appearance = appearance
        window.contentView = hosted
        window.setContentSize(size)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        hosted.layoutSubtreeIfNeeded()
        window.display()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.28))
        hosted.layoutSubtreeIfNeeded()
        window.display()
        CATransaction.flush()

        let rawImage = captureBitmap(hosted: hosted, pxW: pxW, pxH: pxH)
        window.orderOut(nil)

        guard let captured = rawImage else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to capture \(fileName) from AppKit NSHostingView.",
            )
        }
        let normalized = normalizeSize(captured, targetWidth: pxW, targetHeight: pxH)
        guard let pngData = NSBitmapImageRep(cgImage: normalized).representation(using: .png, properties: [:]) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to encode PNG for \(fileName).",
            )
        }
        return ExportedSnapshotFrame(
            label: label,
            fileName: fileName,
            pngData: pngData,
            image: normalized,
            pixelWidth: normalized.width,
            pixelHeight: normalized.height,
        )
    }

    @MainActor
    private static func captureBitmap(hosted: NSView, pxW: Int, pxH: Int) -> CGImage? {
        if let hiDPI = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0,
        ) {
            hiDPI.size = hosted.bounds.size
            hosted.cacheDisplay(in: hosted.bounds, to: hiDPI)
            if let cg = hiDPI.cgImage, hasNonBlankPixels(cg) {
                return cg
            }
        }
        guard let rep = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds) else {
            return nil
        }
        hosted.cacheDisplay(in: hosted.bounds, to: rep)
        return rep.cgImage
    }

    private static func hasNonBlankPixels(_ image: CGImage) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        var minLum = 1.0
        var maxLum = 0.0
        let stepX = max(1, rep.pixelsWide / 20)
        let stepY = max(1, rep.pixelsHigh / 20)
        for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) {
            for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let lum = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                minLum = min(minLum, lum)
                maxLum = max(maxLum, lum)
            }
        }
        return (maxLum - minLum) > 0.05
    }

    private static func normalizeSize(_ image: CGImage, targetWidth: Int, targetHeight: Int) -> CGImage {
        if image.width == targetWidth, image.height == targetHeight { return image }
        guard let ctx = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return ctx.makeImage() ?? image
    }

    private static func composeOverviewGrid(shots: [ExportedSnapshotFrame], isDark: Bool) throws -> Data {
        let canvasW = 2400
        let canvasH = 3400
        let pad: CGFloat = 48
        let headerH: CGFloat = 44
        guard let ctx = CGContext(
            data: nil,
            width: canvasW,
            height: canvasH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to allocate overview CGContext.",
            )
        }
        let bg = isDark
            ? CGColor(red: 0.07, green: 0.08, blue: 0.13, alpha: 1)
            : CGColor(red: 0.94, green: 0.96, blue: 0.99, alpha: 1)
        ctx.setFillColor(bg)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

        let textColor = isDark ? NSColor.white : NSColor(red: 0.10, green: 0.13, blue: 0.22, alpha: 1)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 26, nil)
        let fullW = CGFloat(canvasW) - pad * 2
        let colW = (fullW - pad) / 2
        let rowHeights: [CGFloat] = [1060, 700, 720, 720]
        var cursorTop = CGFloat(canvasH) - pad

        for (index, shot) in shots.enumerated() {
            let cellRect: CGRect
            if index == 0 {
                let h = rowHeights[0]
                cursorTop -= h
                cellRect = CGRect(x: pad, y: cursorTop, width: fullW, height: h)
                cursorTop -= pad
            } else {
                let pairIndex = (index - 1) / 2
                let col = (index - 1) % 2
                let h = rowHeights[min(pairIndex + 1, rowHeights.count - 1)]
                if col == 0 { cursorTop -= h }
                let x = pad + CGFloat(col) * (colW + pad)
                cellRect = CGRect(x: x, y: cursorTop, width: colW, height: h)
                if col == 1 { cursorTop -= pad }
            }
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor.cgColor,
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: shot.label, attributes: attrs))
            ctx.textPosition = CGPoint(x: cellRect.minX, y: cellRect.maxY - 30)
            CTLineDraw(line, ctx)

            let imgArea = CGRect(
                x: cellRect.minX,
                y: cellRect.minY,
                width: cellRect.width,
                height: cellRect.height - headerH,
            )
            let scale = min(imgArea.width / CGFloat(shot.pixelWidth), imgArea.height / CGFloat(shot.pixelHeight))
            let drawW = CGFloat(shot.pixelWidth) * scale
            let drawH = CGFloat(shot.pixelHeight) * scale
            let drawRect = CGRect(
                x: imgArea.minX + (imgArea.width - drawW) * 0.5,
                y: imgArea.minY + (imgArea.height - drawH) * 0.5,
                width: drawW,
                height: drawH,
            )
            ctx.draw(shot.image, in: drawRect)
        }

        guard let outImage = ctx.makeImage(),
              let pngData = NSBitmapImageRep(cgImage: outImage).representation(using: .png, properties: [:])
        else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to encode overview PNG.",
            )
        }
        return pngData
    }
}
