// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore
import Testing

private struct MockHostResolver: HostResolver, Sendable {
    let mapping: [String: [String]]

    func resolveIPAddresses(host: String) async throws -> [String] {
        mapping[host.lowercased()] ?? []
    }
}

@Suite("LogRedactor, KithLogger & SSRFGuard")
struct LoggingAndSSRFTests {
    private func makeSandbox() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step8b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Issue.record("Failed to clean up temporary directory: \(error)")
            }
        }
    }

    // MARK: - LogRedactor

    @Test
    func `LogRedactor masks headers, keys, query params, and PII in priority order without mangling UUIDs or timestamps`() {
        let fakeGoogleKey = ["AIza", "SyDemoKeyValue1234567890abcdef"].joined()
        let fakeOpenAIKey = ["sk", "live", "AbCdEf1234567890GhIjKl"].joined(separator: "-")
        let fakeGitHubToken = ["ghp", "1234567890AbCdEfGhIjKlMnOpQrSt"].joined(separator: "_")
        let fakeTelegramSecret = "AA" + String(repeating: "x", count: 33)
        let fakeTelegramToken = ["bot123456789", fakeTelegramSecret].joined(separator: ":")

        let input = """
        Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.supersecretpayload.sig123 key=rawKeyValue
        x-goog-api-key: \(fakeGoogleKey)
        Cookie: session_id=abc999; csrf=xyz
        openai=\(fakeOpenAIKey)
        gh=\(fakeGitHubToken)
        tg=\(fakeTelegramToken)
        url=https://api.example.com/v1?key=secretQuery1&access_token=tok999&safe=ok
        json={"apiKey":"jsonSecret888","password":"pw777","model":"deepseek-chat"}
        id=11010519900101123X card=6222021234567890123 phone=13812345678
        ts=1798000000 ms=1798000000123 iso=2026-12-25T23:55:41Z uuid=550e8400-e29b-41d4-a716-446655440000
        """

        let redacted = LogRedactor.redact(input)

        // Priority 1: Authorization Bearer intact template & headers stripped.
        #expect(redacted.contains("Authorization: Bearer [REDACTED]"))
        #expect(!redacted.contains("supersecretpayload"))
        #expect(!redacted.contains(fakeGoogleKey))
        #expect(redacted.contains("Cookie: [REDACTED]"))
        #expect(!redacted.contains("session_id=abc999"))

        // Priority 2 & 3: Keys, tokens, query params, JSON fields redacted.
        #expect(!redacted.contains(fakeOpenAIKey))
        #expect(!redacted.contains(fakeGitHubToken))
        #expect(!redacted.contains(fakeTelegramSecret))
        #expect(!redacted.contains("secretQuery1"))
        #expect(!redacted.contains("tok999"))
        #expect(redacted.contains("safe=ok"))
        #expect(!redacted.contains("jsonSecret888"))
        #expect(!redacted.contains("pw777"))
        #expect(redacted.contains(#""model":"deepseek-chat""#))

        // Priority 4: PII redacted while timestamps and UUID remain intact.
        #expect(!redacted.contains("11010519900101123X"))
        #expect(!redacted.contains("6222021234567890123"))
        #expect(!redacted.contains("13812345678"))
        #expect(redacted.contains("ts=1798000000"))
        #expect(redacted.contains("ms=1798000000123"))
        #expect(redacted.contains("iso=2026-12-25T23:55:41Z"))
        #expect(redacted.contains("uuid=550e8400-e29b-41d4-a716-446655440000"))

        // Metadata redaction masks sensitive keys completely and scrubs values in benign keys.
        let meta = LogRedactor.redactMetadata([
            "Authorization": "Bearer raw-meta-token",
            "apiKey": "plain-meta-key",
            "note": "calling https://host.test?token=inlineTok123",
        ])
        #expect(meta["Authorization"] == "[REDACTED]")
        #expect(meta["apiKey"] == "[REDACTED]")
        #expect(meta["note"]?.contains("inlineTok123") == false)
    }

    // MARK: - KithLogger

    @Test
    func `KithLogger writes 0600 redacted JSONL, prevents plaintext leakage on disk, and rotates over size cap`(
    ) async throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox) }

        let logsDir = sandbox.appendingPathComponent("logs", isDirectory: true)
        let logger = KithLogger(
            logsDirectory: logsDir,
            maxFileBytes: 420,
            maxArchivedFiles: 3,
            minimumLevel: .info,
            emitToOSLog: true,
        )

        let secretBearer = ["bearer", "secret", "token", "never", "on", "disk"].joined(separator: "-")
        let secretMeta = ["sk", "live", "MetaSecretKey999888777"].joined(separator: "-")

        for index in 1 ... 6 {
            try await logger.log(
                level: .info,
                category: "network",
                message: "Request #\(index) Authorization: Bearer \(secretBearer) phone 13900139000",
                metadata: [
                    "apiKey": secretMeta,
                    "requestIndex": "\(index)",
                ],
            )
        }
        try await logger.flush()

        let activeURL = await logger.activeLogFileURL
        let archive1URL = await logger.archivedFileURL(index: 1)

        // Rotation must have occurred given maxFileBytes == 420.
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: activeURL.path))
        #expect(fm.fileExists(atPath: archive1URL.path))

        // Active log file permissions must strictly be 0600.
        let attrs = try fm.attributesOfItem(atPath: activeURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Raw disk bytes across both active and archived files must contain ZERO plaintext secrets.
        for fileURL in [activeURL, archive1URL] {
            let rawText = try String(bytes: Data(contentsOf: fileURL), encoding: .utf8) ?? ""
            #expect(!rawText.contains(secretBearer))
            #expect(!rawText.contains(secretMeta))
            #expect(!rawText.contains("13900139000"))
        }

        // recentEntries retrieves chronological redacted entries.
        let recent = try await logger.recentEntries(limit: 4)
        #expect(recent.count == 4)
        #expect(recent.last?.metadata["requestIndex"] == "6")
        #expect(recent.last?.metadata["apiKey"] == "[REDACTED]")
    }

    // MARK: - SSRFGuard

    @Test
    func `SSRFGuard allows proxy Fake-IP 198.18.0.0/15 and public IPs while blocking all dangerous IPv4/IPv6 ranges`() {
        // Allowed: Proxy TUN Fake-IP (198.18.0.0/15) & public IPv4/IPv6.
        let allowedIPs = [
            "198.18.0.1",
            "198.19.255.254",
            "::ffff:198.18.0.1",
            "1.1.1.1",
            "8.8.8.8",
            "2606:4700:4700::1111",
        ]
        for ip in allowedIPs {
            #expect(SSRFGuard.isAllowedIPAddress(ip) == true, "Expected allowed IP: \(ip)")
        }

        // Hard-blocked IPv4, IPv6, and embedded IPv6 variants.
        let blockedIPs = [
            "0.0.0.0",
            "10.0.0.1",
            "100.64.0.1",
            "127.0.0.1",
            "169.254.169.254",
            "172.16.0.1",
            "172.31.255.254",
            "192.168.1.1",
            "224.0.0.1",
            "240.0.0.1",
            "255.255.255.255",
            "::",
            "::1",
            "fc00::1",
            "fd12:3456:789a::1",
            "fe80::1",
            "fe80::1%en0",
            "ff02::1",
            "::ffff:127.0.0.1",
            "::ffff:10.0.0.1",
            "::ffff:169.254.169.254",
            "::ffff:0:127.0.0.1",
            "64:ff9b::10.0.0.1",
            "64:ff9b:1::1",
            "2002:7f00:0001::1",
            "2001::1",
            "not-an-ip",
            "",
        ]
        for ip in blockedIPs {
            #expect(SSRFGuard.isAllowedIPAddress(ip) == false, "Expected blocked IP: \(ip)")
        }
    }

    @Test
    func `SSRFGuard blocks dangerous URLs, rejects mixed public+private DNS answers, and strips cross-origin redirect headers`(
    ) async throws {
        // Forbidden schemes, credentials, and local hostnames.
        let forbiddenURLs = [
            "file:///etc/passwd",
            "ftp://example.com/resource",
            "https://user:pass@example.com/api",
            "http://localhost/admin",
            "http://printer.local/status",
            "https://metadata.google.internal/computeMetadata/v1/",
        ]
        for raw in forbiddenURLs {
            let url = try #require(URL(string: raw))
            #expect(throws: KithDomainError.self) {
                try SSRFGuard.validateURLSyntax(url)
            }
        }

        // Mixed DNS response containing 1 public IP + 1 private IP MUST be rejected.
        let resolver = MockHostResolver(mapping: [
            "dual-rebind.example": ["1.1.1.1", "10.0.0.5"],
            "clean.example": ["1.1.1.1", "2606:4700:4700::1111"],
            "tun-proxy.example": ["198.18.0.42"],
        ])

        let rebindURL = try #require(URL(string: "https://dual-rebind.example/doc"))
        await #expect(throws: KithDomainError.self) {
            _ = try await SSRFGuard.validateResolvedEndpoint(for: rebindURL, resolver: resolver)
        }

        let cleanURL = try #require(URL(string: "https://clean.example/doc"))
        let cleanIPs = try await SSRFGuard.validateResolvedEndpoint(for: cleanURL, resolver: resolver)
        #expect(cleanIPs == ["1.1.1.1", "2606:4700:4700::1111"])

        let fakeIPURL = try #require(URL(string: "https://tun-proxy.example/article"))
        let fakeIPs = try await SSRFGuard.validateResolvedEndpoint(for: fakeIPURL, resolver: resolver)
        #expect(fakeIPs == ["198.18.0.42"])

        // Redirect header sanitization: cross-origin strips sensitive headers; same-origin preserves them.
        let headers = [
            "Authorization": "Bearer secret",
            "Proxy-Authorization": "Basic abc",
            "Cookie": "sid=1",
            "X-Goog-Api-Key": "AIzaKey",
            "Accept": "application/json",
            "User-Agent": "Kith/1.0",
        ]

        let origin = try #require(URL(string: "https://api.example.com/v1/start"))
        let sameOrigin = try #require(URL(string: "https://api.example.com:443/v1/next"))
        let crossOriginHost = try #require(URL(string: "https://cdn.other.org/file"))
        let crossOriginScheme = try #require(URL(string: "http://api.example.com/v1/downgrade"))

        let kept = SSRFGuard.sanitizeHeadersForRedirect(from: origin, to: sameOrigin, headers: headers)
        #expect(kept.count == headers.count)
        #expect(kept["Authorization"] == "Bearer secret")

        for crossTarget in [crossOriginHost, crossOriginScheme] {
            let stripped = SSRFGuard.sanitizeHeadersForRedirect(from: origin, to: crossTarget, headers: headers)
            #expect(stripped["Authorization"] == nil)
            #expect(stripped["Proxy-Authorization"] == nil)
            #expect(stripped["Cookie"] == nil)
            #expect(stripped["X-Goog-Api-Key"] == nil)
            #expect(stripped["Accept"] == "application/json")
            #expect(stripped["User-Agent"] == "Kith/1.0")
        }
    }

    @Test
    func `KithLogger recentEntries skips a power-loss truncated trailing JSONL line and returns intact entries`(
    ) async throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox) }

        let logsDir = sandbox.appendingPathComponent("logs", isDirectory: true)
        let logger = KithLogger(logsDirectory: logsDir, emitToOSLog: false)
        try await logger.log(level: .info, category: "boot", message: "first intact entry")
        try await logger.log(level: .warning, category: "boot", message: "second intact entry")

        let activeURL = await logger.activeLogFileURL
        let handle = try FileHandle(forWritingTo: activeURL)
        defer {
            do { try handle.close() } catch { Issue.record("Failed closing log handle: \(error)") }
        }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"timestamp":"#.utf8))

        let entries = try await logger.recentEntries(limit: 10)
        #expect(entries.count == 2)
        #expect(entries.map(\.message) == ["first intact entry", "second intact entry"])
    }

    @Test
    func `SystemDNSResolver resolves hosts asynchronously off cooperative threads`() async throws {
        let resolver = SystemDNSResolver()
        let results: [[String]] = try await withThrowingTaskGroup(of: [String].self) { group in
            for _ in 0 ..< 4 {
                group.addTask {
                    try await resolver.resolveIPAddresses(host: "localhost")
                }
            }
            var collected: [[String]] = []
            for try await ips in group {
                collected.append(ips)
            }
            return collected
        }
        #expect(results.count == 4)
        for loopbackIPs in results {
            #expect(!loopbackIPs.isEmpty)
            #expect(loopbackIPs.contains("127.0.0.1") || loopbackIPs.contains("::1"))
        }

        // Empty host deterministically fails POSIX getaddrinfo even behind TUN Fake-IP proxies.
        await #expect(throws: KithDomainError.self) {
            _ = try await resolver.resolveIPAddresses(host: "")
        }
    }
}
