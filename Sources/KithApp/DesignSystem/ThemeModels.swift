// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import SwiftUI

/// Immutable sRGB color value with strict `[0.0, 1.0]` finite channel validation and WCAG 2.1 contrast math.
public struct SRGBColor: Sendable, Equatable, Codable, Hashable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public static let black = SRGBColor(clampedRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
    public static let white = SRGBColor(clampedRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) throws {
        guard Self.isValidChannel(red),
              Self.isValidChannel(green),
              Self.isValidChannel(blue),
              Self.isValidChannel(alpha)
        else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.themeImportInvalid.rawValue,
                diagnosticDetail: "SRGBColor channels must be finite values in [0.0, 1.0].",
                isRetryable: false,
            )
        }
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(clampedRed: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        red = Self.clampChannel(clampedRed)
        self.green = Self.clampChannel(green)
        self.blue = Self.clampChannel(blue)
        self.alpha = Self.clampChannel(alpha)
    }

    public init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard raw.count == 6 || raw.count == 8,
              raw.allSatisfy(\.isHexDigit),
              let value = UInt64(raw, radix: 16)
        else {
            return nil
        }
        if raw.count == 6 {
            red = Double((value >> 16) & 0xFF) / 255.0
            green = Double((value >> 8) & 0xFF) / 255.0
            blue = Double(value & 0xFF) / 255.0
            alpha = 1.0
        } else {
            red = Double((value >> 24) & 0xFF) / 255.0
            green = Double((value >> 16) & 0xFF) / 255.0
            blue = Double((value >> 8) & 0xFF) / 255.0
            alpha = Double(value & 0xFF) / 255.0
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let r = try container.decode(Double.self, forKey: .red)
        let g = try container.decode(Double.self, forKey: .green)
        let b = try container.decode(Double.self, forKey: .blue)
        let a = try container.decodeIfPresent(Double.self, forKey: .alpha) ?? 1.0
        try self.init(red: r, green: g, blue: b, alpha: a)
    }

    public var hexString: String {
        let r = Int((red * 255.0).rounded())
        let g = Int((green * 255.0).rounded())
        let b = Int((blue * 255.0).rounded())
        let a = Int((alpha * 255.0).rounded())
        if a == 255 {
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        return String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }

    public var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    /// WCAG 2.1 relative luminance using standard sRGB threshold `0.04045`.
    public var relativeLuminance: Double {
        0.2126 * Self.linearize(red) + 0.7152 * Self.linearize(green) + 0.0722 * Self.linearize(blue)
    }

    /// Composites this foreground color over an opaque backing surface using standard source-over blending.
    public func composited(over background: SRGBColor) -> SRGBColor {
        guard alpha < 1.0 else { return self }
        let inv = 1.0 - alpha
        return SRGBColor(
            clampedRed: red * alpha + background.red * inv,
            green: green * alpha + background.green * inv,
            blue: blue * alpha + background.blue * inv,
            alpha: 1.0,
        )
    }

    /// WCAG 2.1 contrast ratio against `background` (`[1.0, 21.0]`), compositing translucent foregrounds first.
    public func contrastRatio(against background: SRGBColor) -> Double {
        let blended = composited(over: background)
        let l1 = max(blended.relativeLuminance, background.relativeLuminance)
        let l2 = min(blended.relativeLuminance, background.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    func adjustingHSL(hueShiftDegrees: Double, saturationMultiplier: Double) -> SRGBColor {
        let (h, s, l) = toHSL()
        var shiftedHue = (h + hueShiftDegrees).truncatingRemainder(dividingBy: 360.0)
        if shiftedHue < 0 { shiftedHue += 360.0 }
        let scaledSat = min(1.0, max(0.0, s * saturationMultiplier))
        return Self.fromHSL(hue: shiftedHue, saturation: scaledSat, lightness: l, alpha: alpha)
    }

    func toHSL() -> (hue: Double, saturation: Double, lightness: Double) {
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let delta = maxC - minC
        let lightness = (maxC + minC) / 2.0
        guard delta > 1e-9 else { return (0.0, 0.0, lightness) }
        let denom = 1.0 - abs(2.0 * lightness - 1.0)
        let saturation = denom > 1e-9 ? min(1.0, delta / denom) : 0.0
        var hue = if maxC == red {
            60.0 * (((green - blue) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == green {
            60.0 * (((blue - red) / delta) + 2.0)
        } else {
            60.0 * (((red - green) / delta) + 4.0)
        }
        if hue < 0 { hue += 360.0 }
        return (hue, saturation, lightness)
    }

    static func fromHSL(hue: Double, saturation: Double, lightness: Double, alpha: Double = 1.0) -> SRGBColor {
        let c = (1.0 - abs(2.0 * lightness - 1.0)) * saturation
        let hPrime = hue / 60.0
        let x = c * (1.0 - abs(hPrime.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = lightness - c / 2.0
        let (r1, g1, b1): (Double, Double, Double) = switch hPrime {
        case ..<1.0: (c, x, 0.0)
        case ..<2.0: (x, c, 0.0)
        case ..<3.0: (0.0, c, x)
        case ..<4.0: (0.0, x, c)
        case ..<5.0: (x, 0.0, c)
        default: (c, 0.0, x)
        }
        return SRGBColor(clampedRed: r1 + m, green: g1 + m, blue: b1 + m, alpha: alpha)
    }

    private static func isValidChannel(_ value: Double) -> Bool {
        value.isFinite && value >= 0.0 && value <= 1.0
    }

    private static func clampChannel(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(1.0, max(0.0, value))
    }

    private static func linearize(_ channel: Double) -> Double {
        channel <= 0.04045 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
    }
}

/// WCAG 2.1 contrast threshold tiers enforced across the desktop design system.
public enum WCAGLevel: Sendable, Equatable, Codable {
    case bodyText
    case largeTextOrIcon

    public var minimumRatio: Double {
        switch self {
        case .bodyText: 4.5
        case .largeTextOrIcon: 3.0
        }
    }
}

/// Deterministic output of WCAG 2.1 readability verification and auto-correction.
public struct WCAGContrastResolution: Sendable, Equatable, Codable {
    public let resolvedColor: SRGBColor
    public let originalRatio: Double
    public let resolvedRatio: Double
    public let wasAutoCorrected: Bool

    public init(
        resolvedColor: SRGBColor,
        originalRatio: Double,
        resolvedRatio: Double,
        wasAutoCorrected: Bool,
    ) {
        self.resolvedColor = resolvedColor
        self.originalRatio = originalRatio
        self.resolvedRatio = resolvedRatio
        self.wasAutoCorrected = wasAutoCorrected
    }
}

/// Preserves foreground hue/saturation while minimally shifting lightness/opacity until WCAG 2.1 compliance is met.
public enum WCAGContrastResolver: Sendable {
    public static func ensureReadable(
        foreground: SRGBColor,
        on background: SRGBColor,
        level: WCAGLevel,
    ) -> WCAGContrastResolution {
        let originalRatio = foreground.contrastRatio(against: background)
        let threshold = level.minimumRatio
        if originalRatio >= threshold {
            return WCAGContrastResolution(
                resolvedColor: foreground,
                originalRatio: originalRatio,
                resolvedRatio: originalRatio,
                wasAutoCorrected: false,
            )
        }

        let (hue, saturation, baseLightness) = foreground.toHSL()
        let whiteRatio = SRGBColor.white.contrastRatio(against: background)
        let blackRatio = SRGBColor.black.contrastRatio(against: background)

        var candidates: [(shift: Double, color: SRGBColor, ratio: Double)] = []
        if whiteRatio >= threshold {
            candidates.append(
                searchDirection(
                    hue: hue,
                    saturation: saturation,
                    baseLightness: baseLightness,
                    baseAlpha: foreground.alpha,
                    targetLightness: 1.0,
                    fallbackColor: .white,
                    background: background,
                    threshold: threshold,
                ),
            )
        }
        if blackRatio >= threshold {
            candidates.append(
                searchDirection(
                    hue: hue,
                    saturation: saturation,
                    baseLightness: baseLightness,
                    baseAlpha: foreground.alpha,
                    targetLightness: 0.0,
                    fallbackColor: .black,
                    background: background,
                    threshold: threshold,
                ),
            )
        }

        if let best = candidates.min(by: { $0.shift < $1.shift }) {
            return WCAGContrastResolution(
                resolvedColor: best.color,
                originalRatio: originalRatio,
                resolvedRatio: best.ratio,
                wasAutoCorrected: true,
            )
        }

        let ultimate = whiteRatio >= blackRatio ? SRGBColor.white : SRGBColor.black
        return WCAGContrastResolution(
            resolvedColor: ultimate,
            originalRatio: originalRatio,
            resolvedRatio: ultimate.contrastRatio(against: background),
            wasAutoCorrected: true,
        )
    }

    private static func searchDirection(
        hue: Double,
        saturation: Double,
        baseLightness: Double,
        baseAlpha: Double,
        targetLightness: Double,
        fallbackColor: SRGBColor,
        background: SRGBColor,
        threshold: Double,
    ) -> (shift: Double, color: SRGBColor, ratio: Double) {
        var low = 0.0
        var high = 1.0
        for _ in 0 ..< 24 {
            let mid = (low + high) * 0.5
            let probe = shiftedColor(
                hue: hue,
                saturation: saturation,
                baseLightness: baseLightness,
                baseAlpha: baseAlpha,
                targetLightness: targetLightness,
                progress: mid,
            )
            if probe.contrastRatio(against: background) >= threshold {
                high = mid
            } else {
                low = mid
            }
        }
        let candidate = shiftedColor(
            hue: hue,
            saturation: saturation,
            baseLightness: baseLightness,
            baseAlpha: baseAlpha,
            targetLightness: targetLightness,
            progress: high,
        )
        let ratio = candidate.contrastRatio(against: background)
        if ratio >= threshold {
            return (high, candidate, ratio)
        }
        return (1.0, fallbackColor, fallbackColor.contrastRatio(against: background))
    }

    private static func shiftedColor(
        hue: Double,
        saturation: Double,
        baseLightness: Double,
        baseAlpha: Double,
        targetLightness: Double,
        progress: Double,
    ) -> SRGBColor {
        let nextLightness = baseLightness + (targetLightness - baseLightness) * progress
        let nextAlpha = baseAlpha + (1.0 - baseAlpha) * progress
        return SRGBColor.fromHSL(
            hue: hue,
            saturation: saturation,
            lightness: nextLightness,
            alpha: nextAlpha,
        )
    }
}
