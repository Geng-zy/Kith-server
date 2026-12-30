// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Zero-preview, exact-pin validator for `uv.lock` TOML manifests and Python requirement specifications.
public enum UVLockValidator: Sendable {
    private static let previewKeywords: [String] = [
        "alpha", "beta", "nightly", "canary", "preview", "snapshot", "dev", "rc",
    ]

    /// Validates a `uv.lock` TOML string, rejecting empty versions, preview/dev/rc/nightly releases,
    /// unpinned git sources, and lockfiles without at least one pinned package version.
    @discardableResult
    public static func validateLockfileTOML(_ content: String) throws -> Int {
        var inPackageSection = false
        var validatedPackageCount = 0

        for rawLine in content.components(separatedBy: .newlines) {
            let line = stripInlineComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("[") {
                inPackageSection = (line == "[[package]]") || line.hasPrefix("[package.")
                continue
            }

            guard let eqIndex = line.firstIndex(of: "=") else { continue }
            let key = line[..<eqIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let rhs = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)

            if key == "version" {
                if !inPackageSection, !rhs.isEmpty, rhs.allSatisfy(\.isASCII), rhs.allSatisfy(\.isNumber) {
                    continue
                }
                guard let versionValue = extractQuotedTOMLString(rhs) else {
                    throw invalidError("uv.lock version must be a quoted stable release string (got '\(rhs)').")
                }
                try validateStableVersionString(versionValue)
                validatedPackageCount += 1
            } else if key == "source" {
                try validateTOMLSourceField(rhs)
            }
        }

        guard validatedPackageCount >= 1 else {
            throw invalidError("uv.lock must contain at least one pinned stable package version.")
        }
        return validatedPackageCount
    }

    /// Validates exact pinned requirements (`name==x.y.z` or `git+https://...@<40-hex-sha>`),
    /// rejecting range operators (`>=`, `~=`, `<=`, `*`), bare names, option flags, and preview versions.
    @discardableResult
    public static func validatePinnedRequirements(_ requirements: [String]) throws -> Int {
        guard !requirements.isEmpty else {
            throw invalidError("Pinned requirement list must not be empty.")
        }

        for raw in requirements {
            let spec = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !spec.isEmpty, !spec.hasPrefix("-"), !containsControlScalars(spec) else {
                throw invalidError("Requirement '\(spec)' is empty, starts with '-', or contains control chars.")
            }

            if spec.contains("git+") {
                try validatePinnedGitRequirement(spec)
                continue
            }

            let forbidden = ["===", ">=", "<=", "~=", "!=", "*", ">", "<"]
            guard !spec.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }),
                  !forbidden.contains(where: { spec.contains($0) })
            else {
                throw invalidError(
                    "Requirement '\(spec)' uses forbidden whitespace or range operator; exact '==' required.",
                )
            }

            let parts = spec.components(separatedBy: "==")
            guard parts.count == 2, isValidPackageIdentifier(parts[0]) else {
                throw invalidError("Requirement '\(spec)' must be strictly pinned as 'package==x.y.z'.")
            }
            try validateStableVersionString(parts[1])
        }
        return requirements.count
    }

    /// Strict allowlist check accepting only stable numeric release versions (rejecting `a`/`b`/`rc`/`dev`/`nightly`).
    public static func validateStableVersionString(_ version: String) throws {
        guard !version.isEmpty, !containsControlScalars(version) else {
            throw invalidError("Version string must not be empty or contain control characters.")
        }
        let pattern = #"^([0-9]+!)?[0-9]+(\.[0-9]+){1,3}(\.post[0-9]+)?$"#
        guard version.range(of: pattern, options: .regularExpression) != nil else {
            throw invalidError("Version '\(version)' is not a stable non-preview release.")
        }
    }

    private static func validatePinnedGitRequirement(_ spec: String) throws {
        let gitURL: String
        if let atRange = spec.range(of: " @ ") {
            let pkg = String(spec[..<atRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            guard isValidPackageIdentifier(pkg) else {
                throw invalidError("Invalid package name in git requirement '\(spec)'.")
            }
            gitURL = String(spec[atRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else {
            gitURL = spec
        }

        guard gitURL.hasPrefix("git+https://"), let shaSep = gitURL.lastIndex(of: "@") else {
            throw invalidError("Git requirement must use 'git+https://...@<40-hex-sha>'.")
        }
        let commitSHA = String(gitURL[gitURL.index(after: shaSep)...])
        guard commitSHA.range(of: #"^[0-9a-fA-F]{40}$"#, options: .regularExpression) != nil else {
            throw invalidError("Git requirement must pin an exact 40-character commit SHA.")
        }
        let prefixLower = String(gitURL[..<shaSep]).lowercased()
        for keyword in previewKeywords where containsPreviewToken(prefixLower, keyword: keyword) {
            throw invalidError("Git requirement references forbidden preview token '\(keyword)'.")
        }
    }

    private static func validateTOMLSourceField(_ rhs: String) throws {
        let lower = rhs.lowercased()
        guard lower.contains("git") else { return }
        for keyword in previewKeywords where containsPreviewToken(lower, keyword: keyword) {
            throw invalidError("uv.lock git source references forbidden preview token '\(keyword)'.")
        }
        let hasPin = rhs.range(of: #"[#@][0-9a-fA-F]{40}"#, options: .regularExpression) != nil
            || rhs.range(of: #"rev\s*=\s*["'][0-9a-fA-F]{40}["']"#, options: .regularExpression) != nil
        guard hasPin else {
            throw invalidError("uv.lock git source must pin an exact 40-character commit SHA.")
        }
    }

    private static func containsPreviewToken(_ text: String, keyword: String) -> Bool {
        text.range(of: "(^|[^a-z0-9])\(keyword)([^a-z]|$)", options: .regularExpression) != nil
    }

    private static func isValidPackageIdentifier(_ raw: String) -> Bool {
        raw.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*(\[[A-Za-z0-9._,-]+\])?$"#, options: .regularExpression) != nil
    }

    private static func extractQuotedTOMLString(_ raw: String) -> String? {
        guard raw.count >= 2 else { return nil }
        if (raw.hasPrefix("\"") && raw.hasSuffix("\"")) || (raw.hasPrefix("'") && raw.hasSuffix("'")) {
            return String(raw.dropFirst().dropLast())
        }
        return nil
    }

    private static func stripInlineComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var result = ""
        for ch in line {
            if escaped {
                result.append(ch)
                escaped = false
                continue
            }
            if ch == "\\", inDouble {
                result.append(ch)
                escaped = true
                continue
            }
            if ch == "\"", !inSingle {
                inDouble.toggle()
            } else if ch == "'", !inDouble {
                inSingle.toggle()
            } else if ch == "#", !inDouble, !inSingle {
                break
            }
            result.append(ch)
        }
        return result
    }

    private static func containsControlScalars(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || ($0.value >= 0x80 && $0.value <= 0x9F) }
    }

    private static func invalidError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "error.gentle.title",
            diagnosticDetail: detail,
            isRetryable: false,
        )
    }
}
