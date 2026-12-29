// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Four curated light/dark high-chroma Liquid Glass presets shipping out of the box.
public enum ThemePresetID: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case auroraMist
    case sakuraAmber
    case mintBreeze
    case midnightVelvet

    public var id: String {
        rawValue
    }

    public var nameKey: L10nKey {
        switch self {
        case .auroraMist: .themePresetAuroraMistName
        case .sakuraAmber: .themePresetSakuraAmberName
        case .mintBreeze: .themePresetMintBreezeName
        case .midnightVelvet: .themePresetMidnightVelvetName
        }
    }

    public var descriptionKey: L10nKey {
        switch self {
        case .auroraMist: .themePresetAuroraMistDesc
        case .sakuraAmber: .themePresetSakuraAmberDesc
        case .mintBreeze: .themePresetMintBreezeDesc
        case .midnightVelvet: .themePresetMidnightVelvetDesc
        }
    }

    public func palette(isDark: Bool) -> ThemeAppearancePalette {
        isDark ? darkPalette : lightPalette
    }

    public var lightPalette: ThemeAppearancePalette {
        switch self {
        case .auroraMist:
            ThemeAppearancePalette(
                meshAnchors: Self.hexes([
                    "#EEF4FF", "#DCE8FF", "#EAE4FF",
                    "#E4F0FF", "#F5F7FF", "#E6DCFF",
                    "#D9E9FF", "#EDF2FF", "#DFD9FF",
                ]),
                surfaceBackground: Self.hex("#F6F8FC"),
                glassTint: Self.hex("#DCE8FF", alpha: 0.42),
                accent: Self.hex("#2557D6"),
                characterBubbleTint: Self.hex("#E4ECFF"),
                primaryText: Self.hex("#131C2E"),
                secondaryText: Self.hex("#43526E"),
                glassOpacity: 0.72,
            )
        case .sakuraAmber:
            ThemeAppearancePalette(
                meshAnchors: Self.hexes([
                    "#FFF2F5", "#FFE2EA", "#FFF0DF",
                    "#FFE8EE", "#FFF7F4", "#FFE6CC",
                    "#FFDCE6", "#FFF1E8", "#FFE1C4",
                ]),
                surfaceBackground: Self.hex("#FCF7F5"),
                glassTint: Self.hex("#FFE0E8", alpha: 0.44),
                accent: Self.hex("#B5355C"),
                characterBubbleTint: Self.hex("#FCE6EC"),
                primaryText: Self.hex("#2B161E"),
                secondaryText: Self.hex("#66414E"),
                glassOpacity: 0.74,
            )
        case .mintBreeze:
            ThemeAppearancePalette(
                meshAnchors: Self.hexes([
                    "#EAFBF6", "#D4F5EA", "#E1F2FA",
                    "#DFF7F0", "#F3FBF9", "#D7EDF8",
                    "#CCF1E5", "#E8F7F4", "#D0E7F5",
                ]),
                surfaceBackground: Self.hex("#F3FAF8"),
                glassTint: Self.hex("#D2F3E8", alpha: 0.42),
                accent: Self.hex("#0E7464"),
                characterBubbleTint: Self.hex("#DDF4EC"),
                primaryText: Self.hex("#102924"),
                secondaryText: Self.hex("#3A5C54"),
                glassOpacity: 0.70,
            )
        case .midnightVelvet:
            ThemeAppearancePalette(
                meshAnchors: Self.hexes([
                    "#ECEAFF", "#DDD8FF", "#F2E6FF",
                    "#E5E2FF", "#F5F4FF", "#EDE0FA",
                    "#D9D4FA", "#EBE8FF", "#F5E7D6",
                ]),
                surfaceBackground: Self.hex("#F4F3FA"),
                glassTint: Self.hex("#DDD8FA", alpha: 0.44),
                accent: Self.hex("#4E35B8"),
                characterBubbleTint: Self.hex("#E5E0FA"),
                primaryText: Self.hex("#191433"),
                secondaryText: Self.hex("#4B436E"),
                glassOpacity: 0.74,
            )
        }
    }

    public var darkPalette: ThemeAppearancePalette {
        switch self {
        case .auroraMist:
            ThemeAppearancePalette(
                meshAnchors: Self.hexes([
                    "#0E1629", "#152544", "#1E1B42",
                    "#111D35", "#0C1424", "#1B2145",
                    "#142848", "#101B33", "#241E4A",
                ]),
                surfaceBackground: Self.hex("#0E1525"),
                glassTint: Self.hex("#2A4A8A", alpha: 0.34),
                accent: Self.hex("#7BA6FF"),
                characterBubbleTint: Self.hex("#1B2A48"),
                primaryText: Self.hex("#EEF4FF"),
                secondaryText: Self.hex("#A7BADB"),
                glassOpacity: 0.64,
            )
        case .sakuraAmber:
            ThemeAppearancePalette(
                meshAnchors: Self.hexes([
                    "#211118", "#351824", "#332018",
                    "#28141D", "#1B0F15", "#38211C",
                    "#3B1A28", "#26151B", "#3E261B",
                ]),
                surfaceBackground: Self.hex("#1D1016"),
                glassTint: Self.hex("#8A3452", alpha: 0.34),
                accent: Self.hex("#FF8FB1"),
                characterBubbleTint: Self.hex("#331B25"),
                primaryText: Self.hex("#FFF0F4"),
                secondaryText: Self.hex("#D9AEBC"),
                glassOpacity: 0.66,
            )
        case .mintBreeze:
            ThemeAppearancePalette(
                meshAnchors: Self.hexes([
                    "#0B1E1B", "#12342E", "#122938",
                    "#0E2522", "#091816", "#132D3B",
                    "#133B34", "#0E2421", "#163140",
                ]),
                surfaceBackground: Self.hex("#0B1B18"),
                glassTint: Self.hex("#1F6E5F", alpha: 0.34),
                accent: Self.hex("#5CE0C8"),
                characterBubbleTint: Self.hex("#15312C"),
                primaryText: Self.hex("#EAFCF7"),
                secondaryText: Self.hex("#9CCAC0"),
                glassOpacity: 0.64,
            )
        case .midnightVelvet:
            ThemeAppearancePalette(
                meshAnchors: Self.hexes([
                    "#0D0B1F", "#1B1540", "#291845",
                    "#120E2B", "#090717", "#241740",
                    "#1B1847", "#140F30", "#33233F",
                ]),
                surfaceBackground: Self.hex("#0C0A1C"),
                glassTint: Self.hex("#4C3899", alpha: 0.36),
                accent: Self.hex("#C7A6FF"),
                characterBubbleTint: Self.hex("#211A42"),
                primaryText: Self.hex("#F3F0FF"),
                secondaryText: Self.hex("#B8AEDB"),
                glassOpacity: 0.68,
            )
        }
    }

    private static func hex(_ value: String, alpha: Double = 1.0) -> SRGBColor {
        guard let base = SRGBColor(hex: value) else {
            return .black
        }
        return SRGBColor(clampedRed: base.red, green: base.green, blue: base.blue, alpha: alpha)
    }

    private static func hexes(_ values: [String]) -> [SRGBColor] {
        values.map { hex($0) }
    }
}

/// Appearance preference for the Liquid Glass desktop theme system.
public enum ThemeAppearanceMode: String, CaseIterable, Sendable, Equatable, Codable {
    case system
    case light
    case dark

    public var titleKey: L10nKey {
        switch self {
        case .system: .themeAppearanceSystem
        case .light: .themeAppearanceLight
        case .dark: .themeAppearanceDark
        }
    }
}

/// Complete single-appearance palette for a curated preset (3×3 `MeshGradient` anchors + surfaces + text).
public struct ThemeAppearancePalette: Sendable, Equatable, Codable {
    public static let requiredMeshAnchorCount = 9

    public let meshAnchors: [SRGBColor]
    public let surfaceBackground: SRGBColor
    public let glassTint: SRGBColor
    public let accent: SRGBColor
    public let characterBubbleTint: SRGBColor
    public let primaryText: SRGBColor
    public let secondaryText: SRGBColor
    public let glassOpacity: Double

    public init(
        meshAnchors: [SRGBColor],
        surfaceBackground: SRGBColor,
        glassTint: SRGBColor,
        accent: SRGBColor,
        characterBubbleTint: SRGBColor,
        primaryText: SRGBColor,
        secondaryText: SRGBColor,
        glassOpacity: Double,
    ) {
        self.meshAnchors = meshAnchors
        self.surfaceBackground = surfaceBackground
        self.glassTint = glassTint
        self.accent = accent
        self.characterBubbleTint = characterBubbleTint
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.glassOpacity = min(1.0, max(0.0, glassOpacity))
    }
}

/// Runtime-resolved palette after applying custom sliders, character accent overrides, and WCAG 2.1 enforcement.
public struct ResolvedThemePalette: Sendable, Equatable {
    public let preset: ThemePresetID
    public let isDark: Bool
    public let meshAnchors: [SRGBColor]
    public let surfaceBackground: SRGBColor
    public let glassTint: SRGBColor
    public let accent: SRGBColor
    public let characterBubbleTint: SRGBColor
    public let primaryText: SRGBColor
    public let secondaryText: SRGBColor
    public let bubbleText: SRGBColor
    public let glassOpacity: Double
    public let primaryTextContrast: WCAGContrastResolution
    public let secondaryTextContrast: WCAGContrastResolution
    public let bubbleTextContrast: WCAGContrastResolution
    public let accentContrast: WCAGContrastResolution

    public var wasAnyContrastAutoCorrected: Bool {
        primaryTextContrast.wasAutoCorrected
            || secondaryTextContrast.wasAutoCorrected
            || bubbleTextContrast.wasAutoCorrected
            || accentContrast.wasAutoCorrected
    }
}
