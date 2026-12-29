// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import SwiftUI
import Testing

private struct StubLoginBackend: LoginItemServiceBackend, Sendable {
    func currentStatus() -> LoginItemRegistrationState {
        .notRegistered
    }

    func register() throws {}
    func unregister() throws {}
}

private actor RecordingActivationPolicyBackend: ActivationPolicyBackend {
    private(set) var appliedPolicies: [AppActivationPolicyKind] = []

    func apply(policy: AppActivationPolicyKind) async {
        appliedPolicies.append(policy)
    }
}

@Suite("Phase 6 Step 31a — Desktop Control Contracts & Floating Quick Panel Tests")
struct FloatingPanelAndContractsTests {
    @Test
    func `ActiveLeaseSummary, SecretPatchState, RuntimeConfigPatch, and DaemonIPCFrame round-trip JSON cleanly`(
    ) throws {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        let summary = ActiveLeaseSummary(
            items: [
                ActiveLeaseItem(
                    id: "lease-voice-1",
                    kind: .voiceCall,
                    titleKey: "lease.voice_call",
                    detail: "Active voice call",
                    startedAt: now,
                    isInterruptible: true,
                ),
                ActiveLeaseItem(
                    id: "lease-backup-1",
                    kind: .backupOrMigration,
                    titleKey: "lease.backup",
                    detail: "Writing encrypted migration archive",
                    startedAt: now,
                    isInterruptible: false,
                ),
            ],
            capturedAt: now,
        )
        #expect(summary.hasActiveLeases)
        #expect(summary.totalCount == 2)
        #expect(summary.nonInterruptibleCount == 1)

        // All three explicit SecretPatchState states round-trip without ambiguity
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let secretStates: [SecretPatchState] = [.unchanged, .replace("synthetic-new-secret"), .clear]
        for state in secretStates {
            let encoded = try encoder.encode(state)
            let decoded = try decoder.decode(SecretPatchState.self, from: encoded)
            #expect(decoded == state)
        }

        let patch = RuntimeConfigPatch(
            expectedRevision: 3,
            personaOverrides: ["char-aria": "warm"],
            quietHoursEnabled: true,
            themeJSON: "{\"schemaVersion\":1}",
            providerCredentialPatch: ProviderCredentialPatch(
                providerID: "deepseek-main",
                endpointURL: "https://api.example.test/v1",
                endpointDidChange: true,
                secretPatch: .clear,
            ),
            memoryTierOverride: .balanced24To36GB,
        )
        try patch.validate()

        let frames: [DaemonIPCFrame] = [
            .request(DaemonRequest(id: "req-leases", payload: .getActiveLeases)),
            .request(DaemonRequest(id: "req-cfg", payload: .applyRuntimeConfig(patch))),
            .response(DaemonResponse(requestID: "req-leases", result: .ok(.activeLeases(summary)))),
            .response(
                DaemonResponse(
                    requestID: "req-cfg",
                    result: .ok(
                        .runtimeConfigApplied(
                            RuntimeConfigAppliedSnapshot(
                                revision: 4,
                                appliedAt: now,
                                requiredRestart: false,
                                changedFields: patch.changedFieldNames,
                            ),
                        ),
                    ),
                ),
            ),
            .event(
                .runtimeConfigUpdated(
                    RuntimeConfigAppliedSnapshot(
                        revision: 4,
                        appliedAt: now,
                        requiredRestart: false,
                        changedFields: patch.changedFieldNames,
                    ),
                ),
            ),
        ]

        for frame in frames {
            let encoded = try encoder.encode(frame)
            let decoded = try decoder.decode(DaemonIPCFrame.self, from: encoded)
            #expect(decoded == frame)
        }
    }

    @Test
    func `ProviderCredentialPatch blocks endpoint change with .unchanged secret and rejects blank replacement`() {
        let reuseOnEndpointChange = ProviderCredentialPatch(
            providerID: "openai-compat",
            endpointURL: "https://new.endpoint.example/v1",
            endpointDidChange: true,
            secretPatch: .unchanged,
        )
        do {
            try reuseOnEndpointChange.validate()
            Issue.record("Expected invalidContractFormat when endpointDidChange == true and secretPatch == .unchanged")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let blankSecret = ProviderCredentialPatch(
            providerID: "openai-compat",
            endpointURL: "https://new.endpoint.example/v1",
            endpointDidChange: true,
            secretPatch: .replace("   \t\n "),
        )
        do {
            try blankSecret.validate()
            Issue.record("Expected invalidContractFormat for whitespace-only .replace secret")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    @MainActor
    func `FloatingQuickPanelController auto-hides unpinned on resignKey, stays open when pinned, preserves draft`() {
        let controller = FloatingQuickPanelController()
        #expect(!controller.state.isVisible)
        #expect(!controller.state.isPinned)
        #expect(!controller.hasInstantiatedPanel)

        controller.show(characterID: "char-kith", presentPanel: false)
        controller.updateDraft("Half-typed companion message")
        #expect(controller.state.isVisible)
        #expect(controller.state.activeCharacterID == "char-kith")

        // Unpinned: focus loss auto-hides while preserving draft
        let didHideUnpinned = controller.handleResignKey()
        #expect(didHideUnpinned)
        #expect(!controller.state.isVisible)
        #expect(controller.state.draftText == "Half-typed companion message")

        // Re-open keeps preserved draft
        controller.show(presentPanel: false)
        #expect(controller.state.isVisible)
        #expect(controller.state.draftText == "Half-typed companion message")

        // Pinned: focus loss must keep panel visible
        controller.togglePinned()
        #expect(controller.state.isPinned)
        let didHidePinned = controller.handleResignKey()
        #expect(!didHidePinned)
        #expect(controller.state.isVisible)
    }

    @Test
    @MainActor
    func `Floating panel never mutates AppActivationCoordinator policy and hosting view acceptsFirstMouse`() async {
        let policyBackend = RecordingActivationPolicyBackend()
        let coordinator = AppActivationCoordinator(
            loginBackend: StubLoginBackend(),
            policyBackend: policyBackend,
        )
        let floatingController = FloatingQuickPanelController()

        #expect(await coordinator.activationPolicy() == .accessory)

        // Showing, pinning, and hiding floating panel leaves app in .accessory mode
        floatingController.show(characterID: "char-kith", presentPanel: false)
        floatingController.setPinned(true)
        floatingController.hide()
        #expect(await coordinator.activationPolicy() == .accessory)
        #expect(await policyBackend.appliedPolicies.isEmpty)

        // Only primary windows drive .accessory <-> .regular transitions
        #expect(await coordinator.windowDidOpen(id: "main-workbench") == .regular)
        #expect(await coordinator.windowDidClose(id: "main-workbench") == .accessory)
        #expect(await policyBackend.appliedPolicies == [.regular, .accessory])

        let hostingView = KithFirstMouseHostingView(rootView: EmptyView())
        #expect(hostingView.acceptsFirstMouse(for: nil))
    }
}
