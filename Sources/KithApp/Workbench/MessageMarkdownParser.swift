// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Inline prose token distinguishing normal Markdown from genuine LaTeX inline math (never misparsing currency `$`).
public enum InlineTextSegment: Sendable, Equatable {
    case markdown(String)
    case inlineMath(String)
}

/// Top-level message block separating prose, verbatim fenced code blocks, and display math blocks.
public enum MessageRenderBlock: Sendable, Equatable {
    case prose(segments: [InlineTextSegment])
    case fencedCode(language: String?, code: String)
    case displayMath(String)
}

/// Pure `Sendable` Markdown/code-block/math parser with currency `$` disambiguation.
public enum MessageMarkdownParser: Sendable {
    public static func parse(_ text: String) -> [MessageRenderBlock] {
        guard !text.isEmpty else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [MessageRenderBlock] = []
        var proseLines: [String] = []
        var index = 0

        func flushProse() {
            guard !proseLines.isEmpty else { return }
            let joined = proseLines.joined(separator: "\n")
            proseLines.removeAll()
            let segments = parseInlineSegments(joined)
            if !segments.isEmpty {
                blocks.append(.prose(segments: segments))
            }
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushProse()
                let rawLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    if lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.fencedCode(
                    language: rawLang.isEmpty ? nil : rawLang,
                    code: codeLines.joined(separator: "\n"),
                ))
                continue
            }

            if let (formula, nextIndex) = tryConsumeDisplayMath(lines: lines, start: index) {
                flushProse()
                blocks.append(.displayMath(formula))
                index = nextIndex
                continue
            }

            proseLines.append(line)
            index += 1
        }
        flushProse()
        return blocks
    }

    public static func parseInlineSegments(_ text: String) -> [InlineTextSegment] {
        let chars = Array(text)
        var segments: [InlineTextSegment] = []
        var buffer = ""
        var i = 0

        func flushMarkdown() {
            guard !buffer.isEmpty else { return }
            segments.append(.markdown(buffer))
            buffer.removeAll(keepingCapacity: true)
        }

        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "$" {
                    buffer.append("$")
                    i += 2
                    continue
                }
                if next == "(", let closeIdx = findInlineParenClose(chars: chars, from: i + 2) {
                    let formula = String(chars[(i + 2) ..< closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !formula.isEmpty {
                        flushMarkdown()
                        segments.append(.inlineMath(formula))
                        i = closeIdx + 2
                        continue
                    }
                }
            }

            if chars[i] == "$", !(i + 1 < chars.count && chars[i + 1] == "$"), let closeIdx = findInlineDollarMathClose(
                chars: chars,
                openIndex: i,
            ) {
                let formula = String(chars[(i + 1) ..< closeIdx])
                flushMarkdown()
                segments.append(.inlineMath(formula))
                i = closeIdx + 1
                continue
            }

            buffer.append(chars[i])
            i += 1
        }
        flushMarkdown()
        return segments
    }

    public static func attributedMarkdown(for text: String) -> AttributedString {
        do {
            return try AttributedString(
                markdown: text,
                options: AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace,
                ),
            )
        } catch {
            return AttributedString(text)
        }
    }

    private static func tryConsumeDisplayMath(lines: [String], start: Int) -> (String, Int)? {
        let trimmed = lines[start].trimmingCharacters(in: .whitespaces)
        for (openToken, closeToken) in [("$$", "$$"), ("\\[", "\\]")] {
            guard trimmed.hasPrefix(openToken) else { continue }
            if trimmed.count > openToken.count + closeToken.count, trimmed.hasSuffix(closeToken) {
                let inner = String(trimmed.dropFirst(openToken.count).dropLast(closeToken.count))
                    .trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty { return (inner, start + 1) }
            }
            if trimmed == openToken {
                var body: [String] = []
                var cursor = start + 1
                while cursor < lines.count {
                    if lines[cursor].trimmingCharacters(in: .whitespaces) == closeToken {
                        let formula = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        return formula.isEmpty ? nil : (formula, cursor + 1)
                    }
                    body.append(lines[cursor])
                    cursor += 1
                }
            }
        }
        return nil
    }

    private static func findInlineParenClose(chars: [Character], from start: Int) -> Int? {
        var j = start
        while j + 1 < chars.count {
            if chars[j] == "\n" { return nil }
            if chars[j] == "\\", chars[j + 1] == ")" { return j }
            j += 1
        }
        return nil
    }

    private static func findInlineDollarMathClose(chars: [Character], openIndex: Int) -> Int? {
        let contentStart = openIndex + 1
        guard contentStart < chars.count, !chars[contentStart].isWhitespace else { return nil }
        if openIndex > 0, chars[openIndex - 1].isLetter, chars[contentStart].isNumber {
            return nil
        }
        var j = contentStart
        while j < chars.count {
            if chars[j] == "\n" { return nil }
            if chars[j] == "\\", j + 1 < chars.count {
                j += 2
                continue
            }
            if chars[j] == "$" {
                let candidate = String(chars[contentStart ..< j])
                let afterClose: Character? = (j + 1 < chars.count) ? chars[j + 1] : nil
                return isGenuineInlineMath(candidate: candidate, charAfterClose: afterClose) ? j : nil
            }
            j += 1
        }
        return nil
    }

    private static func isGenuineInlineMath(candidate: String, charAfterClose: Character?) -> Bool {
        guard let first = candidate.first, let last = candidate.last, !first.isWhitespace,
              !last.isWhitespace else { return false }
        if let charAfterClose, charAfterClose.isNumber { return false }
        if candidate.unicodeScalars.contains(where: { (0x4E00 ... 0x9FFF).contains($0.value) }) { return false }
        if first.isNumber {
            let mathOperators: Set<Character> = ["\\", "^", "_", "=", "+", "*", "/", "<", ">", "{", "}"]
            if !candidate.contains(where: { mathOperators.contains($0) }) { return false }
        }
        return true
    }
}
