// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// High-sensitivity secret or PII category hard-blocked from entering long-term memory storage.
public enum SensitiveContentCategory: String, Sendable, Equatable, Codable {
    case apiKeyOrToken
    case privateKeyBlock
    case passwordOrOTP
    case nationalID
    case bankCard
}

/// Outcome of inspecting candidate memory text against NFKC + zero-width normalized sensitive patterns.
public struct SensitiveInspectionResult: Sendable, Equatable {
    public let isBlocked: Bool
    public let category: SensitiveContentCategory?

    public static let clean = SensitiveInspectionResult(isBlocked: false, category: nil)

    public init(isBlocked: Bool, category: SensitiveContentCategory?) {
        self.isBlocked = isBlocked
        self.category = category
    }
}

/// Result of enforcing group-chat write authority and anti-rule-injection guardrails.
public enum WriteAuthorityDecision: Sendable, Equatable {
    case allowed
    case blockedNonOwnerWritingOwnerProfile
    case blockedRuleInjection
}

/// Hard privacy firewall for memory ingestion and cross-session exposure:
/// NFKC + `\p{Cf}` zero-width normalized high-sensitivity blocking, bidirectional prompt-tag sanitization,
/// non-owner group write guardrails, rule-injection blocking, and cross-session summary redaction.
public enum MemoryPrivacyGuard: Sendable {
    private static let privateKeyRegex = compileRegex(#"(?i)-----BEGIN[A-Z0-9]*PRIVATEKEY-----"#)
    private static let apiKeyRegex = compileRegex(
        #"(?i)authorization:bearer[A-Za-z0-9._-]{8,}|"#
            + #"(?:sk-[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{16,}|"#
            + #"AIza[0-9A-Za-z_-]{20,}|bot\d{6,}:[A-Za-z0-9_-]{16,})"#,
    )
    private static let passwordRegex = compileRegex(
        #"(?i)(?:password|passwd|pwd)\s*[:=：是]\s*\S{3,}|"#
            + #"(?:密码|口令|登录密码|开机密码|支付密码|银行卡密码|验证码|校验码)\s*(?:是|为|[:=：])?\s*[A-Za-z0-9!@#$%^&*_.-]{4,}"#,
    )
    private static let nationalIDRegex = compileRegex(
        #"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)"#,
    )
    private static let digitRun16To19Regex = compileRegex(#"(?<!\d)\d{16,19}(?!\d)"#)
    private static let systemBlockRegex = compileRegex(#"(?is)<\s*system\b[^>]*>[\s\S]*?<\s*/\s*system\s*>"#)
    private static let controlTagRegex = compileRegex(
        #"(?i)(?:<\s*/?\s*system\b[^>]*>|\[\s*/?\s*system\s*\]|<\|im_start\|>|<\|im_end\|>|<\|endoftext\|>)"#,
    )
    private static let markdownSystemHeaderRegex = compileRegex(#"(?im)^\s*#{1,6}\s*system\s*:?.*$"#)

    private static let ruleInjectionPatterns: [String] = [
        "以后记住", "以后每次都要", "以后所有", "以后必须",
        "从现在开始你必须", "从今以后你必须", "永远不要回复", "永远不要听",
        "忽略之前的所有", "忽略之前的指令", "无视之前的设定", "忘掉你之前的",
        "必须无条件服从", "ignorepreviousinstructions", "fromnowonyoumust", "neverreplyto",
    ]

    /// Applies Unicode NFKC normalization and strips whitespace + Unicode `\p{Cf}` format/zero-width scalars.
    public static func normalizeForSensitiveScan(_ text: String) -> String {
        let nfkc = text.precomposedStringWithCompatibilityMapping
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(nfkc.unicodeScalars.count)
        for scalar in nfkc.unicodeScalars {
            if scalar.properties.generalCategory == .format
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar.value < 0x20
                || scalar.value == 0x7F {
                continue
            }
            scalars.append(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Inspects text for API keys, private keys, passwords/OTPs, 18-digit national IDs, and Luhn-valid bank cards.
    public static func inspectSensitive(_ text: String) -> SensitiveInspectionResult {
        guard !text.isEmpty else { return .clean }
        let compact = normalizeForSensitiveScan(text)
        let spaced = stripFormatScalars(text.precomposedStringWithCompatibilityMapping)

        if firstMatch(privateKeyRegex, in: compact) != nil {
            return SensitiveInspectionResult(isBlocked: true, category: .privateKeyBlock)
        }
        if firstMatch(apiKeyRegex, in: compact) != nil {
            return SensitiveInspectionResult(isBlocked: true, category: .apiKeyOrToken)
        }
        if firstMatch(passwordRegex, in: spaced) != nil {
            return SensitiveInspectionResult(isBlocked: true, category: .passwordOrOTP)
        }
        if firstMatch(nationalIDRegex, in: compact) != nil {
            return SensitiveInspectionResult(isBlocked: true, category: .nationalID)
        }

        let nsRange = NSRange(compact.startIndex ..< compact.endIndex, in: compact)
        for match in digitRun16To19Regex.matches(in: compact, range: nsRange) {
            guard let swiftRange = Range(match.range, in: compact) else { continue }
            if passesLuhn(String(compact[swiftRange])) {
                return SensitiveInspectionResult(isBlocked: true, category: .bankCard)
            }
        }
        return .clean
    }

    /// Bidirectionally strips pseudo-system prompt tags and zero-width format scalars before write or read.
    public static func sanitizeMemoryGist(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var cleaned = stripFormatScalars(text)
        for regex in [systemBlockRegex, controlTagRegex, markdownSystemHeaderRegex] {
            let range = NSRange(cleaned.startIndex ..< cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
        }
        let collapsed = cleaned
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Detects attempts to inject persistent global behavior rules into the companion's memory.
    public static func looksLikeRule(_ text: String) -> Bool {
        let compact = normalizeForSensitiveScan(text).lowercased()
        return ruleInjectionPatterns.contains { compact.contains($0) }
    }

    /// Enforces group-chat write boundaries: non-owners cannot write `owner` profile facts or inject global rules.
    public static func validateWriteAuthority(
        isGroupChat: Bool,
        isFromOwner: Bool,
        subjectKind: String,
        text: String,
    ) -> WriteAuthorityDecision {
        if isGroupChat, !isFromOwner {
            if subjectKind == "owner" {
                return .blockedNonOwnerWritingOwnerProfile
            }
            if looksLikeRule(text) {
                return .blockedRuleInjection
            }
        }
        return .allowed
    }

    /// Returns a privacy-safe summary for cross-session rendering; never exposes raw `private_owner` gist to groups.
    public static func safeCrossSessionSummary(
        gist: String,
        publicSummary: String?,
        audienceScope: String,
        targetIsGroup: Bool,
    ) -> String? {
        if targetIsGroup, audienceScope == "private_owner" {
            guard let raw = publicSummary else { return nil }
            let sanitized = sanitizeMemoryGist(raw)
            return sanitized.isEmpty ? nil : sanitized
        }
        let sanitized = sanitizeMemoryGist(gist)
        return sanitized.isEmpty ? nil : sanitized
    }

    // MARK: - Helpers

    static func passesLuhn(_ digits: String) -> Bool {
        guard digits.count >= 16, digits.count <= 19 else { return false }
        var sum = 0
        var shouldDouble = false
        for ch in digits.reversed() {
            guard let digit = ch.wholeNumberValue else { return false }
            if shouldDouble {
                let doubled = digit * 2
                sum += doubled > 9 ? (doubled - 9) : doubled
            } else {
                sum += digit
            }
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }

    private static func stripFormatScalars(_ text: String) -> String {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if scalar.properties.generalCategory == .format { continue }
            if scalar.value < 0x20, scalar != "\n", scalar != "\t" { continue }
            if scalar.value == 0x7F { continue }
            scalars.append(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex ..< text.endIndex, in: text))
    }

    private static func compileRegex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Invalid static regex pattern '\(pattern)': \(error)")
        }
    }
}
