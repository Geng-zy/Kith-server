// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore

/// Pluggable zero-shot SVC backend protocol supporting seamless A/B switching (`SoulX-Singer` / `YingMusic-SVC`).
public protocol ZeroShotSVCBackend: Sendable {
    var engineKind: ZeroShotSVCEngineKind { get }

    func convertVocals(
        inputVocalsURL: URL,
        referenceVoiceURL: URL,
        request: SingingCoverRequest,
        jobDir: URL,
        paths: KithPaths,
        runner: CoverSubVenvRunner,
        fileManager: FileManager,
    ) async throws -> (outputURL: URL, cacheHit: Bool)
}

/// `Soul-AILab/SoulX-Singer` (Apache-2.0) adapter executing inside isolated `Python 3.12.16` `venv-svc`.
public struct SoulXSingerSVCBackend: ZeroShotSVCBackend {
    public let engineKind: ZeroShotSVCEngineKind = .soulXSinger
    public init() {}

    public func convertVocals(
        inputVocalsURL: URL,
        referenceVoiceURL: URL,
        request: SingingCoverRequest,
        jobDir: URL,
        paths: KithPaths,
        runner: CoverSubVenvRunner,
        fileManager: FileManager,
    ) async throws -> (outputURL: URL, cacheHit: Bool) {
        try await SVCEngineRunnerSupport.runConversion(
            engineKind: .soulXSinger,
            pythonModule: "soulx_singer.cli",
            inputVocalsURL: inputVocalsURL,
            referenceVoiceURL: referenceVoiceURL,
            request: request,
            jobDir: jobDir,
            paths: paths,
            runner: runner,
            fileManager: fileManager,
        )
    }
}

/// `GiantAILab/YingMusic-SVC` (MIT) adapter executing inside isolated `Python 3.12.16` `venv-svc`.
public struct YingMusicSVCBackend: ZeroShotSVCBackend {
    public let engineKind: ZeroShotSVCEngineKind = .yingMusicSVC
    public init() {}

    public func convertVocals(
        inputVocalsURL: URL,
        referenceVoiceURL: URL,
        request: SingingCoverRequest,
        jobDir: URL,
        paths: KithPaths,
        runner: CoverSubVenvRunner,
        fileManager: FileManager,
    ) async throws -> (outputURL: URL, cacheHit: Bool) {
        try await SVCEngineRunnerSupport.runConversion(
            engineKind: .yingMusicSVC,
            pythonModule: "yingmusic_svc.cli",
            inputVocalsURL: inputVocalsURL,
            referenceVoiceURL: referenceVoiceURL,
            request: request,
            jobDir: jobDir,
            paths: paths,
            runner: runner,
            fileManager: fileManager,
        )
    }
}

private enum SVCEngineRunnerSupport {
    static func runConversion(
        engineKind: ZeroShotSVCEngineKind,
        pythonModule: String,
        inputVocalsURL: URL,
        referenceVoiceURL: URL,
        request: SingingCoverRequest,
        jobDir: URL,
        paths: KithPaths,
        runner: CoverSubVenvRunner,
        fileManager: FileManager,
    ) async throws -> (outputURL: URL, cacheHit: Bool) {
        let shaToken = try sanitizeSafeToken(request.referenceVoice.contentSHA256, fieldName: "contentSHA256")
        let charToken = try sanitizeSafeToken(request.characterID, fieldName: "characterID")

        let featureDir = paths.cacheDir
            .appendingPathComponent("svc-features", isDirectory: true)
            .appendingPathComponent(charToken, isDirectory: true)
            .appendingPathComponent(engineKind.rawValue, isDirectory: true)
        try fileManager.createDirectory(at: featureDir, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: featureDir.path)

        let expectedFeatureName = "\(shaToken).feat"
        let featureFileURL = try PathGuard.validateContainedURL(
            featureDir.appendingPathComponent(expectedFeatureName, isDirectory: false),
            within: featureDir,
            allowNonexistentLeaf: true,
        )

        // Automatically invalidate stale dry-vocal feature caches whenever reference SHA changes.
        let existingEntries = try fileManager.contentsOfDirectory(atPath: featureDir.path)
        for entry in existingEntries where entry.hasSuffix(".feat") && entry != expectedFeatureName {
            let staleURL = try PathGuard.validateContainedURL(
                featureDir.appendingPathComponent(entry, isDirectory: false),
                within: featureDir,
                allowNonexistentLeaf: false,
            )
            try fileManager.removeItem(at: staleURL)
        }
        let cacheHit = fileManager.fileExists(atPath: featureFileURL.path)

        let stage3Dir = jobDir.appendingPathComponent("stage3-svc", isDirectory: true)
        try fileManager.createDirectory(at: stage3Dir, withIntermediateDirectories: true)

        let args = [
            "-m", pythonModule,
            "--engine", engineKind.rawValue,
            "--input-vocals", inputVocalsURL.path,
            "--ref-vocal", referenceVoiceURL.path,
            "--ref-feature-cache", featureFileURL.path,
            "--cache-hit", cacheHit ? "1" : "0",
            "--pitch-shift", "\(request.pitchShiftSemitones)",
            "--output-dir", stage3Dir.path,
        ]
        let outcome = try await runner(.zeroShotSVC, args, ["HF_HUB_OFFLINE": "1"])
        guard outcome.exitCode == 0, !outcome.wasTimedOut, !outcome.wasCancelled else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "SVC engine '\(engineKind.rawValue)' failed (exit=\(outcome.exitCode)).",
            )
        }

        let receipt = try CoverWorkerProtocol.parseLastLineJSONReceipt(outcome.stdoutTail)
        let validatedOutput = try PathGuard.validateContainedURL(
            URL(fileURLWithPath: receipt.outputPath),
            within: jobDir,
            allowNonexistentLeaf: false,
        )
        var outStat = stat()
        guard Darwin.lstat(validatedOutput.path, &outStat) == 0, (outStat.st_mode & S_IFMT) == S_IFREG else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "SVC worker output path must be a regular file inside jobDir.",
            )
        }

        if !fileManager.fileExists(atPath: featureFileURL.path) {
            try Data("sha256:\(shaToken)\n".utf8).write(to: featureFileURL, options: [.atomic])
        }
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: featureFileURL.path)

        return (validatedOutput, cacheHit && receipt.cacheHit)
    }

    static func sanitizeSafeToken(_ raw: String, fieldName: String) throws -> String {
        guard !raw.isEmpty, !raw.hasPrefix("-"), !raw.contains(".."), !raw.contains("/"), !raw.contains("\\") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "\(fieldName) contains forbidden path or option characters.",
            )
        }
        let valid = raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || scalar == "_" || scalar == "-"
        }
        guard valid else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "\(fieldName) must contain only alphanumeric, '_' or '-' characters.",
            )
        }
        return String(raw.prefix(80))
    }
}

/// Top-level zero-shot singing cover pipeline orchestrating dual-stage RoFormer separation,
/// pluggable `SoulX-Singer`/`YingMusic-SVC` conversion, strict `PathGuard` input defense,
/// `0600` final artifact persistence, and unconditional `defer` staging directory cleanup.
public struct ZeroShotCoverPipeline: Sendable {
    private let paths: KithPaths
    private let runner: CoverSubVenvRunner
    private let separator: DualRoFormerStemSeparator
    private let backends: [ZeroShotSVCEngineKind: any ZeroShotSVCBackend]

    public init(
        paths: KithPaths,
        runtimeManager: UVRuntimeManager,
        backends: [any ZeroShotSVCBackend] = [SoulXSingerSVCBackend(), YingMusicSVCBackend()],
    ) {
        self.init(
            paths: paths,
            runner: { kind, arguments, extraEnv in
                try await runtimeManager.runInSubVenv(
                    kind: kind,
                    arguments: arguments,
                    extraEnvironment: extraEnv,
                    timeout: .seconds(600),
                )
            },
            backends: backends,
        )
    }

    public init(
        paths: KithPaths,
        runner: @escaping CoverSubVenvRunner,
        backends: [any ZeroShotSVCBackend] = [SoulXSingerSVCBackend(), YingMusicSVCBackend()],
    ) {
        self.paths = paths
        self.runner = runner
        separator = DualRoFormerStemSeparator()
        var map: [ZeroShotSVCEngineKind: any ZeroShotSVCBackend] = [:]
        for backend in backends {
            map[backend.engineKind] = backend
        }
        self.backends = map
    }

    public func run(
        request: SingingCoverRequest,
        fileManager: FileManager = .default,
    ) async throws -> ZeroShotCoverRawResult {
        // Pre-spawn security validation: block remote URLs, traversal, leading '-', and non-KithPaths host files.
        let sourceURL = try validateContainedAudioInput(
            request.sourceAudioPath,
            label: "sourceAudioPath",
            fileManager: fileManager,
        )
        let refVocalURL = try validateContainedAudioInput(
            request.referenceVoice.dryVocalPath,
            label: "dryVocalPath",
            fileManager: fileManager,
        )
        let safeReqToken = try SVCEngineRunnerSupport.sanitizeSafeToken(request.requestID, fieldName: "requestID")
        let safeSHA = try SVCEngineRunnerSupport.sanitizeSafeToken(
            request.referenceVoice.contentSHA256,
            fieldName: "contentSHA256",
        )

        guard let backend = backends[request.preferredEngine] else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "No ZeroShotSVCBackend registered for '\(request.preferredEngine.rawValue)'.",
            )
        }

        try fileManager.createDirectory(at: paths.tmpDir, withIntermediateDirectories: true)
        let jobDir = paths.tmpDir.appendingPathComponent("cover-job-\(UUID().uuidString)", isDirectory: true)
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

        let stems = try await separator.separate(
            sourceAudioURL: sourceURL,
            jobDir: jobDir,
            paths: paths,
            runner: runner,
            fileManager: fileManager,
        )
        let svcInputVocals = stems.dereverbVocalsURL ?? stems.leadVocalsURL
        let (convertedURL, cacheHit) = try await backend.convertVocals(
            inputVocalsURL: svcInputVocals,
            referenceVoiceURL: refVocalURL,
            request: request,
            jobDir: jobDir,
            paths: paths,
            runner: runner,
            fileManager: fileManager,
        )

        let outRoot = paths.cacheDir
            .appendingPathComponent("cover-outputs", isDirectory: true)
            .appendingPathComponent(safeReqToken, isDirectory: true)
        try fileManager.createDirectory(at: outRoot, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: outRoot.path)

        let finalVocals = try copySecuredFile(
            from: convertedURL,
            to: outRoot.appendingPathComponent("converted_vocals.wav"),
            within: outRoot,
            fileManager: fileManager,
        )
        let finalInst = try copySecuredFile(
            from: stems.instrumentalURL,
            to: outRoot.appendingPathComponent("instrumental.wav"),
            within: outRoot,
            fileManager: fileManager,
        )

        try fileManager.removeItem(at: jobDir)
        let cleaned = !fileManager.fileExists(atPath: jobDir.path)

        return ZeroShotCoverRawResult(
            convertedVocalsURL: finalVocals,
            instrumentalURL: finalInst,
            engineUsed: backend.engineKind,
            referenceFeatureCacheHit: cacheHit,
            referenceVoiceSHA256: safeSHA,
            wasDereverbFallbackUsed: stems.wasDereverbFallbackUsed,
            wasStagingDirectoryCleaned: cleaned,
        )
    }

    private func validateContainedAudioInput(_ rawPath: String, label: String, fileManager: FileManager) throws -> URL {
        let lower = rawPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty,
              !lower.hasPrefix("http://"),
              !lower.hasPrefix("https://"),
              !lower.hasPrefix("ftp://"),
              !lower.hasPrefix("file://"),
              !rawPath.hasPrefix("-"),
              !rawPath.contains("..")
        else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "\(label) rejected remote URL, leading '-', or traversal token.",
            )
        }
        let candidateURL = rawPath.hasPrefix("/")
            ? URL(fileURLWithPath: rawPath)
            : paths.rootURL.appendingPathComponent(rawPath, isDirectory: false)
        for root in [paths.cacheDir, paths.dataDir, paths.tmpDir] where fileManager.fileExists(atPath: root.path) {
            do {
                let validated = try PathGuard.validateContainedURL(
                    candidateURL,
                    within: root,
                    allowNonexistentLeaf: false,
                )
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

    private func copySecuredFile(
        from source: URL,
        to dest: URL,
        within root: URL,
        fileManager: FileManager,
    ) throws -> URL {
        let validatedDest = try PathGuard.validateContainedURL(dest, within: root, allowNonexistentLeaf: true)
        if fileManager.fileExists(atPath: validatedDest.path) {
            try fileManager.removeItem(at: validatedDest)
        }
        try fileManager.copyItem(at: source, to: validatedDest)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: validatedDest.path)
        return validatedDest
    }
}
