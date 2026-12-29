// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreGraphics
import Foundation
@testable import KithApp
import KithContracts
import SwiftUI
import Testing

private struct MockScreenCaptureBackend: ScreenCaptureBackend, Sendable {
    let pngBytes: Data
    let excludedCount: Int

    func capturePrimaryDisplayExcludingOwnProcess(
        trigger: ScreenCaptureTrigger,
        selfPID _: pid_t,
    ) async throws -> PendingScreenCapturePreview {
        PendingScreenCapturePreview(
            id: "cap-\(trigger.rawValue)",
            trigger: trigger,
            pngData: pngBytes,
            pixelWidth: 1280,
            pixelHeight: 720,
            excludedOwnWindowCount: excludedCount,
        )
    }
}

@Suite("Phase 6 Step 32b — Markdown/Currency Parser, Manual Screen Capture & PDFKit Preview Tests")
struct WorkbenchViewsAndCaptureTests {
    private func generateInMemoryPDF(pageTexts: [String]) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.test.pdf_consumer",
                diagnosticDetail: "Failed to allocate CGDataConsumer.",
            )
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.test.pdf_context",
                diagnosticDetail: "Failed to create PDF CGContext.",
            )
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for text in pageTexts {
            ctx.beginPDFPage(nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            ctx.textPosition = CGPoint(x: 48, y: 720)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    @Test
    func `MessageMarkdownParser preserves currency prices, parses genuine LaTeX math, and keeps fenced code indentation`() {
        // 1. Currency amounts must produce 0 inlineMath segments
        let priceText = "买了两杯咖啡 $4.50 和 $6.25，共 $10.75"
        let priceBlocks = MessageMarkdownParser.parse(priceText)
        #expect(priceBlocks.count == 1)
        if case let .prose(segments) = priceBlocks[0] {
            let mathCount = segments.count(where: {
                if case .inlineMath = $0 { return true }
                return false
            })
            #expect(mathCount == 0)
            #expect(segments == [.markdown(priceText)])
        } else {
            Issue.record("Expected prose block for currency text")
        }

        // 2. Genuine inline LaTeX ($...$ and \(...\)) is accurately recognized
        let mathText = "公式 $E = mc^2$ 与 \\(a^2 + b^2\\)"
        let mathBlocks = MessageMarkdownParser.parse(mathText)
        #expect(mathBlocks.count == 1)
        if case let .prose(segments) = mathBlocks[0] {
            let formulas: [String] = segments.compactMap { segment in
                if case let .inlineMath(formula) = segment { return formula }
                return nil
            }
            #expect(formulas == ["E = mc^2", "a^2 + b^2"])
        } else {
            Issue.record("Expected prose block for inline math text")
        }

        // 3. Fenced Swift code block preserves exact 4-space indentation
        let fencedText = """
        Here is code:
        ```swift
        func greet() {
            print("hello")
        }
        ```
        """
        let fencedBlocks = MessageMarkdownParser.parse(fencedText)
        #expect(fencedBlocks.count == 2)
        if case let .fencedCode(language, code) = fencedBlocks[1] {
            #expect(language == "swift")
            #expect(code.contains("    print(\"hello\")"))
        } else {
            Issue.record("Expected fencedCode block")
        }

        // AttributedString helper never crashes on inline markdown
        let rendered = MessageMarkdownParser.attributedMarkdown(for: "**bold** & $9.99")
        #expect(String(rendered.characters) == "bold & $9.99")
    }

    @Test
    @MainActor
    func `ScreenCaptureFilterPolicy excludes all own-PID windows and ScreenCaptureController stages preview before send`(
    ) async {
        #expect(!ScreenCaptureController.allowsBackgroundOrScheduledCapture)

        let selfPID: pid_t = 4242
        let windows = [
            CapturableWindowDescriptor(windowID: 1, ownerPID: selfPID, title: "Kith Main"),
            CapturableWindowDescriptor(windowID: 2, ownerPID: selfPID, title: "Kith Quick Panel"),
            CapturableWindowDescriptor(windowID: 3, ownerPID: selfPID, title: "Kith Voice HUD"),
            CapturableWindowDescriptor(windowID: 4, ownerPID: selfPID, title: "Kith Avatar"),
            CapturableWindowDescriptor(windowID: 5, ownerPID: 9001, title: "Safari"),
            CapturableWindowDescriptor(windowID: 6, ownerPID: 9002, title: "Notes"),
        ]
        let filtered = ScreenCaptureFilterPolicy.filterExcludingOwnProcess(selfPID: selfPID, windows: windows)
        #expect(filtered.excludedOwnWindowCount == 4)
        #expect(filtered.includedWindows.map(\.windowID) == [5, 6])

        let backend = MockScreenCaptureBackend(pngBytes: Data([0x89, 0x50, 0x4E, 0x47]), excludedCount: 4)
        let controller = ScreenCaptureController(backend: backend, selfPID: selfPID)

        let preview = await controller.captureOnce(trigger: .manualHotkey)
        #expect(preview != nil)
        #expect(controller.pendingPreview == preview)
        #expect(controller.confirmedAttachments.isEmpty)

        let attached = controller.confirmAttachPendingPreview()
        #expect(attached == preview)
        #expect(controller.pendingPreview == nil)
        #expect(controller.confirmedAttachments.count == 1)

        _ = await controller.captureOnce(trigger: .manualButton)
        #expect(controller.pendingPreview != nil)
        controller.discardPendingPreview()
        #expect(controller.pendingPreview == nil)
    }

    @Test
    func `PDFDocumentInspector parses real in-memory multi-page PDF, enforces soft truncation, and rejects corrupt bytes`(
    ) throws {
        let pdfData = try generateInMemoryPDF(pageTexts: [
            "Page one companion notes alpha beta gamma.",
            "Page two additional details delta epsilon.",
            "Page three closing summary zeta eta theta.",
        ])

        let fullMeta = try PDFDocumentInspector.inspect(data: pdfData, fileName: "notes.pdf")
        #expect(fullMeta.pageCount == 3)
        #expect(!fullMeta.wasTextTruncated)
        #expect(fullMeta.previewText.contains("Page one"))
        #expect(fullMeta.previewText.contains("Page three"))

        let truncatedMeta = try PDFDocumentInspector.inspect(
            data: pdfData,
            fileName: "notes.pdf",
            maxPreviewCharacters: 20,
        )
        #expect(truncatedMeta.pageCount == 3)
        #expect(truncatedMeta.wasTextTruncated)
        #expect(truncatedMeta.previewText.count == 20)

        do {
            _ = try PDFDocumentInspector.inspect(data: Data("not-a-pdf".utf8), fileName: "bad.pdf")
            Issue.record("Expected invalidContractFormat for corrupt PDF bytes")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
    }

    @Test
    @MainActor
    func `ChatWorkbenchView and PDFPreviewCardView instantiate cleanly in Light and Dark appearances`() throws {
        let vm = ConversationViewModel(loadPage: { _ in .empty })
        let pdfData = try generateInMemoryPDF(pageTexts: ["Preview line"])
        let meta = try PDFDocumentInspector.inspect(data: pdfData, fileName: "sample.pdf")
        let lightPalette = ThemeConfiguration(preset: .auroraMist).resolvedPalette(for: false)
        let darkPalette = ThemeConfiguration(preset: .midnightVelvet).resolvedPalette(for: true)

        let lightWorkbench = ChatWorkbenchView(
            conversation: vm,
            palette: lightPalette,
            attachedPDFs: [AttachedPDFDraftItem(metadata: meta, data: pdfData)],
        )
        let darkWorkbench = ChatWorkbenchView(
            conversation: vm,
            palette: darkPalette,
        )
        let pdfCard = PDFPreviewCardView(metadata: meta, pdfData: pdfData, palette: darkPalette)

        #expect(type(of: lightWorkbench) != EmptyView.self)
        #expect(type(of: darkWorkbench) != EmptyView.self)
        #expect(type(of: pdfCard) != EmptyView.self)
    }
}
