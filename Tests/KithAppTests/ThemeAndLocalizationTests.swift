// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import Testing

@Suite("Phase 6 Step 30a — Theme System, WCAG 2.1 & Localization Tests")
struct ThemeAndLocalizationTests {
    @Test
    func `All 4 presets natively pass WCAG AA contrast in both Light and Dark appearances`() {
        for preset in ThemePresetID.allCases {
            for isDark in [false, true] {
                let palette = preset.palette(isDark: isDark)
                #expect(palette.meshAnchors.count == ThemeAppearancePalette.requiredMeshAnchorCount)

                let primaryRatio = palette.primaryText.contrastRatio(against: palette.surfaceBackground)
                let secondaryRatio = palette.secondaryText.contrastRatio(against: palette.surfaceBackground)
                let accentRatio = palette.accent.contrastRatio(against: palette.surfaceBackground)
                let bubbleSurface = palette.characterBubbleTint.composited(over: palette.surfaceBackground)
                let bubbleTextRatio = palette.primaryText.contrastRatio(against: bubbleSurface)

                #expect(primaryRatio >= WCAGLevel.bodyText.minimumRatio)
                #expect(secondaryRatio >= WCAGLevel.bodyText.minimumRatio)
                #expect(accentRatio >= WCAGLevel.largeTextOrIcon.minimumRatio)
                #expect(bubbleTextRatio >= WCAGLevel.bodyText.minimumRatio)

                let resolved = ThemeConfiguration(preset: preset).resolvedPalette(for: isDark)
                #expect(!resolved.wasAnyContrastAutoCorrected)
            }
        }
    }

    @Test
    func `WCAGContrastResolver auto-corrects low-contrast foregrounds and preserves compliant ones`() throws {
        // Low contrast: light gray on pure white
        let lightGray = try SRGBColor(red: 0.82, green: 0.84, blue: 0.88)
        let onWhite = WCAGContrastResolver.ensureReadable(foreground: lightGray, on: .white, level: .bodyText)
        #expect(onWhite.wasAutoCorrected)
        #expect(onWhite.originalRatio < 4.5)
        #expect(onWhite.resolvedRatio >= 4.5)
        #expect(onWhite.resolvedColor.contrastRatio(against: .white) >= 4.5)

        // Low contrast: deep navy on pure black
        let deepNavy = try SRGBColor(red: 0.08, green: 0.11, blue: 0.22)
        let onBlack = WCAGContrastResolver.ensureReadable(foreground: deepNavy, on: .black, level: .bodyText)
        #expect(onBlack.wasAutoCorrected)
        #expect(onBlack.originalRatio < 4.5)
        #expect(onBlack.resolvedRatio >= 4.5)

        // Low contrast translucent foreground on white for large text / icon
        let faintMint = try SRGBColor(red: 0.20, green: 0.65, blue: 0.55, alpha: 0.25)
        let largeIcon = WCAGContrastResolver.ensureReadable(
            foreground: faintMint,
            on: .white,
            level: .largeTextOrIcon,
        )
        #expect(largeIcon.wasAutoCorrected)
        #expect(largeIcon.originalRatio < 3.0)
        #expect(largeIcon.resolvedRatio >= 3.0)

        // Already compliant combination remains untouched
        let darkInk = try SRGBColor(red: 0.08, green: 0.10, blue: 0.15)
        let alreadyOk = WCAGContrastResolver.ensureReadable(foreground: darkInk, on: .white, level: .bodyText)
        #expect(!alreadyOk.wasAutoCorrected)
        #expect(alreadyOk.resolvedColor == darkInk)
        #expect(alreadyOk.resolvedRatio == alreadyOk.originalRatio)
    }

    @Test
    func `Custom palette character override and ThemeJSONCodec round-trip & malformed rejection`() throws {
        let lowContrastOverride = try SRGBColor(red: 0.92, green: 0.93, blue: 0.95)
        let customMesh = ThemePresetID.mintBreeze.lightPalette.meshAnchors
        let config = ThemeConfiguration(
            preset: .sakuraAmber,
            appearanceMode: .dark,
            hueShiftDegrees: 18.0,
            saturationMultiplier: 1.15,
            glassIntensity: 0.65,
            characterAccentOverrides: ["char-aria": lowContrastOverride],
            customMeshOverrides: customMesh,
        )

        // Character accent override should be auto-corrected on light background
        let resolvedLight = config.resolvedPalette(for: false, characterID: "char-aria")
        #expect(resolvedLight.accentContrast.wasAutoCorrected)
        #expect(resolvedLight.accentContrast.resolvedRatio >= WCAGLevel.largeTextOrIcon.minimumRatio)
        #expect(resolvedLight.meshAnchors.count == ThemeAppearancePalette.requiredMeshAnchorCount)

        // Deterministic JSON round-trip
        let encoded = try ThemeJSONCodec.encode(config)
        let decoded = try ThemeJSONCodec.decode(encoded)
        #expect(decoded == config)

        // Reject unsupported schemaVersion
        let badSchema = ThemeConfiguration(schemaVersion: 99)
        do {
            _ = try ThemeJSONCodec.encode(badSchema)
            Issue.record("Expected invalidContractFormat for unsupported schemaVersion")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        // Reject out-of-range glassIntensity
        let badIntensityJSON = Data(
            """
            {
              "appearanceMode": "system",
              "characterAccentOverrides": {},
              "glassIntensity": 1.85,
              "hueShiftDegrees": 0,
              "preset": "auroraMist",
              "saturationMultiplier": 1,
              "schemaVersion": 1
            }
            """.utf8,
        )
        do {
            _ = try ThemeJSONCodec.decode(badIntensityJSON)
            Issue.record("Expected invalidContractFormat for out-of-range glassIntensity")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        // Reject customMeshOverrides with invalid count (5 instead of 9)
        let fiveColors = Array(customMesh.prefix(5))
        let badMeshConfig = ThemeConfiguration(customMeshOverrides: fiveColors)
        do {
            _ = try ThemeJSONCodec.encode(badMeshConfig)
            Issue.record("Expected invalidContractFormat for 5-anchor customMeshOverrides")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        // Reject corrupt JSON and non-hex sign-prefixed hex strings
        #expect(SRGBColor(hex: "+12345") == nil)
        #expect(SRGBColor(hex: "#2557D6")?.hexString == "#2557D6")
        do {
            _ = try ThemeJSONCodec.decode(Data("{not valid json".utf8))
            Issue.record("Expected invalidContractFormat for corrupt JSON")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
    }

    @Test
    func `Compiled Localizable.xcstrings contains 100% parity non-empty zh-Hans and en entries`() throws {
        #expect(L10n.catalogJSONURL() != nil)

        let zhTable = try L10n.loadLocalizedTable(for: "zh-Hans")
        let enTable = try L10n.loadLocalizedTable(for: "en")
        let expectedKeys = Set(L10nKey.allCases.map(\.rawValue))

        #expect(Set(zhTable.keys) == expectedKeys)
        #expect(Set(enTable.keys) == expectedKeys)

        for key in L10nKey.allCases {
            let zhValue = zhTable[key.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let enValue = enTable[key.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(!zhValue.isEmpty)
            #expect(!enValue.isEmpty)
            #expect(zhValue != key.rawValue)
            #expect(enValue != key.rawValue)

            // Verify runtime String(localized:bundle: .module) also resolves to a non-empty string
            let resolved = L10n.text(key).trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(!resolved.isEmpty)
            #expect(resolved != key.rawValue)
        }
    }
}
