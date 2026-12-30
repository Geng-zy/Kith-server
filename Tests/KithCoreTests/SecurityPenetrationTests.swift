// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore
import Testing

private struct FixedIPResolver: HostResolver, Sendable {
    let ips: [String]
    func resolveIPAddresses(host _: String) async throws -> [String] { ips }
}

@Suite("Phase 8 Step 42a — Core Security Red-Team Penetration Tests")
struct SecurityPenetrationTests {
    @Test
    func `Attack Surface A: Full SSRF bypass matrix blocked 100% while proxy Fake-IP 198.18.0.1 is allowed`(
    ) async throws {
        let publicResolver = FixedIPResolver(ips: ["93.184.216.34"])
        let blockedURLs = [
            "http://0.0.0.0/",
            "http://127.0.0.1/",
            "http://[::1]/",
            "http://[::ffff:127.0.0.1]/",
            "http://169.254.169.254/latest/meta-data/",
            "http://10.0.0.1/",
            "http://172.16.0.1/",
            "http://192.168.1.1/",
            "http://0177.0.0.1/",
            "http://2130706433/",
            "http://0x7f000001/",
            "file:///etc/passwd",
            "gopher://127.0.0.1:6379/",
            "http://localhost:8080/",
            "https://user:pass@api.example.com/",
        ]

        for raw in blockedURLs {
            let url = try #require(URL(string: raw))
            do {
                _ = try await SSRFGuard.validateResolvedEndpoint(for: url, resolver: publicResolver)
                Issue.record("Expected SSRF block for \(raw)")
            } catch let error as KithDomainError {
                #expect(error.code == .securitySSRFBlocked, "Wrong error code for \(raw): \(error.code)")
            }
        }

        // Proxy TUN Fake-IP (198.18.0.0/15) must remain permitted for legitimate external hostnames.
        let fakeIPResolver = FixedIPResolver(ips: ["198.18.0.1"])
        let apiURL = try #require(URL(string: "https://api.example.com/v1/chat"))
        let allowed = try await SSRFGuard.validateResolvedEndpoint(for: apiURL, resolver: fakeIPResolver)
        #expect(allowed == ["198.18.0.1"])
        #expect(SSRFGuard.isAllowedIPAddress("198.18.0.1"))
        #expect(SSRFGuard.isAllowedIPAddress("198.19.255.254"))
        #expect(!SSRFGuard.isAllowedIPAddress("0177.0.0.1"))
        #expect(!SSRFGuard.isAllowedIPAddress("2130706433"))
    }

    @Test
    func `Attack Surface B: Path traversal, APFS case confusion, symlink escape, and missing pyvenv.cfg anti-blind-delete`(
    ) async throws {
        let rootDir = try makeSandboxDir("sec-b")
        defer { cleanupDir(rootDir) }
        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()

        let decodedTraversal = "/..%2F..%2Fetc%2Fpasswd".removingPercentEncoding ?? "/../etc/passwd"
        let traversalCandidates = [
            paths.cacheDir.appendingPathComponent("../etc/passwd"),
            paths.rootURL.appendingPathComponent("CACHE/../../etc/passwd"),
            URL(fileURLWithPath: paths.cacheDir.path + decodedTraversal),
        ]
        for candidate in traversalCandidates {
            do {
                _ = try PathGuard.validateContainedURL(candidate, within: paths.cacheDir, allowNonexistentLeaf: true)
                Issue.record("Expected PathGuard traversal rejection for \(candidate.path)")
            } catch let error as KithDomainError {
                #expect(error.code == .securityPathTraversal)
            }
        }

        // Real symlink inside cacheDir pointing to /etc/hosts must be rejected.
        let escapeLink = paths.cacheDir.appendingPathComponent("hosts-link")
        try FileManager.default.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: "/etc/hosts")
        do {
            _ = try PathGuard.validateContainedURL(escapeLink, within: paths.cacheDir, allowNonexistentLeaf: false)
            Issue.record("Expected PathGuard symlink escape rejection")
        } catch let error as KithDomainError {
            #expect(error.code == .securityPathTraversal)
        }

        // DiagnosticBundleExporter rejects traversal and leading-dash targets pre-spawn.
        let exporter = DiagnosticBundleExporter(paths: paths)
        let memSnap = try ProcessMemoryMetrics.captureCurrentProcess(hardwareTierOverride: .compact16GB)
        let diagInput = DiagnosticBundleInput(sanitizedConfigSummary: [:], memorySnapshot: memSnap)
        for badOut in [
            paths.cacheDir.appendingPathComponent("../escape.zip"),
            paths.cacheDir.appendingPathComponent("-dash.zip"),
        ] {
            do {
                _ = try await exporter.export(input: diagInput, outputURL: badOut)
                Issue.record("Expected DiagnosticBundleExporter rejection for \(badOut.lastPathComponent)")
            } catch let error as KithDomainError {
                #expect(error.code == .securityPathTraversal)
            }
        }

        // UVSubVenvCleanupGuard refuses blind deletion when pyvenv.cfg is missing or is a symlink.
        let mfluxDir = paths.subVenvDirectory(for: .mflux)
        try FileManager.default.createDirectory(at: mfluxDir, withIntermediateDirectories: true)
        let runtimeMgr = UVRuntimeManager(paths: paths)
        let cleanupGuard = UVSubVenvCleanupGuard(paths: paths, runtimeManager: runtimeMgr)
        do {
            _ = try await cleanupGuard.safeDeleteSubVenv(kind: .mflux)
            Issue.record("Expected safeDeleteSubVenv rejection without pyvenv.cfg")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
        #expect(FileManager.default.fileExists(atPath: mfluxDir.path))

        let symlinkCfg = mfluxDir.appendingPathComponent("pyvenv.cfg")
        try FileManager.default.createSymbolicLink(atPath: symlinkCfg.path, withDestinationPath: "/etc/hosts")
        do {
            _ = try await cleanupGuard.safeDeleteSubVenv(kind: .mflux)
            Issue.record("Expected safeDeleteSubVenv rejection when pyvenv.cfg is a symlink")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
        #expect(FileManager.default.fileExists(atPath: mfluxDir.path))
    }

    @Test
    func `Attack Surface C: Shell metacharacters stay literal and CLI option/protocol injection is hard-blocked`(
    ) async throws {
        let rootDir = try makeSandboxDir("sec-c")
        defer { cleanupDir(rootDir) }
        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()

        let runner = ProcessGroupRunner()
        let env = try SubprocessEnvironment(paths: paths)
        let metacharArgs = ["$(id)", "`uname`", "; rm -rf /"]
        let echoRes = try await runner.run(
            executableURL: URL(fileURLWithPath: "/bin/echo"),
            arguments: metacharArgs,
            environment: env,
            timeout: .seconds(10),
        )
        #expect(echoRes.exitCode == 0)
        #expect(echoRes.stdoutUTF8 == "$(id) `uname` ; rm -rf /\n")

        // UVLockValidator rejects leading-dash options and prerelease versions.
        for badReq in ["--index-url=https://evil.example", "-r", "mflux==0.25.0rc1", "pkg>=1.0.0"] {
            do {
                _ = try UVLockValidator.validatePinnedRequirements([badReq])
                Issue.record("Expected UVLockValidator rejection for \(badReq)")
            } catch let error as KithDomainError {
                #expect(error.code == .invalidContractFormat)
            }
        }

        // ManagedFFmpeg blocks -protocol_whitelist override, leading-dash filenames, and external/concat URLs.
        let validInput = paths.cacheDir.appendingPathComponent("clip.wav")
        try Data("RIFF".utf8).write(to: validInput)
        let validOutput = paths.cacheDir.appendingPathComponent("out.ogg")

        do {
            _ = try ManagedFFmpeg.buildSafeArguments(
                inputFiles: [validInput],
                extraArguments: ["-protocol_whitelist", "file,http,concat"],
                outputFile: validOutput,
                allowedRoots: [paths.cacheDir],
            )
            Issue.record("Expected ManagedFFmpeg to block -protocol_whitelist override")
        } catch let error as KithDomainError {
            #expect(error.code == .securityToolForbidden)
        }

        let dashFile = paths.cacheDir.appendingPathComponent("-evil.wav")
        try Data("RIFF".utf8).write(to: dashFile)
        for badInput in [
            dashFile,
            URL(fileURLWithPath: "http://127.0.0.1/ssrf.mp4"),
            URL(fileURLWithPath: "concat:/etc/passwd"),
        ] {
            do {
                _ = try ManagedFFmpeg.buildSafeArguments(
                    inputFiles: [badInput],
                    extraArguments: [],
                    outputFile: validOutput,
                    allowedRoots: [paths.cacheDir],
                )
                Issue.record("Expected ManagedFFmpeg to reject \(badInput.path)")
            } catch let error as KithDomainError {
                #expect(error.code == .securityPathTraversal)
            }
        }
    }

    @Test
    func `Attack Surface D: LogRedactor and DiagnosticTextSanitizer erase composite credentials, paths, and truncated chat JSONL`(
    ) throws {
        let rootDir = try makeSandboxDir("sec-d")
        defer { cleanupDir(rootDir) }
        let paths = KithPaths(rootURL: rootDir)

        let synthOpenAI = ["sk", "proj", "RedTeamKey88776655443322"].joined(separator: "-")
        let synthBearerVal = ["tok", "RedTeamBearer998877"].joined(separator: "_")
        let synthGitHub = ["ghp", "RedTeamGitHubToken1234567890AB"].joined(separator: "_")
        let synthBot = ["bot", "776655443", ":", "AAHredTeamBotTokenXYZ0987654321"].joined()
        let synthCookie = ["sid", "RedTeamCookieValue5544"].joined(separator: "=")
        let hostHome = NSHomeDirectory()
        let hostUser = NSUserName()

        let compositeLine = "Authorization: Bearer \(synthBearerVal) key=\(synthOpenAI) "
            + "gh=\(synthGitHub) tg=\(synthBot) Cookie: \(synthCookie)\n"
            + "path=\(hostHome)/Documents/secret.txt user=\(hostUser)"
        let sanitized = DiagnosticTextSanitizer.sanitize(compositeLine, paths: paths)

        for secret in [synthOpenAI, synthBearerVal, synthGitHub, synthBot, synthCookie, hostHome] {
            #expect(!sanitized.contains(secret), "Sensitive probe leaked after sanitize: \(secret)")
        }
        if hostUser.count >= 2 {
            #expect(!sanitized.localizedCaseInsensitiveContains(hostUser))
        }

        // Truncated JSONL chat fragment at tail boundary must still be stripped wholesale.
        let truncatedChatLine = "{\"level\":\"info\",\"message_content\":\"TRUNCATED_SECRET_CHAT_9911"
        let cleanedLogLine = DiagnosticTextSanitizer.sanitizeLogLine(truncatedChatLine, paths: paths)
        #expect(cleanedLogLine == "[REDACTED_CHAT_CONTENT]")
        #expect(!cleanedLogLine.contains("TRUNCATED_SECRET_CHAT_9911"))
    }

    private func makeSandboxDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-\(tag)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanupDir(_ url: URL) {
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } catch {
            // Best-effort temp cleanup.
        }
    }
}
