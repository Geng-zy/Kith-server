// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Structured prompt template for generating seamless chroma-key avatar loops (e.g., Google Flow).
public struct AvatarMotionPrompt: Sendable, Equatable, Codable {
    public let slot: AvatarSlot
    public let promptText: String
    public let negativePrompt: String
    public let backdropColor: String
    public let recommendedLoopSeconds: Int

    public init(
        slot: AvatarSlot,
        promptText: String,
        negativePrompt: String,
        backdropColor: String,
        recommendedLoopSeconds: Int,
    ) {
        self.slot = slot
        self.promptText = promptText
        self.negativePrompt = negativePrompt
        self.backdropColor = backdropColor
        self.recommendedLoopSeconds = max(1, recommendedLoopSeconds)
    }
}

/// Five-slot seamless loop prompt generator for transparent desktop companion avatars.
public enum AvatarMotionPromptTemplates: Sendable {
    public static let maxCharacterSummaryLength = 400
    public static let defaultBackdropColor = "solid uniform chroma green (#00FF00)"

    private static let sharedStudioConstraints =
        "Fixed locked tripod camera, centered full-upper-body framing with generous margin around head and hands, " +
        "flat even shadowless studio lighting with zero background spill, crisp silhouette edges, " +
        "seamless first-frame-to-last-frame loop returning smoothly to the exact starting pose."

    private static let sharedNegativePrompt =
        "text, watermark, logo, subtitles, border, split screen, camera pan, camera zoom, " +
        "drop shadow on background, cluttered background, background objects, flicker, motion blur"

    public static func prompt(
        for slot: AvatarSlot,
        characterSummary: String,
        backdropColor: String = AvatarMotionPromptTemplates.defaultBackdropColor,
    ) -> AvatarMotionPrompt {
        let cleanedSummary = sanitizeText(
            characterSummary,
            fallback: "friendly expressive desktop companion character",
            maxLength: maxCharacterSummaryLength,
        )
        let cleanedBackdrop = sanitizeText(
            backdropColor,
            fallback: defaultBackdropColor,
            maxLength: 80,
        )
        let (actionDescription, seconds) = slotActionInstruction(for: slot)
        let fullPrompt =
            "\(cleanedSummary). \(actionDescription) Background is strictly \(cleanedBackdrop). " +
            sharedStudioConstraints
        return AvatarMotionPrompt(
            slot: slot,
            promptText: fullPrompt,
            negativePrompt: sharedNegativePrompt,
            backdropColor: cleanedBackdrop,
            recommendedLoopSeconds: seconds,
        )
    }

    private static func slotActionInstruction(for slot: AvatarSlot) -> (String, Int) {
        switch slot {
        case .idle:
            (
                "Gentle relaxed breathing, occasional natural eye blink, subtle warm smile, calm resting posture.",
                4,
            )
        case .speaking:
            (
                "Lively natural talking lip movement, warm expressive eye contact, light rhythmic hand gesture.",
                4,
            )
        case .listening:
            (
                "Attentive gentle head tilt, soft affirming nod, bright focused gaze listening closely.",
                4,
            )
        case .thinking:
            (
                "Thoughtful upward glance, finger resting lightly near chin, calm contemplative expression.",
                5,
            )
        case .sleeping:
            (
                "Peacefully closed eyes, slow deep rhythmic resting breath, serene cozy sleepy posture.",
                6,
            )
        }
    }

    private static func sanitizeText(_ raw: String, fallback: String, maxLength: Int) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return fallback }
        if collapsed.count > maxLength {
            return String(collapsed.prefix(maxLength))
        }
        return collapsed
    }
}

/// Request describing a transparent PNG/RGBA frame sequence to wrap as HEVC-with-Alpha `.mov`.
public struct AvatarHEVCEncodeRequest: Sendable, Equatable {
    public static let minFrameRate = 12
    public static let maxFrameRate = 60
    public static let defaultAlphaQuality = 0.75

    public let characterID: String
    public let slot: AvatarSlot
    public let inputFramesDirectory: URL
    public let inputFilePattern: String
    public let frameCount: Int
    public let frameRate: Int
    public let alphaQuality: Double
    public let customOutputURL: URL?

    public init(
        characterID: String,
        slot: AvatarSlot,
        inputFramesDirectory: URL,
        inputFilePattern: String = "frame_%05d.png",
        frameCount: Int,
        frameRate: Int = 30,
        alphaQuality: Double = AvatarHEVCEncodeRequest.defaultAlphaQuality,
        customOutputURL: URL? = nil,
    ) {
        self.characterID = characterID
        self.slot = slot
        self.inputFramesDirectory = inputFramesDirectory
        self.inputFilePattern = inputFilePattern
        self.frameCount = max(1, frameCount)
        self.frameRate = min(Self.maxFrameRate, max(Self.minFrameRate, frameRate))
        let safeQuality = alphaQuality.isFinite ? alphaQuality : Self.defaultAlphaQuality
        self.alphaQuality = min(1.0, max(0.1, safeQuality))
        self.customOutputURL = customOutputURL
    }
}

/// Receipt returned after successfully transcoding a transparent avatar slot into HEVC-with-Alpha `.mov`.
public struct AvatarHEVCEncodeResult: Sendable, Equatable {
    public let outputURL: URL
    public let slot: AvatarSlot
    public let frameCount: Int
    public let fileSizeBytes: Int64
    public let ffmpegArguments: [String]

    public init(
        outputURL: URL,
        slot: AvatarSlot,
        frameCount: Int,
        fileSizeBytes: Int64,
        ffmpegArguments: [String],
    ) {
        self.outputURL = outputURL
        self.slot = slot
        self.frameCount = frameCount
        self.fileSizeBytes = max(0, fileSizeBytes)
        self.ffmpegArguments = ffmpegArguments
    }
}

/// Execution outcome returned by an `FFmpegCommandRunner` invocation.
public struct FFmpegExecutionOutcome: Sendable, Equatable {
    public let exitCode: Int32
    public let wasTimedOut: Bool
    public let wasCancelled: Bool
    public let stderrSummary: String

    public init(
        exitCode: Int32,
        wasTimedOut: Bool = false,
        wasCancelled: Bool = false,
        stderrSummary: String = "",
    ) {
        self.exitCode = exitCode
        self.wasTimedOut = wasTimedOut
        self.wasCancelled = wasCancelled
        self.stderrSummary = stderrSummary
    }
}

/// Injectable `ffmpeg` subprocess invocation closure for 100% offline deterministic testing.
public typealias FFmpegCommandRunner =
    @Sendable (URL, [String], SubprocessEnvironment) async throws -> FFmpegExecutionOutcome

/// Safe HEVC-with-Alpha (`.mov`) muxer backed by `ManagedFFmpeg`, `PathGuard`, and `ProcessGroupRunner`.
public struct AvatarHEVCAlphaTranscoder: Sendable {
    private let paths: KithPaths
    private let commandRunner: FFmpegCommandRunner

    public init(
        paths: KithPaths,
        commandRunner: FFmpegCommandRunner? = nil,
    ) {
        self.paths = paths
        self.commandRunner = commandRunner ?? Self.defaultCommandRunner
    }

    /// Validates all paths & identifiers before launching `ManagedFFmpeg` (never uses `/bin/sh -c`),
    /// produces a `.mov` strictly under `<charactersDir>/<characterID>/avatars/`, and tightens POSIX mode `0600`.
    public func transcodeToHEVCAlpha(
        request: AvatarHEVCEncodeRequest,
        fileManager: FileManager = .default,
    ) async throws -> AvatarHEVCEncodeResult {
        try Self.validateSafeCharacterID(request.characterID)
        try Self.validateSafeFilePattern(request.inputFilePattern)

        let allowedInputRoots = [paths.rootURL, paths.cacheDir, paths.tmpDir, paths.dataDir]
        let validatedInputDir = try Self.validateExistingDirectory(
            request.inputFramesDirectory,
            allowedRoots: allowedInputRoots,
            fileManager: fileManager,
        )
        let inputPatternURL = validatedInputDir.appendingPathComponent(request.inputFilePattern, isDirectory: false)
        guard !inputPatternURL.path.hasPrefix("-"), !inputPatternURL.lastPathComponent.hasPrefix("-") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Input frame pattern path must not start with '-'.",
            )
        }

        let characterDir = try paths.characterDirectory(for: request.characterID)
        let avatarsDir = characterDir.appendingPathComponent("avatars", isDirectory: true)
        let rawOutputURL = request.customOutputURL
            ?? avatarsDir.appendingPathComponent("\(request.slot.rawValue).mov", isDirectory: false)
        guard rawOutputURL.pathExtension.lowercased() == "mov" else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "HEVC-with-Alpha avatar output must use the .mov container.",
                isRetryable: false,
            )
        }
        guard !rawOutputURL.path.hasPrefix("-"), !rawOutputURL.lastPathComponent.hasPrefix("-") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Avatar output filename must not begin with '-'.",
            )
        }
        try fileManager.createDirectory(at: avatarsDir, withIntermediateDirectories: true)
        let validatedOutput = try PathGuard.validateContainedURL(
            rawOutputURL,
            within: avatarsDir,
            allowNonexistentLeaf: true,
        )

        let qualityString = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), request.alphaQuality)
        var arguments = ManagedFFmpeg.requiredSecurityPrefix
        arguments.append(contentsOf: [
            "-y",
            "-framerate", "\(request.frameRate)",
            "-i", inputPatternURL.path,
            "-c:v", "hevc_videotoolbox",
            "-alpha_quality", qualityString,
            "-tag:v", "hvc1",
            "-pix_fmt", "bgra",
            "-movflags", "+faststart",
            validatedOutput.path,
        ])

        let environment = try SubprocessEnvironment(paths: paths)
        let result = try await commandRunner(paths.managedFFmpegFile, arguments, environment)
        guard result.exitCode == 0, !result.wasTimedOut, !result.wasCancelled else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "HEVC-with-Alpha transcode failed (exit=\(result.exitCode), timeout=\(result.wasTimedOut)).",
            )
        }

        var fileSizeBytes: Int64 = 0
        if fileManager.fileExists(atPath: validatedOutput.path) {
            try fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o600)],
                ofItemAtPath: validatedOutput.path,
            )
            let attrs = try fileManager.attributesOfItem(atPath: validatedOutput.path)
            if let sizeNum = attrs[.size] as? NSNumber {
                fileSizeBytes = sizeNum.int64Value
            }
        }

        return AvatarHEVCEncodeResult(
            outputURL: validatedOutput,
            slot: request.slot,
            frameCount: request.frameCount,
            fileSizeBytes: fileSizeBytes,
            ffmpegArguments: arguments,
        )
    }

    private static func validateSafeCharacterID(_ raw: String) throws {
        guard !raw.isEmpty,
              !raw.hasPrefix("-"),
              raw != ".",
              raw != "..",
              !raw.contains(".."),
              !raw.contains("/"),
              !raw.contains("\\")
        else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "characterID contains forbidden traversal or leading '-' prefix.",
            )
        }
        let allowed = raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || scalar == "_" || scalar == "-" || scalar == "."
        }
        guard allowed else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "characterID contains forbidden characters.",
            )
        }
    }

    private static func validateSafeFilePattern(_ pattern: String) throws {
        guard !pattern.isEmpty,
              !pattern.hasPrefix("-"),
              !pattern.contains(".."),
              !pattern.contains("/"),
              !pattern.contains("\\")
        else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Input frame pattern contains forbidden path or option characters.",
            )
        }
        let hasForbiddenScalar = pattern.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        guard !hasForbiddenScalar else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Input frame pattern contains control or whitespace characters.",
            )
        }
    }

    private static func validateExistingDirectory(
        _ directoryURL: URL,
        allowedRoots: [URL],
        fileManager: FileManager,
    ) throws -> URL {
        guard !directoryURL.path.hasPrefix("-"), !directoryURL.lastPathComponent.hasPrefix("-") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Input frames directory must not start with '-'.",
            )
        }
        var lastError: KithDomainError?
        for root in allowedRoots {
            guard fileManager.fileExists(atPath: root.path) else { continue }
            do {
                let validated = try PathGuard.validateContainedURL(
                    directoryURL,
                    within: root,
                    allowNonexistentLeaf: false,
                )
                var isDir: ObjCBool = false
                guard fileManager.fileExists(atPath: validated.path, isDirectory: &isDir), isDir.boolValue else {
                    throw KithDomainError(
                        code: .invalidContractFormat,
                        userFacingSummaryKey: "error.gentle.title",
                        diagnosticDetail: "Input frames path is not an existing directory.",
                        isRetryable: false,
                    )
                }
                return validated
            } catch let error as KithDomainError {
                lastError = error
            }
        }
        throw lastError ?? KithDomainError(
            code: .securityPathTraversal,
            userFacingSummaryKey: "error.security.path_traversal",
            diagnosticDetail: "Input frames directory is outside allowed KithPaths roots.",
        )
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
            timeout: .seconds(120),
        )
        return FFmpegExecutionOutcome(
            exitCode: result.exitCode,
            wasTimedOut: result.wasTimedOut,
            wasCancelled: result.wasCancelled,
            stderrSummary: String(result.stderrUTF8.prefix(256)),
        )
    }
}
