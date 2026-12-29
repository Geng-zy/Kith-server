// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import KithContracts
import SwiftUI

/// Primary native Liquid Glass desktop workspace root view assembling all Phase 6 modules.
public struct KithDesktopRootView: View {
    private let controller: KithDesktopAppController

    @Environment(\.kithPreferMaterialSnapshotFallback) private var preferMaterialFallback

    public init(controller: KithDesktopAppController) {
        self.controller = controller
    }

    public var body: some View {
        let palette = controller.themeStore.resolvedPalette
        ZStack(alignment: .topTrailing) {
            KithAmbientMeshBackground(palette: palette)
                .ignoresSafeArea()

            if preferMaterialFallback {
                HStack(spacing: 0) {
                    sidebarView(palette: palette)
                        .frame(width: 240)
                        .frame(maxHeight: .infinity)
                    Divider()
                    detailView(palette: palette)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                NavigationSplitView {
                    sidebarView(palette: palette)
                } detail: {
                    detailView(palette: palette)
                }
            }

            if controller.isVoiceCallHUDVisible {
                VoiceCallHUDView(viewModel: controller.voiceHUDViewModel, palette: palette)
                    .padding(16)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { controller.isOnboardingSheetPresented },
                set: { controller.isOnboardingSheetPresented = $0 },
            ),
        ) {
            ColdStartOnboardingView(viewModel: controller.onboardingViewModel, palette: palette)
        }
        .sheet(
            isPresented: Binding(
                get: {
                    if case .awaitingUserConfirmation = controller.gracefulExitCoordinator.phase {
                        return true
                    }
                    return false
                },
                set: { presented in
                    if !presented {
                        Task { _ = await controller.gracefulExitCoordinator.confirm(.cancel) }
                    }
                },
            ),
        ) {
            if case let .awaitingUserConfirmation(intent, summary) = controller.gracefulExitCoordinator.phase {
                GracefulExitConfirmationView(
                    coordinator: controller.gracefulExitCoordinator,
                    intent: intent,
                    summary: summary,
                    palette: palette,
                )
            }
        }
        .environment(\.kithThemeStore, controller.themeStore)
        .environment(\.kithResolvedPalette, palette)
        .tint(palette.accent.swiftUIColor)
    }

    private func sidebarView(palette: ResolvedThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.accent.swiftUIColor)
                Text(L10n.text(.appName))
                    .font(.title3.weight(.bold))
                    .foregroundStyle(palette.primaryText.swiftUIColor)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)

            ForEach(DesktopNavigationSection.allCases) { section in
                let isSelected = controller.selectedSection == section
                Button {
                    controller.selectedSection = section
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: section.iconName)
                            .font(.callout)
                            .foregroundStyle(
                                isSelected
                                    ? palette.accent.swiftUIColor
                                    : palette.secondaryText.swiftUIColor,
                            )
                            .frame(width: 18)
                        Text(L10n.text(section.titleKey))
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(
                                isSelected
                                    ? palette.primaryText.swiftUIColor
                                    : palette.secondaryText.swiftUIColor,
                            )
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                    .background(
                        isSelected
                            ? palette.accent.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.12)
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider()
                .padding(.vertical, 4)

            ForEach(controller.sidebarViewModel.characters) { character in
                let isSelectedCharacter = controller.sidebarViewModel.selectedCharacterID == character.id
                Button {
                    controller.sidebarViewModel.selectCharacter(character.id) { _ in
                        controller.conversationViewModel.flushCurrentDraft()
                    }
                    Task {
                        await controller.conversationViewModel.switchContext(
                            characterID: character.id,
                            channelFilter: controller.sidebarViewModel.selectedChannelFilter,
                        )
                    }
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(palette.accent.swiftUIColor.opacity(palette.isDark ? 0.28 : 0.16))
                                .frame(width: 28, height: 28)
                            Circle()
                                .fill(palette.accent.swiftUIColor)
                                .frame(width: 9, height: 9)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(character.displayName)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(palette.primaryText.swiftUIColor)
                                if character.hasUnreadGrowthDot {
                                    Circle().fill(palette.accent.swiftUIColor).frame(width: 6, height: 6)
                                }
                            }
                            HStack(spacing: 5) {
                                ForEach(character.configuredChannels, id: \.self) { badge in
                                    Text(Self.channelDisplayName(badge))
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(palette.accent.swiftUIColor)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            palette.accent.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.11),
                                            in: Capsule(),
                                        )
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .background(
                        isSelectedCharacter
                            ? palette.accent.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.10)
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(14)
        .kithGlassSurface(
            palette: palette,
            role: .sidebar,
            cornerRadius: 0,
            isFullScreenOrSplit: controller.isFullScreenOrSplit,
        )
    }

    private static func channelDisplayName(_ badge: ChannelBadgeKind) -> String {
        switch badge {
        case .desktop: "Desktop"
        case .telegram: "Telegram"
        case .oneBot: "OneBot"
        }
    }

    @ViewBuilder
    private func detailView(palette: ResolvedThemePalette) -> some View {
        switch controller.selectedSection {
        case .workbench:
            VStack(spacing: 10) {
                ChatWorkbenchView(
                    conversation: controller.conversationViewModel,
                    palette: palette,
                    captureController: controller.screenCaptureController,
                    onTriggerManualCapture: {
                        Task { _ = await controller.screenCaptureController.captureOnce(trigger: .manualButton) }
                    },
                )
                BrainInspectorDrawerView(
                    snapshot: controller.latestBrainSnapshot,
                    palette: palette,
                    isInitiallyExpanded: controller.isBrainInspectorInitiallyExpanded,
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        case .memoryAndEvolution:
            MemoryEvolutionReviewView(viewModel: controller.memoryReviewViewModel, palette: palette)
        case .storageAndDiagnostics:
            StorageAndDiagnosticsView(viewModel: controller.storageViewModel, palette: palette)
        }
    }
}
