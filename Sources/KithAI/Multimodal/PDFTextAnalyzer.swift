// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore
import PDFKit

/// Bounded result of extracting plain text from a PDF via native `PDFKit`.
public struct PDFAnalysisResult: Sendable, Equatable, Codable {
    public let extractedText: String
    public let totalPages: Int
    public let extractedPages: Int
    public let wasTruncated: Bool

    public init(extractedText: String, totalPages: Int, extractedPages: Int, wasTruncated: Bool) {
        self.extractedText = extractedText
        self.totalPages = totalPages
        self.extractedPages = extractedPages
        self.wasTruncated = wasTruncated
    }
}

/// Native macOS `PDFKit` bounded text extractor with size/page/character soft truncation.
public enum PDFTextAnalyzer: Sendable {
    public static let maxPDFBytes: Int = 50 * 1024 * 1024
    public static let maxPages = 200
    public static let defaultMaxChars = 6000

    public static func analyze(
        data: Data,
        maxChars: Int = PDFTextAnalyzer.defaultMaxChars,
    ) throws -> PDFAnalysisResult {
        guard !data.isEmpty, data.count <= maxPDFBytes else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "PDF byte size (\(data.count)) is empty or exceeds 50 MB limit.",
            )
        }
        guard let document = PDFDocument(data: data) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Failed to open PDF document via PDFKit.",
            )
        }
        return extractText(from: document, maxChars: maxChars)
    }

    public static func analyze(
        url: URL,
        allowedRoots: [URL],
        maxChars: Int = PDFTextAnalyzer.defaultMaxChars,
    ) throws -> PDFAnalysisResult {
        var validated: URL?
        for root in allowedRoots {
            do {
                validated = try PathGuard.validateContainedURL(url, within: root, allowNonexistentLeaf: false)
                break
            } catch let error as KithDomainError {
                _ = error.diagnosticDetail
            }
        }
        guard let safeURL = validated else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "PDF URL escapes allowed roots.",
            )
        }
        var st = stat()
        guard Darwin.lstat(safeURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "PDF target must be a regular file inside allowed roots.",
            )
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: safeURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize > 0, fileSize <= maxPDFBytes else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "PDF file size (\(fileSize) bytes) is empty or exceeds 50 MB limit before mapping.",
            )
        }
        let data = try Data(contentsOf: safeURL, options: [.mappedIfSafe])
        return try analyze(data: data, maxChars: maxChars)
    }

    private static func extractText(from document: PDFDocument, maxChars: Int) -> PDFAnalysisResult {
        let cap = max(1, maxChars)
        let total = document.pageCount
        let pageLimit = min(total, maxPages)
        var collected = ""
        var pagesRead = 0
        var truncated = total > maxPages

        for pageIndex in 0 ..< pageLimit {
            guard let page = document.page(at: pageIndex) else { continue }
            pagesRead += 1
            let pageText = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if pageText.isEmpty { continue }
            if !collected.isEmpty { collected.append("\n") }
            collected.append(pageText)
            if collected.count > cap {
                collected = String(collected.prefix(cap))
                truncated = true
                break
            }
        }
        return PDFAnalysisResult(
            extractedText: collected,
            totalPages: total,
            extractedPages: pagesRead,
            wasTruncated: truncated,
        )
    }
}
