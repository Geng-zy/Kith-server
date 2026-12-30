// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
@testable import KithCore
import Testing

private struct StaticPublicHostResolver: HostResolver {
    let ipMap: [String: [String]]

    func resolveIPAddresses(host: String) async throws -> [String] {
        ipMap[host.lowercased()] ?? ["140.82.114.6"]
    }
}

private actor MockReleaseTransport: ReleaseUpdateTransport {
    private var responses: [ReleaseHTTPResponse]
    private(set) var visitedURLs: [URL] = []

    init(responses: [ReleaseHTTPResponse]) { self.responses = responses }

    func fetch(
        url: URL,
        headers _: [String: String],
        timeoutSeconds _: TimeInterval,
        maxBodyBytes _: Int,
    ) async throws -> ReleaseHTTPResponse {
        visitedURLs.append(url)
        guard !responses.isEmpty else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "error.release.mock_empty",
                diagnosticDetail: "No stubbed responses left.",
            )
        }
        return responses.removeFirst()
    }

    func recordedURLs() -> [URL] { visitedURLs }
}

@Suite("Phase 9 Step 43a — ReleaseUpdateChecker")
struct ReleaseUpdateCheckerTests {
    private let publicResolver = StaticPublicHostResolver(ipMap: [:])

    @Test
    func `SemanticVersion strictly parses and compares stable MAJOR.MINOR.PATCH only`() throws {
        let v100 = try #require(SemanticVersion(parsing: "1.0.0"))
        let v129 = try #require(SemanticVersion(parsing: "v1.2.9"))
        let v1100 = try #require(SemanticVersion(parsing: "V1.10.0"))
        #expect(v100.description == "1.0.0")
        #expect(v100 < v129)
        #expect(v129 < v1100)

        for bad in [
            "",
            "1.0",
            "1.0.0.1",
            "vv1.0.0",
            "1.0.0-rc.1",
            "v1.0.0-beta",
            "1.0.0-alpha.1",
            "1.0.0+2026",
            "01.2.3",
            "-1.0.0",
        ] {
            #expect(SemanticVersion(parsing: bad) == nil, "Expected rejection for '\(bad)'")
        }
    }

    @Test
    func `Returns updateAvailable with brew upgrade command when newer stable release exists`() async throws {
        let body = Data(
            """
            {"tag_name":"v1.2.0","html_url":"https://github.com/Geng-zy/Kith-server/releases/tag/v1.2.0","draft":false,"prerelease":false,"published_at":"2026-12-30T00:00:00Z"}
            """.utf8,
        )
        let checker = ReleaseUpdateChecker(
            transport: MockReleaseTransport(responses: [ReleaseHTTPResponse(statusCode: 200, body: body)]),
            resolver: publicResolver,
        )
        let current = try SemanticVersion(major: 1, minor: 0, patch: 0)
        let status = try await checker.checkForUpdate(currentVersion: current)
        let expected = try ReleaseUpdateNotice(
            currentVersion: current,
            latestVersion: SemanticVersion(major: 1, minor: 2, patch: 0),
            releaseURL: #require(URL(string: "https://github.com/Geng-zy/Kith-server/releases/tag/v1.2.0")),
            upgradeCommand: "brew upgrade --cask kith",
            publishedAt: "2026-12-30T00:00:00Z",
        )
        #expect(status == .updateAvailable(expected))
    }

    @Test
    func `Returns upToDate for equal, older, prerelease, draft, or non-SemVer tags`() async throws {
        let current = try SemanticVersion(major: 1, minor: 2, patch: 0)
        let cases: [(tag: String, draft: Bool, prerelease: Bool)] = [
            ("v1.2.0", false, false),
            ("v1.1.9", false, false),
            ("v2.0.0", false, true),
            ("v2.0.0", true, false),
            ("v2.0.0-rc.1", false, false),
        ]
        for entry in cases {
            let body = Data(
                """
                {"tag_name":"\(entry.tag)","html_url":"https://github.com/Geng-zy/Kith-server/releases/tag/\(entry.tag)","draft":\(entry.draft),"prerelease":\(entry.prerelease)}
                """.utf8,
            )
            let checker = ReleaseUpdateChecker(
                transport: MockReleaseTransport(responses: [ReleaseHTTPResponse(statusCode: 200, body: body)]),
                resolver: publicResolver,
            )
            #expect(try await checker.checkForUpdate(currentVersion: current) == .upToDate(currentVersion: current))
        }
    }

    @Test
    func `Rejects malformed JSON, non-200 HTTP, non-HTTPS html_url, and >256 KiB payloads`() async throws {
        let current = try SemanticVersion(major: 1, minor: 0, patch: 0)
        let invalidCases: [(ReleaseHTTPResponse, KithErrorCode, Bool)] = [
            (ReleaseHTTPResponse(statusCode: 200, body: Data("{bad".utf8)), .invalidContractFormat, false),
            (ReleaseHTTPResponse(statusCode: 503, body: Data()), .providerUnavailable, true),
            (
                ReleaseHTTPResponse(
                    statusCode: 200,
                    body: Data(
                        #"{"tag_name":"v1.5.0","html_url":"http://github.com/Geng-zy/Kith-server/releases/tag/v1.5.0","draft":false,"prerelease":false}"#
                            .utf8,
                    ),
                ),
                .invalidContractFormat,
                false,
            ),
            (
                ReleaseHTTPResponse(statusCode: 200, body: Data(
                    repeating: 0x20,
                    count: ReleaseUpdateChecker.defaultMaxBodyBytes + 1,
                )),
                .invalidContractFormat,
                false,
            ),
        ]
        for (response, expectedCode, expectedRetryable) in invalidCases {
            let checker = ReleaseUpdateChecker(
                transport: MockReleaseTransport(responses: [response]),
                resolver: publicResolver,
            )
            do {
                _ = try await checker.checkForUpdate(currentVersion: current)
                Issue.record("Expected error code \(expectedCode).")
            } catch let err as KithDomainError {
                #expect(err.code == expectedCode)
                #expect(err.isRetryable == expectedRetryable)
            }
        }
    }

    @Test
    func `Blocks redirects to loopback 127.0.0.1 and downgraded http:// via real SSRFGuard`() async throws {
        let current = try SemanticVersion(major: 1, minor: 0, patch: 0)
        for badLocation in [
            "https://127.0.0.1/releases/latest",
            "http://api.github.com/repos/Geng-zy/Kith-server/releases/latest",
        ] {
            let redirect = ReleaseHTTPResponse(statusCode: 302, headers: ["Location": badLocation], body: Data())
            let transport = MockReleaseTransport(responses: [redirect])
            let checker = ReleaseUpdateChecker(transport: transport, resolver: publicResolver)
            do {
                _ = try await checker.checkForUpdate(currentVersion: current)
                Issue.record("Expected SSRF/HTTP redirect '\(badLocation)' to be blocked.")
            } catch let err as KithDomainError {
                #expect(err.code == .securitySSRFBlocked)
            }
            #expect(await transport.recordedURLs().count == 1)
        }
    }
}
