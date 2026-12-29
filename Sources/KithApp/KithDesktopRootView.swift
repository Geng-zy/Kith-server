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
    }

    private func sidebarView(palette: ResolvedThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text(.appName))
                .font(.title3.weight(.bold))
                .foregroundStyle(palette.primaryText.swiftUIColor)

            ForEach(DesktopNavigationSection.allCases) { section in
                Button {
                    controller.selectedSection = section
                } label: {
                    HStack {
                        Text(L10n.text(section.titleKey))
                            .font(.callout.weight(controller.selectedSection == section ? .semibold : .regular))
                            .foregroundStyle(palette.primaryText.swiftUIColor)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider()

            ForEach(controller.sidebarViewModel.characters) { character in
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
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(character.displayName)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(palette.primaryText.swiftUIColor)
                                if character.hasUnreadGrowthDot {
                                    Circle().fill(palette.accent.swiftUIColor).frame(width: 6, height: 6)
                                }
                            }
                            HStack(spacing: 4) {
                                ForEach(character.configuredChannels, id: \.self) { badge in
                                    Text(badge.rawValue)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 6)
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
