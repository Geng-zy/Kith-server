// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import os
import SwiftUI
import Testing

private final class OnboardingRecorder: Sendable {
    private struct State {
        var appliedPatches: [RuntimeConfigPatch] = []
        var boundAccounts: [(ChannelBadgeKind, String, String)] = []
        var requestedPermissions: [OnboardingTCCPermission] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func recordPatch(_ patch: RuntimeConfigPatch) { lock.withLock { $0.appliedPatches.append(patch) } }
    func recordBind(_ kind: ChannelBadgeKind, _ bot: String, _ owner: String) {
        lock.withLock { $0.boundAccounts.append((kind, bot, owner)) }
    }

    func recordPermission(_ perm: OnboardingTCCPermission) { lock.withLock { $0.requestedPermissions.append(perm) } }

    var appliedPatches: [RuntimeConfigPatch] { lock.withLock(\.appliedPatches) }
    var boundAccounts: [(ChannelBadgeKind, String, String)] { lock.withLock(\.boundAccounts) }
    var requestedPermissions: [OnboardingTCCPermission] { lock.withLock(\.requestedPermissions) }
}

@Suite("Phase 6 Step 34a — 60s Cold-Start Onboarding & Full Desktop Root Assembly Tests")
struct OnboardingAndRootAssemblyTests {
    @Test
    @MainActor
    func `Top-level backup restore shortcut skips fresh onboarding and enters .completed`() async {
        let vm = ColdStartOnboardingViewModel(onRestoreFromBackup: { true })
        #expect(vm.stage == .step1QuickChat)
        #expect(!vm.isDesktopChatUnlocked)

        let restored = await vm.startRestoreFromBackup()
        #expect(restored)
        #expect(vm.stage == .completed)
        #expect(vm.isDesktopChatUnlocked)
    }

    @Test
    @MainActor
    func `Step 1 hot-applies three-state key to unlock chat; Step 2 blocks bot==owner and requests TCC on demand`(
    ) async {
        let recorder = OnboardingRecorder()
        let syntheticAPIKey = ["synth", "key", "alpha", "9012"].joined(separator: "_")

        let vm = ColdStartOnboardingViewModel(
            hasExistingIMConnection: false,
            initialConfigRevision: 2,
            onProbeProvider: { _, key, _ in !key.isEmpty },
            onApplyHotConfig: { patch in
                recorder.recordPatch(patch)
                return RuntimeConfigAppliedSnapshot(
                    revision: patch.expectedRevision + 1,
                    appliedAt: Date(),
                    requiredRestart: false,
                    changedFields: patch.changedFieldNames,
                )
            },
            onBindIMAccount: { kind, bot, owner in
                recorder.recordBind(kind, bot, owner)
            },
            onRequestTCCPermission: { perm in
                recorder.recordPermission(perm)
                return .granted
            },
        )

        // All TCC permissions start untouched (never bulk-prompted at launch)
        for perm in OnboardingTCCPermission.allCases {
            #expect(vm.permissionStatuses[perm] == .notRequested)
        }
        #expect(recorder.requestedPermissions.isEmpty)

        // Step 1 with blank key blocked for DeepSeek
        #expect(await !(vm.completeStep1AndUnlockChat()))
        #expect(vm.lastErrorKey == .onboardingStep1APIKeyRequired)
        #expect(!vm.isDesktopChatUnlocked)

        // Step 1 with runtime-assembled key unlocks desktop chat immediately with zero restart
        vm.selectedProvider = .deepseek
        vm.apiKeyInput = syntheticAPIKey
        #expect(await vm.completeStep1AndUnlockChat())
        #expect(vm.isDesktopChatUnlocked)
        #expect(vm.stage == .step2OptionalSetup)
        #expect(vm.currentConfigRevision == 3)
        #expect(recorder.appliedPatches.count == 1)
        #expect(recorder.appliedPatches[0].providerCredentialPatch?.secretPatch == .replace(syntheticAPIKey))

        // Step 2 hard-blocks identical Bot and Owner IDs (case & whitespace normalized)
        vm.botAccountIDInput = "  10086 "
        vm.ownerAccountIDInput = "10086"
        #expect(await !(vm.bindIMInStep2()))
        #expect(vm.lastErrorKey == .onboardingBotEqualsOwnerError)
        #expect(recorder.boundAccounts.isEmpty)

        // Distinct Bot and Owner IDs pass cleanly
        vm.botAccountIDInput = "bot_20001"
        vm.ownerAccountIDInput = "owner_10086"
        #expect(await vm.bindIMInStep2())
        #expect(vm.hasExistingIMConnection)
        #expect(recorder.boundAccounts.count == 1)

        // On-demand single TCC permission request touches only the clicked permission
        let micStatus = await vm.requestPermission(.microphone)
        #expect(micStatus == .granted)
        #expect(vm.permissionStatuses[.microphone] == .granted)
        #expect(vm.permissionStatuses[.screenRecording] == .notRequested)
        #expect(recorder.requestedPermissions == [.microphone])

        // One-click skip finishes onboarding
        vm.skipStep2AndFinish()
        #expect(vm.stage == .completed)
    }

    @Test
    @MainActor
    func `KithDesktopAppController preview demo and KithDesktopRootView compile cleanly in Light and Dark`() {
        #expect(KithAppEntry.wiredModules() == ["KithContracts", "KithCore"])

        let lightController = KithDesktopAppController.makePreviewDemo(preset: .auroraMist, isDark: false)
        let darkController = KithDesktopAppController.makePreviewDemo(preset: .midnightVelvet, isDark: true)

        #expect(!lightController.themeStore.effectiveIsDark)
        #expect(darkController.themeStore.effectiveIsDark)

        let lightRoot = KithDesktopRootView(controller: lightController)
        let darkRoot = KithDesktopRootView(controller: darkController)
        let onboardingSheet = ColdStartOnboardingView(
            viewModel: lightController.onboardingViewModel,
            palette: lightController.themeStore.resolvedPalette,
        )

        #expect(type(of: lightRoot) != EmptyView.self)
        #expect(type(of: darkRoot) != EmptyView.self)
        #expect(type(of: onboardingSheet) != EmptyView.self)
    }
}
