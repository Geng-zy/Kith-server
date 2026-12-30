// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore

/// Unified generated image artifact produced by local `mflux`, cloud API, or remote Colab backends.
public struct ImageGenerationOutput: Sendable, Equatable {
    public let imageURL: URL
    public let mimeType: String
    public let byteCount: Int64
    public let track: ImageGenerationTrack
    public let appliedArguments: [String]
    public let wasReferenceImageDegraded: Bool
    public let blindVisionHallucinationGuardNote: String?

    public init(
        imageURL: URL,
        mimeType: String,
        byteCount: Int64,
        track: ImageGenerationTrack,
        appliedArguments: [String],
        wasReferenceImageDegraded: Bool,
        blindVisionHallucinationGuardNote: String?,
    ) {
        self.imageURL = imageURL
        self.mimeType = mimeType
        self.byteCount = max(0, byteCount)
        self.track = track
        self.appliedArguments = appliedArguments
        self.wasReferenceImageDegraded = wasReferenceImageDegraded
        self.blindVisionHallucinationGuardNote = blindVisionHallucinationGuardNote
    }
}

/// Pure-byte image magic-number validator and `0600` `PathGuard`-confined cache writer (20 MB hard cap).
public enum ImageMagicValidator: Sendable {
    public static let maxImageBytes: Int = 20 * 1024 * 1024

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let jpegSignature: [UInt8] = [0xFF, 0xD8, 0xFF]
    private static let riffSignature: [UInt8] = [0x52, 0x49, 0x46, 0x46]
    private static let webpSignature: [UInt8] = [0x57, 0x45, 0x42, 0x50]

    /// Validates byte length (`<= 20 MB`) and real PNG/JPEG/WebP magic bytes, rejecting disguised HTML/SVG payloads.
    public static func validateImageData(_ data: Data) throws -> String {
        guard !data.isEmpty else {
            throw invalidError("Generated image payload is empty.")
        }
        guard data.count <= maxImageBytes else {
            throw invalidError("Generated image exceeds 20 MB safety ceiling (\(data.count) bytes).")
        }

        let header = Array(data.prefix(12))
        if header.count >= 8, Array(header[0 ..< 8]) == pngSignature {
            return "image/png"
        }
        if header.count >= 3, Array(header[0 ..< 3]) == jpegSignature {
            return "image/jpeg"
        }
        if header.count >= 12,
           Array(header[0 ..< 4]) == riffSignature,
           Array(header[8 ..< 12]) == webpSignature {
            return "image/webp"
        }
        throw invalidError("Payload failed image magic-byte validation (expected PNG, JPEG, or WebP).")
    }

    public static func fileExtension(for mimeType: String) -> String {
        switch mimeType {
        case "image/jpeg": "jpg"
        case "image/webp": "webp"
        default: "png"
        }
    }

    public static func preparedOutputDirectory(
        paths: KithPaths,
        fileManager: FileManager = .default,
    ) throws -> URL {
        let dir = paths.cacheDir.appendingPathComponent("generated-images", isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: dir.path)
        return dir
    }

    public static func safeFileToken(from requestID: String) -> String {
        let filtered = requestID.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || scalar == "_" || scalar == "-"
        }
        let token = String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !token.isEmpty else { return UUID().uuidString.lowercased() }
        return String(token.prefix(64))
    }

    public static func writeValidatedImage(
        _ data: Data,
        requestID: String,
        paths: KithPaths,
        fileManager: FileManager = .default,
    ) throws -> (url: URL, mimeType: String) {
        let mime = try validateImageData(data)
        let ext = fileExtension(for: mime)
        let outputDir = try preparedOutputDirectory(paths: paths, fileManager: fileManager)
        let fileName = "img-\(safeFileToken(from: requestID)).\(ext)"
        let validatedURL = try PathGuard.validateContainedURL(
            outputDir.appendingPathComponent(fileName, isDirectory: false),
            within: outputDir,
            allowNonexistentLeaf: true,
        )
        try data.write(to: validatedURL, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: validatedURL.path)
        return (validatedURL, mime)
    }

    private static func invalidError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "error.gentle.title",
            diagnosticDetail: detail,
            isRetryable: false,
        )
    }
}

/// Injectable `mflux` subprocess closure (`arguments`, `extraEnvironment`) for offline deterministic testing.
public typealias MfluxSubprocessRunner = @Sendable ([String], [String: String]) async throws -> UVCommandOutcome

/// Local Apple Silicon `mflux 0.25.0` image generation backend enforcing `--low-ram`,
/// three-tier dynamic `--mlx-cache-limit-gb` (`4`/`8`/`16`), `--prompt=` injection defense,
/// `HF_HUB_OFFLINE=1`, `truststore` injection, and strict `PathGuard` reference-image containment.
public struct MfluxLocalImageBackend: Sendable {
    private let paths: KithPaths
    private let runner: MfluxSubprocessRunner

    public init(paths: KithPaths, runtimeManager: UVRuntimeManager) {
        self.paths = paths
        runner = { arguments, extraEnv in
            try await runtimeManager.runInSubVenv(
                kind: .mflux,
                arguments: arguments,
                extraEnvironment: extraEnv,
                timeout: .seconds(300),
            )
        }
    }

    public init(paths: KithPaths, runner: @escaping MfluxSubprocessRunner) {
        self.paths = paths
        self.runner = runner
    }

    public func generate(
        request: ImageGenerationRequest,
        decision: MediaRouteDecision,
        fileManager: FileManager = .default,
    ) async throws -> ImageGenerationOutput {
        guard decision.selectedTrack == .localMflux,
              let preset = decision.localModelPreset,
              let cacheLimitGB = decision.localMfluxCacheLimitGB,
              cacheLimitGB > 0
        else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "MfluxLocalImageBackend requires a .localMflux MediaRouteDecision with valid cache limit.",
            )
        }

        // Validate reference image path strictly BEFORE spawning so host paths (/etc/passwd, ../) can never pass
        // through.
        let validatedReferenceURL: URL? = if let rawRef = request.referenceImagePath, !rawRef.isEmpty {
            try Self.validateReferenceImagePath(rawRef, paths: paths, fileManager: fileManager)
        } else {
            nil
        }

        let outputDir = try ImageMagicValidator.preparedOutputDirectory(paths: paths, fileManager: fileManager)
        let outputName = "mflux-\(ImageMagicValidator.safeFileToken(from: request.requestID)).png"
        let validatedOutput = try PathGuard.validateContainedURL(
            outputDir.appendingPathComponent(outputName, isDirectory: false),
            within: outputDir,
            allowNonexistentLeaf: true,
        )

        let cleanPrompt = Self.sanitizePromptText(request.prompt)
        guard !cleanPrompt.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Image generation prompt must not be empty.",
            )
        }

        var arguments: [String] = [
            "-m", "mflux.cli.generate",
            "--model", preset.rawValue,
            "--low-ram",
            "--mlx-cache-limit-gb", "\(cacheLimitGB)",
            "--width", "\(decision.alignedWidth)",
            "--height", "\(decision.alignedHeight)",
            "--prompt=\(cleanPrompt)",
            "--output", validatedOutput.path,
        ]
        if let neg = request.negativePrompt {
            let cleanNeg = Self.sanitizePromptText(neg)
            if !cleanNeg.isEmpty {
                arguments.append("--negative-prompt=\(cleanNeg)")
            }
        }
        if let refURL = validatedReferenceURL, !decision.shouldDegradeReferenceImageToTextOnly {
            arguments.append("--image-path=\(refURL.path)")
        }

        let extraEnv: [String: String] = [
            "HF_HUB_OFFLINE": "1",
            "KITH_USE_TRUSTSTORE": "1",
            "KITH_TRUSTSTORE_INIT": "truststore.inject_into_ssl()",
        ]

        let outcome = try await runner(arguments, extraEnv)
        guard outcome.exitCode == 0, !outcome.wasTimedOut, !outcome.wasCancelled else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "mflux generation failed (exit=\(outcome.exitCode), timeout=\(outcome.wasTimedOut), cancelled=\(outcome.wasCancelled)).",
            )
        }

        guard fileManager.fileExists(atPath: validatedOutput.path) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "mflux exited 0 without writing the expected output image.",
            )
        }
        let attrs = try fileManager.attributesOfItem(atPath: validatedOutput.path)
        let rawSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard rawSize > 0, rawSize <= Int64(ImageMagicValidator.maxImageBytes) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "mflux output file size (\(rawSize) bytes) is outside valid 1...20MB range.",
            )
        }

        let imageData = try Data(contentsOf: validatedOutput)
        let mimeType = try ImageMagicValidator.validateImageData(imageData)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: validatedOutput.path)

        return ImageGenerationOutput(
            imageURL: validatedOutput,
            mimeType: mimeType,
            byteCount: Int64(imageData.count),
            track: .localMflux,
            appliedArguments: arguments,
            wasReferenceImageDegraded: decision.shouldDegradeReferenceImageToTextOnly,
            blindVisionHallucinationGuardNote: decision.blindVisionHallucinationGuardNote,
        )
    }

    private static func validateReferenceImagePath(
        _ rawPath: String,
        paths: KithPaths,
        fileManager: FileManager,
    ) throws -> URL {
        guard !rawPath.hasPrefix("-"), !rawPath.contains("..") else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Reference image path contains forbidden prefix or traversal token.",
            )
        }
        let candidateURL: URL = if rawPath.hasPrefix("/") {
            URL(fileURLWithPath: rawPath)
        } else {
            paths.rootURL.appendingPathComponent(rawPath, isDirectory: false)
        }
        let allowedRoots = [paths.cacheDir, paths.dataDir, paths.tmpDir]
        for root in allowedRoots where fileManager.fileExists(atPath: root.path) {
            do {
                let validated = try PathGuard.validateContainedURL(
                    candidateURL,
                    within: root,
                    allowNonexistentLeaf: false,
                )
                var st = stat()
                guard Darwin.lstat(validated.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                    throw KithDomainError(
                        code: .securityPathTraversal,
                        userFacingSummaryKey: "error.security.path_traversal",
                        diagnosticDetail: "Reference image must be a regular file inside KithPaths.",
                    )
                }
                return validated
            } catch let error as KithDomainError {
                _ = error.diagnosticDetail
            }
        }
        throw KithDomainError(
            code: .securityPathTraversal,
            userFacingSummaryKey: "error.security.path_traversal",
            diagnosticDetail: "Reference image path escapes allowed KithPaths roots.",
        )
    }

    private static func sanitizePromptText(_ raw: String) -> String {
        var cleaned = ""
        cleaned.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || v == 0x0D {
                cleaned.append(" ")
            } else if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
                continue
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Raw image payload returned by a `ColabSessionDriver` prior to validation and local `0600` persistence.
public struct ColabGenerationPayload: Sendable, Equatable {
    public let imageData: Data
    public let appliedArguments: [String]

    public init(imageData: Data, appliedArguments: [String] = []) {
        self.imageData = imageData
        self.appliedArguments = appliedArguments
    }
}

/// Injectable remote Google Colab VM session driver (`google-colab-cli 0.8.1`).
public protocol ColabSessionDriver: Sendable {
    func launchAndGenerate(
        sessionID: String,
        request: ImageGenerationRequest,
        decision: MediaRouteDecision,
    ) async throws -> ColabGenerationPayload

    func destroyVM(sessionID: String) async throws
}

/// Ephemeral `google-colab-cli 0.8.1` backend guaranteeing unconditional remote VM destruction
/// on normal completion, generation error, AND external Swift `Task` cancellation.
public struct GoogleColabImageBackend: Sendable {
    private let paths: KithPaths
    private let driver: any ColabSessionDriver

    public init(paths: KithPaths, driver: any ColabSessionDriver) {
        self.paths = paths
        self.driver = driver
    }

    public func generate(
        request: ImageGenerationRequest,
        decision: MediaRouteDecision,
        fileManager: FileManager = .default,
    ) async throws -> ImageGenerationOutput {
        guard decision.selectedTrack == .googleColab else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "GoogleColabImageBackend requires a .googleColab MediaRouteDecision.",
            )
        }
        try Task.checkCancellation()

        let sessionID = "colab-\(UUID().uuidString.lowercased())"
        let payload: ColabGenerationPayload
        do {
            payload = try await driver.launchAndGenerate(
                sessionID: sessionID,
                request: request,
                decision: decision,
            )
        } catch {
            await Self.forceDestroyVM(driver: driver, sessionID: sessionID)
            throw error
        }

        await Self.forceDestroyVM(driver: driver, sessionID: sessionID)

        let (savedURL, mimeType) = try ImageMagicValidator.writeValidatedImage(
            payload.imageData,
            requestID: request.requestID,
            paths: paths,
            fileManager: fileManager,
        )
        return ImageGenerationOutput(
            imageURL: savedURL,
            mimeType: mimeType,
            byteCount: Int64(payload.imageData.count),
            track: .googleColab,
            appliedArguments: payload.appliedArguments,
            wasReferenceImageDegraded: false,
            blindVisionHallucinationGuardNote: decision.blindVisionHallucinationGuardNote,
        )
    }

    private static func forceDestroyVM(driver: any ColabSessionDriver, sessionID: String) async {
        // Execute teardown in an uncancelled detached task so Task cancellation can never skip VM destruction.
        let teardown = Task.detached(priority: .userInitiated) {
            do {
                try await driver.destroyVM(sessionID: sessionID)
            } catch {
                _ = error.localizedDescription
            }
        }
        await teardown.value
    }
}
