// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithCore

/// Ordered six-step stages of the outbound leak prevention firewall.
public enum OutboundFirewallStep: String, Sendable, Equatable, Codable {
    case stripThinkingBlocks
    case stripPseudoProtocols
    case guardPromptAndAudience
    case redactSensitiveCredentials
    case safeUTF16Truncate
    case auditLog
}

/// Execution context for `OutboundLeakFirewall.sanitize(_:context:)`.
public struct OutboundFirewallContext: Sendable {
    public let channelKey: String
    public let maxUTF16Length: Int
    public let systemPromptFingerprints: [String]
    public let audienceLeakPredicate: (@Sendable (String) -> Bool)?
    public let logger: KithLogger?

    public init(
        channelKey: String,
        maxUTF16Length: Int = 4096,
        systemPromptFingerprints: [String] = [],
        audienceLeakPredicate: (@Sendable (String) -> Bool)? = nil,
        logger: KithLogger? = nil,
    ) {
        self.channelKey = channelKey
        self.maxUTF16Length = max(1, maxUTF16Length)
        self.systemPromptFingerprints = systemPromptFingerprints
        self.audienceLeakPredicate = audienceLeakPredicate
        self.logger = logger
    }
}

/// Structured sanitization output and audit summary from `OutboundLeakFirewall`.
public struct OutboundSanitizationReport: Sendable, Equatable {
    public let sanitizedText: String
    public let triggeredSteps: [OutboundFirewallStep]
    public let redactionCount: Int
    public let wasTruncated: Bool
    public let blockedEntirely: Bool

    public init(
        sanitizedText: String,
        triggeredSteps: [OutboundFirewallStep],
        redactionCount: Int,
        wasTruncated: Bool,
        blockedEntirely: Bool,
    ) {
        self.sanitizedText = sanitizedText
        self.triggeredSteps = triggeredSteps
        self.redactionCount = redactionCount
        self.wasTruncated = wasTruncated
        self.blockedEntirely = blockedEntirely
    }
}

/// Mandatory six-step outbound leak firewall executed in strict order on every outgoing reply.
public enum OutboundLeakFirewall: Sendable {
    private static let promptLeakFallback = "（这条内容涉及内部设定，我换个方式跟你说吧。）"
    private static let audienceLeakFallback = "（涉及私密信息，这里就不方便提啦。）"

    private static let thinkPatterns: [NSRegularExpression] = compile([
        #"(?is)<(?:think|reasoning)\b[^>]*>[\s\S]*?</(?:think|reasoning)>"#,
        #"(?is)<(?:think|reasoning)\b[^>]*>[\s\S]*$"#,
        #"(?i)</(?:think|reasoning)>"#,
    ])

    private static let pseudoProtocolPatterns: [NSRegularExpression] = compile([
        #"(?is)<(?:tool_call|function_calls)\b[^>]*>[\s\S]*?</(?:tool_call|function_calls)>"#,
        #"(?is)<(?:tool_call|function_calls)\b[^>]*>[\s\S]*$"#,
        #"(?im)^\s*\{[^{}\n]*"(?:name|tool|tool_call)"\s*:\s*"[^"]+"[^{}\n]*"(?:arguments|parameters)"\s*:\s*\{[^\n]*\}\s*\}\s*$"#,
        #"(?i)(?:</?system>|\[SYSTEM\]|<\|im_start\|>|<\|im_end\|>|<\|endoftext\|>)"#,
        #"(?im)^###\s*System\s*:.*$"#,
        #"(?i)</?(?:div|span|p|br|script|style|iframe|html|body|head)(?:\s+[^>]*)?/?>"#,
    ])

    private static let privateKeyRegex: NSRegularExpression = compile([
        #"-----BEGIN[\p{Cf}\sA-Z0-9]*PRIVATE[\p{Cf}\sA-Z0-9]*KEY-----[\s\S]*?(?:-----END[\p{Cf}\sA-Z0-9]*PRIVATE[\p{Cf}\sA-Z0-9]*KEY-----|$)"#,
    ])[0]

    private static let idCandidateRegex: NSRegularExpression = compile([
        #"(?<![0-9A-Za-z_-])[1-9](?:[\p{Cf}]*\d){16}[\p{Cf}]*[\dXx](?![0-9A-Za-z_-])"#,
    ])[0]

    private static let cardCandidateRegex: NSRegularExpression = compile([
        #"(?<![0-9A-Za-z_-])(?:\d[\p{Cf}\s-]*){12,18}\d(?![0-9A-Za-z_-])"#,
    ])[0]

    private static let redactedTagNormalizeRegex: NSRegularExpression = compile([
        #"\[REDACTED_[A-Z_]+\]"#,
    ])[0]

    /// Runs all 6 ordered firewall stages on `text` and emits a redacted audit log when triggered.
    public static func sanitize(
        _ text: String,
        context: OutboundFirewallContext,
    ) async -> OutboundSanitizationReport {
        var current = text
        var triggered: [OutboundFirewallStep] = []
        var redactions = 0
        var wasTruncated = false
        var blockedEntirely = false

        // Step 1: Strip closed and unclosed <think> / <reasoning> blocks.
        let step1 = applyReplacements(current, regexes: thinkPatterns, with: "")
        if step1.hits > 0 {
            current = step1.text
            redactions += step1.hits
            triggered.append(.stripThinkingBlocks)
        }

        // Step 2: Strip pseudo tool-call wrappers, fake system tags, and stray HTML tags.
        let step2 = applyReplacements(current, regexes: pseudoProtocolPatterns, with: "")
        if step2.hits > 0 {
            current = step2.text
            redactions += step2.hits
            triggered.append(.stripPseudoProtocols)
        }

        // Step 3: Strip internal context echo markers and block system-prompt or audience leaks.
        var step3Triggered = false
        for marker in ["[历史对话压缩摘要]", "[本轮动态上下文]"] where current.contains(marker) {
            current = current.replacingOccurrences(of: marker, with: "")
            redactions += 1
            step3Triggered = true
        }
        let validFingerprints = context.systemPromptFingerprints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 12 }
        if validFingerprints.contains(where: { current.contains($0) }) {
            current = promptLeakFallback
            blockedEntirely = true
            redactions += 1
            step3Triggered = true
        } else if let predicate = context.audienceLeakPredicate, predicate(current) {
            current = audienceLeakFallback
            blockedEntirely = true
            redactions += 1
            step3Triggered = true
        }
        if step3Triggered { triggered.append(.guardPromptAndAudience) }

        // Step 4: Secondary credential, private-key, ID, and Luhn bank-card redaction.
        let step4 = redactCredentialsAndPII(current)
        if step4.hits > 0 {
            current = step4.text
            redactions += step4.hits
            triggered.append(.redactSensitiveCredentials)
        }

        current = current.trimmingCharacters(in: .whitespacesAndNewlines)

        // Step 5: UTF-16 grapheme-safe truncation preserving surrogate pairs and closing fenced code blocks.
        if current.utf16.count > context.maxUTF16Length {
            current = truncateUTF16Safely(current, maxUTF16Length: context.maxUTF16Length)
            wasTruncated = true
            triggered.append(.safeUTF16Truncate)
        }

        // Step 6: Structured redacted audit log (never logs original secrets or raw text).
        if !triggered.isEmpty, let logger = context.logger {
            let stepNames = triggered.map(\.rawValue).joined(separator: ",")
            do {
                try await logger.log(
                    level: blockedEntirely ? .warning : .info,
                    category: "outbound-firewall",
                    message: "Outbound leak firewall sanitized message.",
                    metadata: [
                        "channelKey": context.channelKey,
                        "triggeredSteps": stepNames,
                        "redactionCount": "\(redactions)",
                        "wasTruncated": wasTruncated ? "true" : "false",
                        "blockedEntirely": blockedEntirely ? "true" : "false",
                    ],
                )
                triggered.append(.auditLog)
            } catch {
                // Best-effort audit logging must never block or fail outbound message delivery.
                _ = error
            }
        }

        return OutboundSanitizationReport(
            sanitizedText: current,
            triggeredSteps: triggered,
            redactionCount: redactions,
            wasTruncated: wasTruncated,
            blockedEntirely: blockedEntirely,
        )
    }

    // MARK: - Step 4 & Step 5 Helpers

    private static func redactCredentialsAndPII(_ text: String) -> (text: String, hits: Int) {
        var current = text
        var hits = 0

        let pemRes = applyReplacements(current, regexes: [privateKeyRegex], with: "[REDACTED]")
        current = pemRes.text
        hits += pemRes.hits

        let logRedacted = LogRedactor.redact(current)
        if logRedacted != current {
            current = logRedacted
            hits += 1
        }
        let normRes = applyReplacements(current, regexes: [redactedTagNormalizeRegex], with: "[REDACTED]")
        current = normRes.text

        // Secondary NFKC + \p{Cf}-stripped scan for obfuscated 18-digit IDs and 13–19 digit Luhn cards.
        current = replaceMatches(in: current, regex: idCandidateRegex, hits: &hits) { raw in
            let norm = normalizeZeroWidth(raw)
            return isValidChineseID(norm) ? "[REDACTED]" : nil
        }
        current = replaceMatches(in: current, regex: cardCandidateRegex, hits: &hits) { raw in
            let digits = normalizeZeroWidth(raw).filter(\.isASCII).filter(\.isNumber)
            guard (13 ... 19).contains(digits.count), passesLuhn(digits) else { return nil }
            return "[REDACTED]"
        }
        return (current, hits)
    }

    static func truncateUTF16Safely(_ text: String, maxUTF16Length: Int) -> String {
        guard text.utf16.count > maxUTF16Length else { return text }
        let initial = prefixWithinUTF16(text, limit: maxUTF16Length)
        guard hasUnclosedCodeFence(initial), maxUTF16Length >= 4 else { return initial }

        let body = prefixWithinUTF16(text, limit: maxUTF16Length - 4)
        guard hasUnclosedCodeFence(body) else { return body }
        return body + "\n```"
    }

    private static func prefixWithinUTF16(_ text: String, limit: Int) -> String {
        guard limit > 0 else { return "" }
        var used = 0
        var end = text.startIndex
        for idx in text.indices {
            let charLen = text[idx].utf16.count
            if used + charLen > limit { break }
            used += charLen
            end = text.index(after: idx)
        }
        return String(text[..<end])
    }

    private static func hasUnclosedCodeFence(_ text: String) -> Bool {
        var open = false
        for line in text.components(separatedBy: "\n")
            where line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            open.toggle()
        }
        return open
    }

    private static func normalizeZeroWidth(_ raw: String) -> String {
        let scalars = raw.precomposedStringWithCompatibilityMapping.unicodeScalars.filter {
            $0.properties.generalCategory != .format
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func isValidChineseID(_ norm: String) -> Bool {
        guard norm.count == 18 else { return false }
        let chars = Array(norm)
        guard chars[0] != "0", chars.prefix(17).allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        let last = chars[17]
        guard (last.isASCII && last.isNumber) || last == "X" || last == "x" else { return false }
        let year = Int(String(chars[6 ... 9])) ?? 0
        let month = Int(String(chars[10 ... 11])) ?? 0
        let day = Int(String(chars[12 ... 13])) ?? 0
        return (1900 ... 2099).contains(year) && (1 ... 12).contains(month) && (1 ... 31).contains(day)
    }

    private static func passesLuhn(_ digits: String) -> Bool {
        var sum = 0
        var shouldDouble = false
        for ch in digits.reversed() {
            guard let digit = ch.wholeNumberValue else { return false }
            if shouldDouble {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }

    private static func applyReplacements(
        _ text: String, regexes: [NSRegularExpression], with template: String,
    ) -> (text: String, hits: Int) {
        var current = text
        var total = 0
        for regex in regexes {
            let range = NSRange(current.startIndex ..< current.endIndex, in: current)
            let matches = regex.numberOfMatches(in: current, range: range)
            if matches > 0 {
                current = regex.stringByReplacingMatches(in: current, range: range, withTemplate: template)
                total += matches
            }
        }
        return (current, total)
    }

    private static func replaceMatches(
        in text: String, regex: NSRegularExpression, hits: inout Int, transform: (String) -> String?,
    ) -> String {
        var current = text
        let matches = regex.matches(in: current, range: NSRange(current.startIndex ..< current.endIndex, in: current))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: current),
                  let replacement = transform(String(current[range])) else { continue }
            current.replaceSubrange(range, with: replacement)
            hits += 1
        }
        return current
    }

    private static func compile(_ patterns: [String]) -> [NSRegularExpression] {
        patterns.map { pattern in
            do { return try NSRegularExpression(pattern: pattern, options: []) } catch {
                preconditionFailure("Invalid static OutboundLeakFirewall regex: \(pattern) (\(error))")
            }
        }
    }
}
