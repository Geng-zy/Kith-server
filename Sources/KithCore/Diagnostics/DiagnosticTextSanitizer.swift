// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Sanitized inputs assembled into a zero-leakage diagnostic `.zip` archive.
public struct DiagnosticBundleInput: Sendable, Equatable {
    public let sanitizedConfigSummary: [String: String]
    public let memorySnapshot: ProcessMemorySnapshot
    public let memoryPressureLevel: MemoryPressureLevel
    public let uvSubVenvs: [UVSubVenvSnapshot]
    public let installedModelNames: [String]
    public let externalStorageStatus: String
    public let activeLeaseSummary: ActiveLeaseSummary?
    public let logFileURLs: [URL]
    public let maxLogBytesPerFile: Int

    public init(
        sanitizedConfigSummary: [String: String],
        memorySnapshot: ProcessMemorySnapshot,
        memoryPressureLevel: MemoryPressureLevel = .normal,
        uvSubVenvs: [UVSubVenvSnapshot] = [],
        installedModelNames: [String] = [],
        externalStorageStatus: String = "internal",
        activeLeaseSummary: ActiveLeaseSummary? = nil,
        logFileURLs: [URL] = [],
        maxLogBytesPerFile: Int = 256 * 1024,
    ) {
        self.sanitizedConfigSummary = sanitizedConfigSummary
        self.memorySnapshot = memorySnapshot
        self.memoryPressureLevel = memoryPressureLevel
        self.uvSubVenvs = uvSubVenvs
        self.installedModelNames = installedModelNames
        self.externalStorageStatus = externalStorageStatus
        self.activeLeaseSummary = activeLeaseSummary
        self.logFileURLs = logFileURLs
        self.maxLogBytesPerFile = max(1024, maxLogBytesPerFile)
    }
}

/// Metadata receipt for an exported `0600` diagnostic `.zip` bundle.
public struct DiagnosticBundleReceipt: Sendable, Equatable {
    public let archiveURL: URL
    public let fileSizeBytes: Int64
    public let includedEntryNames: [String]
    public let skippedNonLogFiles: Int
    public let createdAt: Date

    public init(
        archiveURL: URL,
        fileSizeBytes: Int64,
        includedEntryNames: [String],
        skippedNonLogFiles: Int,
        createdAt: Date,
    ) {
        self.archiveURL = archiveURL
        self.fileSizeBytes = fileSizeBytes
        self.includedEntryNames = includedEntryNames
        self.skippedNonLogFiles = skippedNonLogFiles
        self.createdAt = createdAt
    }
}

/// Two-layer sanitizer scrubbing secrets, host paths, usernames, and JSONL chat bodies
/// before diagnostic artifacts are written to disk.
public enum DiagnosticTextSanitizer: Sendable {
    private static let sensitiveChatKeys: Set<String> = [
        "chat_body",
        "chatbody",
        "message_content",
        "messagecontent",
        "user_message",
        "usermessage",
        "assistant_reply",
        "assistantreply",
        "prompt",
        "raw_body",
        "rawbody",
        "chat_content",
        "chatcontent",
    ]
    private static let bareBotTokenRegex = compileRegex(#"\b\d{7,12}:[A-Za-z0-9_-]{25,}\b"#)
    private static let unixHomePathRegex = compileRegex(#"/(Users|home)/[^/\s'"<>\\,;)}\]]+"#)
    private static let escapedUnixHomePathRegex = compileRegex(#"\\/(Users|home)\\/[^/\s'"<>\\,;)}\]]+"#)
    private static let rawChatKeyRegex = compileRegex(
        #"(?i)"(?:chat_?body|message_?content|user_?message|assistant_?reply|prompt|raw_?body|chat_?content)"\s*:"#,
    )

    /// Scrubs secrets, host root/home paths, and usernames from arbitrary diagnostic text.
    public static func sanitize(
        _ text: String,
        paths: KithPaths,
        homeDirectory: String = NSHomeDirectory(),
        username: String = NSUserName(),
    ) -> String {
        guard !text.isEmpty else { return text }

        var output = LogRedactor.redact(text)
        output = replaceRegex(bareBotTokenRegex, in: output, with: "[REDACTED_BOT_TOKEN]")

        let rootVariants = uniqueSortedByLengthDescending([
            paths.rootURL.path,
            paths.rootURL.resolvingSymlinksInPath().path,
            paths.modelsRoot.path,
            paths.modelsRoot.resolvingSymlinksInPath().path,
        ])
        for candidate in rootVariants where candidate.count > 1 {
            output = output.replacingOccurrences(of: candidate, with: "<KITH_ROOT>")
        }

        let currentHome = FileManager.default.homeDirectoryForCurrentUser.path
        let homeVariants = uniqueSortedByLengthDescending([
            homeDirectory,
            URL(fileURLWithPath: homeDirectory).resolvingSymlinksInPath().path,
            currentHome,
            URL(fileURLWithPath: currentHome).resolvingSymlinksInPath().path,
        ])
        for candidate in homeVariants where candidate.count > 1 {
            output = output.replacingOccurrences(of: candidate, with: "<HOME>")
        }

        output = replaceRegex(unixHomePathRegex, in: output, with: "/$1/<USER>")
        output = replaceRegex(escapedUnixHomePathRegex, in: output, with: #"\/$1\/<USER>"#)

        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedUser.count >= 2 {
            let escapedUser = NSRegularExpression.escapedPattern(for: trimmedUser)
            let userPattern = "(?i)(?<![A-Za-z0-9])\(escapedUser)(?![A-Za-z0-9])"
            do {
                let userRegex = try NSRegularExpression(pattern: userPattern)
                output = replaceRegex(userRegex, in: output, with: "<USER>")
            } catch {
                output = output.replacingOccurrences(of: trimmedUser, with: "<USER>", options: .caseInsensitive)
            }
        }
        return output
    }

    /// Sanitizes a single log line, replacing any JSONL line containing chat body keys wholesale.
    public static func sanitizeLogLine(
        _ line: String,
        paths: KithPaths,
        homeDirectory: String = NSHomeDirectory(),
        username: String = NSUserName(),
    ) -> String {
        if containsSensitiveChatContent(line) {
            return "[REDACTED_CHAT_CONTENT]"
        }
        return sanitize(line, paths: paths, homeDirectory: homeDirectory, username: username)
    }

    /// Returns true if the line is a JSON object with a sensitive chat key (any depth) or truncated fragment.
    public static func containsSensitiveChatContent(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) {
            do {
                let parsed = try JSONSerialization.jsonObject(with: data)
                if jsonContainsSensitiveChatKey(parsed) {
                    return true
                }
            } catch {
                // Fall through to raw-key regex check for truncated JSON fragments at tail boundaries.
            }
        }
        let range = NSRange(trimmed.startIndex ..< trimmed.endIndex, in: trimmed)
        return rawChatKeyRegex.firstMatch(in: trimmed, options: [], range: range) != nil
    }

    private static func jsonContainsSensitiveChatKey(_ value: Any) -> Bool {
        if let dict = value as? [String: Any] {
            return dict.contains { pair in
                sensitiveChatKeys.contains(pair.key.lowercased()) || jsonContainsSensitiveChatKey(pair.value)
            }
        }
        if let array = value as? [Any] {
            return array.contains { jsonContainsSensitiveChatKey($0) }
        }
        return false
    }

    private static func uniqueSortedByLengthDescending(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.compactMap { raw -> String? in
            var cleaned = raw
            while cleaned.count > 1, cleaned.hasSuffix("/") {
                cleaned.removeLast()
            }
            return seen.insert(cleaned).inserted ? cleaned : nil
        }.sorted { $0.count > $1.count }
    }

    private static func compileRegex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: [])
        } catch {
            preconditionFailure("Invalid static DiagnosticTextSanitizer regex: \(pattern) (\(error))")
        }
    }

    private static func replaceRegex(
        _ regex: NSRegularExpression,
        in text: String,
        with template: String,
    ) -> String {
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
