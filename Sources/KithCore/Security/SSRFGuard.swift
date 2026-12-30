// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts

/// Pluggable DNS resolver abstraction enabling deterministic unit testing of SSRF rules.
public protocol HostResolver: Sendable {
    func resolveIPAddresses(host: String) async throws -> [String]
}

/// Default POSIX `getaddrinfo` host resolver returning numeric IPv4/IPv6 strings.
public struct SystemDNSResolver: HostResolver, Sendable {
    public init() {}

    public func resolveIPAddresses(host: String) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let addresses = try Self.resolveSynchronously(host: host)
                    continuation.resume(returning: addresses)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func resolveSynchronously(host: String) throws -> [String] {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil,
        )
        var resultList: UnsafeMutablePointer<addrinfo>?
        let rc = Darwin.getaddrinfo(host, nil, &hints, &resultList)
        guard rc == 0, let first = resultList else {
            throw KithDomainError(
                code: .securitySSRFBlocked,
                userFacingSummaryKey: "error.security.ssrf_dns_failed",
                diagnosticDetail: "DNS resolution failed for host '\(host)' (gai=\(rc)).",
            )
        }
        defer { Darwin.freeaddrinfo(first) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            if let sockaddrPtr = current.pointee.ai_addr {
                let family = Int32(sockaddrPtr.pointee.sa_family)
                if family == AF_INET {
                    var addr4 = sockaddrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                        $0.pointee.sin_addr
                    }
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if Darwin.inet_ntop(AF_INET, &addr4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                        if let ip = String(bytes: bytes, encoding: .utf8), !addresses.contains(ip) {
                            addresses.append(ip)
                        }
                    }
                } else if family == AF_INET6 {
                    var addr6 = sockaddrPtr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                        $0.pointee.sin6_addr
                    }
                    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    if Darwin.inet_ntop(AF_INET6, &addr6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                        let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                        if let ip = String(bytes: bytes, encoding: .utf8), !addresses.contains(ip) {
                            addresses.append(ip)
                        }
                    }
                }
            }
            cursor = current.pointee.ai_next
        }
        return addresses
    }
}

/// Full IPv4/IPv6 SSRF guard with explicit proxy Fake-IP (`198.18.0.0/15`) allowlist
/// and cross-origin redirect credential-header stripping.
public enum SSRFGuard: Sendable {
    private static let redirectSensitiveHeaders: Set<String> = [
        "authorization",
        "proxy-authorization",
        "cookie",
        "x-goog-api-key",
    ]

    /// Validates URL scheme (`http`/`https` only), rejects control chars, embedded credentials,
    /// empty host, and obvious local-reserved hostnames (`localhost`, `.local`, `.internal`).
    @discardableResult
    public static func validateURLSyntax(_ url: URL) throws -> String {
        let raw = url.absoluteString
        let hasControl = raw.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
        guard !hasControl else {
            throw ssrfError("URL contains forbidden control characters.")
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            throw ssrfError("Only http and https URL schemes are allowed.")
        }

        guard url.user == nil, url.password == nil,
              components.user == nil, components.password == nil
        else {
            throw ssrfError("Embedded credentials (user:pass@host) in URL are forbidden.")
        }

        guard let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty
        else {
            throw ssrfError("URL host must not be empty.")
        }

        var normalizedHost = rawHost.lowercased()
        while normalizedHost.hasSuffix(".") {
            normalizedHost.removeLast()
        }
        guard !normalizedHost.isEmpty else {
            throw ssrfError("Normalized URL host is empty.")
        }

        if normalizedHost == "localhost"
            || normalizedHost.hasSuffix(".localhost")
            || normalizedHost.hasSuffix(".local")
            || normalizedHost.hasSuffix(".internal")
            || normalizedHost.hasSuffix(".localhost.localdomain") {
            throw ssrfError("Local or internal reserved hostname '\(normalizedHost)' is blocked.")
        }

        return normalizedHost
    }

    /// Evaluates an IPv4 or IPv6 address string via POSIX `inet_pton`.
    /// Explicitly allows proxy Fake-IP `198.18.0.0/15`, and blocks all loopback, private,
    /// link-local, CGNAT, cloud metadata, multicast, reserved, ULA, and embedded IPv6 variants.
    public static func isAllowedIPAddress(_ addressString: String) -> Bool {
        var cleaned = addressString.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("["), cleaned.hasSuffix("]") {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        guard !cleaned.isEmpty, !cleaned.contains("%") else {
            return false
        }

        if isCanonicalDecimalIPv4(cleaned) {
            var v4 = in_addr()
            if Darwin.inet_pton(AF_INET, cleaned, &v4) == 1 {
                return isAllowedIPv4(UInt32(bigEndian: v4.s_addr))
            }
            return false
        }

        // Reject all non-canonical IPv4 notations (octal `0177.0.0.1`, integer `2130706433`,
        // hex `0x7f000001`, short `127.1`) to eliminate inet_pton vs inet_aton parser differentials.
        if parseNonCanonicalIPv4(cleaned) != nil {
            return false
        }

        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleaned, &v6) == 1 {
            let bytes: [UInt8] = withUnsafeBytes(of: &v6) { Array($0) }
            guard bytes.count == 16 else { return false }
            return isAllowedIPv6(bytes)
        }

        return false
    }

    /// Validates URL syntax and ensures EVERY resolved IP address passes `isAllowedIPAddress`.
    public static func validateResolvedEndpoint(
        for url: URL,
        resolver: any HostResolver = SystemDNSResolver(),
    ) async throws -> [String] {
        let host = try validateURLSyntax(url)

        if isIPLiteral(host) {
            guard isAllowedIPAddress(host) else {
                throw ssrfError("Direct IP target '\(host)' is blocked by SSRF policy.")
            }
            return [host]
        }

        let resolvedIPs = try await resolver.resolveIPAddresses(host: host)
        guard !resolvedIPs.isEmpty else {
            throw ssrfError("DNS resolved zero IP addresses for '\(host)'.")
        }

        for ip in resolvedIPs {
            guard isAllowedIPAddress(ip) else {
                throw ssrfError("Resolved IP '\(ip)' for host '\(host)' is blocked by SSRF policy.")
            }
        }
        return resolvedIPs
    }

    /// Strips sensitive credential headers when redirecting across origin boundaries (scheme/host/port).
    public static func sanitizeHeadersForRedirect(
        from originalURL: URL,
        to targetURL: URL,
        headers: [String: String],
    ) -> [String: String] {
        if isSameOrigin(originalURL, targetURL) {
            return headers
        }
        return headers.filter { key, _ in
            !redirectSensitiveHeaders.contains(key.lowercased())
        }
    }

    // MARK: - Binary IPv4 / IPv6 Network Rules

    private static func isAllowedIPv4(_ ip: UInt32) -> Bool {
        // Explicit allowlist: proxy TUN Fake-IP range 198.18.0.0/15 (198.18.0.0 - 198.19.255.255).
        if (ip & 0xFFFE_0000) == 0xC612_0000 {
            return true
        }

        // Hard-blocked IPv4 networks.
        if (ip & 0xFF00_0000) == 0x0000_0000 { return false } // 0.0.0.0/8
        if (ip & 0xFF00_0000) == 0x0A00_0000 { return false } // 10.0.0.0/8
        if (ip & 0xFFC0_0000) == 0x6440_0000 { return false } // 100.64.0.0/10 (CGNAT)
        if (ip & 0xFF00_0000) == 0x7F00_0000 { return false } // 127.0.0.0/8 (Loopback)
        if (ip & 0xFFFF_0000) == 0xA9FE_0000 { return false } // 169.254.0.0/16 (Link-Local & Cloud Metadata)
        if (ip & 0xFFF0_0000) == 0xAC10_0000 { return false } // 172.16.0.0/12
        if (ip & 0xFFFF_FF00) == 0xC000_0000 { return false } // 192.0.0.0/24 (IETF Protocol)
        if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return false } // 192.168.0.0/16
        if (ip & 0xF000_0000) == 0xE000_0000 { return false } // 224.0.0.0/4 (Multicast)
        if (ip & 0xF000_0000) == 0xF000_0000 { return false } // 240.0.0.0/4 (Reserved & Broadcast)
        return true
    }

    private static func isAllowedIPv6(_ b: [UInt8]) -> Bool {
        let allZeroPrefix12 = b[0 ..< 12].allSatisfy { $0 == 0 }
        // :: (unspecified), ::1 (loopback), and deprecated IPv4-compatible ::/96
        if allZeroPrefix12 {
            return false
        }

        // ULA fc00::/7, Link-Local fe80::/10, deprecated Site-Local fec0::/10, Multicast ff00::/8
        if (b[0] & 0xFE) == 0xFC { return false }
        if b[0] == 0xFE, (b[1] & 0xC0) == 0x80 { return false }
        if b[0] == 0xFE, (b[1] & 0xC0) == 0xC0 { return false }
        if b[0] == 0xFF { return false }

        // IPv4-mapped ::ffff:0:0/96 -> unpack embedded IPv4 and apply IPv4 rules (preserving Fake-IP allowlist).
        if b[0 ..< 10].allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF {
            return isAllowedIPv4(packIPv4(b[12], b[13], b[14], b[15]))
        }

        // IPv4-translated ::ffff:0:0:0/96 -> hard block.
        if b[0 ..< 8].allSatisfy({ $0 == 0 }), b[8] == 0xFF, b[9] == 0xFF, b[10] == 0, b[11] == 0 {
            return false
        }

        // NAT64 well-known 64:ff9b::/96 -> unpack embedded IPv4; NAT64 local-use 64:ff9b:1::/48 -> hard block.
        if b[0] == 0x00, b[1] == 0x64, b[2] == 0xFF, b[3] == 0x9B {
            if b[4] == 0x00, b[5] == 0x01 {
                return false
            }
            if b[4 ..< 12].allSatisfy({ $0 == 0 }) {
                return isAllowedIPv4(packIPv4(b[12], b[13], b[14], b[15]))
            }
        }

        // 6to4 2002::/16 -> unpack embedded IPv4 from bytes 2..5.
        if b[0] == 0x20, b[1] == 0x02 {
            return isAllowedIPv4(packIPv4(b[2], b[3], b[4], b[5]))
        }

        // Teredo 2001::/32 and documentation 2001:db8::/32 -> hard block.
        if b[0] == 0x20, b[1] == 0x01 {
            if (b[2] == 0x00 && b[3] == 0x00) || (b[2] == 0x0D && b[3] == 0xB8) {
                return false
            }
        }

        return true
    }

    private static func packIPv4(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> UInt32 {
        (UInt32(b0) << 24) | (UInt32(b1) << 16) | (UInt32(b2) << 8) | UInt32(b3)
    }

    private static func isIPLiteral(_ host: String) -> Bool {
        var cleaned = host
        if cleaned.hasPrefix("["), cleaned.hasSuffix("]") {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleaned, &v4) == 1 { return true }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleaned, &v6) == 1 { return true }
        return parseNonCanonicalIPv4(cleaned) != nil
    }

    private static func isCanonicalDecimalIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3,
                  part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber)
            else { return false }
            if part.count > 1, part.first == "0" { return false }
            guard let val = Int(part), val >= 0, val <= 255 else { return false }
        }
        return true
    }

    /// Parses legacy/obfuscated IPv4 literals (octal `0177.0.0.1`, integer `2130706433`, hex `0x7f000001`,
    /// short `127.1`) so SSRF checks block them deterministically before DNS resolution.
    private static func parseNonCanonicalIPv4(_ host: String) -> UInt32? {
        guard !host.isEmpty,
              host.unicodeScalars.allSatisfy({ scalar in
                  let v = scalar.value
                  return (v >= 0x30 && v <= 0x39) || (v >= 0x61 && v <= 0x66) || (v >= 0x41 && v <= 0x46)
                      || scalar == "x" || scalar == "X" || scalar == "."
              })
        else { return nil }
        var addr = in_addr()
        guard Darwin.inet_aton(host, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    private static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lc = URLComponents(url: lhs, resolvingAgainstBaseURL: true),
              let rc = URLComponents(url: rhs, resolvingAgainstBaseURL: true),
              let ls = lc.scheme?.lowercased(),
              let rs = rc.scheme?.lowercased(),
              let lh = lc.host?.lowercased(),
              let rh = rc.host?.lowercased()
        else {
            return false
        }
        let lp = lc.port ?? (ls == "https" ? 443 : (ls == "http" ? 80 : -1))
        let rp = rc.port ?? (rs == "https" ? 443 : (rs == "http" ? 80 : -1))
        return ls == rs && lh == rh && lp == rp
    }

    private static func ssrfError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .securitySSRFBlocked,
            userFacingSummaryKey: "error.security.ssrf_blocked",
            diagnosticDetail: detail,
        )
    }
}
