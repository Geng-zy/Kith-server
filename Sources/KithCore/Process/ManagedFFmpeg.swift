// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CryptoKit
import Darwin
import Foundation
import KithContracts

/// Verified atomic installer and injection-safe argument builder for the single managed `ffmpeg` binary.
public enum ManagedFFmpeg: Sendable {
    public static let requiredSecurityPrefix: [String] = [
        "-hide_banner",
        "-nostdin",
        "-protocol_whitelist",
        "file,pipe",
    ]

    /// Computes streaming SHA-256 of `stagingFileURL`, verifies it against `expectedSHA256`,
    /// runs an isolated `-version` self-test via `ProcessGroupRunner`, and atomically promotes
    /// the binary via POSIX `rename` to `paths.managedFFmpegFile`.
    public static func installVerifiedBinary(
        from stagingFileURL: URL,
        expectedSHA256: String,
        paths: KithPaths,
        runner: ProcessGroupRunner,
        fileManager: FileManager = .default,
    ) async throws -> URL {
        let normalizedExpected = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidSHA256Hex(normalizedExpected) else {
            throw ffmpegError(
                userKey: "error.ffmpeg.invalid_checksum",
                detail: "Expected SHA-256 must be a 64-character hexadecimal string.",
            )
        }

        let actualDigest = try computeSHA256Hex(of: stagingFileURL)
        guard actualDigest == normalizedExpected else {
            throw ffmpegError(
                userKey: "error.ffmpeg.checksum_mismatch",
                detail: "SHA-256 digest mismatch for staged ffmpeg binary.",
            )
        }

        try fileManager.createDirectory(at: paths.managedBinDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: paths.tmpDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: paths.sandboxHomeDir, withIntermediateDirectories: true)

        let tempBinaryURL = paths.managedBinDir
            .appendingPathComponent(".ffmpeg.staging.\(UUID().uuidString)", isDirectory: false)
        var promoted = false
        defer {
            if !promoted, fileManager.fileExists(atPath: tempBinaryURL.path) {
                do {
                    try fileManager.removeItem(at: tempBinaryURL)
                } catch {
                    // Best-effort staging cleanup; original error takes precedence.
                }
            }
        }

        try fileManager.copyItem(at: stagingFileURL, to: tempBinaryURL)
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: tempBinaryURL.path,
        )

        let environment = try SubprocessEnvironment(paths: paths)
        let probe = try await runner.run(
            executableURL: tempBinaryURL,
            arguments: ["-version"],
            environment: environment,
            timeout: .seconds(10),
        )

        let combinedOutput = probe.stdoutUTF8 + "\n" + probe.stderrUTF8
        guard probe.exitCode == 0,
              !probe.wasTimedOut,
              !probe.wasCancelled,
              combinedOutput.lowercased().contains("ffmpeg version")
        else {
            throw ffmpegError(
                userKey: "error.ffmpeg.selftest_failed",
                detail: "Managed ffmpeg -version self-test failed (exitCode=\(probe.exitCode)).",
            )
        }

        let destination = paths.managedFFmpegFile
        let renameRC = Darwin.rename(tempBinaryURL.path, destination.path)
        guard renameRC == 0 else {
            throw ffmpegError(
                userKey: "error.ffmpeg.install_failed",
                detail: "Atomic POSIX rename into managedBinDir failed (errno=\(errno)).",
            )
        }

        promoted = true
        return destination
    }

    /// Builds an injection-safe `ffmpeg` argument array with mandatory `-protocol_whitelist file,pipe`,
    /// strict `PathGuard` containment checks on all input/output files, and option-override blocking.
    public static func buildSafeArguments(
        inputFiles: [URL],
        extraArguments: [String],
        outputFile: URL,
        allowedRoots: [URL],
    ) throws -> [String] {
        guard !allowedRoots.isEmpty else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "At least one allowed root directory must be provided.",
            )
        }
        guard !inputFiles.isEmpty else {
            throw ffmpegError(
                userKey: "error.ffmpeg.no_inputs",
                detail: "At least one input file is required.",
            )
        }

        var validatedInputs: [URL] = []
        validatedInputs.reserveCapacity(inputFiles.count)
        for input in inputFiles {
            let validated = try validateMediaFile(
                input,
                allowedRoots: allowedRoots,
                allowNonexistentLeaf: false,
            )
            validatedInputs.append(validated)
        }

        let validatedOutput = try validateMediaFile(
            outputFile,
            allowedRoots: allowedRoots,
            allowNonexistentLeaf: true,
        )

        for arg in extraArguments {
            try assertNoControlScalars(arg, label: "extraArgument")
            let lowered = arg.trimmingCharacters(in: .whitespaces).lowercased()
            if lowered == "-protocol_whitelist"
                || lowered.hasPrefix("-protocol_whitelist=")
                || lowered == "protocol_whitelist"
                || lowered.hasPrefix("protocol_whitelist=") {
                throw KithDomainError(
                    code: .securityToolForbidden,
                    userFacingSummaryKey: "error.ffmpeg.forbidden_argument",
                    diagnosticDetail: "Overriding -protocol_whitelist in extraArguments is strictly forbidden.",
                )
            }
        }

        var args = requiredSecurityPrefix
        for input in validatedInputs {
            args.append("-i")
            args.append(input.path)
        }
        args.append(contentsOf: extraArguments)
        args.append(validatedOutput.path)
        return args
    }

    /// Streams file bytes in 64 KiB chunks to compute lowercase hexadecimal SHA-256.
    public static func computeSHA256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer {
            do {
                try handle.close()
            } catch {
                // Closing read-only descriptor after hashing; non-fatal.
            }
        }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65536) ?? Data()
            if chunk.isEmpty {
                break
            }
            hasher.update(data: chunk)
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Helpers

    private static func validateMediaFile(
        _ fileURL: URL,
        allowedRoots: [URL],
        allowNonexistentLeaf: Bool,
    ) throws -> URL {
        try assertNoControlScalars(fileURL.path, label: "mediaFile")
        guard !fileURL.path.hasPrefix("-"), !fileURL.lastPathComponent.hasPrefix("-") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.ffmpeg.invalid_media_path",
                diagnosticDetail: "Media file path or name must not begin with '-'.",
            )
        }

        var lastError: KithDomainError?
        for root in allowedRoots {
            do {
                let validated = try PathGuard.validateContainedURL(
                    fileURL,
                    within: root,
                    allowNonexistentLeaf: allowNonexistentLeaf,
                )
                guard !validated.path.hasPrefix("-"), !validated.lastPathComponent.hasPrefix("-") else {
                    throw KithDomainError(
                        code: .securityPathTraversal,
                        userFacingSummaryKey: "error.ffmpeg.invalid_media_path",
                        diagnosticDetail: "Canonical media file path must not begin with '-'.",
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
            diagnosticDetail: "Media file is outside all allowed root directories.",
        )
    }

    private static func assertNoControlScalars(_ text: String, label: String) throws {
        let hasControl = text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
        guard !hasControl else {
            throw ffmpegError(
                userKey: "error.ffmpeg.invalid_argument",
                detail: "\(label) contains forbidden control characters.",
            )
        }
    }

    private static func isValidSHA256Hex(_ hex: String) -> Bool {
        guard hex.count == 64 else { return false }
        return hex.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x61 && scalar.value <= 0x66)
        }
    }

    private static func ffmpegError(userKey: String, detail: String) -> KithDomainError {
        KithDomainError(
            code: .subprocessFailed,
            userFacingSummaryKey: userKey,
            diagnosticDetail: detail,
        )
    }
}
