// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore
import Observation
import SwiftUI

/// Primary navigation sections of the native macOS desktop workbench.
public enum DesktopNavigationSection: String, CaseIterable, Sendable, Equatable, Identifiable {
    case workbench
    case memoryAndEvolution
    case storageAndDiagnostics

    public var id: String { rawValue }

    public var titleKey: L10nKey {
        switch self {
        case .workbench: .navWorkbench
        case .memoryAndEvolution: .navMemory
        case .storageAndDiagnostics: .navStorage
        }
    }

    public var iconName: String {
        switch self {
        case .workbench: "bubble.left.and.bubble.right.fill"
        case .memoryAndEvolution: "sparkles.rectangle.stack.fill"
        case .storageAndDiagnostics: "externaldrive.badge.checkmark"
        }
    }
}

/// Top-level `@Observable @MainActor` desktop application controller assembling all Phase 6 modules
/// while preserving strict `KithApp` DAG isolation (`KithContracts` + `KithCore` only).
@Observable
@MainActor
public final class KithDesktopAppController {
    public let themeStore: ThemeStore
    public let activationCoordinator: AppActivationCoordinator
    public let floatingPanelController: FloatingQuickPanelController
    public let gracefulExitCoordinator: GracefulExitCoordinator
    public let sidebarViewModel: CharacterSidebarViewModel
    public let conversationViewModel: ConversationViewModel
    public let screenCaptureController: ScreenCaptureController
    public let voiceHUDViewModel: VoiceCallHUDViewModel
    public let memoryReviewViewModel: MemoryEvolutionReviewViewModel
    public let storageViewModel: StorageAndDiagnosticsViewModel
    public let onboardingViewModel: ColdStartOnboardingViewModel

    public var selectedSection: DesktopNavigationSection = .workbench
    public var latestBrainSnapshot: BrainInspectorSnapshot
    public var isOnboardingSheetPresented = false
    public var isFullScreenOrSplit = false
    public var isBrainInspectorInitiallyExpanded = false
    public var isVoiceCallHUDVisible = false
    public var isIncognitoEnabled = false
    public var isProactiveOutreachPaused = false

    public init(
        themeStore: ThemeStore = ThemeStore(),
        activationCoordinator: AppActivationCoordinator = AppActivationCoordinator(),
        floatingPanelController: FloatingQuickPanelController = FloatingQuickPanelController(),
        gracefulExitCoordinator: GracefulExitCoordinator,
        sidebarViewModel: CharacterSidebarViewModel,
        conversationViewModel: ConversationViewModel,
        screenCaptureController: ScreenCaptureController = ScreenCaptureController(),
        voiceHUDViewModel: VoiceCallHUDViewModel,
        memoryReviewViewModel: MemoryEvolutionReviewViewModel,
        storageViewModel: StorageAndDiagnosticsViewModel,
        onboardingViewModel: ColdStartOnboardingViewModel,
        latestBrainSnapshot: BrainInspectorSnapshot,
    ) {
        self.themeStore = themeStore
        self.activationCoordinator = activationCoordinator
        self.floatingPanelController = floatingPanelController
        self.gracefulExitCoordinator = gracefulExitCoordinator
        self.sidebarViewModel = sidebarViewModel
        self.conversationViewModel = conversationViewModel
        self.screenCaptureController = screenCaptureController
        self.voiceHUDViewModel = voiceHUDViewModel
        self.memoryReviewViewModel = memoryReviewViewModel
        self.storageViewModel = storageViewModel
        self.onboardingViewModel = onboardingViewModel
        self.latestBrainSnapshot = latestBrainSnapshot
        wireFloatingQuickPanelContent()
    }

    private func wireFloatingQuickPanelContent() {
        floatingPanelController.setContent { [weak self] in
            if let self {
                let palette = themeStore.resolvedPalette
                let previews = conversationViewModel.messages.suffix(2).map {
                    FloatingQuickMessagePreview(id: $0.id, isFromOwner: $0.isFromOwner, text: $0.text)
                }
                ZStack {
                    KithAmbientMeshBackground(palette: palette)
                        .ignoresSafeArea()
                    FloatingQuickPanelView(
                        characterName: sidebarViewModel.selectedCharacter?.displayName ?? L10n.text(.appName),
                        recentMessages: previews,
                        controller: floatingPanelController,
                        palette: palette,
                        onSendDraft: { draft in
                            self.conversationViewModel.draftText = draft
                        },
                    )
                    .padding(12)
                }
            }
        }
    }

    public var menuBarState: MenuBarControlState {
        MenuBarControlState(
            activeCharacterName: sidebarViewModel.selectedCharacter?.displayName ?? L10n.text(.appName),
            isFloatingPanelVisible: floatingPanelController.state.isVisible,
            isVoiceCallActive: isVoiceCallHUDVisible && voiceHUDViewModel.capsule.phase != .ended,
            isVoiceCallMuted: voiceHUDViewModel.capsule.isMuted,
            isIncognitoEnabled: isIncognitoEnabled,
            incognitoRemainingMinutes: isIncognitoEnabled ? 120 : nil,
            memoryTier: storageViewModel.effectiveTier,
            healthStatus: .healthy,
            hasUnreadChannelAlert: false,
            isProactiveOutreachPaused: isProactiveOutreachPaused,
        )
    }

    /// Sends a validated zero-restart `RuntimeConfigPatch` to `KithCoreDaemon` over pure local UDS.
    public nonisolated static func applyHotConfigOverUDS(
        client: LocalUDSClient,
        patch: RuntimeConfigPatch,
    ) async throws -> RuntimeConfigAppliedSnapshot {
        try patch.validate()
        let request = DaemonRequest(id: "cfg-\(UUID().uuidString)", payload: .applyRuntimeConfig(patch))
        let response = try await client.send(request)
        switch response.result {
        case let .ok(.runtimeConfigApplied(snapshot)):
            return snapshot
        case let .error(domainError):
            throw domainError
        default:
            throw KithDomainError(
                code: .daemonIPCProtocolMismatch,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Unexpected daemon response for applyRuntimeConfig.",
            )
        }
    }

    /// Queries in-flight `KithCoreDaemon` workload leases over pure local UDS prior to quit/restart.
    public nonisolated static func queryActiveLeasesOverUDS(
        client: LocalUDSClient,
    ) async throws -> ActiveLeaseSummary {
        let request = DaemonRequest(id: "leases-\(UUID().uuidString)", payload: .getActiveLeases)
        let response = try await client.send(request)
        switch response.result {
        case let .ok(.activeLeases(summary)):
            return summary
        case let .error(domainError):
            throw domainError
        default:
            throw KithDomainError(
                code: .daemonIPCProtocolMismatch,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Unexpected daemon response for getActiveLeases.",
            )
        }
    }

    /// Deterministic sanitized fixture factory powering SwiftUI previews and Step 34b visual verification.
    public static func makePreviewDemo(
        preset: ThemePresetID = .auroraMist,
        isDark: Bool = false,
    ) -> KithDesktopAppController {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        let themeStore = ThemeStore(
            configuration: ThemeConfiguration(preset: preset, appearanceMode: isDark ? .dark : .light),
            systemIsDark: isDark,
            activeCharacterID: "char-kith",
        )
        let sampleMessages = [
            TimelineMessageItem(
                id: "m1",
                characterID: "char-kith",
                channelKind: .desktop,
                channelEntityID: "desktop:dm:char-kith",
                isFromOwner: true,
                text: "Morning! Grabbed two lattes for $4.50 and $5.25.",
                timestamp: now,
            ),
            TimelineMessageItem(
                id: "m2",
                characterID: "char-kith",
                channelKind: .desktop,
                channelEntityID: "desktop:dm:char-kith",
                isFromOwner: false,
                text: """
                Nice pick! Remember your energy equation $E = mc^2$ before noon:
                ```swift
                func brewMorningLatte(cups: Int) -> String {
                    return "Ready: \\(cups) warm oat lattes"
                }
                ```
                """,
                timestamp: now.addingTimeInterval(15),
                estimatedCostUSD: 0.0006,
            ),
        ]
        let sidebar = CharacterSidebarViewModel(
            characters: [
                CharacterSidebarItem(
                    id: "char-kith",
                    displayName: "Kith",
                    configuredChannels: [.desktop, .telegram],
                    lastMessagePreview: "Nice pick!",
                    lastActivityAt: now,
                    hasUnreadGrowthDot: true,
                ),
            ],
            selectedCharacterID: "char-kith",
        )
        let conversation = ConversationViewModel(
            loadPage: { _ in TimelineCursorPage(items: sampleMessages, hasMore: false, nextCursor: nil) },
        )
        let voiceVM = VoiceCallHUDViewModel(
            initialCapsule: DesktopVoiceCapsuleState(
                sessionID: "demo-call",
                characterName: "Kith",
                phase: .listening,
                elapsedSeconds: 75,
                audioLevelNormalized: 0.45,
                activeTrack: .localMLX,
                usesBluetoothSplitMic: true,
                bargeInSensitivity: .balanced,
            ),
        )
        let memoryVM = MemoryEvolutionReviewViewModel(
            memories: [
                DesktopMemoryEntry(
                    id: "mem-1",
                    characterID: "char-kith",
                    layerName: "semantic",
                    gist: "Prefers oat milk lattes in the morning",
                    isOwnerPrivateOnly: true,
                    sourceLabel: "Desktop",
                    updatedAt: now,
                ),
            ],
            dynamicTraits: [
                DesktopDynamicTraitItem(
                    id: "t-1",
                    categoryKey: "cadence",
                    valueText: "Warm concise morning greetings",
                    isPinned: true,
                    updatedAt: now,
                ),
            ],
            snapshots: [
                DesktopPersonaSnapshotItem(
                    version: 0,
                    summary: "Initial baseline",
                    createdAt: now,
                    isCurrent: false,
                    isBaseline: true,
                ),
                DesktopPersonaSnapshotItem(
                    version: 1,
                    summary: "Natural morning warmth",
                    createdAt: now,
                    isCurrent: true,
                    isBaseline: false,
                ),
            ],
            hasUnreadGrowthDot: true,
        )
        let storageVM = StorageAndDiagnosticsViewModel(
            detectedTier: .balanced24To36GB,
            volumeStatus: .internalStorage,
            storageItems: [
                ManagedStorageItem(
                    id: "s-1",
                    name: "Qwen3-TTS-MLX",
                    kind: .mlxModel,
                    sizeBytes: 980_000_000,
                    isBusyInUse: true,
                ),
                ManagedStorageItem(
                    id: "s-2",
                    name: "Voice Cache",
                    kind: .voiceCache,
                    sizeBytes: 36_000_000,
                    isBusyInUse: false,
                ),
            ],
            workers: [
                ResourceWorkerItem(
                    id: "w-1",
                    plainNameKey: "KithCoreDaemon",
                    memoryMB: 164,
                    isActive: true,
                    isReclaimable: true,
                ),
            ],
            rollingSnapshots: [
                RollingSnapshotSummary(id: "snap-1", createdAt: now, sizeBytes: 2_400_000, triggerReason: "daily"),
            ],
        )
        let onboardingVM = ColdStartOnboardingViewModel()
        let exitCoordinator = GracefulExitCoordinator(
            fetchActiveLeases: { .empty(at: now) },
            performTermination: { _ in },
        )
        let brainSnapshot = BrainInspectorSnapshot(
            turnID: "demo-turn",
            memoryClues: [
                BrainMemoryClueCard(
                    id: "c1",
                    gist: "Prefers oat milk lattes",
                    sourceKind: .localVector,
                    relevanceLabel: "High",
                ),
            ],
            activeModelDisplayName: "DeepSeek Chat",
            isPromptCacheHit: true,
            contextFillRatio: 0.32,
            todaySpendUSD: 0.0024,
            dailyBudgetUSD: 2.0,
            toolSafetyTier: .l0ReadOnly,
            plainLanguageSummary: "Matched your morning coffee routine cleanly.",
        )

        return KithDesktopAppController(
            themeStore: themeStore,
            gracefulExitCoordinator: exitCoordinator,
            sidebarViewModel: sidebar,
            conversationViewModel: conversation,
            voiceHUDViewModel: voiceVM,
            memoryReviewViewModel: memoryVM,
            storageViewModel: storageVM,
            onboardingViewModel: onboardingVM,
            latestBrainSnapshot: brainSnapshot,
        )
    }
}
