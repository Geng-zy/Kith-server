// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Persistable user theme configuration with free-form sliders, character accent overrides, and schema validation.
public struct ThemeConfiguration: Sendable, Equatable, Codable {
    public static let currentSchemaVersion = 1
    public static let hueShiftRange: ClosedRange<Double> = -180.0 ... 180.0
    public static let saturationRange: ClosedRange<Double> = 0.4 ... 1.6
    public static let glassIntensityRange: ClosedRange<Double> = 0.15 ... 1.0
    public static let maxCharacterOverrides = 64

    public let schemaVersion: Int
    public let preset: ThemePresetID
    public let appearanceMode: ThemeAppearanceMode
    public let hueShiftDegrees: Double
    public let saturationMultiplier: Double
    public let glassIntensity: Double
    public let characterAccentOverrides: [String: SRGBColor]
    public let customMeshOverrides: [SRGBColor]?

    public static let `default` = ThemeConfiguration(
        preset: .auroraMist,
        appearanceMode: .system,
        hueShiftDegrees: 0.0,
        saturationMultiplier: 1.0,
        glassIntensity: 0.72,
        characterAccentOverrides: [:],
        customMeshOverrides: nil,
    )

    public init(
        schemaVersion: Int = ThemeConfiguration.currentSchemaVersion,
        preset: ThemePresetID = .auroraMist,
        appearanceMode: ThemeAppearanceMode = .system,
        hueShiftDegrees: Double = 0.0,
        saturationMultiplier: Double = 1.0,
        glassIntensity: Double = 0.72,
        characterAccentOverrides: [String: SRGBColor] = [:],
        customMeshOverrides: [SRGBColor]? = nil,
    ) {
        self.schemaVersion = schemaVersion
        self.preset = preset
        self.appearanceMode = appearanceMode
        self.hueShiftDegrees = hueShiftDegrees
        self.saturationMultiplier = saturationMultiplier
        self.glassIntensity = glassIntensity
        self.characterAccentOverrides = characterAccentOverrides
        self.customMeshOverrides = customMeshOverrides
    }

    /// Validates all schema bounds and structural invariants before applying or serializing.
    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw invalidFormat(
                "Unsupported theme schemaVersion \(schemaVersion); expected \(Self.currentSchemaVersion).",
            )
        }
        guard hueShiftDegrees.isFinite, Self.hueShiftRange.contains(hueShiftDegrees) else {
            throw invalidFormat("hueShiftDegrees must be finite and within \(Self.hueShiftRange).")
        }
        guard saturationMultiplier.isFinite, Self.saturationRange.contains(saturationMultiplier) else {
            throw invalidFormat("saturationMultiplier must be finite and within \(Self.saturationRange).")
        }
        guard glassIntensity.isFinite, Self.glassIntensityRange.contains(glassIntensity) else {
            throw invalidFormat("glassIntensity must be finite and within \(Self.glassIntensityRange).")
        }
        guard characterAccentOverrides.count <= Self.maxCharacterOverrides else {
            throw invalidFormat("characterAccentOverrides exceeds limit of \(Self.maxCharacterOverrides).")
        }
        for key in characterAccentOverrides.keys {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 128 else {
                throw invalidFormat("Invalid character ID key in characterAccentOverrides.")
            }
        }
        if let customMeshOverrides {
            guard customMeshOverrides.count == ThemeAppearancePalette.requiredMeshAnchorCount else {
                throw invalidFormat(
                    "customMeshOverrides must contain exactly \(ThemeAppearancePalette.requiredMeshAnchorCount) colors.",
                )
            }
        }
    }

    /// Resolves the concrete palette for Light/Dark appearance and optional character accent override,
    /// enforcing WCAG 2.1 auto-correction on every foreground role.
    public func resolvedPalette(for isDark: Bool, characterID: String? = nil) -> ResolvedThemePalette {
        let base = preset.palette(isDark: isDark)
        let safeHue = hueShiftDegrees.isFinite
            ? min(Self.hueShiftRange.upperBound, max(Self.hueShiftRange.lowerBound, hueShiftDegrees))
            : 0.0
        let safeSat = saturationMultiplier.isFinite
            ? min(Self.saturationRange.upperBound, max(Self.saturationRange.lowerBound, saturationMultiplier))
            : 1.0
        let sourceMesh = customMeshOverrides.flatMap {
            $0.count == ThemeAppearancePalette.requiredMeshAnchorCount ? $0 : nil
        } ?? base.meshAnchors
        let transformedMesh = sourceMesh.map {
            $0.adjustingHSL(hueShiftDegrees: safeHue, saturationMultiplier: safeSat)
        }
        let transformedGlassTint = base.glassTint.adjustingHSL(
            hueShiftDegrees: safeHue,
            saturationMultiplier: safeSat,
        )
        let rawAccent: SRGBColor = if let characterID, let overrideColor = characterAccentOverrides[characterID] {
            overrideColor
        } else {
            base.accent.adjustingHSL(hueShiftDegrees: safeHue, saturationMultiplier: safeSat)
        }
        let transformedBubbleTint = base.characterBubbleTint.adjustingHSL(
            hueShiftDegrees: safeHue,
            saturationMultiplier: safeSat,
        )

        let primaryRes = WCAGContrastResolver.ensureReadable(
            foreground: base.primaryText,
            on: base.surfaceBackground,
            level: .bodyText,
        )
        let secondaryRes = WCAGContrastResolver.ensureReadable(
            foreground: base.secondaryText,
            on: base.surfaceBackground,
            level: .bodyText,
        )
        let effectiveBubbleBg = transformedBubbleTint.composited(over: base.surfaceBackground)
        let bubbleTextRes = WCAGContrastResolver.ensureReadable(
            foreground: base.primaryText,
            on: effectiveBubbleBg,
            level: .bodyText,
        )
        let accentRes = WCAGContrastResolver.ensureReadable(
            foreground: rawAccent,
            on: base.surfaceBackground,
            level: .largeTextOrIcon,
        )

        let clampedIntensity = min(
            Self.glassIntensityRange.upperBound,
            max(Self.glassIntensityRange.lowerBound, glassIntensity.isFinite ? glassIntensity : base.glassOpacity),
        )
        return ResolvedThemePalette(
            preset: preset,
            isDark: isDark,
            meshAnchors: transformedMesh,
            surfaceBackground: base.surfaceBackground,
            glassTint: transformedGlassTint,
            accent: accentRes.resolvedColor,
            characterBubbleTint: transformedBubbleTint,
            primaryText: primaryRes.resolvedColor,
            secondaryText: secondaryRes.resolvedColor,
            bubbleText: bubbleTextRes.resolvedColor,
            glassOpacity: clampedIntensity,
            primaryTextContrast: primaryRes,
            secondaryTextContrast: secondaryRes,
            bubbleTextContrast: bubbleTextRes,
            accentContrast: accentRes,
        )
    }

    private func invalidFormat(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: L10nKey.themeImportInvalid.rawValue,
            diagnosticDetail: detail,
            isRetryable: false,
        )
    }
}

/// Safe bounded JSON codec for exporting and importing `ThemeConfiguration` files.
public enum ThemeJSONCodec: Sendable {
    public static let maxImportBytes = 256 * 1024

    public static func encode(_ configuration: ThemeConfiguration) throws -> Data {
        try configuration.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return try encoder.encode(configuration)
        } catch {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.themeImportInvalid.rawValue,
                diagnosticDetail: "Failed to encode ThemeConfiguration: \(error)",
                isRetryable: false,
            )
        }
    }

    public static func decode(_ data: Data) throws -> ThemeConfiguration {
        guard !data.isEmpty, data.count <= maxImportBytes else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.themeImportInvalid.rawValue,
                diagnosticDetail: "Theme JSON payload size (\(data.count) bytes) is empty or exceeds \(maxImportBytes).",
                isRetryable: false,
            )
        }
        let configuration: ThemeConfiguration
        do {
            configuration = try JSONDecoder().decode(ThemeConfiguration.self, from: data)
        } catch let domainError as KithDomainError {
            throw domainError
        } catch {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.themeImportInvalid.rawValue,
                diagnosticDetail: "Failed to decode ThemeConfiguration JSON: \(error)",
                isRetryable: false,
            )
        }
        try configuration.validate()
        return configuration
    }
}
