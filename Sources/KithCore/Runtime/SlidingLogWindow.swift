// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Bounded UTF-8 tail buffer (default 4 KB) collapsing `tqdm`-style `\r` progress overwrites without OOM.
public struct SlidingLogWindow: Sendable, Equatable {
    public static let defaultMaxBytes = 4096

    public let maxBytes: Int
    private var completedLines: [String] = []
    private var activeLine = ""
    private var pendingCR = false
    private var pendingUTF8Tail: [UInt8] = []

    public init(maxBytes: Int = SlidingLogWindow.defaultMaxBytes) {
        self.maxBytes = max(1, maxBytes)
    }

    /// Appends raw UTF-8 bytes, preserving split multi-byte characters across streaming chunk boundaries.
    public mutating func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        var bytes = pendingUTF8Tail
        bytes.append(contentsOf: chunk)
        pendingUTF8Tail.removeAll(keepingCapacity: true)

        let splitIndex = Self.completeUTF8PrefixLength(bytes)
        if splitIndex < bytes.count {
            pendingUTF8Tail = Array(bytes[splitIndex...])
        }
        if splitIndex > 0 {
            let slice = bytes[0 ..< splitIndex]
            let decoded = String(bytes: slice, encoding: .utf8) ?? Self.lossyDecodeUTF8(slice)
            append(decoded)
        }
    }

    private static func lossyDecodeUTF8(_ bytes: ArraySlice<UInt8>) -> String {
        var result = ""
        var iterator = bytes.makeIterator()
        var decoder = UTF8()
        while true {
            switch decoder.decode(&iterator) {
            case let .scalarValue(scalar):
                result.unicodeScalars.append(scalar)
            case .emptyInput:
                return result
            case .error:
                result.unicodeScalars.append("\u{FFFD}")
            }
        }
    }

    /// Appends text while collapsing `\r` carriage-return progress rewrites (preserving `\r\n` line breaks).
    public mutating func append(_ text: String) {
        guard !text.isEmpty else { return }
        for scalar in text.unicodeScalars {
            if scalar == "\r" {
                pendingCR = true
            } else if scalar == "\n" {
                pendingCR = false
                completedLines.append(activeLine)
                activeLine.removeAll(keepingCapacity: true)
            } else {
                if pendingCR {
                    activeLine.removeAll(keepingCapacity: true)
                    pendingCR = false
                }
                activeLine.unicodeScalars.append(scalar)
            }
        }
        trimToMaxBytes()
    }

    /// Current valid UTF-8 log tail guaranteed to occupy at most `maxBytes` UTF-8 bytes.
    public var text: String {
        if completedLines.isEmpty {
            return activeLine
        }
        return completedLines.joined(separator: "\n") + "\n" + activeLine
    }

    /// Exact UTF-8 byte count of `text` (always `<= maxBytes`).
    public var byteCount: Int {
        text.utf8.count
    }

    private mutating func trimToMaxBytes() {
        var totalBytes = computeByteCount()
        while totalBytes > maxBytes, !completedLines.isEmpty {
            let dropped = completedLines.removeFirst()
            totalBytes -= dropped.utf8.count + 1
        }
        guard totalBytes > maxBytes else { return }

        var idx = activeLine.startIndex
        var remainingBytes = activeLine.utf8.count
        while remainingBytes > maxBytes, idx < activeLine.endIndex {
            let nextIdx = activeLine.index(after: idx)
            remainingBytes -= activeLine[idx ..< nextIdx].utf8.count
            idx = nextIdx
        }
        if idx > activeLine.startIndex {
            activeLine = String(activeLine[idx...])
        }
    }

    private func computeByteCount() -> Int {
        completedLines.reduce(activeLine.utf8.count) { $0 + $1.utf8.count + 1 }
    }

    private static func completeUTF8PrefixLength(_ bytes: [UInt8]) -> Int {
        let count = bytes.count
        guard count > 0 else { return 0 }
        for back in 1 ... min(3, count) {
            let leadIndex = count - back
            let byte = bytes[leadIndex]
            if byte & 0xC0 == 0x80 { continue }
            let expectedLength = if byte < 0x80 {
                1
            } else if byte & 0xE0 == 0xC0 {
                2
            } else if byte & 0xF0 == 0xE0 {
                3
            } else if byte & 0xF8 == 0xF0 {
                4
            } else {
                1
            }
            return back < expectedLength ? leadIndex : count
        }
        return count
    }
}
