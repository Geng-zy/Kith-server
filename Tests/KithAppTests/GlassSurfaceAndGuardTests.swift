// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import SwiftUI
import Testing

@Suite("Phase 6 Step 30b — Liquid Glass Dual-Track Surface & ThemeStore Tests")
struct GlassSurfaceAndGuardTests {
    @Test
    func `KithGlassRenderResolver selects Liquid Glass, macOS 15 fallback, and opaque anti-bleed surfaces`() {
        let palette = ThemeConfiguration(preset: .auroraMist).resolvedPalette(for: false)

        // macOS 26+ Liquid Glass path for cards and floating capsules
        let cardGlass = KithGlassRenderResolver.resolveSurface(
            palette: palette,
            role: .card,
            supportsLiquidGlass: true,
        )
        #expect(!cardGlass.usesOpaqueBacking)
        if case let .nativeLiquidGlass(tintOpacity, interactive) = cardGlass.materialMode {
            #expect(tintOpacity > 0.0)
            #expect(!interactive)
        } else {
            Issue.record("Expected nativeLiquidGlass for card when supportsLiquidGlass == true")
        }

        let capsuleGlass = KithGlassRenderResolver.resolveSurface(
            palette: palette,
            role: .floatingCapsule,
            isInteractive: true,
            supportsLiquidGlass: true,
        )
        #expect(!capsuleGlass.usesOpaqueBacking)
        if case let .nativeLiquidGlass(_, interactive) = capsuleGlass.materialMode {
            #expect(interactive)
        } else {
            Issue.record("Expected interactive nativeLiquidGlass for floatingCapsule")
        }

        // macOS 15 smooth fallback to .ultraThinMaterial
        let fallbackCard = KithGlassRenderResolver.resolveSurface(
            palette: palette,
            role: .card,
            supportsLiquidGlass: false,
        )
        #expect(!fallbackCard.usesOpaqueBacking)
        if case let .ultraThinMaterialFallback(tintOpacity, borderOpacity) = fallbackCard.materialMode {
            #expect(tintOpacity > 0.0)
            #expect(borderOpacity > 0.0)
        } else {
            Issue.record("Expected ultraThinMaterialFallback when supportsLiquidGlass == false")
        }

        // Reduce Transparency forces opaque surface regardless of OS capability
        let reducedTransparency = KithGlassRenderResolver.resolveSurface(
            palette: palette,
            role: .card,
            reduceTransparency: true,
            supportsLiquidGlass: true,
        )
        #expect(reducedTransparency.usesOpaqueBacking)
        if case .opaqueSurface = reducedTransparency.materialMode {
            // Expected
        } else {
            Issue.record("Expected opaqueSurface when reduceTransparency == true")
        }

        // Full-screen / split-view forces opaque sidebar to prevent wallpaper bleed while keeping floating capsule
        // glass
        let fullScreenSidebar = KithGlassRenderResolver.resolveSurface(
            palette: palette,
            role: .sidebar,
            isFullScreenOrSplit: true,
            supportsLiquidGlass: true,
        )
        #expect(fullScreenSidebar.usesOpaqueBacking)
        if case .opaqueSurface = fullScreenSidebar.materialMode {
            // Expected
        } else {
            Issue.record("Expected opaqueSurface for full-screen sidebar")
        }

        let fullScreenCapsule = KithGlassRenderResolver.resolveSurface(
            palette: palette,
            role: .floatingCapsule,
            isFullScreenOrSplit: true,
            supportsLiquidGlass: true,
        )
        #expect(!fullScreenCapsule.usesOpaqueBacking)
        if case .nativeLiquidGlass = fullScreenCapsule.materialMode {
            // Expected
        } else {
            Issue.record("Expected floatingCapsule to remain nativeLiquidGlass in full-screen mode")
        }
    }

    @Test
    func `KithGlassRenderResolver degrades ambient MeshGradient under Reduce Motion and Reduce Transparency`() {
        let palette = ThemeConfiguration(preset: .midnightVelvet).resolvedPalette(for: true)

        let normalMode = KithGlassRenderResolver.resolveAmbientBackdrop(
            palette: palette,
            reduceMotion: false,
            reduceTransparency: false,
        )
        if case let .meshGradient(anchors) = normalMode {
            #expect(anchors.count == ThemeAppearancePalette.requiredMeshAnchorCount)
        } else {
            Issue.record("Expected 9-anchor meshGradient in normal mode")
        }

        let reducedMotion = KithGlassRenderResolver.resolveAmbientBackdrop(
            palette: palette,
            reduceMotion: true,
            reduceTransparency: false,
        )
        if case let .staticLinearGradient(leading, trailing) = reducedMotion {
            #expect(leading == palette.meshAnchors.first)
            #expect(trailing == palette.meshAnchors.last)
        } else {
            Issue.record("Expected staticLinearGradient when reduceMotion == true")
        }

        let reducedTransparency = KithGlassRenderResolver.resolveAmbientBackdrop(
            palette: palette,
            reduceMotion: false,
            reduceTransparency: true,
        )
        #expect(reducedTransparency == .solidSurface(color: palette.surfaceBackground))
    }

    @Test
    @MainActor
    func `ThemeStore hot-updates palettes and preserves active config on invalid JSON import`() throws {
        let store = ThemeStore(configuration: .default, systemIsDark: false, activeCharacterID: "char-kith")
        #expect(!store.effectiveIsDark)
        #expect(store.resolvedPalette.preset == .auroraMist)

        store.selectPreset(.sakuraAmber)
        store.setAppearanceMode(.dark)
        let customAccent = try SRGBColor(red: 0.90, green: 0.92, blue: 0.95)
        store.setCharacterAccent(customAccent, for: "char-kith")

        #expect(store.effectiveIsDark)
        #expect(store.resolvedPalette.preset == .sakuraAmber)
        #expect(store.resolvedPalette.accentContrast.resolvedRatio >= WCAGLevel.largeTextOrIcon.minimumRatio)

        let exported = try store.exportThemeJSON()
        let savedConfig = store.configuration

        // Malformed / out-of-range JSON must fail without mutating active state
        do {
            try store.importThemeJSON(Data("{\"schemaVersion\": 999}".utf8))
            Issue.record("Expected invalidContractFormat for invalid JSON import")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
        #expect(store.configuration == savedConfig)

        // Reset then re-import valid exported JSON atomically
        store.resetToDefault()
        #expect(store.configuration == .default)
        try store.importThemeJSON(exported)
        #expect(store.configuration == savedConfig)
    }

    @Test
    @MainActor
    func `SwiftUI Liquid Glass views and modifiers compile cleanly under macOS 27.3 SDK`() {
        let store = ThemeStore(configuration: ThemeConfiguration(preset: .mintBreeze), systemIsDark: true)
        let palette = store.resolvedPalette

        let composedView = ZStack {
            KithAmbientMeshBackground(palette: palette)
            KithGlassGroupContainer(spacing: 12) {
                Text(L10n.text(.appName))
                    .kithGlassSurface(
                        palette: palette,
                        role: .floatingCapsule,
                        cornerRadius: 20,
                        isFullScreenOrSplit: false,
                        isInteractive: true,
                    )
            }
        }
        .environment(\.kithThemeStore, store)
        .environment(\.kithResolvedPalette, palette)

        #expect(type(of: composedView) != EmptyView.self)
    }
}
