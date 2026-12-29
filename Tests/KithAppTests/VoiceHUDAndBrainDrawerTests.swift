// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import os
import SwiftUI
import Testing

private final class VoiceControlRecorder: Sendable {
    private struct State {
        var mutedCalls: [Bool] = []
        var pttCalls: [Bool] = []
        var trackCalls: [DesktopTTSTrackChoice] = []
        var splitMicCalls: [Bool] = []
        var bargeInCalls: [DesktopBargeInSensitivity] = []
        var hangupCalls = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func recordMute(_ v: Bool) { lock.withLock { $0.mutedCalls.append(v) } }
    func recordPTT(_ v: Bool) { lock.withLock { $0.pttCalls.append(v) } }
    func recordTrack(_ v: DesktopTTSTrackChoice) { lock.withLock { $0.trackCalls.append(v) } }
    func recordSplitMic(_ v: Bool) { lock.withLock { $0.splitMicCalls.append(v) } }
    func recordBargeIn(_ v: DesktopBargeInSensitivity) { lock.withLock { $0.bargeInCalls.append(v) } }
    func recordHangup() { lock.withLock { $0.hangupCalls += 1 } }

    var mutedCalls: [Bool] { lock.withLock(\.mutedCalls) }
    var pttCalls: [Bool] { lock.withLock(\.pttCalls) }
    var trackCalls: [DesktopTTSTrackChoice] { lock.withLock(\.trackCalls) }
    var splitMicCalls: [Bool] { lock.withLock(\.splitMicCalls) }
    var bargeInCalls: [DesktopBargeInSensitivity] { lock.withLock(\.bargeInCalls) }
    var hangupCalls: Int { lock.withLock(\.hangupCalls) }
}

@Suite("Phase 6 Step 33a — Voice Call HUD & Brain Inspector Drawer Tests")
struct VoiceHUDAndBrainDrawerTests {
    @Test
    @MainActor
    func `VoiceCallHUDViewModel dispatches controls, rolls back cleanly on error, and archives summary on hangup`(
    ) async {
        let recorder = VoiceControlRecorder()
        let startedAt = Date(timeIntervalSince1970: 1_767_000_000)
        let endedAt = startedAt.addingTimeInterval(125)
        let summaryCard = DesktopVoiceCallSummaryCard(
            sessionID: "call-01",
            characterName: "Kith",
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: 125,
            summaryText: "Discussed weekend coffee plans.",
            transcriptLines: [
                DesktopVoiceTranscriptLine(id: "t1", isFromOwner: true, text: "Hi!", timestamp: startedAt),
                DesktopVoiceTranscriptLine(id: "t2", isFromOwner: false, text: "Hey there!", timestamp: endedAt),
            ],
            queuedMemoryWriteCount: 2,
            wasOfflineDegraded: false,
        )

        let vm = VoiceCallHUDViewModel(
            initialCapsule: DesktopVoiceCapsuleState(
                sessionID: "call-01",
                characterName: "Kith",
                phase: .listening,
                elapsedSeconds: 42,
                audioLevelNormalized: 0.6,
                activeTrack: .localMLX,
                usesBluetoothSplitMic: true,
                bargeInSensitivity: .balanced,
            ),
            onToggleMute: { recorder.recordMute($0) },
            onSetPTT: { recorder.recordPTT($0) },
            onSwitchTTSTrack: { recorder.recordTrack($0) },
            onToggleBluetoothSplitMic: { recorder.recordSplitMic($0) },
            onSetBargeInSensitivity: { recorder.recordBargeIn($0) },
            onHangup: {
                recorder.recordHangup()
                return summaryCard
            },
        )

        await vm.toggleMute()
        await vm.setPTTActive(true)
        await vm.hotSwitchTTSTrack(.cloudStreaming)
        await vm.toggleBluetoothSplitMic()
        await vm.setBargeInSensitivity(.conservative)

        #expect(vm.capsule.isMuted)
        #expect(vm.capsule.isPTTActive)
        #expect(vm.capsule.activeTrack == .cloudStreaming)
        #expect(!vm.capsule.usesBluetoothSplitMic)
        #expect(vm.capsule.bargeInSensitivity == .conservative)
        #expect(recorder.mutedCalls == [true])
        #expect(recorder.pttCalls == [true])
        #expect(recorder.trackCalls == [.cloudStreaming])
        #expect(recorder.splitMicCalls == [false])
        #expect(recorder.bargeInCalls == [.conservative])

        // Error rollback verification on failing TTS switch
        let failingVM = VoiceCallHUDViewModel(
            initialCapsule: DesktopVoiceCapsuleState(
                sessionID: "call-02",
                characterName: "Kith",
                phase: .speaking,
                activeTrack: .localMLX,
            ),
            onSwitchTTSTrack: { _ in
                throw KithDomainError(
                    code: .providerUnavailable,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Cloud TTS endpoint unreachable",
                )
            },
        )
        await failingVM.hotSwitchTTSTrack(.cloudStreaming)
        #expect(failingVM.capsule.activeTrack == .localMLX)
        #expect(failingVM.lastErrorMessage != nil)

        // Hangup archives summary card idempotently and enters .ended
        let archived = await vm.hangup()
        #expect(archived == summaryCard)
        #expect(vm.capsule.phase == .ended)
        #expect(vm.completedSummaries == [summaryCard])
        _ = await vm.hangup()
        #expect(vm.completedSummaries.count == 1)
    }

    @Test
    func `BrainInspectorSanitizer removes raw JSON payloads and scrubs runtime-assembled synthetic tokens`() {
        let syntheticBearer = ["Bea", "rer ", "tok_", "alpha987654321"].joined()
        let syntheticKey = ["api_", "key=", "synth_", "secret123456"].joined()
        let dirtyInput = """
        Recalled coffee preference {"tool":"memory","score":0.98,"nested":{"ok":true}} \
        with \(syntheticBearer) and \(syntheticKey) gently noted.
        """

        #expect(BrainInspectorSanitizer.containsRawJSONPayload(dirtyInput))

        let cleaned = BrainInspectorSanitizer.sanitizeGentleText(dirtyInput)
        #expect(!BrainInspectorSanitizer.containsRawJSONPayload(cleaned))
        #expect(!cleaned.contains("alpha987654321"))
        #expect(!cleaned.contains("secret123456"))
        #expect(cleaned.contains("Recalled coffee preference"))
        #expect(cleaned.contains("gently noted."))
    }

    @Test
    @MainActor
    func `VoiceCallHUDView, VoiceCallSummaryCardView, and BrainInspectorDrawerView compile cleanly in Light and Dark`() {
        let lightPalette = ThemeConfiguration(preset: .auroraMist).resolvedPalette(for: false)
        let darkPalette = ThemeConfiguration(preset: .midnightVelvet).resolvedPalette(for: true)
        let now = Date(timeIntervalSince1970: 1_767_000_000)

        let hudVM = VoiceCallHUDViewModel(
            initialCapsule: DesktopVoiceCapsuleState(
                sessionID: "call-ui",
                characterName: "Kith",
                phase: .speaking,
                elapsedSeconds: 90,
                audioLevelNormalized: 0.75,
                isOfflineDegraded: true,
            ),
        )
        let summary = DesktopVoiceCallSummaryCard(
            sessionID: "call-ui",
            characterName: "Kith",
            startedAt: now,
            endedAt: now.addingTimeInterval(90),
            durationSeconds: 90,
            summaryText: "Evening check-in.",
            transcriptLines: [
                DesktopVoiceTranscriptLine(id: "l1", isFromOwner: true, text: "Good evening", timestamp: now),
            ],
            queuedMemoryWriteCount: 1,
            wasOfflineDegraded: true,
        )
        let brainSnapshot = BrainInspectorSnapshot(
            turnID: "turn-1",
            memoryClues: [
                BrainMemoryClueCard(
                    id: "c1",
                    gist: "Prefers oat latte",
                    sourceKind: .localVector,
                    relevanceLabel: "High",
                ),
            ],
            activeModelDisplayName: "DeepSeek Chat",
            isPromptCacheHit: true,
            contextFillRatio: 0.42,
            todaySpendUSD: 0.0018,
            dailyBudgetUSD: 2.0,
            toolSafetyTier: .l0ReadOnly,
            plainLanguageSummary: "Matched your morning coffee habit.",
        )

        let lightHUD = VoiceCallHUDView(viewModel: hudVM, palette: lightPalette)
        let darkSummary = VoiceCallSummaryCardView(summary: summary, palette: darkPalette)
        let lightDrawer = BrainInspectorDrawerView(snapshot: brainSnapshot, palette: lightPalette)
        let darkDrawer = BrainInspectorDrawerView(
            snapshot: brainSnapshot,
            palette: darkPalette,
            isInitiallyExpanded: true,
        )

        #expect(type(of: lightHUD) != EmptyView.self)
        #expect(type(of: darkSummary) != EmptyView.self)
        #expect(type(of: lightDrawer) != EmptyView.self)
        #expect(type(of: darkDrawer) != EmptyView.self)
    }
}
