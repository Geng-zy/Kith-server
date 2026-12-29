// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import SwiftUI

/// Assembles the 7 representative core desktop preview scenes for real-window Light/Dark visual capture.
enum KithVisualSnapshotFixtures {
    @MainActor
    static func renderSevenCoreViews(
        preset: ThemePresetID,
        isDark: Bool,
        suffix: String,
    ) throws -> [ExportedSnapshotFrame] {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        let controller = KithDesktopAppController.makePreviewDemo(preset: preset, isDark: isDark)
        controller.isBrainInspectorInitiallyExpanded = true
        KithVisualSnapshotExporter.pumpAsyncOnMainActor {
            await controller.conversationViewModel.switchContext(characterID: "char-kith")
        }
        let palette = controller.themeStore.resolvedPalette

        let s1 = try KithVisualSnapshotExporter.captureWindow(
            view: KithDesktopRootView(controller: controller),
            size: CGSize(width: 1180, height: 760),
            isDark: isDark,
            label: "01 Workbench + Brain Inspector",
            fileName: "01_workbench_\(suffix).png",
        )
        let s2 = try KithVisualSnapshotExporter.captureWindow(
            view: makeFloatingPanelPreview(palette: palette),
            size: CGSize(width: 380, height: 460),
            isDark: isDark,
            label: "02 Floating Quick Panel",
            fileName: "02_floating_panel_\(suffix).png",
        )
        let s3 = try KithVisualSnapshotExporter.captureWindow(
            view: makeMenuBarPreview(palette: palette),
            size: CGSize(width: 340, height: 420),
            isDark: isDark,
            label: "03 Menu Bar 6-Item Card",
            fileName: "03_menubar_card_\(suffix).png",
        )
        let s4 = try KithVisualSnapshotExporter.captureWindow(
            view: makeVoiceHUDPreview(palette: palette, now: now),
            size: CGSize(width: 400, height: 520),
            isDark: isDark,
            label: "04 Voice HUD & Summary",
            fileName: "04_voice_hud_\(suffix).png",
        )
        let s5 = try KithVisualSnapshotExporter.captureWindow(
            view: ZStack {
                KithAmbientMeshBackground(palette: palette)
                MemoryEvolutionReviewView(viewModel: controller.memoryReviewViewModel, palette: palette)
            },
            size: CGSize(width: 880, height: 720),
            isDark: isDark,
            label: "05 Memory & Evolution",
            fileName: "05_memory_evolution_\(suffix).png",
        )
        let s6 = try KithVisualSnapshotExporter.captureWindow(
            view: makeStoragePreview(palette: palette, now: now),
            size: CGSize(width: 880, height: 760),
            isDark: isDark,
            label: "06 Storage & Diagnostics",
            fileName: "06_storage_diagnostics_\(suffix).png",
        )
        let s7 = try KithVisualSnapshotExporter.captureWindow(
            view: ZStack {
                KithAmbientMeshBackground(palette: palette)
                ColdStartOnboardingView(viewModel: controller.onboardingViewModel, palette: palette)
            },
            size: CGSize(width: 540, height: 580),
            isDark: isDark,
            label: "07 Cold-Start Onboarding",
            fileName: "07_onboarding_\(suffix).png",
        )
        return [s1, s2, s3, s4, s5, s6, s7]
    }

    @MainActor
    private static func makeFloatingPanelPreview(palette: ResolvedThemePalette) -> some View {
        ZStack {
            KithAmbientMeshBackground(palette: palette)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.text(.appName))
                        .font(.headline)
                        .foregroundStyle(palette.primaryText.swiftUIColor)
                    Spacer()
                    Label(L10n.text(.windowFloatingPin), systemImage: "pin.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.accent.swiftUIColor)
                }
                Divider()
                Text(L10n.text(.navWorkbench))
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
                Spacer()
                Text(L10n.text(.workbenchInputPlaceholder))
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .kithGlassSurface(palette: palette, role: .floatingCapsule, cornerRadius: 12)
            }
            .padding(16)
            .kithGlassSurface(palette: palette, role: .popover, cornerRadius: 18)
            .padding(16)
        }
    }

    @MainActor
    private static func makeMenuBarPreview(palette: ResolvedThemePalette) -> some View {
        let menuState = MenuBarControlState(
            activeCharacterName: "Kith",
            isFloatingPanelVisible: true,
            isVoiceCallActive: true,
            isVoiceCallMuted: true,
            isIncognitoEnabled: true,
            incognitoRemainingMinutes: 95,
            memoryTier: .balanced24To36GB,
            healthStatus: .healthy,
            hasUnreadChannelAlert: true,
            isProactiveOutreachPaused: false,
        )
        return ZStack {
            KithAmbientMeshBackground(palette: palette)
            MenuBarControlCardView(state: menuState, palette: palette, onAction: { _ in })
        }
    }

    @MainActor
    private static func makeVoiceHUDPreview(palette: ResolvedThemePalette, now: Date) -> some View {
        let hudVM = VoiceCallHUDViewModel(
            initialCapsule: DesktopVoiceCapsuleState(
                sessionID: "call-visual",
                characterName: "Kith",
                phase: .speaking,
                elapsedSeconds: 142,
                audioLevelNormalized: 0.72,
                activeTrack: .localMLX,
                usesBluetoothSplitMic: true,
                bargeInSensitivity: .balanced,
                isOfflineDegraded: true,
            ),
        )
        let summary = DesktopVoiceCallSummaryCard(
            sessionID: "call-visual",
            characterName: "Kith",
            startedAt: now,
            endedAt: now.addingTimeInterval(142),
            durationSeconds: 142,
            summaryText: "Evening walk check-in and tomorrow's coffee plan.",
            transcriptLines: [
                DesktopVoiceTranscriptLine(
                    id: "v1",
                    isFromOwner: true,
                    text: "How was your afternoon?",
                    timestamp: now,
                ),
                DesktopVoiceTranscriptLine(
                    id: "v2",
                    isFromOwner: false,
                    text: "Calm and sunny — ready for tomorrow.",
                    timestamp: now,
                ),
            ],
            queuedMemoryWriteCount: 2,
            wasOfflineDegraded: true,
        )
        return ZStack {
            KithAmbientMeshBackground(palette: palette)
            VStack(spacing: 14) {
                VoiceCallHUDView(viewModel: hudVM, palette: palette)
                VoiceCallSummaryCardView(summary: summary, palette: palette, isTranscriptInitiallyExpanded: true)
                    .frame(width: 340)
            }
            .padding(16)
        }
    }

    @MainActor
    private static func makeStoragePreview(palette: ResolvedThemePalette, now: Date) -> some View {
        let storageVM = StorageAndDiagnosticsViewModel(
            detectedTier: .compact16GB,
            manualOverride: .abundant48GBPlus,
            volumeStatus: .offlineReadOnly(expectedVolumeID: "kith-ext-ssd"),
            storageItems: [
                ManagedStorageItem(
                    id: "st1",
                    name: "Qwen3-TTS-MLX",
                    kind: .mlxModel,
                    sizeBytes: 1_120_000_000,
                    isBusyInUse: true,
                ),
                ManagedStorageItem(
                    id: "st2",
                    name: "Voice Outbound Cache",
                    kind: .voiceCache,
                    sizeBytes: 48_000_000,
                    isBusyInUse: false,
                ),
            ],
            workers: [
                ResourceWorkerItem(
                    id: "wk1",
                    plainNameKey: "KithCoreDaemon",
                    memoryMB: 168,
                    isActive: true,
                    isReclaimable: true,
                ),
                ResourceWorkerItem(
                    id: "wk2",
                    plainNameKey: "Qwen3-TTS Engine",
                    memoryMB: 840,
                    isActive: true,
                    isReclaimable: true,
                ),
            ],
            rollingSnapshots: [
                RollingSnapshotSummary(id: "rs1", createdAt: now, sizeBytes: 3_200_000, triggerReason: "daily-auto"),
            ],
            credentialIssue: .corruptedContainer(fileName: "secrets.enc"),
        )
        return ZStack {
            KithAmbientMeshBackground(palette: palette)
            StorageAndDiagnosticsView(viewModel: storageVM, palette: palette)
        }
    }
}
