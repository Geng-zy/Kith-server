// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import PDFKit
import SwiftUI

/// Immutable metadata and soft-truncated text extract produced from a local PDF attachment.
public struct PDFPreviewMetadata: Sendable, Equatable, Identifiable {
    public let id: String
    public let fileName: String
    public let pageCount: Int
    public let previewText: String
    public let wasTextTruncated: Bool
    public let byteSize: Int64

    public init(
        id: String = UUID().uuidString,
        fileName: String,
        pageCount: Int,
        previewText: String,
        wasTextTruncated: Bool,
        byteSize: Int64,
    ) {
        self.id = id
        self.fileName = fileName
        self.pageCount = max(0, pageCount)
        self.previewText = previewText
        self.wasTextTruncated = wasTextTruncated
        self.byteSize = max(0, byteSize)
    }
}

/// Pure `Sendable` PDFKit inspector enforcing byte limits and soft text truncation off the main thread.
public enum PDFDocumentInspector: Sendable {
    public static let defaultMaxPreviewCharacters = 1200
    public static let maxPDFBytes = 50 * 1024 * 1024

    public static func inspect(
        data: Data,
        fileName: String,
        maxPreviewCharacters: Int = PDFDocumentInspector.defaultMaxPreviewCharacters,
    ) throws -> PDFPreviewMetadata {
        guard !data.isEmpty, data.count <= maxPDFBytes else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "PDF payload size (\(data.count) bytes) is empty or exceeds \(maxPDFBytes) bytes.",
                isRetryable: false,
            )
        }
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Invalid or empty PDF document '\(fileName)'.",
                isRetryable: false,
            )
        }

        let safeLimit = max(1, maxPreviewCharacters)
        var collected = ""
        var truncated = false
        for pageIndex in 0 ..< document.pageCount {
            guard let pageText = document.page(at: pageIndex)?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !pageText.isEmpty
            else { continue }
            if !collected.isEmpty { collected.append("\n") }
            collected.append(pageText)
            if collected.count > safeLimit {
                collected = String(collected.prefix(safeLimit))
                truncated = true
                break
            }
        }

        return PDFPreviewMetadata(
            fileName: fileName,
            pageCount: document.pageCount,
            previewText: collected,
            wasTextTruncated: truncated,
            byteSize: Int64(data.count),
        )
    }

    public static func inspect(
        fileURL: URL,
        maxPreviewCharacters: Int = PDFDocumentInspector.defaultMaxPreviewCharacters,
    ) throws -> PDFPreviewMetadata {
        let data = try Data(contentsOf: fileURL)
        return try inspect(
            data: data,
            fileName: fileURL.lastPathComponent,
            maxPreviewCharacters: maxPreviewCharacters,
        )
    }
}

/// Thin `NSViewRepresentable` bridging native `PDFKit.PDFView` into SwiftUI.
public struct PDFKitDocumentRepresentable: NSViewRepresentable {
    public final class Coordinator {
        var loadedDocumentID: String?
    }

    private let documentID: String
    private let pdfData: Data

    public init(documentID: String, pdfData: Data) {
        self.documentID = documentID
        self.pdfData = pdfData
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(data: pdfData)
        context.coordinator.loadedDocumentID = documentID
        return view
    }

    public func updateNSView(_ nsView: PDFView, context: Context) {
        if context.coordinator.loadedDocumentID != documentID || nsView.document == nil {
            nsView.document = PDFDocument(data: pdfData)
            context.coordinator.loadedDocumentID = documentID
        }
    }
}

/// Liquid Glass PDF attachment card showing page count, soft-truncated preview text, and expandable `PDFView`.
public struct PDFPreviewCardView: View {
    private let metadata: PDFPreviewMetadata
    private let pdfData: Data
    private let palette: ResolvedThemePalette
    private let onRemove: (() -> Void)?

    @State private var isViewerExpanded = false

    public init(
        metadata: PDFPreviewMetadata,
        pdfData: Data,
        palette: ResolvedThemePalette,
        onRemove: (() -> Void)? = nil,
    ) {
        self.metadata = metadata
        self.pdfData = pdfData
        self.palette = palette
        self.onRemove = onRemove
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "doc.richtext.fill")
                    .foregroundStyle(palette.accent.swiftUIColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(metadata.fileName)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(palette.primaryText.swiftUIColor)
                        .lineLimit(1)
                    let pagesSummary = "\(metadata.pageCount) \(L10n.text(.workbenchPDFPages))"
                    Text(pagesSummary)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText.swiftUIColor)
                }
                Spacer()
                Button {
                    isViewerExpanded.toggle()
                } label: {
                    Text(L10n.text(.workbenchPDFToggleViewer))
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                if let onRemove {
                    Button(action: onRemove) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.secondaryText.swiftUIColor)
                    }
                    .buttonStyle(.plain)
                }
            }

            if !metadata.previewText.isEmpty {
                Text(metadata.previewText)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
                    .lineLimit(3)
            }

            if metadata.wasTextTruncated {
                Text(L10n.text(.workbenchPDFTruncated))
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText.swiftUIColor)
            }

            if isViewerExpanded {
                PDFKitDocumentRepresentable(documentID: metadata.id, pdfData: pdfData)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(12)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 14)
    }
}
