// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import SwiftUI

/// Semantic surface roles controlling Liquid Glass intensity, interactivity, and full-screen backing.
public enum KithGlassSurfaceRole: String, CaseIterable, Sendable, Equatable {
    case card
    case floatingCapsule
    case sidebar
    case popover
    case prominentButton
}

/// Resolved rendering material branch selected by `KithGlassRenderResolver`.
public enum KithGlassMaterialMode: Sendable, Equatable {
    case nativeLiquidGlass(tintOpacity: Double, interactive: Bool)
    case ultraThinMaterialFallback(tintOpacity: Double, borderOpacity: Double)
    case opaqueSurface(borderOpacity: Double)
}

/// Resolved ambient backdrop mode honoring motion and transparency accessibility settings.
public enum KithAmbientBackdropMode: Sendable, Equatable {
    case meshGradient(anchors: [SRGBColor])
    case staticLinearGradient(leading: SRGBColor, trailing: SRGBColor)
    case solidSurface(color: SRGBColor)
}

/// Complete deterministic specification used by `KithGlassSurfaceModifier` to paint a surface.
public struct KithGlassSurfaceSpec: Sendable, Equatable {
    public let role: KithGlassSurfaceRole
    public let materialMode: KithGlassMaterialMode
    public let usesOpaqueBacking: Bool
    public let cornerRadius: CGFloat
    public let tintColor: SRGBColor
    public let backingColor: SRGBColor
    public let borderColor: SRGBColor

    public init(
        role: KithGlassSurfaceRole,
        materialMode: KithGlassMaterialMode,
        usesOpaqueBacking: Bool,
        cornerRadius: CGFloat,
        tintColor: SRGBColor,
        backingColor: SRGBColor,
        borderColor: SRGBColor,
    ) {
        self.role = role
        self.materialMode = materialMode
        self.usesOpaqueBacking = usesOpaqueBacking
        self.cornerRadius = cornerRadius
        self.tintColor = tintColor
        self.backingColor = backingColor
        self.borderColor = borderColor
    }
}

/// Pure `Sendable` resolver deciding Liquid Glass, macOS 15 material fallback, and opaque anti-bleed surfaces.
public enum KithGlassRenderResolver: Sendable {
    public static var runtimeSupportsLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    public static func resolveSurface(
        palette: ResolvedThemePalette,
        role: KithGlassSurfaceRole,
        cornerRadius: CGFloat = 16,
        isFullScreenOrSplit: Bool = false,
        reduceTransparency: Bool = false,
        isInteractive: Bool = false,
        supportsLiquidGlass: Bool = KithGlassRenderResolver.runtimeSupportsLiquidGlass,
    ) -> KithGlassSurfaceSpec {
        let clampedRadius = cornerRadius.isFinite ? max(0, cornerRadius) : 0
        let roleTintWeight = switch role {
        case .card: 0.28
        case .floatingCapsule: 0.34
        case .sidebar: 0.22
        case .popover: 0.36
        case .prominentButton: 0.48
        }
        let tintOpacity = min(0.85, max(0.08, palette.glassOpacity * roleTintWeight))
        let tintColor = (role == .prominentButton) ? palette.accent : palette.glassTint
        let borderColor = palette.isDark ? SRGBColor.white : palette.primaryText
        let mode: KithGlassMaterialMode
        let opaqueBacking: Bool
        if reduceTransparency || (role == .sidebar && isFullScreenOrSplit) {
            mode = .opaqueSurface(borderOpacity: palette.isDark ? 0.26 : 0.18)
            opaqueBacking = true
        } else if supportsLiquidGlass {
            mode = .nativeLiquidGlass(tintOpacity: tintOpacity, interactive: isInteractive || role == .prominentButton)
            opaqueBacking = false
        } else {
            mode = .ultraThinMaterialFallback(tintOpacity: tintOpacity, borderOpacity: palette.isDark ? 0.22 : 0.14)
            opaqueBacking = false
        }
        return KithGlassSurfaceSpec(
            role: role,
            materialMode: mode,
            usesOpaqueBacking: opaqueBacking,
            cornerRadius: clampedRadius,
            tintColor: tintColor,
            backingColor: palette.surfaceBackground,
            borderColor: borderColor,
        )
    }

    public static func resolveAmbientBackdrop(
        palette: ResolvedThemePalette,
        reduceMotion: Bool = false,
        reduceTransparency: Bool = false,
    ) -> KithAmbientBackdropMode {
        if reduceTransparency {
            return .solidSurface(color: palette.surfaceBackground)
        }
        let leading = palette.meshAnchors.first ?? palette.surfaceBackground
        let trailing = palette.meshAnchors.last ?? palette.surfaceBackground
        if reduceMotion || palette.meshAnchors.count != ThemeAppearancePalette.requiredMeshAnchorCount {
            return .staticLinearGradient(leading: leading, trailing: trailing)
        }
        return .meshGradient(anchors: palette.meshAnchors)
    }
}

extension EnvironmentValues {
    // Internal test/snapshot hook: forces `.ultraThinMaterial` fallback during in-process `cacheDisplay` capture
    // where WindowServer out-of-process `NSGlassEffectView` layers cannot be composited without TCC.
    @Entry var kithPreferMaterialSnapshotFallback: Bool = false
}

/// Unified SwiftUI surface modifier rendering native macOS 26 Liquid Glass with macOS 15 `.ultraThinMaterial` fallback.
public struct KithGlassSurfaceModifier: ViewModifier {
    private let palette: ResolvedThemePalette
    private let role: KithGlassSurfaceRole
    private let cornerRadius: CGFloat
    private let isFullScreenOrSplit: Bool
    private let isInteractive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.kithPreferMaterialSnapshotFallback) private var preferMaterialFallback

    public init(
        palette: ResolvedThemePalette,
        role: KithGlassSurfaceRole,
        cornerRadius: CGFloat = 16,
        isFullScreenOrSplit: Bool = false,
        isInteractive: Bool = false,
    ) {
        self.palette = palette
        self.role = role
        self.cornerRadius = cornerRadius
        self.isFullScreenOrSplit = isFullScreenOrSplit
        self.isInteractive = isInteractive
    }

    public func body(content: Content) -> some View {
        let spec = KithGlassRenderResolver.resolveSurface(
            palette: palette,
            role: role,
            cornerRadius: cornerRadius,
            isFullScreenOrSplit: isFullScreenOrSplit,
            reduceTransparency: reduceTransparency,
            isInteractive: isInteractive,
            supportsLiquidGlass: KithGlassRenderResolver.runtimeSupportsLiquidGlass && !preferMaterialFallback,
        )
        let shape = RoundedRectangle(cornerRadius: spec.cornerRadius, style: .continuous)

        switch spec.materialMode {
        case let .opaqueSurface(borderOpacity):
            content
                .background(spec.backingColor.swiftUIColor, in: shape)
                .overlay(shape.strokeBorder(spec.borderColor.swiftUIColor.opacity(borderOpacity), lineWidth: 1))
        case let .nativeLiquidGlass(tintOpacity, interactive):
            if #available(macOS 26.0, *) {
                let glass = Glass.regular
                    .tint(spec.tintColor.swiftUIColor.opacity(tintOpacity))
                    .interactive(interactive)
                content
                    .glassEffect(glass, in: shape)
            } else {
                materialFallback(
                    content: content,
                    spec: spec,
                    shape: shape,
                    tintOpacity: tintOpacity,
                    borderOpacity: palette.isDark ? 0.22 : 0.14,
                )
            }
        case let .ultraThinMaterialFallback(tintOpacity, borderOpacity):
            materialFallback(
                content: content,
                spec: spec,
                shape: shape,
                tintOpacity: tintOpacity,
                borderOpacity: borderOpacity,
            )
        }
    }

    private func materialFallback(
        content: Content,
        spec: KithGlassSurfaceSpec,
        shape: RoundedRectangle,
        tintOpacity: Double,
        borderOpacity: Double,
    ) -> some View {
        content
            .background(.ultraThinMaterial, in: shape)
            .background(spec.tintColor.swiftUIColor.opacity(tintOpacity), in: shape)
            .overlay(shape.strokeBorder(spec.borderColor.swiftUIColor.opacity(borderOpacity), lineWidth: 1))
    }
}

public extension View {
    /// Applies the unified Kith Liquid Glass / macOS 15 material / opaque anti-bleed surface treatment.
    func kithGlassSurface(
        palette: ResolvedThemePalette,
        role: KithGlassSurfaceRole = .card,
        cornerRadius: CGFloat = 16,
        isFullScreenOrSplit: Bool = false,
        isInteractive: Bool = false,
    ) -> some View {
        modifier(
            KithGlassSurfaceModifier(
                palette: palette,
                role: role,
                cornerRadius: cornerRadius,
                isFullScreenOrSplit: isFullScreenOrSplit,
                isInteractive: isInteractive,
            ),
        )
    }
}

/// Groups neighboring Liquid Glass controls in a native `GlassEffectContainer` on macOS 26+ while passing through on
/// macOS 15.
public struct KithGlassGroupContainer<Content: View>: View {
    private let spacing: CGFloat?
    private let content: () -> Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Ambient 3×3 `MeshGradient` backdrop that degrades cleanly under Reduce Motion and Reduce Transparency.
public struct KithAmbientMeshBackground: View {
    private static let meshGridPoints: [SIMD2<Float>] = [
        SIMD2(0.0, 0.0), SIMD2(0.5, 0.0), SIMD2(1.0, 0.0),
        SIMD2(0.0, 0.5), SIMD2(0.5, 0.5), SIMD2(1.0, 0.5),
        SIMD2(0.0, 1.0), SIMD2(0.5, 1.0), SIMD2(1.0, 1.0),
    ]

    private let palette: ResolvedThemePalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(palette: ResolvedThemePalette) {
        self.palette = palette
    }

    public var body: some View {
        switch KithGlassRenderResolver.resolveAmbientBackdrop(
            palette: palette,
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
        ) {
        case let .solidSurface(color):
            color.swiftUIColor
        case let .staticLinearGradient(leading, trailing):
            LinearGradient(
                colors: [leading.swiftUIColor, trailing.swiftUIColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing,
            )
        case let .meshGradient(anchors):
            MeshGradient(
                width: 3,
                height: 3,
                points: Self.meshGridPoints,
                colors: anchors.map(\.swiftUIColor),
                background: palette.surfaceBackground.swiftUIColor,
                smoothsColors: true,
            )
        }
    }
}
