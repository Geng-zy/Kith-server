// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Injectable isolated Python sub-venv runner for singing cover stages (`venv-sep` & `venv-svc`).
public typealias CoverSubVenvRunner =
    @Sendable (UVSubVenvKind, [String], [String: String]) async throws -> UVCommandOutcome

/// Last-line single-JSON status receipt emitted by Python SVC workers.
public struct SVCWorkerReceipt: Sendable, Equatable, Codable {
    public let status: String
    public let outputPath: String
    public let cacheHit: Bool

    enum CodingKeys: String, CodingKey {
        case status
        case outputPath = "output_path"
        case cacheHit = "cache_hit"
    }

    public init(status: String, outputPath: String, cacheHit: Bool) {
        self.status = status
        self.outputPath = outputPath
        self.cacheHit = cacheHit
    }
}

/// Offline `download_checks.json` preparer and last-line JSON receipt parser for singing cover workers.
public enum CoverWorkerProtocol: Sendable {
    public static let offlineDownloadChecksFileName = "download_checks.json"

    /// Writes a local offline `download_checks.json` manifest so `audio-separator 0.49.2`
    /// never blocks attempting to contact GitHub when offline.
    public static func prepareOfflineDownloadChecks(
        paths: KithPaths,
        fileManager: FileManager = .default,
    ) throws -> URL {
        let modelDir = paths.cacheDir.appendingPathComponent("audio-separator-models", isDirectory: true)
        try fileManager.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: modelDir.path)

        let manifestURL = try PathGuard.validateContainedURL(
            modelDir.appendingPathComponent(offlineDownloadChecksFileName, isDirectory: false),
            within: modelDir,
            allowNonexistentLeaf: true,
        )
        let manifestJSON = """
        {
          "offline_mode": true,
          "roformer_models": {
            "mel-band-roformer-karaoke": "mel_band_roformer_karaoke_aufr33_viperx_sdr_10.1956.ckpt",
            "dereverb_mel_band_roformer": "dereverb_mel_band_roformer_anvuew_sdr_19.1729.ckpt"
          }
        }
        """
        try Data(manifestJSON.utf8).write(to: manifestURL, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: manifestURL.path)
        return modelDir
    }

    /// Parses the last non-empty JSON line from worker stdout, ignoring preceding PyTorch/CUDA/tqdm log noise.
    public static func parseLastLineJSONReceipt(_ stdout: String) throws -> SVCWorkerReceipt {
        let lines = stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let lastLine = lines.last, let data = lastLine.data(using: .utf8) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "SVC worker stdout contained no non-empty JSON receipt line.",
            )
        }
        let receipt: SVCWorkerReceipt
        do {
            receipt = try JSONDecoder().decode(SVCWorkerReceipt.self, from: data)
        } catch {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to decode SVC last-line JSON receipt: \(error.localizedDescription)",
            )
        }
        guard receipt.status.lowercased() == "ok", !receipt.outputPath.isEmpty else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "SVC worker reported non-ok status '\(receipt.status)'.",
            )
        }
        return receipt
    }
}

/// Dual-stage RoFormer stem separator running inside `venv-sep` with isolated subdirectories
/// preventing stem filename collisions and graceful fallback if optional dereverb fails.
public struct DualRoFormerStemSeparator: Sendable {
    public static let karaokeModelName = "mel-band-roformer-karaoke"
    public static let dereverbModelName = "dereverb_mel_band_roformer"

    public init() {}

    public func separate(
        sourceAudioURL: URL,
        jobDir: URL,
        paths: KithPaths,
        runner: CoverSubVenvRunner,
        fileManager: FileManager = .default,
    ) async throws -> StemSeparationArtifacts {
        let modelDir = try CoverWorkerProtocol.prepareOfflineDownloadChecks(paths: paths, fileManager: fileManager)
        let stage1Dir = jobDir.appendingPathComponent("stage1-karaoke", isDirectory: true)
        let stage2Dir = jobDir.appendingPathComponent("stage2-dereverb", isDirectory: true)
        try fileManager.createDirectory(at: stage1Dir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: stage2Dir, withIntermediateDirectories: true)

        let env = [
            "AUDIO_SEPARATOR_MODEL_DIR": modelDir.path,
            "HF_HUB_OFFLINE": "1",
        ]

        // Stage 1: Lead vocal & instrumental separation (mandatory).
        let stage1Args = [
            "-m", "audio_separator.cli",
            "--model_name", Self.karaokeModelName,
            "--model_file_dir", modelDir.path,
            "--output_dir", stage1Dir.path,
            "--output_format", "wav",
            sourceAudioURL.path,
        ]
        let stage1Outcome = try await runner(.audioSeparator, stage1Args, env)
        guard stage1Outcome.exitCode == 0, !stage1Outcome.wasTimedOut, !stage1Outcome.wasCancelled else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "RoFormer stage-1 karaoke separation failed (exit=\(stage1Outcome.exitCode)).",
            )
        }

        let leadVocals = try PathGuard.validateContainedURL(
            stage1Dir.appendingPathComponent("vocals.wav", isDirectory: false),
            within: stage1Dir,
            allowNonexistentLeaf: false,
        )
        let instrumental = try PathGuard.validateContainedURL(
            stage1Dir.appendingPathComponent("instrumental.wav", isDirectory: false),
            within: stage1Dir,
            allowNonexistentLeaf: false,
        )

        // Stage 2: Optional dereverb enhancement; failure degrades gracefully to Stage-1 lead vocals.
        let stage2Args = [
            "-m", "audio_separator.cli",
            "--model_name", Self.dereverbModelName,
            "--model_file_dir", modelDir.path,
            "--output_dir", stage2Dir.path,
            "--output_format", "wav",
            leadVocals.path,
        ]
        do {
            let stage2Outcome = try await runner(.audioSeparator, stage2Args, env)
            if stage2Outcome.exitCode == 0, !stage2Outcome.wasTimedOut, !stage2Outcome.wasCancelled {
                let dereverb = try PathGuard.validateContainedURL(
                    stage2Dir.appendingPathComponent("dereverb_vocals.wav", isDirectory: false),
                    within: stage2Dir,
                    allowNonexistentLeaf: false,
                )
                return StemSeparationArtifacts(
                    leadVocalsURL: leadVocals,
                    instrumentalURL: instrumental,
                    dereverbVocalsURL: dereverb,
                    wasDereverbFallbackUsed: false,
                )
            }
        } catch {
            // Optional enhancement failed; fall back cleanly to Stage-1 lead vocals.
            _ = error.localizedDescription
        }

        return StemSeparationArtifacts(
            leadVocalsURL: leadVocals,
            instrumentalURL: instrumental,
            dereverbVocalsURL: nil,
            wasDereverbFallbackUsed: true,
        )
    }
}
