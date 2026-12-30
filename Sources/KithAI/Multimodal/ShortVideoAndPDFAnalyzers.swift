// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AVFoundation
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import KithContracts
import KithCore

/// Hard safety guardrails for short-video understanding.
public enum ShortVideoGuardrails: Sendable {
    public static let maxVideoBytes: Int64 = 100 * 1024 * 1024
    public static let maxDurationSeconds: Double = 300.0
    public static let defaultFrameCount = 6
    public static let maxFrameCount = 12
    public static let maxLongestEdge = 768
    public static let maxTextChars = 6000
    public static let totalTimeoutSeconds: TimeInterval = 45.0
    public static let lruCacheCapacity = 64
}

/// Subtitle cleaner stripping `.srt` / `.vtt` / `.ass` timecodes, cues, and style tags with 6000-char soft truncation.
public enum SubtitleTextCleaner: Sendable {
    public static func clean(
        _ rawSubtitle: String,
        maxChars: Int = ShortVideoGuardrails.maxTextChars,
    ) -> (text: String, wasTruncated: Bool) {
        var keptLines: [String] = []
        for rawLine in rawSubtitle.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.uppercased().hasPrefix("WEBVTT") { continue }
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") { continue }
            if trimmed.contains("-->") { continue }
            if trimmed.allSatisfy(\.isNumber) { continue }

            var content = trimmed
            if content.hasPrefix("Dialogue:") {
                // ASS Dialogue line carries 9 comma-separated metadata fields before the actual caption text.
                let pieces = content.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
                content = pieces.count == 10 ? String(pieces[9]) : ""
            } else if content.hasPrefix("Format:") || content.hasPrefix("Style:") || content.hasPrefix("Title:") {
                continue
            }

            content = stripInlineMarkup(content)
                .replacingOccurrences(of: "\\N", with: " ")
                .replacingOccurrences(of: "\\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                keptLines.append(content)
            }
        }
        return softTruncate(keptLines.joined(separator: "\n"), maxChars: maxChars)
    }

    public static func softTruncate(_ text: String, maxChars: Int) -> (text: String, wasTruncated: Bool) {
        let cap = max(1, maxChars)
        guard text.count > cap else { return (text, false) }
        return (String(text.prefix(cap)), true)
    }

    private static func stripInlineMarkup(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        var braceDepth = 0
        var angleDepth = 0
        for ch in input {
            if ch == "{" { braceDepth += 1; continue }
            if ch == "}", braceDepth > 0 { braceDepth -= 1; continue }
            if ch == "<" { angleDepth += 1; continue }
            if ch == ">", angleDepth > 0 { angleDepth -= 1; continue }
            if braceDepth == 0, angleDepth == 0 {
                out.append(ch)
            }
        }
        return out
    }
}

/// Detects silent-track ASR hallucination phrases so visual keyframe extraction is NEVER wrongly skipped.
public enum ASRSilenceHallucinationGuard: Sendable {
    private static let hallucinationPhrases: [String] = [
        "谢谢观看", "感谢观看", "感谢收看", "字幕由", "字幕提供", "请不吝点赞",
        "thank you for watching", "thanks for watching", "subtitles by", "captioned by",
    ]

    public static func isLikelySilenceHallucination(_ transcript: String?) -> Bool {
        guard let raw = transcript else { return true }
        let stripped = raw.unicodeScalars
            .filter {
                !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
            }
        let normalized = String(String.UnicodeScalarView(stripped)).lowercased()
        guard !normalized.isEmpty else { return true }
        return hallucinationPhrases.contains(where: { phrase in
            let compactPhrase = phrase.replacingOccurrences(of: " ", with: "")
            return normalized == compactPhrase ||
                (normalized.count <= compactPhrase.count + 6 && normalized.contains(compactPhrase))
        })
    }

    /// Always returns `false` when ASR is empty or hallucinated so visual frames are still extracted.
    public static func shouldSkipVisualKeyframes(asrTranscript: String?) -> Bool {
        _ = isLikelySilenceHallucination(asrTranscript)
        return false
    }
}

/// Cached summary produced by `ShortVideoAnalyzer`.
public struct VideoAnalysisSummary: Sendable, Equatable, Codable {
    public let contentSHA256: String
    public let durationSeconds: Double
    public let extractedFrameCount: Int
    public let usedAVFoundationFastPath: Bool
    public let transcriptText: String
    public let wasASRHallucinationFiltered: Bool
    public let wasTextTruncated: Bool

    public init(
        contentSHA256: String,
        durationSeconds: Double,
        extractedFrameCount: Int,
        usedAVFoundationFastPath: Bool,
        transcriptText: String,
        wasASRHallucinationFiltered: Bool,
        wasTextTruncated: Bool,
    ) {
        self.contentSHA256 = contentSHA256
        self.durationSeconds = durationSeconds
        self.extractedFrameCount = extractedFrameCount
        self.usedAVFoundationFastPath = usedAVFoundationFastPath
        self.transcriptText = transcriptText
        self.wasASRHallucinationFiltered = wasASRHallucinationFiltered
        self.wasTextTruncated = wasTextTruncated
    }
}

/// Deterministic 64-entry content-hash LRU cache for short-video understanding.
public actor VideoAnalysisLRUCache {
    public struct Entry: Sendable, Equatable, Codable {
        public let key: String
        public let summary: VideoAnalysisSummary
    }

    public let capacity: Int
    private var entries: [Entry] = []

    public init(capacity: Int = ShortVideoGuardrails.lruCacheCapacity) {
        self.capacity = max(1, capacity)
    }

    public func count() -> Int {
        entries.count
    }

    public func get(_ sha256: String) -> VideoAnalysisSummary? {
        guard let idx = entries.firstIndex(where: { $0.key == sha256 }) else { return nil }
        let hit = entries.remove(at: idx)
        entries.append(hit)
        return hit.summary
    }

    public func put(_ sha256: String, summary: VideoAnalysisSummary) {
        if let idx = entries.firstIndex(where: { $0.key == sha256 }) {
            entries.remove(at: idx)
        }
        entries.append(Entry(key: sha256, summary: summary))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
    }

    public func exportSnapshot() -> [Entry] {
        entries
    }

    public func importSnapshot(_ snapshot: [Entry]) {
        entries = Array(snapshot.suffix(capacity))
    }
}

/// Native `AVFoundation` (MP4/MOV) + `ManagedFFmpeg` fallback (MKV/WebM/embedded-subtitle) short-video analyzer.
public struct ShortVideoAnalyzer: Sendable {
    public typealias DurationProbe = @Sendable (URL) async throws -> Double
    public typealias FrameExtractor = @Sendable (URL, [Double], Int) async throws -> [CGImage]
    public typealias AudioTranscriber = @Sendable (URL) async throws -> String?

    private static let avFoundationExtensions: Set<String> = ["mp4", "mov", "m4v"]

    private let paths: KithPaths
    private let cache: VideoAnalysisLRUCache
    private let durationProbe: DurationProbe
    private let frameExtractor: FrameExtractor
    private let audioTranscriber: AudioTranscriber?

    public init(
        paths: KithPaths,
        cache: VideoAnalysisLRUCache = VideoAnalysisLRUCache(),
        durationProbe: DurationProbe? = nil,
        frameExtractor: FrameExtractor? = nil,
        audioTranscriber: AudioTranscriber? = nil,
    ) {
        self.paths = paths
        self.cache = cache
        self.durationProbe = durationProbe ?? Self.avFoundationDuration
        self.frameExtractor = frameExtractor ?? Self.avFoundationExtractFrames
        self.audioTranscriber = audioTranscriber
    }

    public static func prefersAVFoundationFastPath(for fileURL: URL, hasEmbeddedSubtitles: Bool = false) -> Bool {
        !hasEmbeddedSubtitles && avFoundationExtensions.contains(fileURL.pathExtension.lowercased())
    }

    /// Builds injection-safe `ManagedFFmpeg` fallback arguments for MKV/WebM containers (`-protocol_whitelist file`).
    public static func buildFFmpegFallbackArguments(
        inputVideoURL: URL,
        outputPatternURL: URL,
        frameCount: Int,
        durationSeconds: Double,
    ) -> [String] {
        let clampedFrames = min(ShortVideoGuardrails.maxFrameCount, max(1, frameCount))
        let safeDuration = max(1.0, durationSeconds.isFinite ? durationSeconds : 1.0)
        let fps = Double(clampedFrames) / safeDuration
        let fpsStr = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), max(0.01, fps))
        let edge = ShortVideoGuardrails.maxLongestEdge
        return [
            "-hide_banner",
            "-nostdin",
            "-protocol_whitelist", "file",
            "-i", inputVideoURL.path,
            "-vf", "fps=\(fpsStr),scale='min(\(edge),iw)':'min(\(edge),ih)':force_original_aspect_ratio=decrease",
            "-frames:v", "\(clampedFrames)",
            outputPatternURL.path,
        ]
    }

    public func analyze(
        videoPath: String,
        requestedFrames: Int = ShortVideoGuardrails.defaultFrameCount,
        externalSubtitleText: String? = nil,
        hasEmbeddedSubtitles: Bool = false,
        fileManager: FileManager = .default,
    ) async throws -> VideoAnalysisSummary {
        let validatedURL = try validateContainedFile(videoPath, fileManager: fileManager)
        let attrs = try fileManager.attributesOfItem(atPath: validatedURL.path)
        let byteSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard byteSize > 0, byteSize <= ShortVideoGuardrails.maxVideoBytes else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Video size (\(byteSize) bytes) exceeds 100 MB safety ceiling.",
            )
        }

        let sha256 = try Self.computeFileSHA256(url: validatedURL)
        if let cached = await cache.get(sha256) {
            return cached
        }

        let duration = try await durationProbe(validatedURL)
        guard duration.isFinite, duration > 0, duration <= ShortVideoGuardrails.maxDurationSeconds else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Video duration (\(duration)s) exceeds 300s limit or is invalid.",
            )
        }

        let clampedFrames = min(ShortVideoGuardrails.maxFrameCount, max(1, requestedFrames))
        let timestamps = (0 ..< clampedFrames).map { idx in
            (Double(idx) + 0.5) * (duration / Double(clampedFrames))
        }

        let rawASR = try await audioTranscriber?(validatedURL)
        let hallucinated = ASRSilenceHallucinationGuard.isLikelySilenceHallucination(rawASR)
        let usableASR = hallucinated ? "" : (rawASR ?? "")
        let cleanedSub = externalSubtitleText.map { SubtitleTextCleaner.clean($0).text } ?? ""
        let combinedRaw = [cleanedSub, usableASR].filter { !$0.isEmpty }.joined(separator: "\n")
        let (finalText, truncated) = SubtitleTextCleaner.softTruncate(
            combinedRaw,
            maxChars: ShortVideoGuardrails.maxTextChars,
        )

        let extracted = try await frameExtractor(validatedURL, timestamps, ShortVideoGuardrails.maxLongestEdge)
        let summary = VideoAnalysisSummary(
            contentSHA256: sha256,
            durationSeconds: duration,
            extractedFrameCount: min(ShortVideoGuardrails.maxFrameCount, extracted.count),
            usedAVFoundationFastPath: Self.prefersAVFoundationFastPath(
                for: validatedURL,
                hasEmbeddedSubtitles: hasEmbeddedSubtitles,
            ),
            transcriptText: finalText,
            wasASRHallucinationFiltered: rawASR != nil && hallucinated,
            wasTextTruncated: truncated,
        )
        await cache.put(sha256, summary: summary)
        return summary
    }

    private func validateContainedFile(_ rawPath: String, fileManager: FileManager) throws -> URL {
        guard !rawPath.isEmpty, !rawPath.hasPrefix("-"), !rawPath.contains("..") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Video path contains forbidden prefix or traversal token.",
            )
        }
        let candidate = rawPath.hasPrefix("/")
            ? URL(fileURLWithPath: rawPath)
            : paths.rootURL.appendingPathComponent(rawPath, isDirectory: false)
        for root in [paths.cacheDir, paths.dataDir, paths.tmpDir] where fileManager.fileExists(atPath: root.path) {
            do {
                let validated = try PathGuard.validateContainedURL(candidate, within: root, allowNonexistentLeaf: false)
                var st = stat()
                if Darwin.lstat(validated.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                    return validated
                }
            } catch let error as KithDomainError {
                _ = error.diagnosticDetail
            }
        }
        throw KithDomainError(
            code: .securityPathTraversal,
            userFacingSummaryKey: "error.security.path_traversal",
            diagnosticDetail: "Video path escapes allowed KithPaths roots.",
        )
    }

    private static func avFoundationDuration(_ url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        return CMTimeGetSeconds(duration)
    }

    private static func avFoundationExtractFrames(
        _ url: URL,
        timestamps: [Double],
        maxEdge: Int,
    ) async throws -> [CGImage] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxEdge, height: maxEdge)
        var frames: [CGImage] = []
        for sec in timestamps {
            let cm = CMTime(seconds: sec, preferredTimescale: 600)
            let (image, _) = try await generator.image(at: cm)
            frames.append(image)
        }
        return frames
    }

    private static func computeFileSHA256(url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
