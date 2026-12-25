// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Structured severity levels for Kith-server logs.
public enum KithLogLevel: String, Sendable, Equatable, Codable, Comparable {
    case debug
    case info
    case warning
    case error

    private var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warning: return 2
        case .error: return 3
        }
    }

    public static func < (lhs: KithLogLevel, rhs: KithLogLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Redacted structured log record serialized as JSONL.
public struct KithLogEntry: Sendable, Equatable, Codable {
    public let timestamp: Date
    public let level: KithLogLevel
    public let subsystem: String
    public let category: String
    public let message: String
    public let metadata: [String: String]

    public init(
        timestamp: Date = Date(),
        level: KithLogLevel,
        subsystem: String,
        category: String,
        message: String,
        metadata: [String: String] = [:]
    ) {
        self.timestamp = timestamp
        self.level = level
        self.subsystem = subsystem
        self.category = category
        self.message = message
        self.metadata = metadata
    }
}

/// Ordered, priority-preserving redaction engine preventing secrets and PII from reaching OSLog,
/// JSONL log files, or diagnostic bundles.
public enum LogRedactor: Sendable {
    private struct Rule: Sendable {
        let regex: NSRegularExpression
        let replacement: String

        init(_ pattern: String, replacement: String) {
            do {
                self.regex = try NSRegularExpression(pattern: pattern, options: [])
            } catch {
                preconditionFailure("Invalid static LogRedactor regex pattern: \(pattern) (\(error))")
            }
            self.replacement = replacement
        }
    }

    private static let sensitiveMetadataKeyTokens: [String] = [
        "authorization",
        "proxy-authorization",
        "cookie",
        "set-cookie",
        "x-goog-api-key",
        "x-api-key",
        "apikey",
        "api_key",
        "token",
        "secret",
        "password",
        "passwd",
        "credential",
        "private_key",
        "privatekey",
    ]

    /// Strictly ordered rules: strong header & prefix rules run before generic key=value and PII rules.
    private static let orderedRules: [Rule] = [
        // Priority 1: Sensitive HTTP headers (must run before generic key=value).
        Rule(
            #"(?i)\b(Authorization|Proxy-Authorization)\s*:\s*Bearer\s+[^\s,;'"<>]+"#,
            replacement: "$1: Bearer [REDACTED]"
        ),
        Rule(
            #"(?i)\b(Authorization|Proxy-Authorization)\s*:\s*(Basic|Digest|Token)\s+[^\s,;'"<>]+"#,
            replacement: "$1: $2 [REDACTED]"
        ),
        Rule(
            #"(?i)\b(x-goog-api-key|x-api-key)\s*:\s*[^\s,;'"<>]+"#,
            replacement: "$1: [REDACTED]"
        ),
        Rule(
            #"(?i)\b(Set-Cookie|Cookie)\s*:\s*[^\r\n]+"#,
            replacement: "$1: [REDACTED]"
        ),

        // Priority 2: Common provider API key prefixes and sensitive URL query parameters.
        Rule(
            #"\bsk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{12,}\b"#,
            replacement: "[REDACTED_KEY]"
        ),
        Rule(
            #"\bAIza[0-9A-Za-z_-]{20,}\b"#,
            replacement: "[REDACTED_KEY]"
        ),
        Rule(
            #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b"#,
            replacement: "[REDACTED_KEY]"
        ),
        Rule(
            #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#,
            replacement: "[REDACTED_KEY]"
        ),
        Rule(
            #"\bbot\d{6,}:[A-Za-z0-9_-]{20,}\b"#,
            replacement: "[REDACTED_BOT_TOKEN]"
        ),
        Rule(
            #"(?i)([?&](?:api_?key|key|access_token|refresh_token|token|secret|password|sig)=)[^&\s#'"]+"#,
            replacement: "$1[REDACTED]"
        ),

        // Priority 3: Generic JSON and key=value secret fields.
        Rule(
            #"(?i)("(?:api_?key|apiKey|access_?token|accessToken|refresh_?token|"#
                + #"token|secret|password|passwd|cookie|authorization|webhook_?secret|webhookSecret)"\s*:\s*)"[^"]*""#,
            replacement: #"$1"[REDACTED]""#
        ),
        Rule(
            #"(?i)\b(api_?key|access_?token|refresh_?token|client_?secret|secret|password|passwd|token)\s*([=:])\s*(?![\[\s])[^\s,;'"&}]+"#,
            replacement: "$1$2[REDACTED]"
        ),

        // Priority 4: High-sensitivity personal IDs, bank cards, and mobile numbers (strict boundaries).
        Rule(
            #"(?<![0-9A-Za-z_-])[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?![0-9A-Za-z_-])"#,
            replacement: "[REDACTED_ID]"
        ),
        Rule(
            #"(?<![0-9A-Za-z_-])[3456]\d{15,18}(?![0-9A-Za-z_-])"#,
            replacement: "[REDACTED_CARD]"
        ),
        Rule(
            #"(?<![0-9A-Za-z_-])1[3-9]\d{9}(?![0-9A-Za-z_-])"#,
            replacement: "[REDACTED_PHONE]"
        ),
    ]

    /// Redacts secrets, headers, tokens, and personal sensitive numbers in strict priority order.
    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var current = text
        for rule in orderedRules {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            current = rule.regex.stringByReplacingMatches(
                in: current,
                options: [],
                range: range,
                withTemplate: rule.replacement
            )
        }
        return current
    }

    /// Redacts structured log metadata, masking entire values for sensitive key names and scrubbing all other values.
    public static func redactMetadata(_ metadata: [String: String]) -> [String: String] {
        var sanitized: [String: String] = [:]
        sanitized.reserveCapacity(metadata.count)
        for (key, value) in metadata {
            let loweredKey = key.lowercased()
            let isSensitiveKey = sensitiveMetadataKeyTokens.contains { loweredKey.contains($0) }
            sanitized[key] = isSensitiveKey ? "[REDACTED]" : redact(value)
        }
        return sanitized
    }
}
