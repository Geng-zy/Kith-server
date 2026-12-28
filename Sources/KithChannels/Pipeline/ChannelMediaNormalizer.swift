// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreFoundation
import CryptoKit
import Darwin
import Foundation
import KithContracts
import KithCore

/// Byte-size ceilings enforced across all inbound IM media and text attachments.
public struct ChannelMediaLimits: Sendable, Equatable {
    public let maxImageOrVoiceBytes: Int
    public let maxVideoOrFileBytes: Int
    public let maxTextAttachmentBytes: Int

    public init(
        maxImageOrVoiceBytes: Int = 16 * 1024 * 1024,
        maxVideoOrFileBytes: Int = 50 * 1024 * 1024,
        maxTextAttachmentBytes: Int = 2 * 1024 * 1024,
    ) {
        self.maxImageOrVoiceBytes = max(1, maxImageOrVoiceBytes)
        self.maxVideoOrFileBytes = max(1, maxVideoOrFileBytes)
        self.maxTextAttachmentBytes = max(1, maxTextAttachmentBytes)
    }
}

/// Verified, disk-cached media attachment with zero in-memory Base64 retention.
public struct NormalizedMediaAttachment: Sendable, Equatable {
    public let attachment: ChannelAttachment
    public let fileURL: URL
    public let sha256Hex: String
}

/// Cross-platform streaming media cache and safe read-only text attachment reader.
/// Enforces SSRF-guarded bounded downloads, magic-byte anti-spoofing, `PathGuard`, and `0600` storage.
public enum ChannelMediaNormalizer: Sendable {
    private static let untrustedPrefix = "[BEGIN UNTRUSTED ATTACHMENT]\n"
    private static let untrustedSuffix = "\n[END UNTRUSTED ATTACHMENT]"

    /// Streams media from `url` via `transport`, verifies magic bytes against `kind`, and writes `0600`
    /// under `paths.cacheDir/channel-media/<adapterID>/<sha256_prefix16>.<safeExt>`.
    public static func downloadAndCache(
        from url: URL,
        adapterID: String,
        kind: ChannelAttachmentKind,
        suggestedFileName: String? = nil,
        declaredMimeType: String? = nil,
        allowLoopback: Bool,
        transport: any ChannelHTTPTransport,
        paths: KithPaths,
        limits: ChannelMediaLimits = ChannelMediaLimits(),
    ) async throws -> NormalizedMediaAttachment {
        try validateAdapterID(adapterID)

        let maxBytes = (kind == .image || kind == .voice) ? limits.maxImageOrVoiceBytes : limits.maxVideoOrFileBytes
        let (response, data) = try await transport.downloadBounded(
            for: URLRequest(url: url), allowLoopback: allowLoopback, maxBytes: maxBytes,
        )
        guard (200 ... 299).contains(response.statusCode) else {
            throw formatError("Media download returned non-2xx HTTP status \(response.statusCode).")
        }
        guard !data.isEmpty, data.count <= maxBytes else {
            throw formatError("Media payload empty or exceeded max size (\(maxBytes) bytes).")
        }

        try rejectSpoofedHTMLOrExecutable(data)
        let (safeExt, canonicalMime) = try sniffSafeFormat(
            data: data, kind: kind, suggestedFileName: suggestedFileName, declaredMimeType: declaredMimeType,
        )

        let sha256Hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: paths.cacheDir, withIntermediateDirectories: true)

        let mediaRoot = paths.cacheDir.appendingPathComponent("channel-media", isDirectory: true)
        let adapterDir = mediaRoot.appendingPathComponent(adapterID, isDirectory: true)
        let validatedDir = try PathGuard.validateContainedURL(adapterDir, within: paths.cacheDir)
        try FileManager.default.createDirectory(at: validatedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: validatedDir.path,
        )

        let safeFileName = "\(sha256Hex.prefix(16)).\(safeExt)"
        let relativePath = "channel-media/\(adapterID)/\(safeFileName)"
        let destURL = validatedDir.appendingPathComponent(safeFileName, isDirectory: false)
        let validatedDest = try PathGuard.validateContainedURL(destURL, within: paths.cacheDir)
        try atomicWriteMode0600(data: data, to: validatedDest)

        let attachment = ChannelAttachment(
            kind: kind, relativePath: relativePath, mimeType: canonicalMime,
            fileName: safeFileName, byteSize: Int64(data.count),
        )
        return NormalizedMediaAttachment(attachment: attachment, fileURL: validatedDest, sha256Hex: sha256Hex)
    }

    /// Reads a cached text attachment safely within `paths.cacheDir`, rejecting non-regular files and NUL binaries,
    /// falling back from UTF-8 to GB18030, and wrapping content in untrusted-attachment delimiters.
    public static func readSafeTextAttachment(
        relativePath: String,
        in paths: KithPaths,
        maxBytes: Int = 2 * 1024 * 1024,
    ) throws -> String {
        let limit = max(1, maxBytes)
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("\\") else {
            throw traversalError("Relative attachment path is invalid.")
        }
        let candidate = paths.cacheDir.appendingPathComponent(relativePath, isDirectory: false)
        let validated = try PathGuard.validateContainedURL(
            candidate, within: paths.cacheDir, allowNonexistentLeaf: false,
        )

        let attrs = try FileManager.default.attributesOfItem(atPath: validated.path)
        guard (attrs[.type] as? FileAttributeType) == .typeRegular else {
            throw formatError("Text attachment path is not a regular file.")
        }
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > limit {
            throw formatError("Text attachment exceeds maxBytes (\(limit)).")
        }
        let data = try Data(contentsOf: validated)
        guard data.count <= limit else { throw formatError("Text attachment exceeds maxBytes (\(limit)).") }
        guard !data.contains(0x00) else { throw formatError("Binary NUL byte detected in text attachment.") }

        let decoded: String
        if let utf8 = String(bytes: data, encoding: .utf8) {
            decoded = utf8
        } else {
            let gbRaw = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue),
            )
            guard let gbText = String(data: data, encoding: String.Encoding(rawValue: gbRaw)) else {
                throw formatError("Text attachment is neither valid UTF-8 nor GB18030.")
            }
            decoded = gbText
        }
        return untrustedPrefix + decoded + untrustedSuffix
    }

    // MARK: - Magic-Byte Sniffing & Anti-Spoofing

    private static func rejectSpoofedHTMLOrExecutable(_ data: Data) throws {
        let b = Array(data.prefix(16))
        if b.count >= 4 {
            let magic4 = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
            let forbidden: Set<UInt32> = [
                0xFEED_FACF, 0xCFFA_EDFE, 0xFEED_FACE, 0xCEFA_EDFE, 0xCAFE_BABE, 0xBEBA_FECA, 0x7F45_4C46,
            ]
            if forbidden.contains(magic4) { throw formatError("Rejected executable Mach-O/ELF binary media payload.") }
        }
        if b.count >= 2, b[0] == 0x4D, b[1] == 0x5A { throw formatError("Rejected PE/MZ executable media payload.") }

        let asciiHead = String(bytes: data.prefix(512).map { $0 < 0x80 ? $0 : 0x20 }, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        for marker in ["<!doctype", "<html", "<script", "<svg"] where asciiHead.contains(marker) {
            throw formatError("Rejected spoofed HTML/script payload matching '\(marker)'.")
        }
    }

    private static func sniffSafeFormat(
        data: Data, kind: ChannelAttachmentKind, suggestedFileName: String?, declaredMimeType: String?,
    ) throws -> (ext: String, mime: String) {
        let b = Array(data.prefix(16))
        let isFtyp = b.count >= 12 && b[4 ... 7] == [0x66, 0x74, 0x79, 0x70]
        let brand = isFtyp ? (String(bytes: b[8 ... 11], encoding: .ascii)?.lowercased() ?? "") : ""
        switch kind {
        case .image:
            if b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return ("png", "image/png") }
            if b.starts(with: [0xFF, 0xD8, 0xFF]) { return ("jpg", "image/jpeg") }
            if b.starts(with: [0x47, 0x49, 0x46, 0x38]) { return ("gif", "image/gif") }
            if b.count >= 12, b.starts(with: [0x52, 0x49, 0x46, 0x46]), b[8 ... 11] == [0x57, 0x45, 0x42, 0x50] {
                return ("webp", "image/webp")
            }
            if isFtyp, ["heic", "heix", "hevc", "mif1", "msf1"].contains(brand) { return ("heic", "image/heic") }
            throw formatError("Image bytes do not match allowlisted JPEG/PNG/GIF/WebP/HEIC signatures.")

        case .voice:
            let silk: [UInt8] = [0x23, 0x21, 0x53, 0x49, 0x4C, 0x4B, 0x5F, 0x56, 0x33]
            if b.starts(with: [0x4F, 0x67, 0x67, 0x53]) { return ("ogg", "audio/ogg") }
            if b.count >= 12, b.starts(with: [0x52, 0x49, 0x46, 0x46]), b[8 ... 11] == [0x57, 0x41, 0x56, 0x45] {
                return ("wav", "audio/wav")
            }
            if b.starts(with: [0x49, 0x44, 0x33]) || (b.count >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) {
                return ("mp3", "audio/mpeg")
            }
            if b.count >= 8, b[4 ... 7] == [0x66, 0x74, 0x79, 0x70] { return ("m4a", "audio/mp4") }
            if b.starts(with: [0x23, 0x21, 0x41, 0x4D, 0x52]) { return ("amr", "audio/amr") }
            if b.starts(with: silk) || (b.count >= 10 && b[0] == 0x02 && b[1 ... 9].elementsEqual(silk)) {
                return ("silk", "audio/silk")
            }
            throw formatError("Voice bytes do not match allowlisted OGG/WAV/MP3/M4A/AMR/SILK signatures.")

        case .video:
            if isFtyp { return brand == "qt  " ? ("mov", "video/quicktime") : ("mp4", "video/mp4") }
            if b.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return ("webm", "video/webm") }
            throw formatError("Video bytes do not match allowlisted MP4/MOV/WebM signatures.")

        case .file:
            if b.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D]) { return ("pdf", "application/pdf") }
            guard !data.contains(0x00) else { throw formatError("Rejected unallowlisted binary file attachment.") }
            let rawExt = (suggestedFileName as NSString?)?.pathExtension.lowercased() ?? ""
            let mime = declaredMimeType?.lowercased() ?? ""
            if rawExt == "json" || mime.contains("json") { return ("json", "application/json") }
            if rawExt == "csv" || mime.contains("csv") { return ("csv", "text/csv") }
            if rawExt == "md" || rawExt == "markdown" || mime.contains("markdown") { return ("md", "text/markdown") }
            return ("txt", "text/plain")
        }
    }

    private static func validateAdapterID(_ id: String) throws {
        let invalidScalar = id.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains($0)
        }
        guard !id.isEmpty, id != ".", id != "..", !id.contains(".."), !id.contains("/"), !id.contains("\\"),
              !invalidScalar
        else { throw traversalError("Invalid adapterID '\(id)' for media cache isolation.") }
    }

    private static func atomicWriteMode0600(data: Data, to dest: URL) throws {
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".media.tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw ioError("open temp media file failed (errno=\(errno)).") }
        var renamed = false
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !renamed { _ = Darwin.unlink(tmp.path) }
        }
        guard Darwin.fchmod(fd, mode_t(0o600)) == 0 else { throw ioError("fchmod 0600 failed (errno=\(errno)).") }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 { written += n } else if n == -1, errno == EINTR { continue } else {
                    throw ioError("write media failed (errno=\(errno)).")
                }
            }
        }
        guard Darwin.fsync(fd) == 0 else { throw ioError("fsync media failed (errno=\(errno)).") }
        guard Darwin.close(fd) == 0 else { closed = true; throw ioError("close media failed (errno=\(errno)).") }
        closed = true
        guard Darwin.rename(tmp.path, dest.path) == 0 else { throw ioError("rename media failed (errno=\(errno)).") }
        renamed = true
    }

    private static func formatError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "channel.error.invalid_media",
            diagnosticDetail: detail,
        )
    }

    private static func traversalError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .securityPathTraversal,
            userFacingSummaryKey: "error.security.path_traversal",
            diagnosticDetail: detail,
        )
    }

    private static func ioError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .storagePersistenceFailure,
            userFacingSummaryKey: "error.storage.persistence_failure",
            diagnosticDetail: detail,
        )
    }
}
