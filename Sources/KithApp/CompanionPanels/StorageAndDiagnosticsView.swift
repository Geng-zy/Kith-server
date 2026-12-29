// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import SwiftUI

/// Thin Liquid Glass Unified Storage, External SSD, Resource Monitor & Credential Recovery View (100% `L10n`).
public struct StorageAndDiagnosticsView: View {
    private let viewModel: StorageAndDiagnosticsViewModel
    private let palette: ResolvedThemePalette

    public init(viewModel: StorageAndDiagnosticsViewModel, palette: ResolvedThemePalette) {
        self.viewModel = viewModel
        self.palette = palette
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if viewModel.isExternalVolumeOfflineReadOnly {
                    externalSSDOfflineBanner
                }
                if viewModel.credentialIssue.hasIssue {
                    credentialRecoveryCard
                }
                memoryTierCard
                managedStorageCard
                backupAndOffPeakCard
                resourceMonitorCard
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(palette.accent.swiftUIColor)
    }

    private var externalSSDOfflineBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .foregroundStyle(Color.orange)
            Text(L10n.text(.storageExternalSSDOfflineBanner))
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.primaryText.swiftUIColor)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .kithGlassSurface(palette: palette, role: .floatingCapsule, cornerRadius: 14)
    }

    private var credentialRecoveryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text(.storageCredentialsTitle))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)
            Text(L10n.text(.storageCredentialsIssueDetected))
                .font(.caption)
                .foregroundStyle(palette.secondaryText.swiftUIColor)
            Button {
                Task { _ = await viewModel.resetBrokenCredentials() }
            } label: {
                Text(L10n.text(.storageCredentialsResetAction)).font(.caption)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }

    private var memoryTierCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text(.storageMemoryTierTitle))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)
            Picker(
                selection: Binding(
                    get: { viewModel.effectiveTier },
                    set: { viewModel.setManualMemoryTierOverride($0) },
                ),
            ) {
                Text(L10n.text(.memoryTierCompact)).tag(HardwareMemoryTier.compact16GB)
                Text(L10n.text(.memoryTierBalanced)).tag(HardwareMemoryTier.balanced24To36GB)
                Text(L10n.text(.memoryTierAbundant)).tag(HardwareMemoryTier.abundant48GBPlus)
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)

            if viewModel.isOverridingAboveHardware {
                Text(L10n.text(.storageMemoryTierAboveHardwareWarning))
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }

    private var managedStorageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text(.storageAssetsTitle))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)
            ForEach(viewModel.storageItems) { item in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.callout)
                            .foregroundStyle(palette.primaryText.swiftUIColor)
                        Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryText.swiftUIColor)
                    }
                    Spacer()
                    if item.isBusyInUse {
                        Text(L10n.text(.storageAssetsInUse))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.accent.swiftUIColor)
                    } else {
                        Button(role: .destructive) {
                            Task { _ = await viewModel.deleteStorageItem(id: item.id) }
                        } label: {
                            Text(L10n.text(.storageAssetsDelete)).font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }

    private var backupAndOffPeakCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(.storageBackupTitle))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)
            Toggle(
                isOn: Binding(get: { viewModel.offPeakEnabled }, set: { viewModel.offPeakEnabled = $0 }),
            ) {
                Text(L10n.text(.storageOffPeakToggle))
                    .font(.callout)
                    .foregroundStyle(palette.primaryText.swiftUIColor)
            }
            HStack(spacing: 8) {
                Button {
                    Task { await viewModel.exportEncryptedArchive() }
                } label: {
                    Text(L10n.text(.storageBackupExportArchive)).font(.caption)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    Task { await viewModel.exportSanitizedDiagnostics() }
                } label: {
                    Text(L10n.text(.storageDiagnosticsExport)).font(.caption)
                }
                .buttonStyle(.bordered)
            }
            ForEach(viewModel.rollingSnapshots) { snap in
                HStack(spacing: 8) {
                    Text(snap.triggerReason)
                        .font(.caption)
                        .foregroundStyle(palette.primaryText.swiftUIColor)
                    Spacer()
                    Button {
                        Task { await viewModel.restoreRollingSnapshot(id: snap.id) }
                    } label: {
                        Text(L10n.text(.storageBackupRestoreSnapshot)).font(.caption2)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }

    private var resourceMonitorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.text(.storageResourcesTitle))
                    .font(.headline)
                    .foregroundStyle(palette.primaryText.swiftUIColor)
                Spacer()
                Button {
                    Task { await viewModel.reclaimModels() }
                } label: {
                    Text(L10n.text(.storageResourcesReclaimModels)).font(.caption)
                }
                .buttonStyle(.bordered)
            }
            ForEach(viewModel.workers) { worker in
                HStack(spacing: 8) {
                    Text(worker.plainNameKey)
                        .font(.callout)
                        .foregroundStyle(palette.primaryText.swiftUIColor)
                    Spacer()
                    let mbText = "\(worker.memoryMB) MB"
                    Text(mbText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }
}
