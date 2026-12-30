// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import Testing

@Suite("Phase 8 Step 41b — Full Localizable.xcstrings Bidirectional & Format-Placeholder Audit")
struct LocalizationAuditTests {
    private static let repoRootURL: URL = .init(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let xcstringsURL: URL = repoRootURL
        .appendingPathComponent("Sources/KithApp/Resources/Localizable.xcstrings", isDirectory: false)

    /// Matches real printf/Foundation format placeholders while excluding literal percentages like `50% Off`.
    private static let placeholderRegex: NSRegularExpression = {
        let pattern = #"%(?:\d+\$)?(?:[+#0-]*\d*(?:\.\d+)?(?:hh|h|ll|l|z|t|j)?[@dDuUxXoOfeEgGcCsSpaAF]| [+#0-]*\d*(?:\.\d+)?(?:hh|h|ll|l)?[difFeEgGaA])"#
        do {
            return try NSRegularExpression(pattern: pattern, options: [])
        } catch {
            preconditionFailure("Invalid static format placeholder regex: \(error)")
        }
    }()

    private static let caseDeclRegex: NSRegularExpression = {
        do {
            return try NSRegularExpression(pattern: #"case\s+([A-Za-z0-9_]+)\s*=\s*"([^"]+)""#, options: [])
        } catch {
            preconditionFailure("Invalid static L10nKey declaration regex: \(error)")
        }
    }()

    @Test
    func `Raw Localizable.xcstrings matches L10nKey.allCases 1-to-1 with 100% non-empty bilingual values and matching format placeholders`(
    ) throws {
        let rawData = try Data(contentsOf: Self.xcstringsURL)
        let rootObject = try #require(try JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        let stringsDict = try #require(rootObject["strings"] as? [String: Any])

        let catalogKeys = Set(stringsDict.keys)
        let enumKeys = Set(L10nKey.allCases.map(\.rawValue))

        let orphanInCatalog = catalogKeys.subtracting(enumKeys).sorted()
        let missingInCatalog = enumKeys.subtracting(catalogKeys).sorted()
        #expect(orphanInCatalog.isEmpty, "Orphan keys in Localizable.xcstrings: \(orphanInCatalog)")
        #expect(missingInCatalog.isEmpty, "Missing keys in Localizable.xcstrings: \(missingInCatalog)")
        #expect(catalogKeys == enumKeys)

        var emptyEntries: [String] = []
        var placeholderMismatches: [String] = []

        for key in catalogKeys.sorted() {
            guard let entry = stringsDict[key] as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any]
            else {
                emptyEntries.append("\(key) (missing localizations)")
                continue
            }

            let zhValue = extractStringUnitValue(from: localizations["zh-Hans"])
            let enValue = extractStringUnitValue(from: localizations["en"])

            if zhValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyEntries.append("\(key) [zh-Hans]")
            }
            if enValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyEntries.append("\(key) [en]")
            }

            let zhPlaceholders = extractFormatPlaceholders(from: zhValue)
            let enPlaceholders = extractFormatPlaceholders(from: enValue)
            if zhPlaceholders != enPlaceholders {
                placeholderMismatches.append("\(key): zh=\(zhPlaceholders) vs en=\(enPlaceholders)")
            }
        }

        #expect(emptyEntries.isEmpty, "Empty or missing translations: \(emptyEntries)")
        #expect(placeholderMismatches.isEmpty, "Format placeholder mismatches: \(placeholderMismatches)")
    }

    @Test
    func `Every L10nKey is genuinely referenced in Sources with zero dead orphan keys`() throws {
        let l10nSwiftURL = Self.repoRootURL.appendingPathComponent("Sources/KithApp/DesignSystem/L10n.swift")
        let l10nText = try String(contentsOf: l10nSwiftURL, encoding: .utf8)

        let matches = Self.caseDeclRegex.matches(
            in: l10nText,
            options: [],
            range: NSRange(l10nText.startIndex ..< l10nText.endIndex, in: l10nText),
        )
        #expect(matches.count == L10nKey.allCases.count)

        let allSourcesText = try collectAllSwiftSourcesExcludingL10n()
        var deadKeys: [String] = []

        for match in matches {
            guard let nameRange = Range(match.range(at: 1), in: l10nText),
                  let rawRange = Range(match.range(at: 2), in: l10nText)
            else { continue }
            let caseName = String(l10nText[nameRange])
            let rawValue = String(l10nText[rawRange])

            let hasEnumUsage = allSourcesText.contains(".\(caseName)")
            let hasCrossModuleRawUsage = allSourcesText.contains("\"\(rawValue)\"")
            if !hasEnumUsage, !hasCrossModuleRawUsage {
                deadKeys.append("\(caseName) (\(rawValue))")
            }
        }

        #expect(deadKeys.isEmpty, "Dead unused L10nKey entries found: \(deadKeys)")
    }

    private func extractStringUnitValue(from localeEntry: Any?) -> String {
        guard let dict = localeEntry as? [String: Any],
              let unit = dict["stringUnit"] as? [String: Any],
              let value = unit["value"] as? String
        else { return "" }
        return value
    }

    private func extractFormatPlaceholders(from text: String) -> [String] {
        let unescaped = text.replacingOccurrences(of: "%%", with: "")
        let range = NSRange(unescaped.startIndex ..< unescaped.endIndex, in: unescaped)
        return Self.placeholderRegex.matches(in: unescaped, options: [], range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: unescaped) else { return nil }
            return String(unescaped[swiftRange])
        }.sorted()
    }

    private func collectAllSwiftSourcesExcludingL10n() throws -> String {
        let sourcesDir = Self.repoRootURL.appendingPathComponent("Sources", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: sourcesDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles],
        ) else { return "" }

        var combined = ""
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift"
            && fileURL.lastPathComponent != "L10n.swift" {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            combined.append("\n")
            combined.append(content)
        }
        return combined
    }
}
