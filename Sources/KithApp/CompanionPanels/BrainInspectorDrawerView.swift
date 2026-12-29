// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore
import SwiftUI

/// Strips raw JSON payloads and scrubs credentials so the Brain Inspector never shows cold JSON or secrets.
public enum BrainInspectorSanitizer: Sendable {
    private static let rawJSONRegex: NSRegularExpression? = {
        do {
            return try NSRegularExpression(
                pattern: #"(?:\[\s*)?\{\s*"[^"\n]{1,64}"\s*:"#,
                options: [],
            )
        } catch {
            return nil
        }
    }()

    private static let fencedJSONRegex: NSRegularExpression? = {
        do {
            return try NSRegularExpression(
                pattern: #"```(?:json)?[\s\S]*?```"#,
                options: [.caseInsensitive],
            )
        } catch {
            return nil
        }
    }()

    private static let bearerFallbackRegex: NSRegularExpression? = {
        do {
            return try NSRegularExpression(
                pattern: #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{6,}"#,
                options: [],
            )
        } catch {
            return nil
        }
    }()

    public static func containsRawJSONPayload(_ text: String) -> Bool {
        guard let regex = rawJSONRegex, !text.isEmpty else { return false }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    public static func sanitizeGentleText(_ text: String, maxLength: Int = 240) -> String {
        guard !text.isEmpty else { return "" }
        var cleaned = text

        if let fenced = fencedJSONRegex {
            let range = NSRange(cleaned.startIndex ..< cleaned.endIndex, in: cleaned)
            cleaned = fenced.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
        }

        cleaned = stripInlineJSONBlocks(cleaned)
        cleaned = LogRedactor.redact(cleaned)

        if let bearer = bearerFallbackRegex {
            let range = NSRange(cleaned.startIndex ..< cleaned.endIndex, in: cleaned)
            cleaned = bearer.stringByReplacingMatches(
                in: cleaned,
                options: [],
                range: range,
                withTemplate: "Bearer [REDACTED]",
            )
        }

        let collapsed = cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let safeLimit = max(1, maxLength)
        if collapsed.count > safeLimit {
            return String(collapsed.prefix(safeLimit))
        }
        return collapsed
    }

    private static func stripInlineJSONBlocks(_ input: String) -> String {
        let chars = Array(input)
        var output = ""
        output.reserveCapacity(chars.count)
        var index = 0

        while index < chars.count {
            let ch = chars[index]
            if ch == "{" || ch == "[" {
                if let endIndex = findBalancedJSONSpanEnd(chars: chars, start: index) {
                    let span = String(chars[index ... endIndex])
                    if containsRawJSONPayload(span) {
                        output.append(" ")
                        index = endIndex + 1
                        continue
                    }
                }
            }
            output.append(ch)
            index += 1
        }
        return output
    }

    private static func findBalancedJSONSpanEnd(chars: [Character], start: Int) -> Int? {
        let openChar = chars[start]
        let closeChar: Character = (openChar == "{") ? "}" : "]"
        var depth = 0
        var inString = false
        var escaped = false
        var cursor = start
        let limit = min(chars.count, start + 4096)

        while cursor < limit {
            let c = chars[cursor]
            if escaped {
                escaped = false
            } else if c == "\\", inString {
                escaped = true
            } else if c == "\"" {
                inString.toggle()
            } else if !inString {
                if c == openChar {
                    depth += 1
                } else if c == closeChar {
                    depth -= 1
                    if depth == 0 {
                        return cursor
                    }
                }
            }
            cursor += 1
        }
        return nil
    }
}

/// Default-collapsed gentle card-based Brain Inspector drawer (zero raw JSON, 100% `L10n` strings).
public struct BrainInspectorDrawerView: View {
    private let snapshot: BrainInspectorSnapshot
    private let palette: ResolvedThemePalette

    @State private var isExpanded: Bool

    public init(
        snapshot: BrainInspectorSnapshot,
        palette: ResolvedThemePalette,
        isInitiallyExpanded: Bool = false,
    ) {
        self.snapshot = snapshot
        self.palette = palette
        _isExpanded = State(initialValue: isInitiallyExpanded)
    }

    public var body: some View {
        DisclosureGroup(L10n.text(.brainDrawerTitle), isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                let summary = BrainInspectorSanitizer.sanitizeGentleText(snapshot.plainLanguageSummary)
                if !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                }

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                    ],
                    spacing: 10,
                ) {
                    memoryCluesCard
                    modelAndCacheCard
                    budgetCard
                    safetyTierCard
                }
            }
            .padding(.top, 8)
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(palette.primaryText.swiftUIColor)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }

    private var memoryCluesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(.brainCardMemories))
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText.swiftUIColor)
            if snapshot.memoryClues.isEmpty {
                Text(L10n.text(.brainCardMemoriesEmpty))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
            } else {
                ForEach(snapshot.memoryClues) { clue in
                    HStack(alignment: .top, spacing: 6) {
                        Text(L10n.text(Self.sourceKey(clue.sourceKind)))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.accent.swiftUIColor)
                        Text(BrainInspectorSanitizer.sanitizeGentleText(clue.gist))
                            .font(.caption)
                            .foregroundStyle(palette.primaryText.swiftUIColor)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(10)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 12)
    }

    private var modelAndCacheCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.text(.brainCardModelCache))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText.swiftUIColor)
                Spacer()
                Text(L10n.text(snapshot.isPromptCacheHit ? .brainCardCacheHit : .brainCardCacheMiss))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.accent.swiftUIColor)
            }
            Text(BrainInspectorSanitizer.sanitizeGentleText(snapshot.activeModelDisplayName, maxLength: 80))
                .font(.caption)
                .foregroundStyle(palette.secondaryText.swiftUIColor)
            ProgressView(value: snapshot.contextFillRatio)
                .tint(palette.accent.swiftUIColor)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(10)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 12)
    }

    private var budgetCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(.brainCardBudget))
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText.swiftUIColor)
            let spendText = "\(MicroCostFormatter.formatUSD(snapshot.todaySpendUSD)) / " +
                MicroCostFormatter.formatUSD(snapshot.dailyBudgetUSD)
            Text(spendText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.secondaryText.swiftUIColor)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(10)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 12)
    }

    private var safetyTierCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(.brainCardSafetyTier))
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText.swiftUIColor)
            Text(L10n.text(Self.safetyTierKey(snapshot.toolSafetyTier)))
                .font(.caption)
                .foregroundStyle(palette.secondaryText.swiftUIColor)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(10)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 12)
    }

    static func sourceKey(_ kind: BrainMemorySourceKind) -> L10nKey {
        switch kind {
        case .hotCache: .brainSourceHotCache
        case .localFTS: .brainSourceLocalFTS
        case .localVector: .brainSourceLocalVector
        case .entityGraph: .brainSourceEntityGraph
        }
    }

    static func safetyTierKey(_ tier: ToolSecurityTier) -> L10nKey {
        switch tier {
        case .l0ReadOnly: .brainSafetyL0
        case .l1LocalWriteOrParse: .brainSafetyL1
        case .l2MeteredCompute: .brainSafetyL2
        case .l3ForbiddenSystem: .brainSafetyL3
        }
    }
}
