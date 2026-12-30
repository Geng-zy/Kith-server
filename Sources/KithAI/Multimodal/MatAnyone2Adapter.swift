// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore

/// Injectable `venv-matanyone2` execution closure for deterministic offline testing.
public typealias MatAnyone2SubVenvRunner = @Sendable ([String], [String: String]) async throws -> UVCommandOutcome

/// Request describing a high-precision video matting job via `MatAnyone 2 v1.0.0` (`S-Lab License 1.0`).
public struct MatAnyone2Request: Sendable, Equatable {
    public let requestID: String
    public let characterID: String
    public let slot: AvatarSlot
    public let sourceVideoPath: String
    public let origin: MultimodalTriggerOrigin
    public let frameRate: Int

    public init(
        requestID: String,
        characterID: String,
        slot: AvatarSlot,
        sourceVideoPath: String,
        origin: MultimodalTriggerOrigin = .desktopUI,
        frameRate: Int = 30,
    ) {
        self.requestID = requestID
        self.characterID = characterID
        self.slot = slot
        self.sourceVideoPath = sourceVideoPath
        self.origin = origin
        self.frameRate = min(60, max(12, frameRate))
    }
}

/// Receipt returned after `MatAnyone 2` produces a validated `0600` transparent avatar artifact.
public struct MatAnyone2Result: Sendable, Equatable {
    public let outputURL: URL
    public let slot: AvatarSlot
    public let fileSizeBytes: Int64
    public let logTail: String
    public let wasStagingDirectoryCleaned: Bool

    public init(
        outputURL: URL,
        slot: AvatarSlot,
        fileSizeBytes: Int64,
        logTail: String,
        wasStagingDirectoryCleaned: Bool,
    ) {
        self.outputURL = outputURL
        self.slot = slot
        self.fileSizeBytes = max(0, fileSizeBytes)
        self.logTail = logTail
        self.wasStagingDirectoryCleaned = wasStagingDirectoryCleaned
    }
}

/// Isolated `MatAnyone 2 v1.0.0` adapter strictly enforcing `S-Lab License 1.0` non-commercial consent
/// via `MultimodalConsentLedger` BEFORE spawning any subprocess, with `PathGuard` containment,
/// `0600` output permissions, 4 KB bounded log tail, and unconditional `defer` staging cleanup.
public struct MatAnyone2Adapter: Sendable {
    private let paths: KithPaths
    private let consentLedger: MultimodalConsentLedger
    private let runner: MatAnyone2SubVenvRunner

    public init(
        paths: KithPaths,
        consentLedger: MultimodalConsentLedger,
        runtimeManager: UVRuntimeManager,
    ) {
        self.paths = paths
        self.consentLedger = consentLedger
        runner = { arguments, extraEnv in
            try await runtimeManager.runInSubVenv(
                kind: .matAnyone2,
                arguments: arguments,
                extraEnvironment: extraEnv,
                timeout: .seconds(600),
            )
        }
    }

    public init(
        paths: KithPaths,
        consentLedger: MultimodalConsentLedger,
        runner: @escaping MatAnyone2SubVenvRunner,
    ) {
        self.paths = paths
        self.consentLedger = consentLedger
        self.runner = runner
    }

    /// Runs `MatAnyone 2` inside `venv-matanyone2` ONLY after verifying signed `S-Lab License 1.0` consent.
    public func runMatting(
        request: MatAnyone2Request,
        isSubVenvInstalled: Bool = true,
        fileManager: FileManager = .default,
    ) async throws -> MatAnyone2Result {
        // Priority 1: Non-commercial S-Lab License 1.0 & IM zero-silent-download hard gate (zero subprocesses if
        // blocked).
        let gateDecision = await consentLedger.evaluateDownloadGate(
            for: .matAnyone2,
            origin: request.origin,
            isInstalled: isSubVenvInstalled,
        )
        guard gateDecision == .allowed else {
            let detail = switch gateDecision {
            case .allowed:
                ""
            case let .requiresDesktopConsent(spec):
                "MatAnyone 2 requires signed non-commercial consent (\(spec.licenseName)) before execution."
            case let .blockedSilentIMDownload(spec, _):
                "MatAnyone 2 (\(spec.licenseName)) cannot be silently downloaded or invoked from non-desktop origin '\(request.origin.rawValue)'."
            }
            throw KithDomainError(
                code: .permissionDenied,
                userFacingSummaryKey: MultimodalConsentLedger.imRedirectGuideKey,
                diagnosticDetail: detail,
                isRetryable: false,
            )
        }

        // Priority 2: Pre-spawn input/output PathGuard & lstat validation.
        let validatedInput = try validateContainedVideoFile(request.sourceVideoPath, fileManager: fileManager)
        let characterDir = try paths.characterDirectory(for: request.characterID)
        let avatarsDir = characterDir.appendingPathComponent("avatars", isDirectory: true)
        try fileManager.createDirectory(at: avatarsDir, withIntermediateDirectories: true)
        let finalOutputURL = try PathGuard.validateContainedURL(
            avatarsDir.appendingPathComponent("\(request.slot.rawValue).mov", isDirectory: false),
            within: avatarsDir,
            allowNonexistentLeaf: true,
        )

        try fileManager.createDirectory(at: paths.tmpDir, withIntermediateDirectories: true)
        let jobDir = paths.tmpDir.appendingPathComponent("matanyone2-job-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: jobDir, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: jobDir.path)

        defer {
            if fileManager.fileExists(atPath: jobDir.path) {
                do {
                    try fileManager.removeItem(at: jobDir)
                } catch {
                    _ = error.localizedDescription
                }
            }
        }

        let stagedOutputURL = try PathGuard.validateContainedURL(
            jobDir.appendingPathComponent("\(request.slot.rawValue).mov", isDirectory: false),
            within: jobDir,
            allowNonexistentLeaf: true,
        )
        let args = [
            "-m", "matanyone2.cli",
            "--input-video", validatedInput.path,
            "--output-alpha-mov", stagedOutputURL.path,
            "--fps", "\(request.frameRate)",
        ]
        let outcome = try await runner(args, ["HF_HUB_OFFLINE": "1"])
        guard outcome.exitCode == 0, !outcome.wasTimedOut, !outcome.wasCancelled else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "MatAnyone 2 subprocess failed (exit=\(outcome.exitCode), timeout=\(outcome.wasTimedOut)).",
            )
        }

        let verifiedStaged = try PathGuard.validateContainedURL(
            stagedOutputURL,
            within: jobDir,
            allowNonexistentLeaf: false,
        )
        var stagedStat = stat()
        guard Darwin.lstat(verifiedStaged.path, &stagedStat) == 0, (stagedStat.st_mode & S_IFMT) == S_IFREG else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "MatAnyone 2 staged output must be a regular file inside jobDir.",
            )
        }

        if fileManager.fileExists(atPath: finalOutputURL.path) {
            try fileManager.removeItem(at: finalOutputURL)
        }
        try fileManager.copyItem(at: verifiedStaged, to: finalOutputURL)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: finalOutputURL.path)

        let attrs = try fileManager.attributesOfItem(atPath: finalOutputURL.path)
        let sizeBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        try fileManager.removeItem(at: jobDir)
        let cleaned = !fileManager.fileExists(atPath: jobDir.path)
        let safeLog = LogRedactor.redact(outcome.stderrTail.isEmpty ? outcome.stdoutTail : outcome.stderrTail)

        return MatAnyone2Result(
            outputURL: finalOutputURL,
            slot: request.slot,
            fileSizeBytes: sizeBytes,
            logTail: safeLog,
            wasStagingDirectoryCleaned: cleaned,
        )
    }

    private func validateContainedVideoFile(_ rawPath: String, fileManager: FileManager) throws -> URL {
        guard !rawPath.isEmpty, !rawPath.hasPrefix("-"), !rawPath.contains("..") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "MatAnyone 2 sourceVideoPath contains forbidden prefix or traversal token.",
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
            diagnosticDetail: "MatAnyone 2 sourceVideoPath escapes allowed KithPaths roots or is not a regular file.",
        )
    }
}
