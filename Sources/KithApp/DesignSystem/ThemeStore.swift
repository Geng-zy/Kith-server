// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import Observation
import SwiftUI

/// Zero-restart observable theme state container for `KithApp`.
@Observable
@MainActor
public final class ThemeStore {
    public private(set) var configuration: ThemeConfiguration
    public var systemIsDark: Bool
    public var activeCharacterID: String?

    public init(
        configuration: ThemeConfiguration = .default,
        systemIsDark: Bool = false,
        activeCharacterID: String? = nil,
    ) {
        self.configuration = configuration
        self.systemIsDark = systemIsDark
        self.activeCharacterID = activeCharacterID
    }

    public var effectiveIsDark: Bool {
        switch configuration.appearanceMode {
        case .system: systemIsDark
        case .light: false
        case .dark: true
        }
    }

    public var resolvedPalette: ResolvedThemePalette {
        configuration.resolvedPalette(for: effectiveIsDark, characterID: activeCharacterID)
    }

    /// Validates `next` before atomically replacing the active configuration so invalid input never corrupts state.
    public func applyConfiguration(_ next: ThemeConfiguration) throws {
        try next.validate()
        configuration = next
    }

    public func importThemeJSON(_ data: Data) throws {
        let decoded = try ThemeJSONCodec.decode(data)
        configuration = decoded
    }

    public func exportThemeJSON() throws -> Data {
        try ThemeJSONCodec.encode(configuration)
    }

    public func selectPreset(_ preset: ThemePresetID) {
        configuration = ThemeConfiguration(
            schemaVersion: configuration.schemaVersion,
            preset: preset,
            appearanceMode: configuration.appearanceMode,
            hueShiftDegrees: configuration.hueShiftDegrees,
            saturationMultiplier: configuration.saturationMultiplier,
            glassIntensity: configuration.glassIntensity,
            characterAccentOverrides: configuration.characterAccentOverrides,
            customMeshOverrides: configuration.customMeshOverrides,
        )
    }

    public func setAppearanceMode(_ mode: ThemeAppearanceMode) {
        configuration = ThemeConfiguration(
            schemaVersion: configuration.schemaVersion,
            preset: configuration.preset,
            appearanceMode: mode,
            hueShiftDegrees: configuration.hueShiftDegrees,
            saturationMultiplier: configuration.saturationMultiplier,
            glassIntensity: configuration.glassIntensity,
            characterAccentOverrides: configuration.characterAccentOverrides,
            customMeshOverrides: configuration.customMeshOverrides,
        )
    }

    public func setCharacterAccent(_ color: SRGBColor?, for characterID: String) {
        let trimmed = characterID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return }
        var overrides = configuration.characterAccentOverrides
        if let color {
            if overrides[trimmed] == nil, overrides.count >= ThemeConfiguration.maxCharacterOverrides {
                return
            }
            overrides[trimmed] = color
        } else {
            overrides.removeValue(forKey: trimmed)
        }
        configuration = ThemeConfiguration(
            schemaVersion: configuration.schemaVersion,
            preset: configuration.preset,
            appearanceMode: configuration.appearanceMode,
            hueShiftDegrees: configuration.hueShiftDegrees,
            saturationMultiplier: configuration.saturationMultiplier,
            glassIntensity: configuration.glassIntensity,
            characterAccentOverrides: overrides,
            customMeshOverrides: configuration.customMeshOverrides,
        )
    }

    public func resetToDefault() {
        configuration = .default
    }
}

public extension EnvironmentValues {
    @Entry var kithThemeStore: ThemeStore?
    @Entry var kithResolvedPalette: ResolvedThemePalette = ThemeConfiguration.default.resolvedPalette(for: false)
}
