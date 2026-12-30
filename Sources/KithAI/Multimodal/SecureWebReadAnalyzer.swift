// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreFoundation
import CryptoKit
import Foundation
import KithContracts
import KithCore

/// Sliding-window per-session rate limiter preventing `web_read` request storms.
public actor WebReadRateLimiter {
    public let maxRequestsPerWindow: Int
    public let windowSeconds: TimeInterval
    private let clock: @Sendable () -> Date
    private var timestampsBySession: [String: [Date]] = [:]

    public init(
        maxRequestsPerWindow: Int = 10,
        windowSeconds: TimeInterval = 60,
        clock: @escaping @Sendable () -> Date = { Date() },
    ) {
        self.maxRequestsPerWindow = max(1, maxRequestsPerWindow)
        self.windowSeconds = max(1, windowSeconds.isFinite ? windowSeconds : 60)
        self.clock = clock
    }

    public func checkAndRecord(sessionID: String) throws {
        let now = clock()
        let cutoff = now.addingTimeInterval(-windowSeconds)
        var history = (timestampsBySession[sessionID] ?? []).filter { $0 >= cutoff }
        guard history.count < maxRequestsPerWindow else {
            timestampsBySession[sessionID] = history
            throw KithDomainError(
                code: .rateLimited,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "web_read rate limit exceeded for session '\(sessionID)' (max \(maxRequestsPerWindow) per \(Int(windowSeconds))s).",
                isRetryable: true,
            )
        }
        history.append(now)
        timestampsBySession[sessionID] = history
    }
}

/// O(N) single-pass HTML sanitizer with native macOS GB18030 decoding, surrogate filtering,
/// 6000-character soft truncation, and per-call random Nonce untrusted-content fencing.
public enum HTMLContentSanitizer: Sendable {
    public static let maxExtractedChars = 6000
    public static let fenceTagName = "untrusted_web_content"

    /// Decodes HTML bytes honoring UTF-8 and legacy Chinese GBK/GB2312/GB18030 pages without mojibake.
    public static func decodeHTMLBytes(
        _ data: Data,
        contentTypeHeader: String? = nil,
    ) -> (text: String, encodingName: String) {
        let headerLower = (contentTypeHeader ?? "").lowercased()
        let asciiHead = String(bytes: data.prefix(2048).map { $0 < 0x80 ? $0 : 0x20 }, encoding: .ascii)?
            .lowercased() ?? ""
        let declaresGB = containsGBCharset(headerLower) || containsGBCharset(asciiHead)

        let gbEncoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue),
            ),
        )

        if declaresGB, let decodedGB = String(data: data, encoding: gbEncoding) {
            return (decodedGB, "gb18030")
        }
        if let decodedUTF8 = String(bytes: data, encoding: .utf8) {
            return (decodedUTF8, "utf-8")
        }
        if let decodedGB = String(data: data, encoding: gbEncoding) {
            return (decodedGB, "gb18030")
        }
        return (String(data: data, encoding: .isoLatin1) ?? "", "iso-8859-1")
    }

    /// Strict O(N) single-pass state machine stripping `<script>`/`<style>`/`<noscript>`/comments/tags,
    /// decoding HTML entities while filtering UTF-16 surrogates (`0xD800...0xDFFF`), and soft-truncating.
    public static func sanitizeHTMLToPlainText(
        _ html: String,
        maxChars: Int = HTMLContentSanitizer.maxExtractedChars,
    ) -> (text: String, wasTruncated: Bool) {
        let chars = Array(html)
        let n = chars.count
        var output = ""
        output.reserveCapacity(min(n, maxChars + 64))

        var i = 0
        var skippingTag: String?
        var lastWasSpace = true

        func appendSafeScalar(_ scalar: UnicodeScalar) {
            let v = scalar.value
            if v >= 0xD800, v <= 0xDFFF { return }
            if v < 0x20, v != 0x09, v != 0x0A { return }
            if v == 0x7F || (v >= 0x80 && v <= 0x9F) { return }
            if scalar == " " || scalar == "\t" || scalar == "\r" || scalar == "\n" {
                if !lastWasSpace {
                    output.append(scalar == "\n" ? "\n" : " ")
                    lastWasSpace = true
                }
            } else {
                output.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }

        while i < n {
            if let skip = skippingTag {
                if chars[i] == "<", i + 1 < n, chars[i + 1] == "/" {
                    var j = i + 2
                    var tagName = ""
                    while j < n, chars[j].isLetter { tagName.append(chars[j].lowercased()); j += 1 }
                    if tagName == skip {
                        while j < n, chars[j] != ">" { j += 1 }
                        i = min(n, j + 1)
                        skippingTag = nil
                        continue
                    }
                }
                i += 1
                continue
            }

            if chars[i] == "<" {
                // Skip HTML comments <!-- ... -->
                if i + 3 < n, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                    i += 4
                    while i + 2 < n, !(chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">") { i += 1 }
                    i = min(n, i + 3)
                    continue
                }
                var j = i + 1
                let isClosing = j < n && chars[j] == "/"
                if isClosing { j += 1 }
                var tagName = ""
                while j < n, chars[j].isLetter || chars[j].isNumber {
                    tagName.append(chars[j].lowercased())
                    j += 1
                }
                while j < n, chars[j] != ">" { j += 1 }
                i = min(n, j + 1)

                if !isClosing, tagName == "script" || tagName == "style" || tagName == "noscript" {
                    skippingTag = tagName
                } else if !lastWasSpace {
                    output.append(" ")
                    lastWasSpace = true
                }
                continue
            }

            if chars[i] == "&" {
                let (decoded, consumed) = decodeHTMLEntity(chars: chars, start: i)
                if let decoded {
                    for scalar in decoded.unicodeScalars { appendSafeScalar(scalar) }
                    i += consumed
                    continue
                }
            }

            for scalar in String(chars[i]).unicodeScalars {
                appendSafeScalar(scalar)
            }
            i += 1
        }

        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return SubtitleTextCleaner.softTruncate(trimmed, maxChars: maxChars)
    }

    /// Wraps untrusted web text in a freshly generated 128-bit random Nonce fence, neutralizing literal closing tags.
    public static func wrapInUntrustedFence(_ text: String, nonce: String? = nil) -> (fenced: String, nonce: String) {
        let token = nonce ?? generateRandomNonce()
        let neutralized = text
            .replacingOccurrences(of: "</\(fenceTagName)", with: "&lt;/\(fenceTagName)", options: [.caseInsensitive])
            .replacingOccurrences(of: "<\(fenceTagName)", with: "&lt;\(fenceTagName)", options: [.caseInsensitive])
        let fenced = "<\(fenceTagName) nonce=\"\(token)\">\n\(neutralized)\n</\(fenceTagName) nonce=\"\(token)\">"
        return (fenced, token)
    }

    public static func generateRandomNonce() -> String {
        let key = SymmetricKey(size: .bits128)
        return key.withUnsafeBytes { raw in
            raw.map { String(format: "%02x", $0) }.joined()
        }
    }

    private static func containsGBCharset(_ text: String) -> Bool {
        text.contains("charset=gbk")
            || text.contains("charset=\"gbk")
            || text.contains("charset=gb2312")
            || text.contains("charset=\"gb2312")
            || text.contains("charset=gb18030")
            || text.contains("charset=\"gb18030")
    }

    private static func decodeHTMLEntity(chars: [Character], start: Int) -> (String?, Int) {
        let maxEnd = min(chars.count, start + 12)
        var semiIdx: Int?
        for idx in (start + 1) ..< maxEnd {
            if chars[idx] == ";" { semiIdx = idx; break }
            if chars[idx] == " " || chars[idx] == "<" || chars[idx] == "&" { return (nil, 0) }
        }
        guard let end = semiIdx else { return (nil, 0) }
        let body = String(chars[(start + 1) ..< end])
        let consumed = end - start + 1
        switch body.lowercased() {
        case "amp": return ("&", consumed)
        case "lt": return ("<", consumed)
        case "gt": return (">", consumed)
        case "quot": return ("\"", consumed)
        case "apos", "#39": return ("'", consumed)
        case "nbsp": return (" ", consumed)
        default:
            if body.hasPrefix("#") {
                let numStr = String(body.dropFirst())
                let value: UInt32? = if numStr.lowercased().hasPrefix("x") {
                    UInt32(numStr.dropFirst(), radix: 16)
                } else {
                    UInt32(numStr, radix: 10)
                }
                if let v = value, !(v >= 0xD800 && v <= 0xDFFF), let scalar = UnicodeScalar(v) {
                    return (String(scalar), consumed)
                }
            }
            return (nil, 0)
        }
    }
}

/// Output returned by `SecureWebReadAnalyzer.read`.
public struct WebReadResult: Sendable, Equatable {
    public let finalURL: URL
    public let detectedEncoding: String
    public let fencedContent: String
    public let fenceNonce: String
    public let wasTruncated: Bool

    public init(
        finalURL: URL,
        detectedEncoding: String,
        fencedContent: String,
        fenceNonce: String,
        wasTruncated: Bool,
    ) {
        self.finalURL = finalURL
        self.detectedEncoding = detectedEncoding
        self.fencedContent = fencedContent
        self.fenceNonce = fenceNonce
        self.wasTruncated = wasTruncated
    }
}

/// SSRF-hardened `web_read` fetcher verifying every redirect hop through `SSRFGuard`,
/// decoding UTF-8/GB18030, sanitizing HTML in O(N), fencing output with random Nonces, and rate-limiting per session.
public struct SecureWebReadAnalyzer: Sendable {
    public static let maxResponseBytes = 5 * 1024 * 1024
    public static let maxRedirectHops = 5

    private let transport: any CloudImageHTTPTransport
    private let resolver: any HostResolver
    private let rateLimiter: WebReadRateLimiter

    public init(
        transport: any CloudImageHTTPTransport = URLSessionCloudImageHTTPTransport(),
        resolver: any HostResolver = SystemDNSResolver(),
        rateLimiter: WebReadRateLimiter = WebReadRateLimiter(),
    ) {
        self.transport = transport
        self.resolver = resolver
        self.rateLimiter = rateLimiter
    }

    public func read(
        url: URL,
        sessionID: String,
        maxChars: Int = HTMLContentSanitizer.maxExtractedChars,
    ) async throws -> WebReadResult {
        try await rateLimiter.checkAndRecord(sessionID: sessionID)

        var currentURL = url
        var headers = ["Accept": "text/html,text/plain;q=0.9,*/*;q=0.1"]

        for _ in 0 ... Self.maxRedirectHops {
            _ = try await SSRFGuard.validateResolvedEndpoint(for: currentURL, resolver: resolver)
            var request = URLRequest(url: currentURL)
            request.httpMethod = "GET"
            request.allHTTPHeaderFields = headers

            let response = try await transport.send(
                request,
                timeoutSeconds: 20,
                maxResponseBytes: Self.maxResponseBytes,
            )

            if [301, 302, 303, 307, 308].contains(response.statusCode),
               let location = response.headerValue(named: "Location"),
               let nextURL = URL(string: location, relativeTo: currentURL)?.absoluteURL {
                headers = SSRFGuard.sanitizeHeadersForRedirect(from: currentURL, to: nextURL, headers: headers)
                currentURL = nextURL
                continue
            }

            guard (200 ... 299).contains(response.statusCode) else {
                throw KithDomainError(
                    code: .providerUnavailable,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "web_read failed with HTTP \(response.statusCode).",
                    isRetryable: response.statusCode >= 500,
                )
            }

            let (decodedText, encodingName) = HTMLContentSanitizer.decodeHTMLBytes(
                response.body,
                contentTypeHeader: response.headerValue(named: "Content-Type"),
            )
            let (plainText, wasTruncated) = HTMLContentSanitizer.sanitizeHTMLToPlainText(
                decodedText,
                maxChars: maxChars,
            )
            let (fenced, nonce) = HTMLContentSanitizer.wrapInUntrustedFence(plainText)
            return WebReadResult(
                finalURL: currentURL,
                detectedEncoding: encodingName,
                fencedContent: fenced,
                fenceNonce: nonce,
                wasTruncated: wasTruncated,
            )
        }

        throw KithDomainError(
            code: .securitySSRFBlocked,
            userFacingSummaryKey: "error.security.ssrf_blocked",
            diagnosticDetail: "web_read exceeded maximum redirect hops (\(Self.maxRedirectHops)).",
        )
    }
}
