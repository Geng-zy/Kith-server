// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Controls how eagerly a reply is split into conversational short bubbles.
public enum BubbleSplitPropensity: String, Sendable, Equatable, Codable {
    case compact
    case natural
    case chatty
}

/// Options governing bubble splitting, anti-slop cleanup, and verbatim repeat exemptions.
public struct ReplySegmentationOptions: Sendable, Equatable {
    public let propensity: BubbleSplitPropensity
    public let maxBubbles: Int
    public let allowVerbatimRepeat: Bool

    public init(
        propensity: BubbleSplitPropensity = .natural,
        maxBubbles: Int = 5,
        allowVerbatimRepeat: Bool = false,
    ) {
        self.propensity = propensity
        self.maxBubbles = min(5, max(1, maxBubbles))
        self.allowVerbatimRepeat = allowVerbatimRepeat
    }
}

/// Result of protecting code/list blocks, running 0ms anti-slop cleanup, and splitting into bubbles.
public struct SegmentedReply: Sendable, Equatable {
    public let bubbles: [String]
    public let protectedCodeBlockCount: Int
    public let appliedAntiSlop: Bool
    public let fellBackToOriginal: Bool

    public init(
        bubbles: [String],
        protectedCodeBlockCount: Int,
        appliedAntiSlop: Bool,
        fellBackToOriginal: Bool,
    ) {
        self.bubbles = bubbles
        self.protectedCodeBlockCount = protectedCodeBlockCount
        self.appliedAntiSlop = appliedAntiSlop
        self.fellBackToOriginal = fellBackToOriginal
    }
}

/// Zero-latency reply cleaner and conversational bubble splitter that preserves fenced code blocks
/// and multi-line lists byte-for-byte across all cleanup and segmentation passes.
public enum ReplySegmenter: Sendable {
    private static let leadingSlopPrefixes: [String] = [
        "作为一名人工智能", "作为一个人工智能", "作为人工智能", "作为一名AI", "作为一个AI", "作为AI",
        "好的，我来为您解答", "好的，我来为你解答", "好的,我来为您解答", "好的,我来为你解答",
        "当然，我很乐意为您解答", "当然，我很乐意为你解答", "当然可以，以下是", "以下是我的回答",
    ]
    private static let trailingSlopSuffixes: [String] = [
        "希望以上信息对你有所帮助", "希望以上信息对您有所帮助", "希望这些信息对你有帮助",
        "希望这能帮到你", "希望对你有所帮助", "希望对您有所帮助",
        "如果你还有其他问题，请随时告诉我", "如果您还有其他问题，请随时告诉我",
        "如有其他问题，欢迎随时提问", "祝你生活愉快", "祝您生活愉快",
    ]

    public static func segment(
        _ rawText: String,
        options: ReplySegmentationOptions = ReplySegmentationOptions(),
    ) -> SegmentedReply {
        let trimmedOriginal = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOriginal.isEmpty else {
            return SegmentedReply(
                bubbles: [],
                protectedCodeBlockCount: 0,
                appliedAntiSlop: false,
                fellBackToOriginal: false,
            )
        }

        let sentinel = uniqueSentinel(for: trimmedOriginal)
        var placeholders: [String: String] = [:]
        var protectedCodeCount = 0

        let afterCode = extractCodeFences(
            trimmedOriginal, sentinel: sentinel, placeholders: &placeholders, codeCount: &protectedCodeCount,
        )
        let afterLists = extractListBlocks(afterCode, sentinel: sentinel, placeholders: &placeholders)

        var working = afterLists
        var appliedAntiSlop = false
        if !options.allowVerbatimRepeat {
            let cleaned = applyAntiSlop(working, sentinel: sentinel)
            if cleaned != working {
                working = cleaned
                appliedAntiSlop = true
            }
        }

        let restoredCheck = restorePlaceholders(working, placeholders: placeholders)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if restoredCheck.isEmpty {
            return SegmentedReply(
                bubbles: [trimmedOriginal],
                protectedCodeBlockCount: protectedCodeCount,
                appliedAntiSlop: appliedAntiSlop,
                fellBackToOriginal: true,
            )
        }

        let rawBubbles = splitIntoBubbles(working, options: options)
        let restoredBubbles = rawBubbles
            .map { restorePlaceholders($0, placeholders: placeholders).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if restoredBubbles.isEmpty {
            return SegmentedReply(
                bubbles: [trimmedOriginal],
                protectedCodeBlockCount: protectedCodeCount,
                appliedAntiSlop: appliedAntiSlop,
                fellBackToOriginal: true,
            )
        }
        return SegmentedReply(
            bubbles: restoredBubbles,
            protectedCodeBlockCount: protectedCodeCount,
            appliedAntiSlop: appliedAntiSlop,
            fellBackToOriginal: false,
        )
    }

    // MARK: - Block Extraction & Restoration (Linear O(N))

    private static func uniqueSentinel(for text: String) -> String {
        var prefix = "\u{E000}KITHBLK"
        while text.contains(prefix) { prefix.append("_") }
        return prefix
    }

    private static func extractCodeFences(
        _ text: String, sentinel: String, placeholders: inout [String: String], codeCount: inout Int,
    ) -> String {
        let lines = text.components(separatedBy: "\n")
        var out: [String] = []
        var activeFence: String?
        var blockLines: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = activeFence {
                blockLines.append(line)
                if trimmed.hasPrefix(fence),
                   trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces).isEmpty {
                    let token = "\(sentinel)C\(codeCount)\u{E001}"
                    placeholders[token] = blockLines.joined(separator: "\n")
                    codeCount += 1
                    out.append(token)
                    activeFence = nil
                    blockLines.removeAll()
                }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                activeFence = String(trimmed.prefix(3))
                blockLines = [line]
            } else {
                out.append(line)
            }
        }
        if activeFence != nil, !blockLines.isEmpty {
            let token = "\(sentinel)C\(codeCount)\u{E001}"
            placeholders[token] = blockLines.joined(separator: "\n")
            codeCount += 1
            out.append(token)
        }
        return out.joined(separator: "\n")
    }

    private static func extractListBlocks(
        _ text: String, sentinel: String, placeholders: inout [String: String],
    ) -> String {
        let lines = text.components(separatedBy: "\n")
        var out: [String] = []
        var run: [String] = []
        var listIndex = 0

        func flushRun() {
            guard !run.isEmpty else { return }
            if run.count >= 2 {
                let token = "\(sentinel)L\(listIndex)\u{E001}"
                placeholders[token] = run.joined(separator: "\n")
                listIndex += 1
                out.append(token)
            } else {
                out.append(contentsOf: run)
            }
            run.removeAll()
        }

        for line in lines {
            if isListLine(line) { run.append(line) } else { flushRun(); out.append(line) }
        }
        flushRun()
        return out.joined(separator: "\n")
    }

    private static func isListLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") { return true }
        var idx = t.startIndex
        while idx < t.endIndex, t[idx].isASCII, t[idx].isNumber { idx = t.index(after: idx) }
        guard idx > t.startIndex, idx < t.endIndex else { return false }
        let sep = t[idx]
        guard sep == "." || sep == ")" else { return false }
        let afterSep = t.index(after: idx)
        return afterSep < t.endIndex && t[afterSep] == " "
    }

    private static func restorePlaceholders(_ text: String, placeholders: [String: String]) -> String {
        var result = text
        for (token, original) in placeholders {
            result = result.replacingOccurrences(of: token, with: original)
        }
        return result
    }

    // MARK: - 0ms Anti-Slop Cleanup (Exempting Placeholders, URLs & Base64)

    private static func applyAntiSlop(_ text: String, sentinel: String) -> String {
        var current = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimPunct = CharacterSet(charactersIn: "，,。！？!?：:;； \t\n")

        var changed = true
        while changed {
            changed = false
            for prefix in leadingSlopPrefixes where current.hasPrefix(prefix) {
                current = String(current.dropFirst(prefix.count)).trimmingCharacters(in: trimPunct)
                changed = true
            }
            for suffix in trailingSlopSuffixes {
                let stripped = current.trimmingCharacters(in: CharacterSet(charactersIn: "。！？!? \t\n"))
                if stripped.hasSuffix(suffix) {
                    current = String(stripped.dropLast(suffix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }

        return collapseAbnormalRepeats(current, sentinel: sentinel)
    }

    private static func collapseAbnormalRepeats(_ text: String, sentinel: String) -> String {
        // Mask protected tokens, URLs, and Base64 blobs before repetition folding.
        var masks: [String: String] = [:]
        var masked = text
        let patterns = [
            NSRegularExpression.escapedPattern(for: sentinel) + "[CL]\\d+\u{E001}",
            #"https?://[^\s]+"#,
            #"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{24,}={0,2}(?![A-Za-z0-9+/=])"#,
        ]
        var maskIdx = 0
        for pattern in patterns {
            let regex: NSRegularExpression
            do { regex = try NSRegularExpression(pattern: pattern, options: []) } catch {
                preconditionFailure("Invalid static ReplySegmenter regex: \(pattern) (\(error))")
            }
            let matches = regex.matches(in: masked, range: NSRange(masked.startIndex ..< masked.endIndex, in: masked))
            for match in matches.reversed() {
                guard let range = Range(match.range, in: masked) else { continue }
                let token = "\u{E002}M\(maskIdx)\u{E003}"
                masks[token] = String(masked[range])
                maskIdx += 1
                masked.replaceSubrange(range, with: token)
            }
        }

        let chars = Array(masked)
        var result: [Character] = []
        var i = 0
        while i < chars.count {
            var folded = false
            let maxUnit = min(12, (chars.count - i) / 6)
            if maxUnit >= 1 {
                for unitLen in 1 ... maxUnit {
                    let unit = Array(chars[i ..< i + unitLen])
                    if unit.contains("\u{E002}") || unit.contains("\u{E003}") { continue }
                    let unitStr = String(unit)
                    if unitStr == "哈" || unitStr.lowercased() == "ha"
                        || unitStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        continue
                    }
                    var reps = 1
                    while i + (reps + 1) * unitLen <= chars.count,
                          Array(chars[i + reps * unitLen ..< i + (reps + 1) * unitLen]) == unit {
                        reps += 1
                    }
                    if reps >= 6 {
                        result.append(contentsOf: unit)
                        result.append(contentsOf: unit)
                        i += reps * unitLen
                        folded = true
                        break
                    }
                }
            }
            if !folded { result.append(chars[i]); i += 1 }
        }

        var restored = String(result)
        for (token, original) in masks { restored = restored.replacingOccurrences(of: token, with: original) }
        return restored
    }

    // MARK: - Tunable Conversational Splitting

    private static func splitIntoBubbles(_ text: String, options: ReplySegmentationOptions) -> [String] {
        let cap: Int = switch options.propensity {
        case .compact: min(2, options.maxBubbles)
        case .natural: min(3, options.maxBubbles)
        case .chatty: min(5, options.maxBubbles)
        }

        let paragraphs = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var segments: [String] = []

        switch options.propensity {
        case .compact:
            segments = paragraphs
        case .natural:
            for para in paragraphs {
                if para.count > 80, !para.contains("\u{E001}") {
                    segments.append(contentsOf: splitBySentences(para))
                } else {
                    segments.append(para)
                }
            }
        case .chatty:
            for para in paragraphs {
                for line in para.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) })
                    where !line.isEmpty {
                    if line.contains("\u{E001}") {
                        segments.append(line)
                    } else {
                        segments.append(contentsOf: splitBySentences(line))
                    }
                }
            }
        }

        guard segments.count > cap else { return segments }
        var merged = Array(segments.prefix(cap - 1))
        let tail = segments.dropFirst(cap - 1).joined(separator: "\n\n")
        merged.append(tail)
        return merged
    }

    private static func splitBySentences(_ text: String) -> [String] {
        let terminators: Set<Character> = ["。", "！", "？", "!", "?"]
        var parts: [String] = []
        var buf = ""
        for ch in text {
            buf.append(ch)
            if terminators.contains(ch) {
                let t = buf.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { parts.append(t) }
                buf = ""
            }
        }
        let rem = buf.trimmingCharacters(in: .whitespaces)
        if !rem.isEmpty { parts.append(rem) }
        return parts.isEmpty ? [text] : parts
    }
}
