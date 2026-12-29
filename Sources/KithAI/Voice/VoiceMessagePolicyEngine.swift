// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Character-level 4-tier asynchronous IM voice-message reply policy.
public enum VoiceReplyPolicy: String, Sendable, Equatable, Codable, CaseIterable {
    case never
    case onlyWhenRequested = "only_when_requested"
    case smartShortVoice = "smart_short_voice"
    case alwaysVoice = "always_voice"
}

/// Configurable length and probability thresholds governing asynchronous IM voice replies.
public struct VoiceReplyPolicyConfig: Sendable, Equatable, Codable {
    public let policy: VoiceReplyPolicy
    public let smartShortMaxChars: Int
    public let alwaysVoiceMaxChars: Int
    public let smartShortProbability: Double

    public init(
        policy: VoiceReplyPolicy = .smartShortVoice,
        smartShortMaxChars: Int = 120,
        alwaysVoiceMaxChars: Int = 360,
        smartShortProbability: Double = 0.45,
    ) {
        self.policy = policy
        self.smartShortMaxChars = max(1, smartShortMaxChars)
        self.alwaysVoiceMaxChars = max(self.smartShortMaxChars, alwaysVoiceMaxChars)
        self.smartShortProbability = min(max(smartShortProbability, 0.0), 1.0)
    }
}

/// Classified user intent regarding voice vs text replies.
public enum VoiceRequestIntent: String, Sendable, Equatable {
    case explicitlyDenied = "explicitly_denied"
    case explicitlyRequested = "explicitly_requested"
    case neutral
}

/// Deterministic decision selecting either sanitized TTS voice delivery or text fallback.
public enum VoiceMessageDecision: Sendable, Equatable {
    case sendVoice(sanitizedSpeechText: String, reason: String)
    case sendText(reason: String)
}

/// Evaluates 4-tier asynchronous voice policies, negation-first intent matching,
/// structure gating (code/URL/lists), and Emoji/control-scalar speech sanitization.
public enum VoiceMessagePolicyEngine: Sendable {
    private static let denialKeywords = [
        "别发语音", "不要发语音", "不要语音", "不用发语音", "不用语音",
        "别说话", "打字就行", "发文字", "不方便听",
        "don't send voice", "do not send voice", "no voice", "text only",
    ]
    private static let requestKeywords = [
        "发条语音", "发个语音", "发语音", "语音回复", "用语音",
        "念给我听", "读给我听", "想听你声音", "说给我听",
        "send a voice", "voice message", "voice note",
    ]

    /// Classifies user intent with explicit negation keywords strictly taking precedence.
    public static func classifyVoiceIntent(in userMessage: String) -> VoiceRequestIntent {
        let normalized = userMessage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return .neutral }
        if denialKeywords.contains(where: { normalized.contains($0) }) {
            return .explicitlyDenied
        }
        if requestKeywords.contains(where: { normalized.contains($0) }) {
            return .explicitlyRequested
        }
        return .neutral
    }

    /// Strips Emoji and non-printable control scalars while detecting non-speakable structures
    /// (fenced code blocks, HTTP/HTTPS URLs, or `>= 4` list lines).
    public static func sanitizeForSpeech(
        _ replyText: String,
    ) -> (text: String, hasNonSpeakableStructure: Bool) {
        let lowered = replyText.lowercased()
        let hasCodeOrURL = replyText.contains("```")
            || lowered.contains("http://")
            || lowered.contains("https://")
        let listLines = replyText.split(whereSeparator: \.isNewline).reduce(into: 0) { count, line in
            if isStructuredListLine(String(line)) { count += 1 }
        }
        let hasNonSpeakableStructure = hasCodeOrURL || listLines >= 4

        var filtered = String.UnicodeScalarView()
        filtered.reserveCapacity(replyText.unicodeScalars.count)
        for scalar in replyText.unicodeScalars {
            if isStrippedForSpeech(scalar) { continue }
            filtered.append(scalar)
        }
        let collapsed = collapseWhitespace(String(filtered))
        return (collapsed, hasNonSpeakableStructure)
    }

    /// Evaluates whether an outbound IM reply should be synthesized as a voice message or sent as text.
    public static func evaluate(
        userMessage: String,
        replyText: String,
        channelSupportsVoice: Bool,
        config: VoiceReplyPolicyConfig = .init(),
        randomRoll: Double = 0.25,
    ) -> VoiceMessageDecision {
        guard channelSupportsVoice else {
            return .sendText(reason: "channel_voice_unsupported")
        }
        let intent = classifyVoiceIntent(in: userMessage)
        guard intent != .explicitlyDenied else {
            return .sendText(reason: "user_denied_voice")
        }
        let (speechText, hasNonSpeakableStructure) = sanitizeForSpeech(replyText)
        guard !hasNonSpeakableStructure else {
            return .sendText(reason: "non_speakable_structure")
        }
        guard !speechText.isEmpty else {
            return .sendText(reason: "empty_after_emoji_strip")
        }

        switch config.policy {
        case .never:
            return .sendText(reason: "policy_never")

        case .onlyWhenRequested:
            guard intent == .explicitlyRequested else {
                return .sendText(reason: "policy_only_when_requested")
            }
            guard speechText.count <= config.alwaysVoiceMaxChars else {
                return .sendText(reason: "reply_too_long_for_voice")
            }
            return .sendVoice(sanitizedSpeechText: speechText, reason: "explicitly_requested")

        case .smartShortVoice:
            if intent == .explicitlyRequested {
                guard speechText.count <= config.alwaysVoiceMaxChars else {
                    return .sendText(reason: "reply_too_long_for_voice")
                }
                return .sendVoice(sanitizedSpeechText: speechText, reason: "explicitly_requested")
            }
            guard speechText.count <= config.smartShortMaxChars else {
                return .sendText(reason: "reply_too_long_for_smart_short")
            }
            guard randomRoll < config.smartShortProbability else {
                return .sendText(reason: "smart_short_roll_skipped")
            }
            return .sendVoice(sanitizedSpeechText: speechText, reason: "smart_short_voice")

        case .alwaysVoice:
            guard speechText.count <= config.alwaysVoiceMaxChars else {
                return .sendText(reason: "reply_too_long_for_voice")
            }
            return .sendVoice(sanitizedSpeechText: speechText, reason: "policy_always_voice")
        }
    }

    private static func isStructuredListLine(_ rawLine: String) -> Bool {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
            return true
        }
        var digits = 0
        for scalar in trimmed.unicodeScalars {
            if scalar.value >= 0x30, scalar.value <= 0x39 {
                digits += 1
            } else if digits > 0, scalar == "." || scalar == "、" || scalar == ")" {
                return true
            } else {
                break
            }
        }
        return false
    }

    private static func isStrippedForSpeech(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        if value == 0xFE0E || value == 0xFE0F || value == 0x200D || value == 0x20E3 { return true }
        if (0x1F3FB ... 0x1F3FF).contains(value) || (0x1F1E6 ... 0x1F1FF).contains(value) { return true }
        if (value < 0x20 && value != 0x09 && value != 0x0A && value != 0x0D)
            || value == 0x7F || (0x80 ... 0x9F).contains(value) {
            return true
        }
        if scalar.properties.isEmojiPresentation { return true }
        if !scalar.isASCII, scalar.properties.isEmoji { return true }
        return false
    }

    private static func collapseWhitespace(_ input: String) -> String {
        let parts = input.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }
}

/// Target IM-compatible container formats supported by `VoiceOutboundTranscoder`.
public enum OutboundVoiceTargetFormat: String, Sendable, Equatable {
    case oggOpus = "ogg_opus"
    case m4aAAC = "m4a_aac"

    public var fileExtension: String {
        switch self {
        case .oggOpus: "ogg"
        case .m4aAAC: "m4a"
        }
    }

    public var mimeType: String {
        switch self {
        case .oggOpus: "audio/ogg"
        case .m4aAAC: "audio/mp4"
        }
    }

    public var ffmpegCodecArguments: [String] {
        switch self {
        case .oggOpus: ["-y", "-c:a", "libopus", "-b:a", "32k", "-ar", "48000", "-ac", "1", "-f", "ogg"]
        case .m4aAAC: ["-y", "-c:a", "aac", "-b:a", "48k", "-ar", "24000", "-ac", "1", "-movflags", "+faststart"]
        }
    }
}

/// Controlled outbound voice transcoder enforcing `PathGuard`, `ManagedFFmpeg` protocol whitelist,
/// `ProcessGroupRunner` `-pgid` timeout reaping, and `0600` cache file permissions.
public enum VoiceOutboundTranscoder: Sendable {
    /// Returns the `KithPaths.cacheDir`-relative path for an outbound cached voice attachment,
    /// matching `ChannelMediaNormalizer` and channel adapter media loaders.
    public static func cacheRelativePath(forFileName fileName: String) -> String {
        "voice-outbound/\(fileName)"
    }

    public static func buildTranscodeArguments(
        inputWAVURL: URL,
        outputURL: URL,
        targetFormat: OutboundVoiceTargetFormat,
        paths: KithPaths,
    ) throws -> [String] {
        let validatedInput = try PathGuard.validateContainedURL(
            inputWAVURL,
            within: paths.cacheDir,
            allowNonexistentLeaf: false,
        )
        let validatedOutput = try PathGuard.validateContainedURL(
            outputURL,
            within: paths.cacheDir,
            allowNonexistentLeaf: true,
        )
        return try ManagedFFmpeg.buildSafeArguments(
            inputFiles: [validatedInput],
            extraArguments: targetFormat.ffmpegCodecArguments,
            outputFile: validatedOutput,
            allowedRoots: [paths.cacheDir],
        )
    }

    public static func transcodeToCachedVoiceFile(
        pcm: PCMFloatChunk,
        targetFormat: OutboundVoiceTargetFormat,
        paths: KithPaths,
        runner: ProcessGroupRunner,
        timeout: Duration = .seconds(20),
        fileManager: FileManager = .default,
    ) async throws -> ChannelAttachment {
        guard fileManager.isExecutableFile(atPath: paths.managedFFmpegFile.path) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "voice.transcode.ffmpeg_missing",
                diagnosticDetail: "Managed ffmpeg binary is not installed.",
            )
        }
        let outboundDir = paths.cacheDir.appendingPathComponent("voice-outbound", isDirectory: true)
        try fileManager.createDirectory(at: outboundDir, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: outboundDir.path)

        let jobID = UUID().uuidString.lowercased()
        let tempWAVURL = outboundDir.appendingPathComponent("src-\(jobID).wav", isDirectory: false)
        let outputName = "voice-\(jobID).\(targetFormat.fileExtension)"
        let outputURL = outboundDir.appendingPathComponent(outputName, isDirectory: false)
        defer {
            if fileManager.fileExists(atPath: tempWAVURL.path) {
                do { try fileManager.removeItem(at: tempWAVURL) } catch {
                    // Best-effort temp WAV cleanup; primary transcode result/error takes precedence.
                }
            }
        }

        let wavData = try VoiceAudioContainerInspector.encodePCMFloatAsWAV(pcm)
        try wavData.write(to: tempWAVURL, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: tempWAVURL.path)

        let args = try buildTranscodeArguments(
            inputWAVURL: tempWAVURL,
            outputURL: outputURL,
            targetFormat: targetFormat,
            paths: paths,
        )
        let env = try SubprocessEnvironment(paths: paths)
        let result = try await runner.run(
            executableURL: paths.managedFFmpegFile,
            arguments: args,
            environment: env,
            timeout: timeout,
        )
        guard result.exitCode == 0, !result.wasTimedOut, !result.wasCancelled else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "voice.transcode.failed",
                diagnosticDetail: "Managed ffmpeg voice transcode failed (exitCode=\(result.exitCode)).",
            )
        }

        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: outputURL.path)
        let encodedData = try Data(contentsOf: outputURL)
        let inspected = try VoiceAudioContainerInspector.inspect(encodedData)
        return ChannelAttachment(
            kind: .voice,
            relativePath: cacheRelativePath(forFileName: outputName),
            mimeType: targetFormat.mimeType,
            fileName: outputName,
            byteSize: Int64(encodedData.count),
            durationSeconds: inspected.durationSeconds,
        )
    }
}
