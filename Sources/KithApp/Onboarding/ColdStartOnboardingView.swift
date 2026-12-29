// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import SwiftUI

/// Thin Liquid Glass 60-second 2-step cold-start onboarding sheet (100% `L10n`, zero hardcoded strings).
public struct ColdStartOnboardingView: View {
    private let viewModel: ColdStartOnboardingViewModel
    private let palette: ResolvedThemePalette

    public init(viewModel: ColdStartOnboardingViewModel, palette: ResolvedThemePalette) {
        self.viewModel = viewModel
        self.palette = palette
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow
                restoreBackupBanner

                if let errorKey = viewModel.lastErrorKey {
                    Text(L10n.text(errorKey))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.red)
                }

                switch viewModel.stage {
                case .step1QuickChat, .restoringBackup:
                    step1Card
                case .step2OptionalSetup, .completed:
                    step2Card
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 460, minHeight: 380)
        .tint(palette.accent.swiftUIColor)
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(palette.accent.swiftUIColor.opacity(palette.isDark ? 0.28 : 0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: "sparkles")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.accent.swiftUIColor)
            }
            Text(L10n.text(.onboardingTitle))
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.primaryText.swiftUIColor)
            Spacer()
            let badgeKey: L10nKey = (viewModel.stage == .step2OptionalSetup || viewModel.stage == .completed)
                ? .onboardingStepBadge2
                : .onboardingStepBadge1
            Text(L10n.text(badgeKey))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.accent.swiftUIColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    palette.accent.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.12),
                    in: Capsule(),
                )
        }
    }

    private var restoreBackupBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.rotation")
                .foregroundStyle(palette.accent.swiftUIColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text(.onboardingRestoreTitle))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.primaryText.swiftUIColor)
                Text(L10n.text(.onboardingRestoreSubtitle))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
            }
            Spacer()
            Button {
                Task { _ = await viewModel.startRestoreFromBackup() }
            } label: {
                Text(L10n.text(.onboardingRestoreAction)).font(.caption)
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .kithGlassSurface(palette: palette, role: .floatingCapsule, cornerRadius: 14)
    }

    private var step1Card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(.onboardingStep1Title))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)

            Picker(
                selection: Binding(
                    get: { viewModel.selectedProvider },
                    set: { viewModel.selectedProvider = $0 },
                ),
            ) {
                ForEach(OnboardingModelProvider.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            } label: {
                Text(L10n.text(.onboardingStep1Provider))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
            }
            .pickerStyle(.segmented)

            SecureField(
                L10n.text(.onboardingStep1APIKeyPlaceholder),
                text: Binding(get: { viewModel.apiKeyInput }, set: { viewModel.apiKeyInput = $0 }),
            )
            .textFieldStyle(.roundedBorder)

            TextField(
                L10n.text(.onboardingStep1EndpointPlaceholder),
                text: Binding(get: { viewModel.customEndpointInput }, set: { viewModel.customEndpointInput = $0 }),
            )
            .textFieldStyle(.roundedBorder)

            Button {
                Task { _ = await viewModel.completeStep1AndUnlockChat() }
            } label: {
                Text(L10n.text(.onboardingStep1UnlockAction))
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }

    private var step2Card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(.onboardingStep2Title))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)

            if viewModel.hasExistingIMConnection {
                Text(L10n.text(.onboardingStep2ExistingIMReady))
                    .font(.caption)
                    .foregroundStyle(palette.accent.swiftUIColor)
            }

            HStack(spacing: 8) {
                TextField(
                    L10n.text(.onboardingStep2BotIDPlaceholder),
                    text: Binding(get: { viewModel.botAccountIDInput }, set: { viewModel.botAccountIDInput = $0 }),
                )
                .textFieldStyle(.roundedBorder)
                TextField(
                    L10n.text(.onboardingStep2OwnerIDPlaceholder),
                    text: Binding(get: { viewModel.ownerAccountIDInput }, set: { viewModel.ownerAccountIDInput = $0 }),
                )
                .textFieldStyle(.roundedBorder)
                Button {
                    Task { _ = await viewModel.bindIMInStep2() }
                } label: {
                    Text(L10n.text(.onboardingStep2BindIMAction)).font(.caption)
                }
                .buttonStyle(.bordered)
            }

            Picker(
                selection: Binding(
                    get: { viewModel.selectedMirrorPreset },
                    set: { viewModel.selectedMirrorPreset = $0 },
                ),
            ) {
                ForEach(OnboardingMirrorPreset.allCases) { preset in
                    Text(L10n.text(preset.titleKey)).tag(preset)
                }
            } label: {
                Text(L10n.text(.onboardingStep2MirrorLabel))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
            }
            .pickerStyle(.segmented)

            Text(L10n.text(.onboardingStep2TCCTitle))
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText.swiftUIColor)

            ForEach(OnboardingTCCPermission.allCases) { perm in
                HStack(spacing: 8) {
                    Text(L10n.text(perm == .microphone ? .onboardingStep2TCCMic : .onboardingStep2TCCScreen))
                        .font(.caption)
                        .foregroundStyle(palette.primaryText.swiftUIColor)
                    Spacer()
                    let status = viewModel.permissionStatuses[perm] ?? .notRequested
                    if status == .notRequested {
                        Button {
                            Task { _ = await viewModel.requestPermission(perm) }
                        } label: {
                            Text(L10n.text(.onboardingStep2TCCRequest)).font(.caption2)
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Text(L10n.text(status == .granted ? .onboardingStep2TCCGranted : .onboardingStep2TCCDenied))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.accent.swiftUIColor)
                    }
                }
            }

            HStack {
                Spacer()
                Button {
                    viewModel.skipStep2AndFinish()
                } label: {
                    Text(L10n.text(.onboardingStep2SkipFinish))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }
}
