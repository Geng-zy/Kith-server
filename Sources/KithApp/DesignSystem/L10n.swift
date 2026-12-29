// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Strongly typed localization keys backed by `Sources/KithApp/Resources/Localizable.xcstrings`.
public enum L10nKey: String, CaseIterable, Sendable, Codable {
    // App & primary navigation
    case appName = "app.name"
    case navWorkbench = "nav.workbench"
    case navMemory = "nav.memory"
    case navEvolution = "nav.evolution"
    case navStorage = "nav.storage"
    case navSettings = "nav.settings"

    // Curated Liquid Glass theme presets
    case themePresetAuroraMistName = "theme.preset.aurora_mist.name"
    case themePresetAuroraMistDesc = "theme.preset.aurora_mist.desc"
    case themePresetSakuraAmberName = "theme.preset.sakura_amber.name"
    case themePresetSakuraAmberDesc = "theme.preset.sakura_amber.desc"
    case themePresetMintBreezeName = "theme.preset.mint_breeze.name"
    case themePresetMintBreezeDesc = "theme.preset.mint_breeze.desc"
    case themePresetMidnightVelvetName = "theme.preset.midnight_velvet.name"
    case themePresetMidnightVelvetDesc = "theme.preset.midnight_velvet.desc"

    // Appearance, custom palette, contrast & import/export
    case themeAppearanceSystem = "theme.appearance.system"
    case themeAppearanceLight = "theme.appearance.light"
    case themeAppearanceDark = "theme.appearance.dark"
    case themePaletteTitle = "theme.palette.title"
    case themePaletteHueShift = "theme.palette.hue_shift"
    case themePaletteSaturation = "theme.palette.saturation"
    case themePaletteGlassIntensity = "theme.palette.glass_intensity"
    case themePaletteCharacterAccent = "theme.palette.character_accent"
    case themeContrastAutoCorrected = "theme.contrast.auto_corrected"
    case themeExportButton = "theme.export.button"
    case themeImportButton = "theme.import.button"
    case themeImportInvalid = "theme.import.invalid"

    // Window & 6-item menu bar control card
    case menuBarOpenMainWindow = "menubar.open_main_window"
    case menuBarToggleFloatingPanel = "menubar.toggle_floating_panel"
    case menuBarToggleVoiceCall = "menubar.toggle_voice_call"
    case menuBarToggleIncognito = "menubar.toggle_incognito"
    case menuBarDaemonHealth = "menubar.daemon_health"
    case menuBarPauseOrQuit = "menubar.pause_or_quit"
    case windowFloatingPin = "window.floating.pin"
    case windowFloatingUnpin = "window.floating.unpin"

    // Common buttons & gentle two-layer error templates
    case commonSave = "common.save"
    case commonCancel = "common.cancel"
    case commonRetry = "common.retry"
    case commonReset = "common.reset"
    case commonCopySanitizedDiagnostics = "common.copy_sanitized_diagnostics"
    case errorGentleTitle = "error.gentle.title"
    case errorGentleSubtitle = "error.gentle.subtitle"
    case errorDetailsDisclosure = "error.details.disclosure"
}

/// Centralized localization lookup bound strictly to `KithApp`'s `Bundle.module`.
public enum L10n: Sendable {
    public static let supportedLocalizations: [String] = ["zh-Hans", "en"]

    public static var resourceBundle: Bundle {
        Bundle.module
    }

    public static func text(_ key: L10nKey) -> String {
        String(localized: String.LocalizationValue(key.rawValue), bundle: .module)
    }

    public static func localized(_ key: L10nKey) -> LocalizedStringResource {
        LocalizedStringResource(
            String.LocalizationValue(key.rawValue),
            bundle: .atURL(Bundle.module.bundleURL),
        )
    }

    /// Returns the URL of the compiled `Localizable.strings` table for a specific localization (e.g. `"zh-Hans"`,
    /// `"en"`).
    public static func localizationTableURL(for localization: String) -> URL? {
        Bundle.module.url(
            forResource: "Localizable",
            withExtension: "strings",
            subdirectory: nil,
            localization: localization,
        )
    }

    /// Returns the catalog JSON URL when bundled uncompiled, or the primary compiled `.strings` table URL.
    public static func catalogJSONURL() -> URL? {
        if let rawCatalog = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings") {
            return rawCatalog
        }
        return localizationTableURL(for: "zh-Hans")
    }

    /// Loads the full key-value dictionary for a compiled localization table inside `Bundle.module`.
    public static func loadLocalizedTable(for localization: String) throws -> [String: String] {
        guard let tableURL = localizationTableURL(for: localization) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Missing compiled Localizable.strings for localization '\(localization)'.",
                isRetryable: false,
            )
        }
        let data = try Data(contentsOf: tableURL)
        let plist = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil,
        )
        guard let table = plist as? [String: String] else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Compiled Localizable.strings for '\(localization)' is not a string map.",
                isRetryable: false,
            )
        }
        return table
    }
}
