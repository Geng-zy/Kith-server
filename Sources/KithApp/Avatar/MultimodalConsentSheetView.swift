// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import SwiftUI

/// Pure `Sendable` state and gating logic for `MultimodalConsentSheetView`.
public struct MultimodalConsentSheetState: Sendable, Equatable {
    public let spec: UVSubVenvSpec
    public var hasAcceptedNonCommercialLicense: Bool

    public init(
        spec: UVSubVenvSpec,
        hasAcceptedNonCommercialLicense: Bool = false,
    ) {
        self.spec = spec
        self.hasAcceptedNonCommercialLicense = hasAcceptedNonCommercialLicense
    }

    /// Confirm button is enabled immediately for standard commercial-friendly licenses,
    /// and strictly locked until explicit checkbox acceptance for non-commercial licenses (e.g., S-Lab 1.0).
    public var canConfirmDownload: Bool {
        !spec.requiresNonCommercialConsent || hasAcceptedNonCommercialLicense
    }

    public var formattedEstimatedSize: String {
        ByteCountFormatter.string(fromByteCount: spec.estimatedDownloadBytes, countStyle: .file)
    }

    public static func displayNameKey(for kind: UVSubVenvKind) -> L10nKey {
        switch kind {
        case .mflux: .multimodalKindMflux
        case .audioSeparator: .multimodalKindAudioSeparator
        case .zeroShotSVC: .multimodalKindZeroShotSVC
        case .colab: .multimodalKindColab
        case .matAnyone2: .multimodalKindMatAnyone2
        }
    }
}

/// Desktop confirmation sheet displayed prior to on-demand `uv` sub-venv download
/// and mandatory non-commercial license consent (e.g., `MatAnyone 2` / `S-Lab License 1.0`).
public struct MultimodalConsentSheetView: View {
    public let palette: ResolvedThemePalette
    public let onConfirm: () -> Void
    public let onCancel: () -> Void

    @State private var sheetState: MultimodalConsentSheetState

    public init(
        spec: UVSubVenvSpec,
        palette: ResolvedThemePalette,
        initiallyAcceptedNonCommercial: Bool = false,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void,
    ) {
        self.palette = palette
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _sheetState = State(
            initialValue: MultimodalConsentSheetState(
                spec: spec,
                hasAcceptedNonCommercialLicense: initiallyAcceptedNonCommercial,
            ),
        )
    }

    public var currentState: MultimodalConsentSheetState {
        sheetState
    }

    public var body: some View {
        let spec = sheetState.spec
        VStack(alignment: .leading, spacing: 16) {
            headerSection(spec: spec)
            metadataCard(spec: spec)

            if spec.requiresNonCommercialConsent {
                nonCommercialConsentCard(spec: spec)
            }

            HStack(spacing: 12) {
                Button(action: onCancel) {
                    Text(L10n.text(.commonCancel))
                        .frame(minWidth: 88)
                }
                .buttonStyle(.bordered)

                Spacer(minLength: 0)

                Button(action: onConfirm) {
                    Text(L10n.text(.multimodalConsentConfirmDownload))
                        .fontWeight(.semibold)
                        .frame(minWidth: 140)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent.swiftUIColor)
                .disabled(!sheetState.canConfirmDownload)
            }
        }
        .padding(22)
        .frame(minWidth: 440, maxWidth: 520)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 18)
        .tint(palette.accent.swiftUIColor)
    }

    private func headerSection(spec: UVSubVenvSpec) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(.multimodalConsentTitle))
                .font(.title3.weight(.semibold))
                .foregroundStyle(palette.primaryText.swiftUIColor)

            Text(L10n.text(MultimodalConsentSheetState.displayNameKey(for: spec.kind)))
                .font(.headline)
                .foregroundStyle(palette.accent.swiftUIColor)

            Text(L10n.text(.multimodalConsentSubtitle))
                .font(.callout)
                .foregroundStyle(palette.secondaryText.swiftUIColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metadataCard(spec: UVSubVenvSpec) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            infoRow(
                labelKey: .multimodalConsentPythonVersion,
                value: "\(spec.pythonVersion) (\(spec.directoryName))",
            )
            infoRow(
                labelKey: .multimodalConsentDownloadSize,
                value: sheetState.formattedEstimatedSize,
            )
            infoRow(
                labelKey: .multimodalConsentLicenseLabel,
                value: spec.licenseName,
            )

            if let licenseURL = URL(string: spec.licenseURL) {
                Link(destination: licenseURL) {
                    Text(L10n.text(.multimodalConsentViewLicense))
                        .font(.caption.weight(.medium))
                }
            }

            Divider()

            Text(L10n.text(.multimodalConsentSharedCacheNote))
                .font(.caption)
                .foregroundStyle(palette.secondaryText.swiftUIColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(
            palette.surfaceBackground.swiftUIColor.opacity(palette.isDark ? 0.45 : 0.65),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous),
        )
    }

    private func infoRow(labelKey: L10nKey, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(L10n.text(labelKey))
                .font(.callout)
                .foregroundStyle(palette.secondaryText.swiftUIColor)
            Spacer(minLength: 12)
            Text(verbatim: value)
                .font(.callout.monospacedDigit().weight(.medium))
                .foregroundStyle(palette.primaryText.swiftUIColor)
        }
    }

    private func nonCommercialConsentCard(spec: UVSubVenvSpec) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.orange)
                Text(L10n.text(.multimodalConsentNonCommercialTitle))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText.swiftUIColor)
                Spacer(minLength: 0)
                Text(verbatim: spec.licenseName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.orange)
            }

            Text(L10n.text(.multimodalConsentNonCommercialBody))
                .font(.caption)
                .foregroundStyle(palette.secondaryText.swiftUIColor)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $sheetState.hasAcceptedNonCommercialLicense) {
                Text(L10n.text(.multimodalConsentNonCommercialCheckbox))
                    .font(.callout)
                    .foregroundStyle(palette.primaryText.swiftUIColor)
            }
            .toggleStyle(.checkbox)
        }
        .padding(14)
        .background(
            Color.orange.opacity(palette.isDark ? 0.16 : 0.10),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous),
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1),
        )
    }
}
