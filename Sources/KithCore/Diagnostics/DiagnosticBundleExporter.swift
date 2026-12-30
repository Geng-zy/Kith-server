// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts

/// Exports zero-leakage `0600` diagnostic `.zip` archives using `/usr/bin/ditto` via `ProcessGroupRunner`.
public struct DiagnosticBundleExporter: Sendable {
    private static let allowedLogExtensions: Set<String> = ["log", "jsonl", "txt"]
    private static let dittoExecutableURL = URL(fileURLWithPath: "/usr/bin/ditto")

    private let paths: KithPaths
    private let runner: ProcessGroupRunner
    private let homeDirectory: String
    private let username: String

    public init(
        paths: KithPaths,
        runner: ProcessGroupRunner = ProcessGroupRunner(),
        homeDirectory: String = NSHomeDirectory(),
        username: String = NSUserName(),
    ) {
        self.paths = paths
        self.runner = runner
        self.homeDirectory = homeDirectory
        self.username = username
    }

    /// Generates a strictly sanitized `0600` `.zip` diagnostic bundle.
    public func export(
        input: DiagnosticBundleInput,
        outputURL: URL? = nil,
        createdAt: Date = Date(),
    ) async throws -> DiagnosticBundleReceipt {
        let validatedZipURL = try validateOutputZipURL(outputURL, createdAt: createdAt)
        let fm = FileManager.default
        try fm.createDirectory(at: paths.tmpDir, withIntermediateDirectories: true)

        let stagingRoot = paths.tmpDir.appendingPathComponent("kith-diag-\(UUID().uuidString)", isDirectory: true)
        let bundleDir = stagingRoot.appendingPathComponent("kith-diagnostic-bundle", isDirectory: true)
        let logsStageDir = bundleDir.appendingPathComponent("logs", isDirectory: true)
        try fm.createDirectory(at: logsStageDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: stagingRoot.path)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: bundleDir.path)
        defer {
            do {
                if fm.fileExists(atPath: stagingRoot.path) { try fm.removeItem(at: stagingRoot) }
            } catch {
                // Best-effort removal of temporary diagnostic staging folder.
            }
        }

        let (included, skipped) = try populateStagingBundle(
            input: input,
            bundleDir: bundleDir,
            logsStageDir: logsStageDir,
            createdAt: createdAt,
        )

        try fm.createDirectory(at: validatedZipURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: validatedZipURL.path) { try fm.removeItem(at: validatedZipURL) }

        let env = try SubprocessEnvironment(paths: paths)
        let result = try await runner.run(
            executableURL: Self.dittoExecutableURL,
            arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", bundleDir.path, validatedZipURL.path],
            environment: env,
            timeout: .seconds(30),
        )
        guard result.exitCode == 0, !result.wasTimedOut, !result.wasCancelled else {
            let errDetail = scrub(result.stderrUTF8)
            throw exportError("ditto archive creation failed (exit=\(result.exitCode), stderr=\(errDetail)).")
        }
        guard Darwin.chmod(validatedZipURL.path, mode_t(0o600)) == 0 else {
            throw exportError("Failed to tighten diagnostic archive permissions to 0600 (errno=\(errno)).")
        }
        var st = stat()
        guard Darwin.lstat(validatedZipURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw exportError("Diagnostic archive is missing or is not a regular file after export.")
        }
        return DiagnosticBundleReceipt(
            archiveURL: validatedZipURL,
            fileSizeBytes: Int64(st.st_size),
            includedEntryNames: included,
            skippedNonLogFiles: skipped,
            createdAt: createdAt,
        )
    }

    private func populateStagingBundle(
        input: DiagnosticBundleInput,
        bundleDir: URL,
        logsStageDir: URL,
        createdAt: Date,
    ) throws -> (included: [String], skipped: Int) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        var included = ["manifest.json", "system_profile.json", "runtime_and_models.json", "leases.json"]
        try writeJSON(
            SystemProfilePayload(
                memorySnapshot: input.memorySnapshot,
                memoryPressureLevel: input.memoryPressureLevel,
                externalStorageStatus: scrub(input.externalStorageStatus),
                sanitizedConfigSummary: sanitizeConfigSummary(input.sanitizedConfigSummary),
            ),
            to: bundleDir.appendingPathComponent("system_profile.json"),
            encoder: encoder,
        )
        try writeJSON(
            RuntimeAndModelsPayload(
                uvSubVenvs: input.uvSubVenvs.map { sanitizeSubVenv($0) },
                installedModelNames: input.installedModelNames.map { scrub($0) }.sorted(),
            ),
            to: bundleDir.appendingPathComponent("runtime_and_models.json"),
            encoder: encoder,
        )
        try writeJSON(
            sanitizeLeases(input.activeLeaseSummary ?? .empty(at: createdAt)),
            to: bundleDir.appendingPathComponent("leases.json"),
            encoder: encoder,
        )

        var skipped = 0
        var usedNames: Set<String> = []
        for candidateURL in input.logFileURLs {
            guard let resolvedLogURL = validateEligibleLogFile(candidateURL) else {
                skipped += 1
                continue
            }
            let sanitizedText = try readAndSanitizeLogTail(at: resolvedLogURL, maxBytes: input.maxLogBytesPerFile)
            let stagedName = uniqueSafeLogFileName(for: resolvedLogURL.lastPathComponent, used: &usedNames)
            try writeDataMode0600(Data(sanitizedText.utf8), to: logsStageDir.appendingPathComponent(stagedName))
            included.append("logs/\(stagedName)")
        }

        let policies = [
            "log_redactor",
            "path_normalization",
            "chat_content_stripping",
            "zero_sqlite_zero_secrets",
        ]
        try writeJSON(
            ManifestPayload(
                schemaVersion: 1,
                createdAt: createdAt,
                includedEntryNames: included,
                skippedNonLogFiles: skipped,
                sanitizationPolicy: policies,
            ),
            to: bundleDir.appendingPathComponent("manifest.json"),
            encoder: encoder,
        )
        return (included, skipped)
    }

    private func validateOutputZipURL(_ requested: URL?, createdAt: Date) throws -> URL {
        let targetURL = requested ?? paths.cacheDir
            .appendingPathComponent("diagnostics", isDirectory: true)
            .appendingPathComponent("kith-diagnostic-\(Int64(createdAt.timeIntervalSince1970)).zip", isDirectory: false)
        let name = targetURL.lastPathComponent
        guard name.count > 4, !name.hasPrefix("-"), !name.hasPrefix("."), name.lowercased().hasSuffix(".zip") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.diagnostics.invalid_output_path",
                diagnosticDetail: "Diagnostic output path must be a safe '.zip' filename not starting with '-'.",
            )
        }
        var rawStat = stat()
        if Darwin.lstat(targetURL.path, &rawStat) == 0, (rawStat.st_mode & S_IFMT) != S_IFREG {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.diagnostics.invalid_output_path",
                diagnosticDetail: "Diagnostic output target exists and is not a regular file.",
            )
        }
        let validated = try PathGuard.validateContainedURL(targetURL, within: paths.rootURL, allowNonexistentLeaf: true)
        var st = stat()
        if Darwin.lstat(validated.path, &st) == 0, (st.st_mode & S_IFMT) != S_IFREG {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.diagnostics.invalid_output_path",
                diagnosticDetail: "Diagnostic output target exists and is not a regular file.",
            )
        }
        return validated
    }

    private func validateEligibleLogFile(_ candidate: URL) -> URL? {
        let nameLower = candidate.lastPathComponent.lowercased()
        guard Self.allowedLogExtensions.contains(candidate.pathExtension.lowercased()),
              !nameLower.contains(".sqlite"), nameLower != "secrets.enc"
        else { return nil }

        var rawStat = stat()
        guard Darwin.lstat(candidate.path, &rawStat) == 0, (rawStat.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        for root in [paths.logsDir, paths.tmpDir] where FileManager.default.fileExists(atPath: root.path) {
            do {
                let resolved = try PathGuard.validateContainedURL(candidate, within: root, allowNonexistentLeaf: false)
                var st = stat()
                if Darwin.lstat(resolved.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG { return resolved }
            } catch {
                continue
            }
        }
        return nil
    }

    private func readAndSanitizeLogTail(at url: URL, maxBytes: Int) throws -> String {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw exportError("Failed to open log file (errno=\(errno)).") }
        defer { _ = Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw exportError("Log file is not a regular file during read.")
        }
        let fileSize = Int64(st.st_size)
        let truncated = fileSize > Int64(maxBytes)
        let startOffset = truncated ? fileSize - Int64(maxBytes) : 0
        if startOffset > 0, Darwin.lseek(fd, off_t(startOffset), SEEK_SET) < 0 {
            throw exportError("Failed seeking log tail (errno=\(errno)).")
        }
        let toRead = Int(fileSize - startOffset)
        var buffer = Data(count: toRead)
        var totalRead = 0
        while totalRead < toRead {
            let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base.advanced(by: totalRead), toRead - totalRead)
            }
            if bytesRead > 0 { totalRead += bytesRead } else if bytesRead == 0 { break } else if errno != EINTR {
                throw exportError("Failed reading log file (errno=\(errno)).")
            }
        }
        if totalRead < buffer.count { buffer.removeSubrange(totalRead ..< buffer.count) }
        var rawText = String(bytes: buffer, encoding: .utf8) ?? String(decoding: buffer, as: Unicode.UTF8.self)
        if truncated, let newlineIdx = rawText.firstIndex(of: "\n") {
            rawText = String(rawText[rawText.index(after: newlineIdx)...])
        }
        let lines = rawText.split(separator: "\n", omittingEmptySubsequences: false).map { slice in
            DiagnosticTextSanitizer.sanitizeLogLine(
                String(slice),
                paths: paths,
                homeDirectory: homeDirectory,
                username: username,
            )
        }
        return lines.joined(separator: "\n")
    }

    private func sanitizeConfigSummary(_ summary: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: LogRedactor.redactMetadata(summary).map { (scrub($0.key), scrub($0.value)) })
    }

    private func sanitizeSubVenv(_ item: UVSubVenvSnapshot) -> UVSubVenvSnapshot {
        UVSubVenvSnapshot(
            kind: item.kind, status: item.status, venvPath: scrub(item.venvPath),
            pythonExecutablePath: scrub(item.pythonExecutablePath),
            diskUsageBytes: item.diskUsageBytes, scanEpoch: item.scanEpoch,
        )
    }

    private func sanitizeLeases(_ summary: ActiveLeaseSummary) -> ActiveLeaseSummary {
        let items = summary.items.map { item in
            ActiveLeaseItem(
                id: scrub(item.id), kind: item.kind, titleKey: scrub(item.titleKey),
                detail: scrub(item.detail), startedAt: item.startedAt, isInterruptible: item.isInterruptible,
            )
        }
        return ActiveLeaseSummary(items: items, capturedAt: summary.capturedAt)
    }

    private func scrub(_ text: String) -> String {
        DiagnosticTextSanitizer.sanitize(text, paths: paths, homeDirectory: homeDirectory, username: username)
    }

    private func uniqueSafeLogFileName(for rawName: String, used: inout Set<String>) -> String {
        let allowedChars = rawName.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-")) ? ch : "_"
        }
        var base = String(allowedChars)
        while base.hasPrefix("-") || base.hasPrefix(".") {
            base.removeFirst()
        }
        if base.isEmpty { base = "kith.log" }
        if used.insert(base).inserted { return base }
        let stem = (base as NSString).deletingPathExtension
        let ext = (base as NSString).pathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            if used.insert(candidate).inserted { return candidate }
            index += 1
        }
    }

    private func writeJSON(_ value: some Encodable, to url: URL, encoder: JSONEncoder) throws {
        let encoded = try encoder.encode(value)
        try writeDataMode0600(encoded, to: url)
    }

    private func writeDataMode0600(_ data: Data, to url: URL) throws {
        let fd = Darwin.open(url.path, O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw exportError("Failed to open staging file (errno=\(errno)).") }
        defer { _ = Darwin.close(fd) }
        guard Darwin.fchmod(fd, mode_t(0o600)) == 0 else {
            throw exportError("Failed to chmod staging file (errno=\(errno)).")
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 { offset += written } else if written == -1, errno == EINTR { continue } else {
                    throw exportError("Failed writing staging file (errno=\(errno)).")
                }
            }
        }
    }

    private func exportError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .storagePersistenceFailure,
            userFacingSummaryKey: "error.diagnostics.export_failed",
            diagnosticDetail: detail,
        )
    }
}

private struct ManifestPayload: Encodable {
    let schemaVersion: Int
    let createdAt: Date
    let includedEntryNames: [String]
    let skippedNonLogFiles: Int
    let sanitizationPolicy: [String]
}

private struct SystemProfilePayload: Encodable {
    let memorySnapshot: ProcessMemorySnapshot
    let memoryPressureLevel: MemoryPressureLevel
    let externalStorageStatus: String
    let sanitizedConfigSummary: [String: String]
}

private struct RuntimeAndModelsPayload: Encodable {
    let uvSubVenvs: [UVSubVenvSnapshot]
    let installedModelNames: [String]
}
