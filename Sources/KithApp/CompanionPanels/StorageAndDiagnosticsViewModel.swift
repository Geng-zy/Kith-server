// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import Observation

/// Headless-testable ViewModel for the Unified Model & External SSD Storage Center,
/// 3-tier memory override warning, plain-language resource monitor, and `.broken-*` credential recovery.
@Observable
@MainActor
public final class StorageAndDiagnosticsViewModel {
    public let detectedTier: HardwareMemoryTier
    public private(set) var manualOverride: HardwareMemoryTier?
    public private(set) var pressureLevel: String
    public private(set) var volumeStatus: ExternalVolumeStatus
    public private(set) var storageItems: [ManagedStorageItem]
    public private(set) var workers: [ResourceWorkerItem]
    public var offPeakEnabled: Bool
    public private(set) var rollingSnapshots: [RollingSnapshotSummary]
    public private(set) var credentialIssue: CredentialDiagnosticIssue
    public private(set) var lastResetReceipt: CredentialResetReceipt?
    public private(set) var lastNoticeKey: L10nKey?
    public private(set) var lastErrorMessage: String?

    private let onDeleteStorageItem: @Sendable (String) async throws -> Void
    private let onApplyHotConfig: @Sendable (RuntimeConfigPatch) async throws -> RuntimeConfigAppliedSnapshot
    private let onReclaimModels: @Sendable () async throws -> Void
    private let onResetCredentials: @Sendable () async throws -> CredentialResetReceipt
    private let onRestoreRollingSnapshot: @Sendable (String) async throws -> Void
    private let onExportEncryptedArchive: @Sendable () async throws -> Void
    private let onExportSanitizedDiagnostics: @Sendable () async throws -> Void

    public init(
        detectedTier: HardwareMemoryTier,
        manualOverride: HardwareMemoryTier? = nil,
        pressureLevel: String = "normal",
        volumeStatus: ExternalVolumeStatus = .internalStorage,
        storageItems: [ManagedStorageItem] = [],
        workers: [ResourceWorkerItem] = [],
        offPeakEnabled: Bool = true,
        rollingSnapshots: [RollingSnapshotSummary] = [],
        credentialIssue: CredentialDiagnosticIssue = .none,
        onDeleteStorageItem: @escaping @Sendable (String) async throws -> Void = { _ in },
        onApplyHotConfig: (@Sendable (RuntimeConfigPatch) async throws -> RuntimeConfigAppliedSnapshot)? = nil,
        onReclaimModels: @escaping @Sendable () async throws -> Void = {},
        onResetCredentials: (@Sendable () async throws -> CredentialResetReceipt)? = nil,
        onRestoreRollingSnapshot: @escaping @Sendable (String) async throws -> Void = { _ in },
        onExportEncryptedArchive: @escaping @Sendable () async throws -> Void = {},
        onExportSanitizedDiagnostics: @escaping @Sendable () async throws -> Void = {},
    ) {
        self.detectedTier = detectedTier
        self.manualOverride = manualOverride
        self.pressureLevel = pressureLevel
        self.volumeStatus = volumeStatus
        self.storageItems = storageItems
        self.workers = workers
        self.offPeakEnabled = offPeakEnabled
        self.rollingSnapshots = rollingSnapshots
        self.credentialIssue = credentialIssue
        self.onDeleteStorageItem = onDeleteStorageItem
        self.onApplyHotConfig = onApplyHotConfig ?? Self.defaultHotConfigApplier
        self.onReclaimModels = onReclaimModels
        self.onResetCredentials = onResetCredentials ?? Self.defaultCredentialResetter
        self.onRestoreRollingSnapshot = onRestoreRollingSnapshot
        self.onExportEncryptedArchive = onExportEncryptedArchive
        self.onExportSanitizedDiagnostics = onExportSanitizedDiagnostics
    }

    public var effectiveTier: HardwareMemoryTier {
        manualOverride ?? detectedTier
    }

    /// True when the user overrides memory tier above the detected physical RAM tier.
    public var isOverridingAboveHardware: Bool {
        Self.tierRank(effectiveTier) > Self.tierRank(detectedTier)
    }

    public var isExternalVolumeOfflineReadOnly: Bool {
        if case .offlineReadOnly = volumeStatus { return true }
        return false
    }

    /// Hard-disables new downloads when the external SSD is disconnected to prevent accidental overwrite.
    public var canStartDownloads: Bool {
        !isExternalVolumeOfflineReadOnly
    }

    public func setManualMemoryTierOverride(_ tier: HardwareMemoryTier?) {
        manualOverride = tier
    }

    /// Refuses deletion of busy/in-use assets cleanly without touching disk.
    @discardableResult
    public func deleteStorageItem(id: String) async -> Bool {
        guard let item = storageItems.first(where: { $0.id == id }) else { return false }
        if item.isBusyInUse {
            lastNoticeKey = .storageBusyCannotDelete
            return false
        }
        lastErrorMessage = nil
        do {
            try await onDeleteStorageItem(id)
            storageItems.removeAll(where: { $0.id == id })
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    /// Validates three-state credentials and applies a zero-restart hot configuration patch.
    @discardableResult
    public func applyHotSettingsPatch(
        expectedRevision: UInt64,
        quietHoursEnabled: Bool? = nil,
        providerPatch: ProviderCredentialPatch? = nil,
        memoryTierOverride: HardwareMemoryTier? = nil,
    ) async throws -> RuntimeConfigAppliedSnapshot {
        let patch = RuntimeConfigPatch(
            expectedRevision: expectedRevision,
            quietHoursEnabled: quietHoursEnabled,
            providerCredentialPatch: providerPatch,
            memoryTierOverride: memoryTierOverride,
        )
        try patch.validate()
        let snapshot = try await onApplyHotConfig(patch)
        if let memoryTierOverride {
            manualOverride = memoryTierOverride
        }
        return snapshot
    }

    public func reclaimModels() async {
        lastErrorMessage = nil
        do {
            try await onReclaimModels()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Archives the corrupted container as `.broken-<ts>` and resets credentials safely.
    @discardableResult
    public func resetBrokenCredentials() async -> CredentialResetReceipt? {
        lastErrorMessage = nil
        do {
            let receipt = try await onResetCredentials()
            lastResetReceipt = receipt
            if receipt.resetSucceeded {
                credentialIssue = .none
                lastNoticeKey = .storageCredentialsResetDone
            }
            return receipt
        } catch {
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    public func restoreRollingSnapshot(id: String) async {
        lastErrorMessage = nil
        do { try await onRestoreRollingSnapshot(id) } catch { lastErrorMessage = error.localizedDescription }
    }

    public func exportEncryptedArchive() async {
        lastErrorMessage = nil
        do { try await onExportEncryptedArchive() } catch { lastErrorMessage = error.localizedDescription }
    }

    public func exportSanitizedDiagnostics() async {
        lastErrorMessage = nil
        do { try await onExportSanitizedDiagnostics() } catch { lastErrorMessage = error.localizedDescription }
    }

    private static func tierRank(_ tier: HardwareMemoryTier) -> Int {
        switch tier {
        case .compact16GB: 0
        case .balanced24To36GB: 1
        case .abundant48GBPlus: 2
        }
    }

    private nonisolated static func defaultHotConfigApplier(
        patch: RuntimeConfigPatch,
    ) async throws -> RuntimeConfigAppliedSnapshot {
        RuntimeConfigAppliedSnapshot(
            revision: patch.expectedRevision + 1,
            appliedAt: Date(),
            requiredRestart: false,
            changedFields: patch.changedFieldNames,
        )
    }

    private nonisolated static func defaultCredentialResetter() async throws -> CredentialResetReceipt {
        CredentialResetReceipt(
            archivedBrokenPath: "secrets.enc.broken-\(Int(Date().timeIntervalSince1970))",
            resetSucceeded: true,
        )
    }
}
