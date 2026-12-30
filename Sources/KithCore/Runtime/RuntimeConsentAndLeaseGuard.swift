// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts

/// Origin surface attempting to invoke an on-demand multimodal capability.
public enum MultimodalTriggerOrigin: String, Sendable, Equatable, Codable {
    case desktopUI = "desktop_ui"
    case imGateway = "im_gateway"
    case automation
}

/// Deterministic decision returned by `MultimodalConsentLedger.evaluateDownloadGate`.
public enum MultimodalDownloadGateDecision: Sendable, Equatable {
    case allowed
    case requiresDesktopConsent(spec: UVSubVenvSpec)
    case blockedSilentIMDownload(spec: UVSubVenvSpec, desktopGuideKey: String)
}

/// Receipt returned after safely deleting an isolated `uv` sub-venv and advancing `scanEpoch`.
public struct UVSubVenvCleanupReceipt: Sendable, Equatable {
    public let kind: UVSubVenvKind
    public let freedBytes: Int64
    public let newScanEpoch: UInt64

    public init(kind: UVSubVenvKind, freedBytes: Int64, newScanEpoch: UInt64) {
        self.kind = kind
        self.freedBytes = max(0, freedBytes)
        self.newScanEpoch = newScanEpoch
    }
}

/// Persisted `0600` ledger recording explicit desktop user consent for on-demand heavy downloads
/// and non-commercial upstream licenses (e.g., `S-Lab License 1.0`), enforcing zero silent IM downloads.
public actor MultimodalConsentLedger {
    public static let fileName = "multimodal_consent.json"
    public static let imRedirectGuideKey = "multimodal.consent.im_redirect_hint"
    private static let currentSchemaVersion = 1

    private struct PersistedPayload: Sendable, Codable {
        let schemaVersion: Int
        let records: [String: MultimodalConsentRecord]
    }

    private let ledgerFileURL: URL
    private var consents: [UVSubVenvKind: MultimodalConsentRecord]

    public init(paths: KithPaths, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: paths.stateDir, withIntermediateDirectories: true)
        let candidate = paths.stateDir.appendingPathComponent(Self.fileName, isDirectory: false)
        let validated = try PathGuard.validateContainedURL(
            candidate,
            within: paths.stateDir,
            allowNonexistentLeaf: true,
        )
        ledgerFileURL = validated
        consents = try Self.loadConsents(from: validated, fileManager: fileManager)
    }

    /// Persists explicit desktop consent for `kind` using the current catalog license baseline (`0600` atomic write).
    @discardableResult
    public func recordConsent(for kind: UVSubVenvKind, acceptedAt: Date = Date()) throws -> MultimodalConsentRecord {
        let spec = UVSubVenvSpec.catalogSpec(for: kind)
        let record = MultimodalConsentRecord(
            kind: kind,
            licenseName: spec.licenseName,
            licenseURL: spec.licenseURL,
            acceptedAt: acceptedAt,
            estimatedDownloadBytes: spec.estimatedDownloadBytes,
        )
        var next = consents
        next[kind] = record
        try Self.saveConsents(next, to: ledgerFileURL)
        consents = next
        return record
    }

    /// Revokes previously stored consent for `kind` and persists atomically (`0600`).
    public func revokeConsent(for kind: UVSubVenvKind) throws {
        var next = consents
        next.removeValue(forKey: kind)
        try Self.saveConsents(next, to: ledgerFileURL)
        consents = next
    }

    public func consentRecord(for kind: UVSubVenvKind) -> MultimodalConsentRecord? {
        consents[kind]
    }

    public func allConsents() -> [UVSubVenvKind: MultimodalConsentRecord] {
        consents
    }

    /// Evaluates whether a capability may download/run:
    /// - Non-desktop origins (`.imGateway`, `.automation`) are NEVER allowed to silently download or bypass consent.
    /// - Desktop origin requires explicit consent before first install and whenever a non-commercial license is
    /// unsigned
    ///   or changed upstream.
    public func evaluateDownloadGate(
        for kind: UVSubVenvKind,
        origin: MultimodalTriggerOrigin,
        isInstalled: Bool,
    ) -> MultimodalDownloadGateDecision {
        let spec = UVSubVenvSpec.catalogSpec(for: kind)
        let hasValidConsent = consents[kind].map { $0.licenseName == spec.licenseName } ?? false

        if origin != .desktopUI {
            if !isInstalled || (spec.requiresNonCommercialConsent && !hasValidConsent) {
                return .blockedSilentIMDownload(spec: spec, desktopGuideKey: Self.imRedirectGuideKey)
            }
            return .allowed
        }

        if (!isInstalled && !hasValidConsent) || (spec.requiresNonCommercialConsent && !hasValidConsent) {
            return .requiresDesktopConsent(spec: spec)
        }
        return .allowed
    }

    // MARK: - Persistence Helpers

    private static func loadConsents(
        from fileURL: URL,
        fileManager: FileManager,
    ) throws -> [UVSubVenvKind: MultimodalConsentRecord] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return [:]
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to read multimodal consent ledger: \(error.localizedDescription)",
            )
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload: PersistedPayload
        do {
            payload = try decoder.decode(PersistedPayload.self, from: data)
        } catch {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Corrupted multimodal consent ledger JSON: \(error.localizedDescription)",
            )
        }

        guard payload.schemaVersion == currentSchemaVersion else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Unsupported multimodal consent ledger schemaVersion \(payload.schemaVersion).",
            )
        }

        var mapped: [UVSubVenvKind: MultimodalConsentRecord] = [:]
        for (rawKey, record) in payload.records {
            guard let kind = UVSubVenvKind(rawValue: rawKey), record.kind == kind else {
                throw KithDomainError(
                    code: .storagePersistenceFailure,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Invalid key/record mismatch '\(rawKey)' in multimodal consent ledger.",
                )
            }
            mapped[kind] = record
        }
        return mapped
    }

    private static func saveConsents(_ records: [UVSubVenvKind: MultimodalConsentRecord], to fileURL: URL) throws {
        var keyed: [String: MultimodalConsentRecord] = [:]
        for (kind, record) in records {
            keyed[kind.rawValue] = record
        }
        let payload = PersistedPayload(schemaVersion: currentSchemaVersion, records: keyed)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let data: Data
        do {
            data = try encoder.encode(payload)
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o600)],
                ofItemAtPath: fileURL.path,
            )
        } catch {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to persist multimodal consent ledger: \(error.localizedDescription)",
            )
        }
    }
}

/// APFS-safe sub-venv cleanup guard enforcing busy locks, `PathGuard` containment,
/// `pyvenv.cfg` regular-file verification, and monotonic `scanEpoch` anti-stale-overwrite protection.
public actor UVSubVenvCleanupGuard {
    private let paths: KithPaths
    private let runtimeManager: UVRuntimeManager
    private var currentScanEpoch: UInt64 = 0
    private var latestSnapshots: [UVSubVenvKind: UVSubVenvSnapshot] = [:]
    private var cleaningKinds: Set<UVSubVenvKind> = []

    public init(paths: KithPaths, runtimeManager: UVRuntimeManager) {
        self.paths = paths
        self.runtimeManager = runtimeManager
    }

    public func scanEpoch() -> UInt64 {
        currentScanEpoch
    }

    /// Allocates a new monotonically increasing `scanEpoch` for an upcoming background disk inspection.
    public func nextScanEpoch() -> UInt64 {
        currentScanEpoch += 1
        return currentScanEpoch
    }

    public func snapshot(for kind: UVSubVenvKind) -> UVSubVenvSnapshot? {
        latestSnapshots[kind]
    }

    public func allSnapshots() -> [UVSubVenvKind: UVSubVenvSnapshot] {
        latestSnapshots
    }

    /// Commits a batch of scan snapshots only if every entry has `scanEpoch >= currentScanEpoch`,
    /// rejecting stale background scans that raced with a newer cleanup deletion.
    @discardableResult
    public func commitScanSnapshots(_ snapshots: [UVSubVenvSnapshot]) -> Bool {
        guard !snapshots.isEmpty else { return true }
        if snapshots.contains(where: { $0.scanEpoch < currentScanEpoch }) {
            return false
        }
        for snap in snapshots {
            if snap.scanEpoch > currentScanEpoch {
                currentScanEpoch = snap.scanEpoch
            }
            latestSnapshots[snap.kind] = snap
        }
        return true
    }

    /// Safely removes a single isolated sub-venv after verifying:
    /// 1. Neither cleanup nor `UVRuntimeManager` is busy with `kind`;
    /// 2. APFS-aware `PathGuard` containment & safe-deletion rules pass;
    /// 3. `<venvDir>/pyvenv.cfg` exists as a genuine regular file (not a symlink or directory).
    public func safeDeleteSubVenv(kind: UVSubVenvKind) async throws -> UVSubVenvCleanupReceipt {
        guard !cleaningKinds.contains(kind) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Cleanup is already in progress for '\(kind.directoryName)'.",
                isRetryable: true,
            )
        }
        cleaningKinds.insert(kind)
        defer { cleaningKinds.remove(kind) }

        if await runtimeManager.isBusy(kind: kind) {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Cannot delete '\(kind.directoryName)' while it is busy provisioning or executing.",
                isRetryable: true,
            )
        }

        let fileManager = FileManager.default
        let rawVenvDir = paths.subVenvDirectory(for: kind)
        let validatedDir = try PathGuard.validateContainedURL(
            rawVenvDir,
            within: paths.uvVenvsDir,
            allowNonexistentLeaf: false,
        )
        _ = try PathGuard.assertSafeForDeletion(validatedDir, within: paths.uvVenvsDir, fileManager: fileManager)

        var dirStat = stat()
        guard Darwin.lstat(validatedDir.path, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Target sub-venv '\(kind.directoryName)' is not a real directory.",
            )
        }

        let cfgURL = validatedDir.appendingPathComponent("pyvenv.cfg", isDirectory: false)
        var cfgStat = stat()
        guard Darwin.lstat(cfgURL.path, &cfgStat) == 0, (cfgStat.st_mode & S_IFMT) == S_IFREG else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Refusing to delete '\(kind.directoryName)': missing regular pyvenv.cfg verification file.",
                isRetryable: false,
            )
        }

        let freedBytes = UVRuntimeManager.directoryByteSize(
            at: validatedDir,
            fileManager: fileManager,
            includeHidden: true,
        )
        try fileManager.removeItem(at: validatedDir)

        currentScanEpoch += 1
        let updatedEpoch = currentScanEpoch
        let pythonPath = validatedDir.appendingPathComponent("bin/python", isDirectory: false).path
        latestSnapshots[kind] = UVSubVenvSnapshot(
            kind: kind,
            status: .notInstalled,
            venvPath: validatedDir.path,
            pythonExecutablePath: pythonPath,
            diskUsageBytes: 0,
            scanEpoch: updatedEpoch,
        )
        return UVSubVenvCleanupReceipt(kind: kind, freedBytes: freedBytes, newScanEpoch: updatedEpoch)
    }
}
