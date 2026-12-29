// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import KithContracts
import SwiftUI

/// Compact recent-message item rendered inside `FloatingQuickPanelView`.
public struct FloatingQuickMessagePreview: Sendable, Equatable, Identifiable {
    public let id: String
    public let isFromOwner: Bool
    public let text: String

    public init(id: String, isFromOwner: Bool, text: String) {
        self.id = id
        self.isFromOwner = isFromOwner
        self.text = text
    }
}

/// Real Liquid Glass corner floating quick-chat panel view wired to `FloatingQuickPanelController`.
public struct FloatingQuickPanelView: View {
    private let characterName: String
    private let recentMessages: [FloatingQuickMessagePreview]
    private let controller: FloatingQuickPanelController
    private let palette: ResolvedThemePalette
    private let onSendDraft: @MainActor (String) -> Void

    public init(
        characterName: String,
        recentMessages: [FloatingQuickMessagePreview],
        controller: FloatingQuickPanelController,
        palette: ResolvedThemePalette,
        onSendDraft: @escaping @MainActor (String) -> Void = { _ in },
    ) {
        self.characterName = characterName
        self.recentMessages = recentMessages
        self.controller = controller
        self.palette = palette
        self.onSendDraft = onSendDraft
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            Divider()
            recentConversationStrip
            Spacer(minLength: 4)
            quickInputBar
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .kithGlassSurface(palette: palette, role: .popover, cornerRadius: 18)
        .tint(palette.accent.swiftUIColor)
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(palette.accent.swiftUIColor.opacity(palette.isDark ? 0.28 : 0.16))
                    .frame(width: 28, height: 28)
                Circle()
                    .fill(palette.accent.swiftUIColor)
                    .frame(width: 10, height: 10)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(characterName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.primaryText.swiftUIColor)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text(L10n.text(.windowFloatingStatusReady))
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                controller.togglePinned()
            } label: {
                let pinned = controller.state.isPinned
                Label(
                    L10n.text(pinned ? .windowFloatingUnpin : .windowFloatingPin),
                    systemImage: pinned ? "pin.fill" : "pin",
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.accent.swiftUIColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    palette.accent.swiftUIColor.opacity(pinned ? (palette.isDark ? 0.24 : 0.14) : 0.08),
                    in: Capsule(),
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var recentConversationStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(recentMessages.prefix(2)) { item in
                HStack {
                    if item.isFromOwner { Spacer(minLength: 32) }
                    Text(item.text)
                        .font(.callout)
                        .foregroundStyle(
                            (item.isFromOwner ? palette.primaryText : palette.bubbleText).swiftUIColor,
                        )
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(
                            (item.isFromOwner ? palette.surfaceBackground : palette.characterBubbleTint).swiftUIColor,
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous),
                        )
                    if !item.isFromOwner { Spacer(minLength: 32) }
                }
            }
        }
    }

    private var quickInputBar: some View {
        HStack(spacing: 8) {
            TextField(
                L10n.text(.workbenchInputPlaceholder),
                text: Binding(
                    get: { controller.state.draftText },
                    set: { controller.updateDraft($0) },
                ),
            )
            .textFieldStyle(.plain)
            .font(.callout)

            Button {
                let draft = controller.state.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !draft.isEmpty else { return }
                onSendDraft(draft)
                controller.clearDraft()
            } label: {
                Image(systemName: "paperplane.fill")
                    .font(.caption.weight(.semibold))
            }
            .accessibilityLabel(L10n.text(.workbenchInputSend))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .kithGlassSurface(palette: palette, role: .floatingCapsule, cornerRadius: 13, isInteractive: true)
    }
}
