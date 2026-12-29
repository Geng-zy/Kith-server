// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import Observation
import SwiftUI

/// Headless-testable ViewModel for the floating real-time voice call HUD with clean error rollback.
@Observable
@MainActor
public final class VoiceCallHUDViewModel {
    public private(set) var capsule: DesktopVoiceCapsuleState
    public private(set) var completedSummaries: [DesktopVoiceCallSummaryCard] = []
    public private(set) var lastErrorMessage: String?

    private let onToggleMute: @Sendable (Bool) async throws -> Void
    private let onSetPTT: @Sendable (Bool) async throws -> Void
    private let onSwitchTTSTrack: @Sendable (DesktopTTSTrackChoice) async throws -> Void
    private let onToggleBluetoothSplitMic: @Sendable (Bool) async throws -> Void
    private let onSetBargeInSensitivity: @Sendable (DesktopBargeInSensitivity) async throws -> Void
    private let onHangup: @Sendable () async throws -> DesktopVoiceCallSummaryCard

    public init(
        initialCapsule: DesktopVoiceCapsuleState,
        onToggleMute: @escaping @Sendable (Bool) async throws -> Void = { _ in },
        onSetPTT: @escaping @Sendable (Bool) async throws -> Void = { _ in },
        onSwitchTTSTrack: @escaping @Sendable (DesktopTTSTrackChoice) async throws -> Void = { _ in },
        onToggleBluetoothSplitMic: @escaping @Sendable (Bool) async throws -> Void = { _ in },
        onSetBargeInSensitivity: @escaping @Sendable (DesktopBargeInSensitivity) async throws -> Void = { _ in },
        onHangup: (@Sendable () async throws -> DesktopVoiceCallSummaryCard)? = nil,
    ) {
        capsule = initialCapsule
        self.onToggleMute = onToggleMute
        self.onSetPTT = onSetPTT
        self.onSwitchTTSTrack = onSwitchTTSTrack
        self.onToggleBluetoothSplitMic = onToggleBluetoothSplitMic
        self.onSetBargeInSensitivity = onSetBargeInSensitivity
        self.onHangup = onHangup ?? {
            let now = Date()
            return DesktopVoiceCallSummaryCard(
                sessionID: initialCapsule.sessionID,
                characterName: initialCapsule.characterName,
                startedAt: now,
                endedAt: now,
                durationSeconds: initialCapsule.elapsedSeconds,
                summaryText: "",
                transcriptLines: [],
                queuedMemoryWriteCount: 0,
                wasOfflineDegraded: initialCapsule.isOfflineDegraded,
            )
        }
    }

    public func toggleMute() async {
        let previousMuted = capsule.isMuted
        let previousPhase = capsule.phase
        let nextMuted = !previousMuted
        let nextPhase: DesktopVoiceCallPhase = nextMuted ? .muted : .listening
        capsule = capsule.updating(phase: nextPhase, isMuted: nextMuted)
        lastErrorMessage = nil
        do {
            try await onToggleMute(nextMuted)
        } catch {
            capsule = capsule.updating(phase: previousPhase, isMuted: previousMuted)
            lastErrorMessage = error.localizedDescription
        }
    }

    public func setPTTActive(_ active: Bool) async {
        let previousPTT = capsule.isPTTActive
        capsule = capsule.updating(isPTTActive: active)
        lastErrorMessage = nil
        do {
            try await onSetPTT(active)
        } catch {
            capsule = capsule.updating(isPTTActive: previousPTT)
            lastErrorMessage = error.localizedDescription
        }
    }

    public func hotSwitchTTSTrack(_ track: DesktopTTSTrackChoice) async {
        let previousTrack = capsule.activeTrack
        capsule = capsule.updating(activeTrack: track)
        lastErrorMessage = nil
        do {
            try await onSwitchTTSTrack(track)
        } catch {
            capsule = capsule.updating(activeTrack: previousTrack)
            lastErrorMessage = error.localizedDescription
        }
    }

    public func toggleBluetoothSplitMic() async {
        let previousSplit = capsule.usesBluetoothSplitMic
        let nextValue = !previousSplit
        capsule = capsule.updating(usesBluetoothSplitMic: nextValue)
        lastErrorMessage = nil
        do {
            try await onToggleBluetoothSplitMic(nextValue)
        } catch {
            capsule = capsule.updating(usesBluetoothSplitMic: previousSplit)
            lastErrorMessage = error.localizedDescription
        }
    }

    public func setBargeInSensitivity(_ sensitivity: DesktopBargeInSensitivity) async {
        let previousSensitivity = capsule.bargeInSensitivity
        capsule = capsule.updating(bargeInSensitivity: sensitivity)
        lastErrorMessage = nil
        do {
            try await onSetBargeInSensitivity(sensitivity)
        } catch {
            capsule = capsule.updating(bargeInSensitivity: previousSensitivity)
            lastErrorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func hangup() async -> DesktopVoiceCallSummaryCard? {
        let previous = capsule
        lastErrorMessage = nil
        do {
            let summary = try await onHangup()
            capsule = capsule.updating(phase: .ended, audioLevelNormalized: 0, isPTTActive: false)
            if !completedSummaries.contains(where: { $0.sessionID == summary.sessionID }) {
                completedSummaries.append(summary)
            }
            return summary
        } catch {
            capsule = previous
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }
}

/// Floating Liquid Glass real-time voice call HUD pill (zero business logic, 100% `L10n` strings).
public struct VoiceCallHUDView: View {
    private let viewModel: VoiceCallHUDViewModel
    private let palette: ResolvedThemePalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(viewModel: VoiceCallHUDViewModel, palette: ResolvedThemePalette) {
        self.viewModel = viewModel
        self.palette = palette
    }

    public var body: some View {
        let capsule = viewModel.capsule
        KithGlassGroupContainer(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: capsule.isMuted ? "mic.slash.fill" : "waveform")
                        .foregroundStyle(palette.accent.swiftUIColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(capsule.characterName)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(palette.primaryText.swiftUIColor)
                        Text(L10n.text(Self.phaseKey(capsule.phase)))
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText.swiftUIColor)
                    }
                    Spacer()
                    Text(capsule.formattedElapsedDuration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                }

                levelMeter(level: capsule.audioLevelNormalized)

                if capsule.isOfflineDegraded {
                    Text(L10n.text(.voiceBadgeOfflineDegraded))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.accent.swiftUIColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            palette.accent.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.12),
                            in: Capsule(),
                        )
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await viewModel.toggleMute() }
                    } label: {
                        Text(L10n.text(capsule.isMuted ? .voiceControlUnmute : .voiceControlMute))
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        Task { await viewModel.setPTTActive(!capsule.isPTTActive) }
                    } label: {
                        Text(L10n.text(.voiceControlPTT))
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(role: .destructive) {
                        Task { _ = await viewModel.hangup() }
                    } label: {
                        Text(L10n.text(.voiceControlHangup))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.red, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .tint(.red)
                }

                Picker(
                    selection: Binding(
                        get: { capsule.activeTrack },
                        set: { next in Task { await viewModel.hotSwitchTTSTrack(next) } },
                    ),
                ) {
                    ForEach(DesktopTTSTrackChoice.allCases) { track in
                        Text(L10n.text(track == .localMLX ? .voiceTTSLocalMLX : .voiceTTSCloudStreaming))
                            .tag(track)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Toggle(
                        isOn: Binding(
                            get: { capsule.usesBluetoothSplitMic },
                            set: { _ in Task { await viewModel.toggleBluetoothSplitMic() } },
                        ),
                    ) {
                        Text(L10n.text(.voiceControlSplitMic))
                            .font(.caption)
                            .foregroundStyle(palette.primaryText.swiftUIColor)
                    }
                    Spacer()
                    Picker(
                        selection: Binding(
                            get: { capsule.bargeInSensitivity },
                            set: { next in Task { await viewModel.setBargeInSensitivity(next) } },
                        ),
                    ) {
                        ForEach(DesktopBargeInSensitivity.allCases) { tier in
                            Text(L10n.text(Self.bargeInKey(tier))).tag(tier)
                        }
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.menu)
                }
            }
            .padding(14)
            .frame(width: 340)
            .kithGlassSurface(palette: palette, role: .floatingCapsule, cornerRadius: 24, isInteractive: true)
            .tint(palette.accent.swiftUIColor)
        }
    }

    private func levelMeter(level: Double) -> some View {
        GeometryReader { proxy in
            let width = max(6, proxy.size.width * level)
            ZStack(alignment: .leading) {
                Capsule().fill(palette.secondaryText.swiftUIColor.opacity(0.2))
                Capsule()
                    .fill(palette.accent.swiftUIColor)
                    .frame(width: width)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: level)
            }
        }
        .frame(height: 5)
    }

    static func phaseKey(_ phase: DesktopVoiceCallPhase) -> L10nKey {
        switch phase {
        case .idle: .voicePhaseIdle
        case .connecting: .voicePhaseConnecting
        case .listening: .voicePhaseListening
        case .thinking: .voicePhaseThinking
        case .speaking: .voicePhaseSpeaking
        case .muted: .voicePhaseMuted
        case .ended: .voicePhaseEnded
        }
    }

    static func bargeInKey(_ tier: DesktopBargeInSensitivity) -> L10nKey {
        switch tier {
        case .sensitive: .voiceBargeInSensitive
        case .balanced: .voiceBargeInBalanced
        case .conservative: .voiceBargeInConservative
        }
    }
}

/// Archived voice call summary card with default-collapsed full transcript disclosure.
public struct VoiceCallSummaryCardView: View {
    private let summary: DesktopVoiceCallSummaryCard
    private let palette: ResolvedThemePalette

    @State private var isTranscriptExpanded: Bool

    public init(
        summary: DesktopVoiceCallSummaryCard,
        palette: ResolvedThemePalette,
        isTranscriptInitiallyExpanded: Bool = false,
    ) {
        self.summary = summary
        self.palette = palette
        _isTranscriptExpanded = State(initialValue: isTranscriptInitiallyExpanded)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "phone.badge.waveform.fill")
                    .foregroundStyle(palette.accent.swiftUIColor)
                Text(L10n.text(.voiceSummaryTitle))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.primaryText.swiftUIColor)
                Spacer()
                Text(summary.formattedDuration)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
            }

            if !summary.summaryText.isEmpty {
                Text(summary.summaryText)
                    .font(.caption)
                    .foregroundStyle(palette.primaryText.swiftUIColor)
            }

            HStack(spacing: 8) {
                let queuedLabel = "\(summary.queuedMemoryWriteCount) \(L10n.text(.voiceSummaryMemoryQueued))"
                Text(queuedLabel)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
                if summary.wasOfflineDegraded {
                    Text(L10n.text(.voiceBadgeOfflineDegraded))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.accent.swiftUIColor)
                }
            }

            if !summary.transcriptLines.isEmpty {
                DisclosureGroup(L10n.text(.voiceSummaryTranscriptDisclosure), isExpanded: $isTranscriptExpanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(summary.transcriptLines) { line in
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(
                                        line.isFromOwner
                                            ? palette.secondaryText.swiftUIColor
                                            : palette.accent.swiftUIColor,
                                    )
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 4)
                                Text(line.isFromOwner ? L10n.text(.voiceTranscriptSpeakerOwner) : summary.characterName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(
                                        line.isFromOwner
                                            ? palette.primaryText.swiftUIColor
                                            : palette.accent.swiftUIColor,
                                    )
                                Text(line.text)
                                    .font(.caption)
                                    .foregroundStyle(palette.primaryText.swiftUIColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 14)
        .tint(palette.accent.swiftUIColor)
    }
}
