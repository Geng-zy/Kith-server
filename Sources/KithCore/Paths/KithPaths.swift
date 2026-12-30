// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Single-root directory layout abstraction for Kith-server.
/// All runtime, config, persistence, cache, log, and model paths must flow through `KithPaths`.
public struct KithPaths: Sendable, Equatable {
    public let rootURL: URL
    public let modelsRoot: URL
    public let usesExternalModelsRoot: Bool

    public init(rootURL: URL, modelsRootURL: URL? = nil) {
        let normalizedRoot = rootURL.standardizedFileURL
        self.rootURL = normalizedRoot
        if let modelsRootURL {
            modelsRoot = modelsRootURL.standardizedFileURL
            usesExternalModelsRoot = true
        } else {
            modelsRoot = normalizedRoot.appendingPathComponent("models", isDirectory: true)
            usesExternalModelsRoot = false
        }
    }

    /// Resolves the default user application support root (`<HOME>/Library/Application Support/Kith`).
    public static func systemDefault(
        fileManager: FileManager = .default,
        customModelsRoot: URL? = nil,
    ) throws -> KithPaths {
        guard let appSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.paths.app_support_unavailable",
                diagnosticDetail: "Unable to resolve user Application Support directory.",
            )
        }
        let root = appSupport.appendingPathComponent("Kith", isDirectory: true)
        return KithPaths(rootURL: root, modelsRootURL: customModelsRoot)
    }

    // MARK: - Config

    public var configDir: URL {
        rootURL.appendingPathComponent("config", isDirectory: true)
    }

    public var settingsFile: URL {
        configDir.appendingPathComponent("settings.json", isDirectory: false)
    }

    public var secretsFile: URL {
        configDir.appendingPathComponent("secrets.enc", isDirectory: false)
    }

    // MARK: - Data

    public var dataDir: URL {
        rootURL.appendingPathComponent("data", isDirectory: true)
    }

    public var sharedDataDir: URL {
        dataDir.appendingPathComponent("shared", isDirectory: true)
    }

    public var stateDir: URL {
        dataDir.appendingPathComponent("state", isDirectory: true)
    }

    public var ownerCardFile: URL {
        sharedDataDir.appendingPathComponent("owner_card.json", isDirectory: false)
    }

    public var charactersDir: URL {
        dataDir.appendingPathComponent("characters", isDirectory: true)
    }

    public func characterDirectory(for characterID: String) throws -> URL {
        try Self.validateIdentifier(characterID, fieldName: "characterID")
        return charactersDir.appendingPathComponent(characterID, isDirectory: true)
    }

    // MARK: - Models (Internal or External SSD)

    public var modelsVolumeSentinelFile: URL {
        modelsRoot.appendingPathComponent(ExternalVolumeGuard.sentinelFileName, isDirectory: false)
    }

    public var mlxModelsDir: URL {
        modelsRoot.appendingPathComponent("mlx", isDirectory: true)
    }

    public var multimodalModelsDir: URL {
        modelsRoot.appendingPathComponent("multimodal", isDirectory: true)
    }

    public var hfCacheDir: URL {
        modelsRoot.appendingPathComponent("hf-cache", isDirectory: true)
    }

    // MARK: - Runtime & Managed Subprocess Boundaries

    public var runtimeDir: URL {
        rootURL.appendingPathComponent("runtime", isDirectory: true)
    }

    public var daemonSocketFile: URL {
        runtimeDir.appendingPathComponent("kithd.sock", isDirectory: false)
    }

    public var daemonPIDFile: URL {
        runtimeDir.appendingPathComponent("kithd.pid", isDirectory: false)
    }

    public var managedBinDir: URL {
        runtimeDir.appendingPathComponent("bin", isDirectory: true)
    }

    public var managedFFmpegFile: URL {
        managedBinDir.appendingPathComponent("ffmpeg", isDirectory: false)
    }

    public var managedUVFile: URL {
        managedBinDir.appendingPathComponent("uv", isDirectory: false)
    }

    public var uvRootDir: URL {
        runtimeDir.appendingPathComponent("uv", isDirectory: true)
    }

    public var uvRuntimeDir: URL {
        uvRootDir
    }

    public var uvCacheDir: URL {
        cacheDir.appendingPathComponent("uv", isDirectory: true)
    }

    public var uvPythonInstallDir: URL {
        uvRuntimeDir.appendingPathComponent("python", isDirectory: true)
    }

    public var uvVenvsDir: URL {
        uvRuntimeDir.appendingPathComponent("venvs", isDirectory: true)
    }

    public var venvsDir: URL {
        uvVenvsDir
    }

    public func venvDirectory(named name: String) throws -> URL {
        try Self.validateIdentifier(name, fieldName: "venvName")
        return uvVenvsDir.appendingPathComponent(name, isDirectory: true)
    }

    public func subVenvDirectory(for kind: UVSubVenvKind) -> URL {
        uvVenvsDir.appendingPathComponent(kind.directoryName, isDirectory: true)
    }

    public var sandboxHomeDir: URL {
        runtimeDir.appendingPathComponent("sandbox-home", isDirectory: true)
    }

    public var sandboxConfigDir: URL {
        sandboxHomeDir.appendingPathComponent(".config", isDirectory: true)
    }

    // MARK: - Cache, Logs & Backups

    public var cacheDir: URL {
        rootURL.appendingPathComponent("cache", isDirectory: true)
    }

    public var tmpDir: URL {
        cacheDir.appendingPathComponent("tmp", isDirectory: true)
    }

    public var xdgCacheDir: URL {
        cacheDir.appendingPathComponent("xdg", isDirectory: true)
    }

    public var logsDir: URL {
        rootURL.appendingPathComponent("logs", isDirectory: true)
    }

    public var backupsDir: URL {
        rootURL.appendingPathComponent("backups", isDirectory: true)
    }

    // MARK: - Bootstrap

    /// Ensures core local directories exist and enforces POSIX 0700 on sensitive directories.
    /// When `usesExternalModelsRoot` is true, external model directories are never blindly created.
    public func ensureCoreDirectories(fileManager: FileManager = .default) throws {
        var directories: [URL] = [
            rootURL,
            configDir,
            dataDir,
            sharedDataDir,
            stateDir,
            charactersDir,
            runtimeDir,
            managedBinDir,
            uvRootDir,
            uvCacheDir,
            uvPythonInstallDir,
            venvsDir,
            sandboxHomeDir,
            sandboxConfigDir,
            cacheDir,
            tmpDir,
            xdgCacheDir,
            logsDir,
            backupsDir,
        ]

        if !usesExternalModelsRoot {
            directories.append(contentsOf: [
                modelsRoot,
                mlxModelsDir,
                multimodalModelsDir,
                hfCacheDir,
            ])
        }

        for dir in directories {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let restrictedDirectories = [configDir, runtimeDir, dataDir]
        for dir in restrictedDirectories {
            try fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o700)],
                ofItemAtPath: dir.path,
            )
        }
    }

    private static func validateIdentifier(_ raw: String, fieldName: String) throws {
        guard !raw.isEmpty else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.paths.invalid_identifier",
                diagnosticDetail: "\(fieldName) must not be empty.",
            )
        }
        guard raw != ".", raw != "..", !raw.contains(".."), !raw.contains("/"), !raw.contains("\\") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.paths.invalid_identifier",
                diagnosticDetail: "\(fieldName) contains forbidden path traversal token.",
            )
        }
        let hasForbiddenScalar = raw.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) || CharacterSet.whitespacesAndNewlines
                .contains(scalar)
        }
        guard !hasForbiddenScalar else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.paths.invalid_identifier",
                diagnosticDetail: "\(fieldName) contains forbidden control or whitespace characters.",
            )
        }
    }
}
