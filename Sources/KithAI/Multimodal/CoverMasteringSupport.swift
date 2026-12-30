// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore

/// Request for final `ManagedFFmpeg` singing cover mastering (full instrumental mix or acapella direct output).
public struct CoverMasteringRequest: Sendable, Equatable { // swiftlint:disable:this inclusive_language
    public let requestID: String
    public let convertedVocalsPath: String
    public let instrumentalPath: String?
    public let acapellaOnly: Bool
    public let chorusWindow: ChorusWindow

    public init(
        requestID: String,
        convertedVocalsPath: String,
        instrumentalPath: String?,
        acapellaOnly: Bool,
        chorusWindow: ChorusWindow,
    ) {
        self.requestID = requestID
        self.convertedVocalsPath = convertedVocalsPath
        self.instrumentalPath = instrumentalPath
        self.acapellaOnly = acapellaOnly
        self.chorusWindow = chorusWindow
    }
}

/// Output receipt produced by `CoverMasteringEngine`, tracking stale-session delivery suppression.
public struct CoverMasteringResult: Sendable, Equatable { // swiftlint:disable:this inclusive_language
    public let outputURL: URL
    public let acapellaOnly: Bool
    public let fileSizeBytes: Int64
    public let ffmpegArguments: [String]
    public let wasSuppressedAsStaleSession: Bool

    public init(
        outputURL: URL,
        acapellaOnly: Bool,
        fileSizeBytes: Int64,
        ffmpegArguments: [String],
        wasSuppressedAsStaleSession: Bool,
    ) {
        self.outputURL = outputURL
        self.acapellaOnly = acapellaOnly
        self.fileSizeBytes = max(0, fileSizeBytes)
        self.ffmpegArguments = ffmpegArguments
        self.wasSuppressedAsStaleSession = wasSuppressedAsStaleSession
    }
}

/// Primitive 4: `ManagedFFmpeg` automated mastering chain (`loudnorm`, `amix=inputs=2:duration=longest:normalize=0`,
/// `alimiter=limit=0.95`, chorus `afade`, `320k` output, acapella direct mode, `0600` permissions, and `isCurrent()`
/// gate).
public struct CoverMasteringEngine: Sendable { // swiftlint:disable:this inclusive_language
    private let paths: KithPaths
    private let commandRunner: FFmpegCommandRunner

    public init(
        paths: KithPaths,
        commandRunner: FFmpegCommandRunner? = nil,
    ) {
        self.paths = paths
        self.commandRunner = commandRunner ?? Self.defaultCommandRunner
    }

    public func renderMix(
        request: CoverMasteringRequest,
        isSessionCurrent: @Sendable () async -> Bool = { true },
        fileManager: FileManager = .default,
    ) async throws -> CoverMasteringResult {
        let vocalsURL = try validateInputAudio(
            request.convertedVocalsPath,
            label: "convertedVocalsPath",
            fileManager: fileManager,
        )
        let instrumentalURL: URL?
        if request.acapellaOnly {
            instrumentalURL = nil
        } else {
            guard let rawInst = request.instrumentalPath, !rawInst.isEmpty else {
                throw KithDomainError(
                    code: .invalidContractFormat,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Instrumental path is required when acapellaOnly is false.",
                )
            }
            instrumentalURL = try validateInputAudio(rawInst, label: "instrumentalPath", fileManager: fileManager)
        }

        let outputDir = paths.cacheDir.appendingPathComponent("cover-mastered", isDirectory: true)
        try fileManager.createDirectory(at: outputDir, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: outputDir.path)

        let token = ImageMagicValidator.safeFileToken(from: request.requestID)
        let outputURL = try PathGuard.validateContainedURL(
            outputDir.appendingPathComponent("cover-\(token).mp3", isDirectory: false),
            within: outputDir,
            allowNonexistentLeaf: true,
        )

        let arguments = buildFFmpegArguments(
            vocalsURL: vocalsURL,
            instrumentalURL: instrumentalURL,
            chorusWindow: request.chorusWindow,
            outputURL: outputURL,
        )

        let environment = try SubprocessEnvironment(paths: paths)
        let outcome = try await commandRunner(paths.managedFFmpegFile, arguments, environment)
        guard outcome.exitCode == 0, !outcome.wasTimedOut, !outcome.wasCancelled else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Cover mastering ffmpeg failed (exit=\(outcome.exitCode), timeout=\(outcome.wasTimedOut)).",
            )
        }

        var byteCount: Int64 = 0
        if fileManager.fileExists(atPath: outputURL.path) {
            try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: outputURL.path)
            let attrs = try fileManager.attributesOfItem(atPath: outputURL.path)
            if let sizeNum = attrs[.size] as? NSNumber {
                byteCount = sizeNum.int64Value
            }
        }

        let sessionStillCurrent = await isSessionCurrent()
        return CoverMasteringResult(
            outputURL: outputURL,
            acapellaOnly: request.acapellaOnly,
            fileSizeBytes: byteCount,
            ffmpegArguments: arguments,
            wasSuppressedAsStaleSession: !sessionStillCurrent,
        )
    }

    private func buildFFmpegArguments(
        vocalsURL: URL,
        instrumentalURL: URL?,
        chorusWindow: ChorusWindow,
        outputURL: URL,
    ) -> [String] {
        let startStr = Self.posixDecimal(chorusWindow.startSeconds)
        let endStr = Self.posixDecimal(chorusWindow.endSeconds)
        let fadeInStr = Self.posixDecimal(chorusWindow.fadeInSeconds)
        let fadeOutStr = Self.posixDecimal(chorusWindow.fadeOutSeconds)
        let fadeOutStart = max(0.0, chorusWindow.durationSeconds - chorusWindow.fadeOutSeconds)
        let fadeOutStartStr = Self.posixDecimal(fadeOutStart)
        let trimStage = chorusWindow.durationSeconds > 0
            ? "atrim=start=\(startStr):end=\(endStr),asetpts=PTS-STARTPTS,"
            : ""

        var args = ManagedFFmpeg.requiredSecurityPrefix
        args.append(contentsOf: ["-y", "-i", vocalsURL.path])

        if let instURL = instrumentalURL {
            let filterComplex =
                "[0:a]\(trimStage)loudnorm=I=-14:TP=-1.5:LRA=11[v];"
                    + "[1:a]\(trimStage)loudnorm=I=-16:TP=-1.5:LRA=11[inst];"
                    + "[v][inst]amix=inputs=2:duration=longest:normalize=0,"
                    + "afade=t=in:st=0:d=\(fadeInStr),"
                    + "afade=t=out:st=\(fadeOutStartStr):d=\(fadeOutStr),"
                    + "alimiter=limit=0.95[out]"
            args.append(contentsOf: [
                "-i", instURL.path,
                "-filter_complex", filterComplex,
                "-map", "[out]",
                "-c:a", "libmp3lame",
                "-b:a", "320k",
                outputURL.path,
            ])
        } else {
            let acapellaFilter =
                "\(trimStage)loudnorm=I=-14:TP=-1.5:LRA=11,"
                    + "afade=t=in:st=0:d=\(fadeInStr),"
                    + "afade=t=out:st=\(fadeOutStartStr):d=\(fadeOutStr),"
                    + "alimiter=limit=0.95"
            args.append(contentsOf: [
                "-af", acapellaFilter,
                "-c:a", "libmp3lame",
                "-b:a", "320k",
                outputURL.path,
            ])
        }
        return args
    }

    private func validateInputAudio(_ rawPath: String, label: String, fileManager: FileManager) throws -> URL {
        guard !rawPath.isEmpty, !rawPath.hasPrefix("-"), !rawPath.contains("..") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "\(label) contains forbidden leading '-' or traversal token.",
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
            diagnosticDetail: "\(label) escapes allowed KithPaths roots or is not a regular file.",
        )
    }

    private static func posixDecimal(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0.0, value.isFinite ? value : 0.0))
    }

    private static func defaultCommandRunner(
        executableURL: URL,
        arguments: [String],
        environment: SubprocessEnvironment,
    ) async throws -> FFmpegExecutionOutcome {
        let runner = ProcessGroupRunner()
        let result = try await runner.run(
            executableURL: executableURL,
            arguments: arguments,
            environment: environment,
            timeout: .seconds(180),
        )
        return FFmpegExecutionOutcome(
            exitCode: result.exitCode,
            wasTimedOut: result.wasTimedOut,
            wasCancelled: result.wasCancelled,
            stderrSummary: String(result.stderrUTF8.prefix(256)),
        )
    }
}

/// Primitive 5: In-character failure sanitizer scrubbing stack traces, local paths, and credentials
/// via `LogRedactor` before returning gentle, natural companion copy.
public enum CoverDeliverySanitizer: Sendable {
    private static let pathRegex: NSRegularExpression = makeRegex(
        #"(?:/(?:Users|var|tmp|private|Applications|Library|Volumes|home|opt|etc)/[^\s:'"<>]+)"#,
    )

    /// Strips credentials, tracebacks, and local filesystem paths for safe diagnostic logging.
    public static func scrubTechnicalNoise(_ raw: String) -> String {
        let redacted = LogRedactor.redact(raw)
        let lines = redacted.components(separatedBy: .newlines).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("Traceback")
                && !trimmed.hasPrefix("File \"")
                && !trimmed.contains("at 0x")
        }
        let joined = lines.joined(separator: " ")
        let range = NSRange(joined.startIndex ..< joined.endIndex, in: joined)
        return pathRegex.stringByReplacingMatches(in: joined, options: [], range: range, withTemplate: "[PATH]")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Converts raw subprocess/DSP failure strings into gentle, natural, leak-free companion copy.
    public static func formatUserFacingFailure(
        rawError: String,
        isInstrumentalOnly: Bool = false,
    ) -> String {
        let scrubbed = scrubTechnicalNoise(rawError).lowercased()

        if isInstrumentalOnly
            || scrubbed.contains("below_silence_threshold")
            || scrubbed.contains("separated_vocals_empty")
            || scrubbed.contains("instrumental only") {
            return "这段音频里好像只有纯伴奏，听不到明显的人声，换一首带原唱的歌发我试试吧。"
        }

        if scrubbed.contains("oom")
            || scrubbed.contains("out of memory")
            || scrubbed.contains("timeout")
            || scrubbed.contains("timed out")
            || scrubbed.contains("busy")
            || scrubbed.contains("rate_limited") {
            return "这会儿算力有点忙不过来，我先缓一缓，等一下你再发我重新唱一遍呀。"
        }

        return "刚才试唱的时候嗓子卡壳了没录成，换一段更清晰的原唱或者稍后再让我试试好不好？"
    }

    private static func makeRegex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: [])
        } catch {
            preconditionFailure("Invalid CoverDeliverySanitizer regex: \(pattern) (\(error))")
        }
    }
}
