// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import SwiftUI

/// Attached PDF bundle rendered in the composer preview strip before explicit send confirmation.
public struct AttachedPDFDraftItem: Sendable, Equatable, Identifiable {
    public var id: String { metadata.id }
    public let metadata: PDFPreviewMetadata
    public let data: Data

    public init(metadata: PDFPreviewMetadata, data: Data) {
        self.metadata = metadata
        self.data = data
    }
}

/// Thin Liquid Glass conversation workbench view (`LazyVStack`, Markdown/code/currency-safe bubbles,
/// regret actions, interrupted resume queue, gentle two-layer error card, and manual attachment previews).
public struct ChatWorkbenchView: View {
    private let conversation: ConversationViewModel
    private let palette: ResolvedThemePalette
    private let captureController: ScreenCaptureController?
    private let attachedPDFs: [AttachedPDFDraftItem]
    private let onSend: @MainActor () -> Void
    private let onTriggerManualCapture: @MainActor () -> Void
    private let onAttachPDF: @MainActor () -> Void
    private let onRemovePDF: @MainActor (String) -> Void
    private let onCopySanitizedDiagnostics: @MainActor (String) -> Void

    @State private var isErrorDetailsExpanded = false

    public init(
        conversation: ConversationViewModel,
        palette: ResolvedThemePalette,
        captureController: ScreenCaptureController? = nil,
        attachedPDFs: [AttachedPDFDraftItem] = [],
        onSend: @escaping @MainActor () -> Void = {},
        onTriggerManualCapture: @escaping @MainActor () -> Void = {},
        onAttachPDF: @escaping @MainActor () -> Void = {},
        onRemovePDF: @escaping @MainActor (String) -> Void = { _ in },
        onCopySanitizedDiagnostics: @escaping @MainActor (String) -> Void = { _ in },
    ) {
        self.conversation = conversation
        self.palette = palette
        self.captureController = captureController
        self.attachedPDFs = attachedPDFs
        self.onSend = onSend
        self.onTriggerManualCapture = onTriggerManualCapture
        self.onAttachPDF = onAttachPDF
        self.onRemovePDF = onRemovePDF
        self.onCopySanitizedDiagnostics = onCopySanitizedDiagnostics
    }

    public var body: some View {
        VStack(spacing: 10) {
            if conversation.lastRegretNoticeKey != nil {
                Text(L10n.text(.workbenchRegretDegradedLocal))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .kithGlassSurface(palette: palette, role: .floatingCapsule, cornerRadius: 12)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if conversation.hasMore {
                        HStack {
                            Spacer()
                            Button {
                                Task { await conversation.loadOlderPage() }
                            } label: {
                                Text(L10n.text(.workbenchLoadOlder)).font(.caption)
                            }
                            .buttonStyle(.bordered)
                            Spacer()
                        }
                    }

                    ForEach(conversation.messages) { message in
                        messageRow(message)
                    }
                }
                .padding(16)
            }

            if let errorMessage = conversation.lastErrorMessage {
                gentleErrorCard(detail: errorMessage)
            }

            if !conversation.pendingResumeQueue.isEmpty {
                resumeQueueStrip
            }

            composerBar
        }
        .padding(12)
    }

    private func messageRow(_ message: TimelineMessageItem) -> some View {
        HStack {
            if message.isFromOwner { Spacer(minLength: 48) }
            VStack(alignment: .leading, spacing: 6) {
                if let hintKey = message.subtleHintKey, !hintKey.isEmpty {
                    Text(hintKey)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                }
                messageBodyView(message.text, textColor: message.isFromOwner ? palette.primaryText : palette.bubbleText)
                if let cost = message.estimatedCostUSD {
                    Text(MicroCostFormatter.formatUSD(cost))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                }
            }
            .padding(12)
            .background(
                (message.isFromOwner ? palette.surfaceBackground : palette.characterBubbleTint).swiftUIColor,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            )
            .contextMenu {
                Button {
                    triggerRegret(messageID: message.id, action: .editAndResend(newText: message.text))
                } label: {
                    Text(L10n.text(.workbenchRegretEditResend))
                }
                Button {
                    triggerRegret(messageID: message.id, action: .regenerate)
                } label: {
                    Text(L10n.text(.workbenchRegretRegenerate))
                }
                Button(role: .destructive) {
                    triggerRegret(messageID: message.id, action: .deleteAndForget)
                } label: {
                    Text(L10n.text(.workbenchRegretDeleteForget))
                }
            }
            if !message.isFromOwner { Spacer(minLength: 48) }
        }
    }

    private func triggerRegret(messageID: String, action: RegretActionKind) {
        Task { @MainActor in
            do {
                _ = try await conversation.performRegret(messageID: messageID, action: action)
            } catch {
                onCopySanitizedDiagnostics(error.localizedDescription)
            }
        }
    }

    @ViewBuilder
    private func messageBodyView(_ text: String, textColor: SRGBColor) -> some View {
        let blocks = MessageMarkdownParser.parse(text)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case let .prose(segments):
                    inlineProseText(segments, textColor: textColor)
                case let .fencedCode(language, code):
                    VStack(alignment: .leading, spacing: 4) {
                        Text(language ?? L10n.text(.workbenchCodeBlockLabel))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.secondaryText.swiftUIColor)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(code)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.primaryText.swiftUIColor)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(10)
                    .kithGlassSurface(palette: palette, role: .card, cornerRadius: 10)
                case let .displayMath(formula):
                    Text(formula)
                        .font(.callout.monospaced())
                        .foregroundStyle(palette.accent.swiftUIColor)
                        .padding(8)
                        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 10)
                }
            }
        }
    }

    private func inlineProseText(_ segments: [InlineTextSegment], textColor: SRGBColor) -> Text {
        var combined = AttributedString()
        for segment in segments {
            switch segment {
            case let .markdown(md):
                var attr = MessageMarkdownParser.attributedMarkdown(for: md)
                attr.foregroundColor = textColor.swiftUIColor
                combined.append(attr)
            case let .inlineMath(formula):
                var attr = AttributedString(formula)
                attr.font = SwiftUI.Font.callout.monospaced()
                attr.foregroundColor = palette.accent.swiftUIColor
                combined.append(attr)
            }
        }
        return Text(combined)
    }

    private var resumeQueueStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(.workbenchResumeQueueTitle))
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText.swiftUIColor)
            ForEach(Array(conversation.pendingResumeQueue.enumerated()), id: \.offset) { idx, queued in
                HStack(spacing: 8) {
                    Text(queued)
                        .font(.caption)
                        .foregroundStyle(palette.primaryText.swiftUIColor)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        _ = conversation.resumeQueuedDraft(at: idx)
                    } label: {
                        Text(L10n.text(.workbenchResumeQueueResume)).font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        _ = conversation.discardQueuedDraft(at: idx)
                    } label: {
                        Text(L10n.text(.workbenchResumeQueueDiscard)).font(.caption2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 12)
    }

    private func gentleErrorCard(detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(.errorGentleTitle))
                .font(.callout.weight(.semibold))
                .foregroundStyle(palette.primaryText.swiftUIColor)
            Text(L10n.text(.errorGentleSubtitle))
                .font(.caption)
                .foregroundStyle(palette.secondaryText.swiftUIColor)
            DisclosureGroup(L10n.text(.errorDetailsDisclosure), isExpanded: $isErrorDetailsExpanded) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                    Button {
                        onCopySanitizedDiagnostics(detail)
                    } label: {
                        Text(L10n.text(.commonCopySanitizedDiagnostics)).font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
            .font(.caption)
        }
        .padding(12)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 14)
    }

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let captureController, let preview = captureController.pendingPreview {
                HStack(spacing: 8) {
                    Image(systemName: "camera.viewfinder")
                        .foregroundStyle(palette.accent.swiftUIColor)
                    let dimLabel = "\(preview.pixelWidth)x\(preview.pixelHeight)"
                    Text(dimLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                    Spacer()
                    Button {
                        _ = captureController.confirmAttachPendingPreview()
                    } label: {
                        Text(L10n.text(.workbenchPreviewConfirmAttach)).font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        captureController.discardPendingPreview()
                    } label: {
                        Text(L10n.text(.workbenchPreviewDiscard)).font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }

            ForEach(attachedPDFs) { item in
                PDFPreviewCardView(
                    metadata: item.metadata,
                    pdfData: item.data,
                    palette: palette,
                    onRemove: { onRemovePDF(item.id) },
                )
            }

            HStack(spacing: 8) {
                Button(action: onTriggerManualCapture) {
                    Image(systemName: "viewfinder")
                }
                .accessibilityLabel(L10n.text(.workbenchInputCaptureScreen))
                .buttonStyle(.bordered)

                Button(action: onAttachPDF) {
                    Image(systemName: "doc.badge.plus")
                }
                .accessibilityLabel(L10n.text(.workbenchInputAttachPDF))
                .buttonStyle(.bordered)

                TextField(
                    L10n.text(.workbenchInputPlaceholder),
                    text: Binding(
                        get: { conversation.draftText },
                        set: { conversation.draftText = $0 },
                    ),
                )
                .textFieldStyle(.plain)

                Button(action: onSend) {
                    Text(L10n.text(.workbenchInputSend))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .kithGlassSurface(palette: palette, role: .floatingCapsule, cornerRadius: 16, isInteractive: true)
    }
}
