// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import os
import SwiftUI
import Testing

private final class TerminationRecorder: Sendable {
    private struct State {
        var waitCount = 0
        var abortCount = 0
        var terminatedIntents: [GracefulTerminationIntent] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func recordWait() { lock.withLock { $0.waitCount += 1 } }
    func recordAbort() { lock.withLock { $0.abortCount += 1 } }
    func recordTermination(_ intent: GracefulTerminationIntent) { lock.withLock { $0.terminatedIntents.append(intent) }
    }

    var waitCount: Int { lock.withLock(\.waitCount) }
    var abortCount: Int { lock.withLock(\.abortCount) }
    var terminatedIntents: [GracefulTerminationIntent] { lock.withLock(\.terminatedIntents) }
}

@Suite("Phase 6 Step 31b — Menu Bar 6-Item Card & Graceful Exit Coordinator Tests")
struct MenuBarAndGracefulExitTests {
    @Test
    @MainActor
    func `GracefulExitCoordinator proceeds immediately when no active leases exist`() async {
        let recorder = TerminationRecorder()
        let coordinator = GracefulExitCoordinator(
            fetchActiveLeases: { .empty() },
            performTermination: { intent in recorder.recordTermination(intent) },
        )

        let outcome = await coordinator.requestTermination(.quitApplication)
        #expect(outcome == .proceededImmediately)
        #expect(coordinator.phase == .completed(.quitApplication))
        #expect(recorder.terminatedIntents == [.quitApplication])

        // Re-requesting while already completed must be ignored by single-flight guard
        let duplicate = await coordinator.requestTermination(.quitApplication)
        #expect(duplicate == .ignoredAlreadyInFlight)
        #expect(recorder.terminatedIntents.count == 1)
    }

    @Test
    @MainActor
    func `GracefulExitCoordinator enforces single-flight modal, cancel reset, abort, and wait branches`() async {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        let activeSummary = ActiveLeaseSummary(
            items: [
                ActiveLeaseItem(
                    id: "voice-1",
                    kind: .voiceCall,
                    titleKey: "lease.kind.voice_call",
                    detail: "Voice call active",
                    startedAt: now,
                    isInterruptible: true,
                ),
                ActiveLeaseItem(
                    id: "backup-1",
                    kind: .backupOrMigration,
                    titleKey: "lease.kind.backup_or_migration",
                    detail: "Writing encrypted archive",
                    startedAt: now,
                    isInterruptible: false,
                ),
            ],
            capturedAt: now,
        )

        // 1. Active leases pause for confirmation; second click is ignored; cancel resets cleanly to .idle
        let cancelRecorder = TerminationRecorder()
        let cancelCoordinator = GracefulExitCoordinator(
            fetchActiveLeases: { activeSummary },
            waitForLeases: { _ in cancelRecorder.recordWait() },
            abortInterruptibleLeases: { _ in cancelRecorder.recordAbort() },
            performTermination: { intent in cancelRecorder.recordTermination(intent) },
        )

        let firstOutcome = await cancelCoordinator.requestTermination(.quitApplication)
        #expect(firstOutcome == .awaitingConfirmation(activeSummary))
        #expect(cancelCoordinator.phase == .awaitingUserConfirmation(.quitApplication, activeSummary))

        let duplicateClick = await cancelCoordinator.requestTermination(.quitApplication)
        #expect(duplicateClick == .ignoredAlreadyInFlight)

        let cancelled = await cancelCoordinator.confirm(.cancel)
        #expect(!cancelled)
        #expect(cancelCoordinator.phase == .idle)
        #expect(cancelRecorder.terminatedIntents.isEmpty)

        // 2. Abort branch triggers abortInterruptibleLeases then termination
        let abortOutcome = await cancelCoordinator.requestTermination(.restartDaemon)
        #expect(abortOutcome == .awaitingConfirmation(activeSummary))
        let aborted = await cancelCoordinator.confirm(.abortActiveAndProceed)
        #expect(aborted)
        #expect(cancelCoordinator.phase == .completed(.restartDaemon))
        #expect(cancelRecorder.abortCount == 1)
        #expect(cancelRecorder.waitCount == 0)
        #expect(cancelRecorder.terminatedIntents == [.restartDaemon])

        // 3. Wait branch triggers waitForLeases then termination
        let waitRecorder = TerminationRecorder()
        let waitCoordinator = GracefulExitCoordinator(
            fetchActiveLeases: { activeSummary },
            waitForLeases: { _ in waitRecorder.recordWait() },
            abortInterruptibleLeases: { _ in waitRecorder.recordAbort() },
            performTermination: { intent in waitRecorder.recordTermination(intent) },
        )
        #expect(await waitCoordinator.requestTermination(.quitApplication) == .awaitingConfirmation(activeSummary))
        #expect(await waitCoordinator.confirm(.waitForCompletionThenProceed))
        #expect(waitCoordinator.phase == .completed(.quitApplication))
        #expect(waitRecorder.waitCount == 1)
        #expect(waitRecorder.abortCount == 0)
        #expect(waitRecorder.terminatedIntents == [.quitApplication])
    }

    @Test
    @MainActor
    func `MenuBarControlCardView locks 6 actions and compiles cleanly in Light and Dark appearances`() {
        #expect(MenuBarControlAction.allCases.count == 6)

        let lightPalette = ThemeConfiguration(preset: .auroraMist).resolvedPalette(for: false)
        let darkPalette = ThemeConfiguration(preset: .midnightVelvet).resolvedPalette(for: true)
        let state = MenuBarControlState(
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

        let lightCard = MenuBarControlCardView(
            state: state,
            palette: lightPalette,
            onAction: { _ in },
        )
        let darkCard = MenuBarControlCardView(
            state: state,
            palette: darkPalette,
            onAction: { _ in },
        )

        let coordinator = GracefulExitCoordinator(
            fetchActiveLeases: { .empty() },
            performTermination: { _ in },
        )
        let confirmView = GracefulExitConfirmationView(
            coordinator: coordinator,
            intent: .quitApplication,
            summary: .empty(),
            palette: darkPalette,
        )

        #expect(type(of: lightCard) != EmptyView.self)
        #expect(type(of: darkCard) != EmptyView.self)
        #expect(type(of: confirmView) != EmptyView.self)
    }
}
