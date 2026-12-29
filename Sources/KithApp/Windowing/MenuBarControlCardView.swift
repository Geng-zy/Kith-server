// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import SwiftUI

/// Health classification displayed on the 6-item menu bar control card.
public enum MenuBarHealthStatus: String, Sendable, Equatable, Codable {
    case healthy
    case degraded
    case offline

    public var labelKey: L10nKey {
        switch self {
        case .healthy: .menuBarStatusHealthHealthy
        case .degraded: .menuBarStatusHealthDegraded
        case .offline: .menuBarStatusHealthOffline
        }
    }
}

/// Pure `Sendable` snapshot rendered by `MenuBarControlCardView`.
public struct MenuBarControlState: Sendable, Equatable {
    public let activeCharacterName: String
    public let isFloatingPanelVisible: Bool
    public let isVoiceCallActive: Bool
    public let isVoiceCallMuted: Bool
    public let isIncognitoEnabled: Bool
    public let incognitoRemainingMinutes: Int?
    public let memoryTier: HardwareMemoryTier
    public let healthStatus: MenuBarHealthStatus
    public let hasUnreadChannelAlert: Bool
    public let isProactiveOutreachPaused: Bool

    public init(
        activeCharacterName: String,
        isFloatingPanelVisible: Bool = false,
        isVoiceCallActive: Bool = false,
        isVoiceCallMuted: Bool = false,
        isIncognitoEnabled: Bool = false,
        incognitoRemainingMinutes: Int? = nil,
        memoryTier: HardwareMemoryTier = .balanced24To36GB,
        healthStatus: MenuBarHealthStatus = .healthy,
        hasUnreadChannelAlert: Bool = false,
        isProactiveOutreachPaused: Bool = false,
    ) {
        self.activeCharacterName = activeCharacterName
        self.isFloatingPanelVisible = isFloatingPanelVisible
        self.isVoiceCallActive = isVoiceCallActive
        self.isVoiceCallMuted = isVoiceCallMuted
        self.isIncognitoEnabled = isIncognitoEnabled
        self.incognitoRemainingMinutes = incognitoRemainingMinutes
        self.memoryTier = memoryTier
        self.healthStatus = healthStatus
        self.hasUnreadChannelAlert = hasUnreadChannelAlert
        self.isProactiveOutreachPaused = isProactiveOutreachPaused
    }
}

/// Strictly locked 6-item menu bar control catalog (prevents menu bar bloat).
public enum MenuBarControlAction: String, CaseIterable, Sendable, Equatable {
    case openMainWindow
    case toggleFloatingPanel
    case toggleVoiceCall
    case toggleIncognito
    case openResourceMonitor
    case pauseOutreachOrQuit

    public var titleKey: L10nKey {
        switch self {
        case .openMainWindow: .menuBarOpenMainWindow
        case .toggleFloatingPanel: .menuBarToggleFloatingPanel
        case .toggleVoiceCall: .menuBarToggleVoiceCall
        case .toggleIncognito: .menuBarToggleIncognito
        case .openResourceMonitor: .menuBarDaemonHealth
        case .pauseOutreachOrQuit: .menuBarPauseOrQuit
        }
    }
}

/// Streamlined 6-item Liquid Glass menu bar control card (zero business logic, 100% localized via `L10n`).
public struct MenuBarControlCardView: View {
    private let state: MenuBarControlState
    private let palette: ResolvedThemePalette
    private let onAction: @MainActor (MenuBarControlAction) -> Void
    private let onTogglePauseOutreach: @MainActor () -> Void
    private let onRequestQuit: @MainActor () -> Void

    public init(
        state: MenuBarControlState,
        palette: ResolvedThemePalette,
        onAction: @escaping @MainActor (MenuBarControlAction) -> Void,
        onTogglePauseOutreach: @escaping @MainActor () -> Void = {},
        onRequestQuit: @escaping @MainActor () -> Void = {},
    ) {
        self.state = state
        self.palette = palette
        self.onAction = onAction
        self.onTogglePauseOutreach = onTogglePauseOutreach
        self.onRequestQuit = onRequestQuit
    }

    public var body: some View {
        KithGlassGroupContainer(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow
                Divider()
                actionButton(
                    icon: "macwindow",
                    title: L10n.text(.menuBarOpenMainWindow),
                    badge: nil,
                    action: .openMainWindow,
                )
                actionButton(
                    icon: state.isFloatingPanelVisible ? "rectangle.inset.bottomright.filled" : "pip.enter",
                    title: L10n.text(.menuBarToggleFloatingPanel),
                    badge: nil,
                    action: .toggleFloatingPanel,
                )
                actionButton(
                    icon: voiceIconName,
                    title: L10n.text(.menuBarToggleVoiceCall),
                    badge: voiceBadgeText,
                    action: .toggleVoiceCall,
                )
                actionButton(
                    icon: state.isIncognitoEnabled ? "eye.slash.fill" : "eye.slash",
                    title: L10n.text(.menuBarToggleIncognito),
                    badge: incognitoBadgeText,
                    action: .toggleIncognito,
                )
                healthStripButton
                Divider()
                footerOutreachAndQuitRow
            }
            .padding(14)
            .frame(width: 344)
            .kithGlassSurface(palette: palette, role: .popover, cornerRadius: 18)
            .tint(palette.accent.swiftUIColor)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.callout.weight(.semibold))
                .foregroundStyle(palette.accent.swiftUIColor)
            Text(L10n.text(.appName))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)
                .lineLimit(1)
            Spacer()
            let appTitle = L10n.text(.appName)
            let showsCharacterName = !state.activeCharacterName.isEmpty
                && state.activeCharacterName.caseInsensitiveCompare(appTitle) != .orderedSame
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Text(showsCharacterName ? state.activeCharacterName : L10n.text(state.healthStatus.labelKey))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
                    .lineLimit(1)
            }
        }
    }

    private var statusDotColor: Color {
        switch state.healthStatus {
        case .healthy: .green
        case .degraded: .orange
        case .offline: .red
        }
    }

    private var healthStripButton: some View {
        Button {
            onAction(.openResourceMonitor)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .foregroundStyle(palette.accent.swiftUIColor)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text(.menuBarDaemonHealth))
                        .font(.callout)
                        .foregroundStyle(palette.primaryText.swiftUIColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(healthSummaryText)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if state.hasUnreadChannelAlert {
                    HStack(spacing: 4) {
                        Circle().fill(Color.red).frame(width: 6, height: 6)
                        Text(L10n.text(.menuBarStatusChannelAlert))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.red)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.red.opacity(palette.isDark ? 0.22 : 0.12), in: Capsule())
                    .fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footerOutreachAndQuitRow: some View {
        HStack(spacing: 8) {
            Button {
                onTogglePauseOutreach()
                onAction(.pauseOutreachOrQuit)
            } label: {
                let pauseKey: L10nKey = state.isProactiveOutreachPaused
                    ? .menuBarActionResumeOutreach : .menuBarActionPauseOutreach
                Label(L10n.text(pauseKey), systemImage: state.isProactiveOutreachPaused ? "bell" : "bell.slash")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            Spacer()
            Button(action: onRequestQuit) {
                Text(L10n.text(.menuBarActionQuitKith))
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
        }
    }

    private func actionButton(icon: String, title: String, badge: String?, action: MenuBarControlAction) -> some View {
        Button { onAction(action) } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(palette.accent.swiftUIColor)
                    .frame(width: 18)
                Text(title)
                    .font(.callout)
                    .foregroundStyle(palette.primaryText.swiftUIColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.accent.swiftUIColor)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            palette.accent.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.12),
                            in: Capsule(),
                        )
                        .fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var voiceIconName: String {
        if state.isVoiceCallActive, state.isVoiceCallMuted { return "mic.slash.fill" }
        return state.isVoiceCallActive ? "waveform.circle.fill" : "phone.fill"
    }

    private var voiceBadgeText: String? {
        guard state.isVoiceCallActive else { return nil }
        return state.isVoiceCallMuted ? L10n.text(.menuBarStatusMuted) : L10n.text(.menuBarStatusInCall)
    }

    private var incognitoBadgeText: String? {
        guard state.isIncognitoEnabled else { return nil }
        let base = L10n.text(.menuBarStatusIncognitoActive)
        if let mins = state.incognitoRemainingMinutes, mins > 0 {
            return "\(base) · \(mins)m"
        }
        return base
    }

    private var healthSummaryText: String {
        let tierKey: L10nKey = switch state.memoryTier {
        case .compact16GB: .memoryTierCompact
        case .balanced24To36GB: .memoryTierBalanced
        case .abundant48GBPlus: .memoryTierAbundant
        }
        return "\(L10n.text(state.healthStatus.labelKey)) · \(L10n.text(tierKey))"
    }
}
