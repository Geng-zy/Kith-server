// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import SwiftUI
import Testing

@Suite("Phase 6 Step 34b — Real-Device Light & Dark Visual Snapshot Suite")
struct VisualSnapshotCaptureTests {
    @Test
    @MainActor
    func `Offscreen Light and Dark SwiftUI snapshots render with verified non-blank pixel variance`() throws {
        let env = ProcessInfo.processInfo.environment
        let shouldWriteToDisk = env["KITH_CAPTURE_UI_SCREENSHOTS"] == "1"
            || env["TEST_RUNNER_KITH_CAPTURE_UI_SCREENSHOTS"] == "1"
        let rawRound = env["KITH_SCREENSHOT_ROUND"] ?? env["TEST_RUNNER_KITH_SCREENSHOT_ROUND"] ?? ""
        let roundName = rawRound.isEmpty ? "round1" : rawRound

        if !shouldWriteToDisk {
            // Fast in-memory verification for CI & daily local runs (zero files written to disk).
            for isDark in [false, true] {
                let controller = KithDesktopAppController.makePreviewDemo(
                    preset: isDark ? .midnightVelvet : .auroraMist,
                    isDark: isDark,
                )
                let palette = controller.themeStore.resolvedPalette
                let preview = ZStack {
                    KithAmbientMeshBackground(palette: palette)
                    VStack(spacing: 14) {
                        MenuBarControlCardView(
                            state: controller.menuBarState,
                            palette: palette,
                            onAction: { _ in },
                        )
                        BrainInspectorDrawerView(
                            snapshot: controller.latestBrainSnapshot,
                            palette: palette,
                            isInitiallyExpanded: true,
                        )
                        .frame(width: 460)
                    }
                    .padding(16)
                }
                let png = try VisualSnapshotRendererSupport.renderInMemory(
                    view: preview,
                    size: CGSize(width: 520, height: 640),
                    isDark: isDark,
                )
                try VisualSnapshotRendererSupport.assertQuality(png, expectedWidth: 1040, expectedHeight: 1280)
            }
            return
        }

        // Real-device capture mode: invoke the real KithApp macOS GUI process so NavigationSplitView,
        // ScrollView, Picker, TextField, MeshGradient, and Liquid Glass render natively without xctest loss.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let outDir = repoRoot
            .appendingPathComponent("ui-screenshots", isDirectory: true)
            .appendingPathComponent(roundName, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let appBinary = try VisualSnapshotRendererSupport.locateBuiltKithAppExecutable()
        let proc = Process()
        proc.executableURL = appBinary
        proc.arguments = ["-AppleLanguages", "(zh-Hans)"]
        var childEnv = ProcessInfo.processInfo.environment
        childEnv.removeValue(forKey: "LLVM_PROFILE_FILE")
        childEnv["KITH_CAPTURE_UI_SCREENSHOTS_DIR"] = outDir.path
        childEnv["KITH_SCREENSHOT_ROUND"] = roundName
        childEnv["KITH_UI_LOCALE"] = "zh-Hans"
        proc.environment = childEnv
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let expectedSpecs: [(String, Int, Int)] = [
            ("01_workbench", 2360, 1520),
            ("02_floating_panel", 760, 920),
            ("03_menubar_card", 776, 860),
            ("04_voice_hud", 800, 1040),
            ("05_memory_evolution", 1760, 1440),
            ("06_storage_diagnostics", 1760, 1520),
            ("07_onboarding", 1080, 920),
        ]

        for suffix in ["light", "dark"] {
            for (prefix, width, height) in expectedSpecs {
                let fileURL = outDir.appendingPathComponent("\(prefix)_\(suffix).png")
                let data = try Data(contentsOf: fileURL)
                try VisualSnapshotRendererSupport.assertQuality(data, expectedWidth: width, expectedHeight: height)
            }
            let overviewURL = outDir
                .appendingPathComponent("\(roundName.uppercased())_\(suffix.uppercased())_OVERVIEW.png")
            let overviewData = try Data(contentsOf: overviewURL)
            try VisualSnapshotRendererSupport.assertQuality(
                overviewData,
                expectedWidth: 2400,
                expectedHeight: 3400,
                minBytes: 16384,
            )
        }
    }
}
