// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Deterministic ASR routing plan chosen from the host hardware memory tier and SpeechAnalyzer readiness.
public struct VoiceASRRoutePlan: Sendable, Equatable, Codable {
    public let tier: HardwareMemoryTier
    public let primaryEngine: VoiceEngineKind
    public let fallbackEngine: VoiceEngineKind?
    public let keepQwen3ASRResident: Bool
    public let enableSpeechAnalyzerPreview: Bool

    public init(
        tier: HardwareMemoryTier,
        primaryEngine: VoiceEngineKind,
        fallbackEngine: VoiceEngineKind?,
        keepQwen3ASRResident: Bool,
        enableSpeechAnalyzerPreview: Bool,
    ) {
        self.tier = tier
        self.primaryEngine = primaryEngine
        self.fallbackEngine = fallbackEngine
        self.keepQwen3ASRResident = keepQwen3ASRResident
        self.enableSpeechAnalyzerPreview = enableSpeechAnalyzerPreview
    }
}

/// Three-tier hardware adaptive ASR selector avoiding hardcoded 16GB limits.
public enum VoiceTierASRSelector: Sendable {
    public static func selectPlan(
        for tier: HardwareMemoryTier,
        appleSpeechAvailable: Bool,
    ) -> VoiceASRRoutePlan {
        switch tier {
        case .compact16GB:
            if appleSpeechAvailable {
                return VoiceASRRoutePlan(
                    tier: tier,
                    primaryEngine: .appleSpeechFastPath,
                    fallbackEngine: .mlxQwen3ASR,
                    keepQwen3ASRResident: false,
                    enableSpeechAnalyzerPreview: true,
                )
            }
            return VoiceASRRoutePlan(
                tier: tier,
                primaryEngine: .mlxQwen3ASR,
                fallbackEngine: nil,
                keepQwen3ASRResident: false,
                enableSpeechAnalyzerPreview: false,
            )

        case .balanced24To36GB, .abundant48GBPlus:
            return VoiceASRRoutePlan(
                tier: tier,
                primaryEngine: .mlxQwen3ASR,
                fallbackEngine: appleSpeechAvailable ? .appleSpeechFastPath : nil,
                keepQwen3ASRResident: true,
                enableSpeechAnalyzerPreview: appleSpeechAvailable,
            )
        }
    }
}

/// Self-healing quarantine and pre-load validator for local MLX voice model directories.
/// Every filesystem touch is strictly confined inside `KithPaths.mlxModelsDir` via `PathGuard`.
public enum VoiceModelQuarantineStore: Sendable {
    private static let weightExtensions: Set<String> = ["safetensors", "npz", "bin"]

    /// Validates that `relativeDir` resides inside `paths.mlxModelsDir`, contains a valid JSON-object
    /// `config.json`, and contains at least one non-empty model weight file (with zero truncated files).
    public static func validateModelDirectory(
        relativeDir: String,
        in paths: KithPaths,
        fileManager: FileManager = .default,
    ) throws -> URL {
        let candidate = try resolveContainedModelURL(
            relativeDir: relativeDir,
            in: paths,
            allowNonexistentLeaf: true,
        )

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue else {
            throw modelUnavailableError("MLX voice model directory is missing: \(relativeDir)")
        }

        let configURL = try PathGuard.validateContainedURL(
            candidate.appendingPathComponent("config.json", isDirectory: false),
            within: candidate,
            allowNonexistentLeaf: false,
        )
        let configData: Data
        do {
            configData = try Data(contentsOf: configURL)
        } catch {
            throw modelUnavailableError("Unable to read config.json in \(relativeDir): \(error)")
        }
        guard !configData.isEmpty else {
            throw modelUnavailableError("Model config.json is empty in \(relativeDir)")
        }
        let parsedConfig: Any
        do {
            parsedConfig = try JSONSerialization.jsonObject(with: configData)
        } catch {
            throw modelUnavailableError("Malformed JSON in config.json for \(relativeDir)")
        }
        guard parsedConfig is [String: Any] else {
            throw modelUnavailableError("Model config.json root must be a JSON object in \(relativeDir)")
        }

        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: candidate,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles],
            )
        } catch {
            throw modelUnavailableError("Unable to enumerate model weights in \(relativeDir): \(error)")
        }

        var validWeightCount = 0
        for entry in entries where weightExtensions.contains(entry.pathExtension.lowercased()) {
            _ = try PathGuard.validateContainedURL(entry, within: candidate, allowNonexistentLeaf: false)
            let values = try entry.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            guard size > 0 else {
                throw modelUnavailableError("Detected truncated 0-byte weight file: \(entry.lastPathComponent)")
            }
            validWeightCount += 1
        }

        guard validWeightCount > 0 else {
            throw modelUnavailableError("No non-empty weight files (.safetensors/.npz/.bin) found in \(relativeDir)")
        }
        return candidate
    }

    /// Atomically renames a corrupted or poisoned model directory to `<name>.quarantined-<unix_ts>`
    /// inside `paths.mlxModelsDir` without deleting user data.
    public static func quarantineCorruptedDirectory(
        relativeDir: String,
        reason: String,
        in paths: KithPaths,
        now: Date = Date(),
        fileManager: FileManager = .default,
    ) throws -> VoiceModelHealthState {
        let sourceURL = try resolveContainedModelURL(
            relativeDir: relativeDir,
            in: paths,
            allowNonexistentLeaf: false,
        )
        let canonicalRoot = try PathGuard.validateContainedURL(
            paths.mlxModelsDir,
            within: paths.mlxModelsDir,
            allowNonexistentLeaf: false,
        )
        guard sourceURL.path != canonicalRoot.path else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Refusing to quarantine mlxModelsDir root itself.",
            )
        }

        let timestamp = Int64(now.timeIntervalSince1970)
        let parentDir = sourceURL.deletingLastPathComponent()
        let baseName = "\(sourceURL.lastPathComponent).quarantined-\(timestamp)"
        var destURL = parentDir.appendingPathComponent(baseName, isDirectory: true)
        if fileManager.fileExists(atPath: destURL.path) {
            let suffix = String(UUID().uuidString.prefix(8)).lowercased()
            destURL = parentDir.appendingPathComponent("\(baseName)-\(suffix)", isDirectory: true)
        }
        let validatedDest = try PathGuard.validateContainedURL(
            destURL,
            within: paths.mlxModelsDir,
            allowNonexistentLeaf: true,
        )
        try fileManager.moveItem(at: sourceURL, to: validatedDest)

        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let relativeQuarantinePath = validatedDest.path.hasPrefix(rootPrefix)
            ? String(validatedDest.path.dropFirst(rootPrefix.count))
            : validatedDest.lastPathComponent
        return .quarantined(quarantinePath: relativeQuarantinePath, reason: reason)
    }

    private static func resolveContainedModelURL(
        relativeDir: String,
        in paths: KithPaths,
        allowNonexistentLeaf: Bool,
    ) throws -> URL {
        guard !relativeDir.isEmpty, !relativeDir.hasPrefix("/"), !relativeDir.contains("\\") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Voice model relativeDir must be a non-empty relative path.",
            )
        }
        let candidate = paths.mlxModelsDir.appendingPathComponent(relativeDir, isDirectory: true)
        return try PathGuard.validateContainedURL(
            candidate,
            within: paths.mlxModelsDir,
            allowNonexistentLeaf: allowNonexistentLeaf,
        )
    }

    private static func modelUnavailableError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .providerUnavailable,
            userFacingSummaryKey: "voice.model.unavailable",
            diagnosticDetail: detail,
        )
    }
}
