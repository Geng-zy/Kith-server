// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import os

/// Validated filesystem layout for a single isolated `uv` sub-venv.
public struct UVSubVenvLayout: Sendable, Equatable {
    public let kind: UVSubVenvKind
    public let venvDirectory: URL
    public let pyvenvConfigFile: URL
    public let pythonExecutable: URL
    public let uvCacheDir: URL
    public let uvPythonInstallDir: URL

    public init(
        kind: UVSubVenvKind,
        venvDirectory: URL,
        pyvenvConfigFile: URL,
        pythonExecutable: URL,
        uvCacheDir: URL,
        uvPythonInstallDir: URL,
    ) {
        self.kind = kind
        self.venvDirectory = venvDirectory
        self.pyvenvConfigFile = pyvenvConfigFile
        self.pythonExecutable = pythonExecutable
        self.uvCacheDir = uvCacheDir
        self.uvPythonInstallDir = uvPythonInstallDir
    }
}

/// Result returned after provisioning and validating an isolated `uv` sub-venv.
public struct UVSubVenvProvisionResult: Sendable, Equatable {
    public let layout: UVSubVenvLayout
    public let status: UVEnvironmentStatus
    public let validatedPackageCount: Int
    public let logTail: String

    public init(layout: UVSubVenvLayout, status: UVEnvironmentStatus, validatedPackageCount: Int, logTail: String) {
        self.layout = layout
        self.status = status
        self.validatedPackageCount = validatedPackageCount
        self.logTail = logTail
    }
}

/// Bounded outcome of executing a command inside an isolated `uv` sub-venv.
public struct UVCommandOutcome: Sendable, Equatable {
    public let exitCode: Int32
    public let terminatingSignal: Int32?
    public let wasTimedOut: Bool
    public let wasCancelled: Bool
    public let stdoutTail: String
    public let stderrTail: String

    public init(
        exitCode: Int32, terminatingSignal: Int32?, wasTimedOut: Bool,
        wasCancelled: Bool, stdoutTail: String, stderrTail: String,
    ) {
        self.exitCode = exitCode
        self.terminatingSignal = terminatingSignal
        self.wasTimedOut = wasTimedOut
        self.wasCancelled = wasCancelled
        self.stdoutTail = stdoutTail
        self.stderrTail = stderrTail
    }
}

/// On-demand shared `uv` runtime manager coordinating 5 isolated task sub-venvs,
/// strict zero-preview `uv.lock` validation, `KithPaths` env hijacking, 4 KB log windows,
/// and deterministic `-pgid` process-group reaping.
public actor UVRuntimeManager {
    private let paths: KithPaths
    private let runner: ProcessGroupRunner
    private let proxy: SubprocessProxyConfig?
    private let mirrors: SubprocessMirrorConfig?
    private let logWindowBytes: Int
    private var installingKinds: Set<UVSubVenvKind> = []
    private var activeRunCounts: [UVSubVenvKind: Int] = [:]

    public init(
        paths: KithPaths,
        runner: ProcessGroupRunner = ProcessGroupRunner(),
        proxy: SubprocessProxyConfig? = nil,
        mirrors: SubprocessMirrorConfig? = nil,
        logWindowBytes: Int = SlidingLogWindow.defaultMaxBytes,
    ) {
        self.paths = paths
        self.runner = runner
        self.proxy = proxy
        self.mirrors = mirrors
        self.logWindowBytes = max(256, logWindowBytes)
    }

    /// Returns `true` while `kind` is actively provisioning or executing a subprocess.
    public func isBusy(kind: UVSubVenvKind) -> Bool {
        installingKinds.contains(kind) || activeRunCounts[kind, default: 0] > 0
    }

    /// Resolves and validates the `PathGuard`-confined directory layout for `kind`.
    public func layout(for kind: UVSubVenvKind) throws -> UVSubVenvLayout {
        let validatedVenvDir = try PathGuard.validateContainedURL(
            paths.subVenvDirectory(for: kind),
            within: paths.uvVenvsDir,
            allowNonexistentLeaf: true,
        )
        return UVSubVenvLayout(
            kind: kind,
            venvDirectory: validatedVenvDir,
            pyvenvConfigFile: validatedVenvDir.appendingPathComponent("pyvenv.cfg", isDirectory: false),
            pythonExecutable: validatedVenvDir
                .appendingPathComponent("bin", isDirectory: true)
                .appendingPathComponent("python", isDirectory: false),
            uvCacheDir: paths.uvCacheDir,
            uvPythonInstallDir: paths.uvPythonInstallDir,
        )
    }

    /// Validates `uv.lock` / pinned requirements BEFORE launching any subprocess,
    /// provisions an isolated sub-venv via `uv` (`only-managed`), and verifies `pyvenv.cfg` + `bin/python`.
    public func provisionSubVenv(
        kind: UVSubVenvKind,
        lockfileContent: String? = nil,
        requirements: [String]? = nil,
        timeout: Duration = .seconds(300),
    ) async throws -> UVSubVenvProvisionResult {
        let spec = UVSubVenvSpec.catalogSpec(for: kind)
        try UVLockValidator.validateStableVersionString(spec.pythonVersion)

        let validatedCount: Int
        let installRequirements: [String]?
        if let lockfileContent {
            validatedCount = try UVLockValidator.validateLockfileTOML(lockfileContent)
            if let requirements {
                _ = try UVLockValidator.validatePinnedRequirements(requirements)
                installRequirements = requirements
            } else {
                installRequirements = nil
            }
        } else {
            let effective = requirements ?? spec.pinnedPackages
            validatedCount = try UVLockValidator.validatePinnedRequirements(effective)
            installRequirements = effective
        }

        guard !installingKinds.contains(kind) else {
            throw Self.runtimeError("Sub-venv '\(kind.directoryName)' is already being provisioned.", retryable: true)
        }
        guard activeRunCounts[kind, default: 0] == 0 else {
            throw Self.runtimeError("Sub-venv '\(kind.directoryName)' has active running tasks.", retryable: true)
        }
        installingKinds.insert(kind)
        defer { installingKinds.remove(kind) }

        let fileManager = FileManager.default
        let managedUV = try validatedManagedUVExecutable(fileManager: fileManager)
        try ensureUVDirectories(fileManager: fileManager)
        let venvLayout = try layout(for: kind)
        let environment = try SubprocessEnvironment(paths: paths, proxy: proxy, mirrors: mirrors)

        let sharedLog = OSAllocatedUnfairLock(initialState: SlidingLogWindow(maxBytes: logWindowBytes))
        let appendLog: @Sendable (Data) -> Void = { chunk in sharedLog.withLock { $0.append(chunk) } }
        let streamLimits = SubprocessLimits(maxStdoutBytes: 0, maxStderrBytes: 0)

        let venvArgs = [
            "venv",
            "--python", spec.pythonVersion,
            "--python-preference", "only-managed",
            venvLayout.venvDirectory.path,
        ]
        let venvResult = try await runner.run(
            executableURL: managedUV,
            arguments: venvArgs,
            environment: environment,
            timeout: timeout,
            limits: streamLimits,
            onStdoutChunk: appendLog,
            onStderrChunk: appendLog,
        )
        guard venvResult.exitCode == 0, !venvResult.wasTimedOut, !venvResult.wasCancelled else {
            throw Self.runtimeError(
                "uv venv failed for '\(kind.directoryName)' (exit=\(venvResult.exitCode), timeout=\(venvResult.wasTimedOut), cancelled=\(venvResult.wasCancelled)).",
            )
        }

        let installResult = try await runDependencySync(
            managedUV: managedUV,
            venvLayout: venvLayout,
            installRequirements: installRequirements,
            lockfileContent: lockfileContent,
            environment: environment,
            timeout: timeout,
            limits: streamLimits,
            sharedLog: sharedLog,
            appendLog: appendLog,
            fileManager: fileManager,
        )
        guard installResult.exitCode == 0, !installResult.wasTimedOut, !installResult.wasCancelled else {
            throw Self.runtimeError(
                "uv dependency sync failed for '\(kind.directoryName)' (exit=\(installResult.exitCode), timeout=\(installResult.wasTimedOut), cancelled=\(installResult.wasCancelled)).",
            )
        }

        guard fileManager.fileExists(atPath: venvLayout.pyvenvConfigFile.path),
              fileManager.isExecutableFile(atPath: venvLayout.pythonExecutable.path)
        else {
            throw Self.runtimeError("Provisioned '\(kind.directoryName)' is missing pyvenv.cfg or bin/python.")
        }

        return UVSubVenvProvisionResult(
            layout: venvLayout,
            status: .ready,
            validatedPackageCount: validatedCount,
            logTail: LogRedactor.redact(sharedLog.withLock { $0.text }),
        )
    }

    /// Executes an executable strictly inside the provisioned sub-venv (default `bin/python`),
    /// enforcing `PathGuard`, full env hijacking, 4 KB sliding log capture, and `-pgid` cancellation reaping.
    public func runInSubVenv(
        kind: UVSubVenvKind,
        executable: URL? = nil,
        arguments: [String],
        extraEnvironment: [String: String] = [:],
        timeout: Duration = .seconds(300),
        onStdoutChunk: (@Sendable (Data) -> Void)? = nil,
        onStderrChunk: (@Sendable (Data) -> Void)? = nil,
    ) async throws -> UVCommandOutcome {
        guard !installingKinds.contains(kind) else {
            throw Self.runtimeError("Sub-venv '\(kind.directoryName)' is currently being provisioned.", retryable: true)
        }
        activeRunCounts[kind, default: 0] += 1
        defer {
            let remaining = activeRunCounts[kind, default: 1] - 1
            activeRunCounts[kind] = remaining > 0 ? remaining : nil
        }

        let fileManager = FileManager.default
        let venvLayout = try layout(for: kind)
        guard fileManager.fileExists(atPath: venvLayout.pyvenvConfigFile.path) else {
            throw Self.runtimeError("Sub-venv '\(kind.directoryName)' is not provisioned (missing pyvenv.cfg).")
        }

        let validatedExe = try PathGuard.validateContainedURL(
            executable ?? venvLayout.pythonExecutable,
            within: venvLayout.venvDirectory,
            allowNonexistentLeaf: false,
        )
        guard fileManager.isExecutableFile(atPath: validatedExe.path) else {
            throw Self.runtimeError("Target executable inside '\(kind.directoryName)' is not executable.")
        }

        for key in extraEnvironment.keys where key.uppercased() == "VIRTUAL_ENV" {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.subprocess.protected_env_override",
                diagnosticDetail: "Attempted to override managed VIRTUAL_ENV for '\(kind.directoryName)'.",
            )
        }
        var mergedExtra = extraEnvironment
        mergedExtra["VIRTUAL_ENV"] = venvLayout.venvDirectory.path
        let environment = try SubprocessEnvironment(
            paths: paths,
            proxy: proxy,
            mirrors: mirrors,
            extraVariables: mergedExtra,
        )

        let stdoutWindow = OSAllocatedUnfairLock(initialState: SlidingLogWindow(maxBytes: logWindowBytes))
        let stderrWindow = OSAllocatedUnfairLock(initialState: SlidingLogWindow(maxBytes: logWindowBytes))
        let result = try await runner.run(
            executableURL: validatedExe,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            limits: SubprocessLimits(maxStdoutBytes: 0, maxStderrBytes: 0),
            onStdoutChunk: { chunk in
                stdoutWindow.withLock { $0.append(chunk) }
                onStdoutChunk?(chunk)
            },
            onStderrChunk: { chunk in
                stderrWindow.withLock { $0.append(chunk) }
                onStderrChunk?(chunk)
            },
        )

        return UVCommandOutcome(
            exitCode: result.exitCode,
            terminatingSignal: result.terminatingSignal,
            wasTimedOut: result.wasTimedOut,
            wasCancelled: result.wasCancelled,
            stdoutTail: stdoutWindow.withLock { $0.text },
            stderrTail: stderrWindow.withLock { $0.text },
        )
    }

    /// Performs a read-only offline scan of all 5 isolated sub-venvs without creating or modifying directories.
    public func inspectAllSubVenvs(scanEpoch: UInt64 = 0) -> [UVSubVenvSnapshot] {
        let fileManager = FileManager.default
        return UVSubVenvKind.allCases.map { kind in
            let venvDir = paths.subVenvDirectory(for: kind)
            let cfgURL = venvDir.appendingPathComponent("pyvenv.cfg", isDirectory: false)
            let pythonURL = venvDir.appendingPathComponent("bin/python", isDirectory: false)
            var isDir: ObjCBool = false
            let exists = fileManager.fileExists(atPath: venvDir.path, isDirectory: &isDir)

            let status: UVEnvironmentStatus
            let bytes: Int64
            if installingKinds.contains(kind) {
                status = .installing
                bytes = Self.directoryByteSize(at: venvDir, fileManager: fileManager)
            } else if !exists {
                status = .notInstalled
                bytes = 0
            } else {
                let isReady = isDir.boolValue
                    && fileManager.fileExists(atPath: cfgURL.path)
                    && fileManager.isExecutableFile(atPath: pythonURL.path)
                status = isReady ? .ready : .corrupted
                bytes = Self.directoryByteSize(at: venvDir, fileManager: fileManager)
            }

            return UVSubVenvSnapshot(
                kind: kind,
                status: status,
                venvPath: venvDir.path,
                pythonExecutablePath: pythonURL.path,
                diskUsageBytes: bytes,
                scanEpoch: scanEpoch,
            )
        }
    }

    // MARK: - Private Helpers

    private func runDependencySync(
        managedUV: URL,
        venvLayout: UVSubVenvLayout,
        installRequirements: [String]?,
        lockfileContent: String?,
        environment: SubprocessEnvironment,
        timeout: Duration,
        limits: SubprocessLimits,
        sharedLog: OSAllocatedUnfairLock<SlidingLogWindow>,
        appendLog: @escaping @Sendable (Data) -> Void,
        fileManager: FileManager,
    ) async throws -> SubprocessResult {
        if let installRequirements {
            return try await runner.run(
                executableURL: managedUV,
                arguments: ["pip", "install", "--python", venvLayout.pythonExecutable.path] + installRequirements,
                environment: environment,
                timeout: timeout,
                limits: limits,
                onStdoutChunk: appendLog,
                onStderrChunk: appendLog,
            )
        }

        let stagingDir = paths.tmpDir.appendingPathComponent("uv-sync-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer {
            if fileManager.fileExists(atPath: stagingDir.path) {
                do {
                    try fileManager.removeItem(at: stagingDir)
                } catch {
                    sharedLog.withLock { $0.append("\n[cleanup] \(error.localizedDescription)\n") }
                }
            }
        }
        let lockFileURL = stagingDir.appendingPathComponent("uv.lock", isDirectory: false)
        try Data((lockfileContent ?? "").utf8).write(to: lockFileURL, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: lockFileURL.path)

        return try await runner.run(
            executableURL: managedUV,
            arguments: ["sync", "--locked", "--no-dev", "--python", venvLayout.pythonExecutable.path],
            environment: environment,
            workingDirectory: stagingDir,
            timeout: timeout,
            limits: limits,
            onStdoutChunk: appendLog,
            onStderrChunk: appendLog,
        )
    }

    private func validatedManagedUVExecutable(fileManager: FileManager) throws -> URL {
        guard fileManager.fileExists(atPath: paths.managedBinDir.path) else {
            throw Self.runtimeError("Managed bin directory does not exist; uv is not installed.")
        }
        let validatedUV = try PathGuard.validateContainedURL(
            paths.managedUVFile,
            within: paths.managedBinDir,
            allowNonexistentLeaf: false,
        )
        guard fileManager.isExecutableFile(atPath: validatedUV.path) else {
            throw Self.runtimeError("Managed uv binary exists but is not executable.")
        }
        return validatedUV
    }

    private func ensureUVDirectories(fileManager: FileManager) throws {
        let requiredDirs = [
            paths.uvCacheDir, paths.uvRuntimeDir, paths.uvPythonInstallDir,
            paths.uvVenvsDir, paths.tmpDir, paths.sandboxHomeDir,
            paths.sandboxConfigDir, paths.xdgCacheDir,
        ]
        for dir in requiredDirs {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    static func directoryByteSize(
        at root: URL,
        fileManager: FileManager,
        includeHidden: Bool = false,
    ) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: includeHidden ? [] : [.skipsHiddenFiles],
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            } catch {
                continue
            }
            if values.isRegularFile == true, let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func runtimeError(_ detail: String, retryable: Bool = false) -> KithDomainError {
        KithDomainError(
            code: .subprocessFailed,
            userFacingSummaryKey: "error.gentle.title",
            diagnosticDetail: detail,
            isRetryable: retryable,
        )
    }
}
