// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Strict `MAJOR.MINOR.PATCH` semantic version rejecting prerelease and build-metadata suffixes.
public struct SemanticVersion: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int, minor: Int, patch: Int

    public init(major: Int, minor: Int, patch: Int) throws {
        guard major >= 0, minor >= 0, patch >= 0 else {
            throw ReleaseUpdateChecker.err(.invalidContractFormat, "error.release.invalid_version", "Negative version.")
        }
        (self.major, self.minor, self.patch) = (major, minor, patch)
    }

    public init?(parsing raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains("-"), !s.contains("+") else { return nil }
        let body: Substring = (s.hasPrefix("v") || s.hasPrefix("V")) ? s.dropFirst() : s[...]
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.allSatisfy({ $0.isASCII && $0.isNumber }), !(p.count > 1 && p.first == "0"),
                  let val = Int(p), val >= 0 else { return nil }
            nums.append(val)
        }
        (major, minor, patch) = (nums[0], nums[1], nums[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Non-intrusive update notification surfaced to the user (zero auto-download or binary execution).
public struct ReleaseUpdateNotice: Equatable, Sendable {
    public static let defaultUpgradeCommand = "brew upgrade --cask kith"
    public let currentVersion: SemanticVersion, latestVersion: SemanticVersion
    public let releaseURL: URL, upgradeCommand: String, publishedAt: String?

    public init(
        currentVersion: SemanticVersion, latestVersion: SemanticVersion, releaseURL: URL,
        upgradeCommand: String = ReleaseUpdateNotice.defaultUpgradeCommand, publishedAt: String? = nil,
    ) {
        (self.currentVersion, self.latestVersion, self.releaseURL) = (currentVersion, latestVersion, releaseURL)
        (self.upgradeCommand, self.publishedAt) = (upgradeCommand, publishedAt)
    }
}

public enum ReleaseUpdateStatus: Equatable, Sendable {
    case upToDate(currentVersion: SemanticVersion)
    case updateAvailable(ReleaseUpdateNotice)
}

public struct ReleaseHTTPResponse: Equatable, Sendable {
    public let statusCode: Int, headers: [String: String], body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data) {
        (self.statusCode, self.headers, self.body) = (statusCode, headers, body)
    }
}

public protocol ReleaseUpdateTransport: Sendable {
    func fetch(
        url: URL, headers: [String: String], timeoutSeconds: TimeInterval, maxBodyBytes: Int,
    ) async throws -> ReleaseHTTPResponse
}

/// Production `URLSession` transport disabling auto-redirects and capping streamed body size.
public struct URLSessionReleaseUpdateTransport: ReleaseUpdateTransport, Sendable {
    private let resolver: any HostResolver
    public init(resolver: any HostResolver = SystemDNSResolver()) { self.resolver = resolver }

    public func fetch(
        url: URL, headers: [String: String], timeoutSeconds: TimeInterval, maxBodyBytes: Int,
    ) async throws -> ReleaseHTTPResponse {
        try await ReleaseUpdateChecker.validateHTTPSDestination(url, resolver: resolver)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
        req.httpMethod = "GET"
        for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
        let (bytes, response) = try await URLSession.shared.bytes(for: req, delegate: NoRedirectSessionDelegate())
        guard let http = response as? HTTPURLResponse else {
            throw ReleaseUpdateChecker.err(
                .providerUnavailable,
                "error.release.invalid_response",
                "No HTTP",
                retry: true,
            )
        }
        var data = Data()
        data.reserveCapacity(min(maxBodyBytes, 16384))
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxBodyBytes {
                throw ReleaseUpdateChecker.err(.invalidContractFormat, "error.release.response_too_large", "Too large.")
            }
        }
        var map: [String: String] = [:]
        for (k, v) in http.allHeaderFields where k is String && v is String {
            if let key = k as? String, let val = v as? String { map[key] = val }
        }
        return ReleaseHTTPResponse(statusCode: http.statusCode, headers: map, body: data)
    }
}

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
    ) async -> URLRequest? { nil }
}

/// Lightweight, Sparkle-free GitHub Releases checker with hop-by-hop HTTPS + `SSRFGuard` validation.
public struct ReleaseUpdateChecker: Sendable {
    public static let defaultEndpointString = "https://api.github.com/repos/Geng-zy/Kith-server/releases/latest"
    public static let defaultMaxBodyBytes = 256 * 1024
    public static let defaultMaxRedirects = 3
    public static let defaultTimeoutSeconds: TimeInterval = 10

    private let endpoint: String, upgradeCommand: String
    private let transport: any ReleaseUpdateTransport, resolver: any HostResolver
    private let maxBodyBytes: Int, maxRedirects: Int, timeout: TimeInterval

    public init(
        endpointURLString: String = ReleaseUpdateChecker.defaultEndpointString,
        transport: any ReleaseUpdateTransport = URLSessionReleaseUpdateTransport(),
        resolver: any HostResolver = SystemDNSResolver(),
        maxBodyBytes: Int = ReleaseUpdateChecker.defaultMaxBodyBytes,
        maxRedirects: Int = ReleaseUpdateChecker.defaultMaxRedirects,
        timeoutSeconds: TimeInterval = ReleaseUpdateChecker.defaultTimeoutSeconds,
        upgradeCommand: String = ReleaseUpdateNotice.defaultUpgradeCommand,
    ) {
        (endpoint, self.transport, self.resolver) = (endpointURLString, transport, resolver)
        (self.maxBodyBytes, self.maxRedirects) = (max(1024, maxBodyBytes), max(0, maxRedirects))
        (timeout, self.upgradeCommand) = (max(1, timeoutSeconds), upgradeCommand)
    }

    public func checkForUpdate(currentVersion: SemanticVersion) async throws -> ReleaseUpdateStatus {
        guard var url = URL(string: endpoint) else {
            throw Self.err(.securitySSRFBlocked, "error.security.ssrf_blocked", "Malformed update endpoint URL.")
        }
        var headers = ["Accept": "application/vnd.github+json", "User-Agent": "Kith/\(currentVersion)"]
        let finalRes = try await fetchWithRedirects(url: &url, headers: &headers)
        let code = finalRes.statusCode
        guard code == 200 else {
            let retry = code >= 500 || code == 429
            throw Self.err(.providerUnavailable, "error.release.http_error", "HTTP \(code).", retry: retry)
        }
        let payload: GitHubReleasePayload
        do { payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: finalRes.body) } catch {
            throw Self.err(.invalidContractFormat, "error.release.invalid_payload", "JSON decode failed: \(error)")
        }
        guard !payload.draft, !payload.prerelease,
              let latest = SemanticVersion(parsing: payload.tagName), latest > currentVersion
        else { return .upToDate(currentVersion: currentVersion) }
        guard let releaseURL = URL(string: payload.htmlURL), releaseURL.scheme?.lowercased() == "https" else {
            throw Self.err(.invalidContractFormat, "error.release.invalid_payload", "Release html_url must be https.")
        }
        _ = try SSRFGuard.validateURLSyntax(releaseURL)
        return .updateAvailable(ReleaseUpdateNotice(
            currentVersion: currentVersion, latestVersion: latest, releaseURL: releaseURL,
            upgradeCommand: upgradeCommand, publishedAt: payload.publishedAt,
        ))
    }

    private func fetchWithRedirects(
        url: inout URL,
        headers: inout [String: String],
    ) async throws -> ReleaseHTTPResponse {
        for hop in 0 ... maxRedirects {
            try await Self.validateHTTPSDestination(url, resolver: resolver)
            let res = try await transport.fetch(
                url: url,
                headers: headers,
                timeoutSeconds: timeout,
                maxBodyBytes: maxBodyBytes,
            )
            guard res.body.count <= maxBodyBytes else {
                throw Self.err(.invalidContractFormat, "error.release.response_too_large", "Body > \(maxBodyBytes) B.")
            }
            guard [301, 302, 303, 307, 308].contains(res.statusCode) else { return res }
            guard hop < maxRedirects else {
                throw Self.err(.providerUnavailable, "error.release.too_many_redirects", "Exceeded redirects.")
            }
            guard let loc = res.headers.first(where: { $0.key.lowercased() == "location" })?.value,
                  let next = URL(string: loc, relativeTo: url)?.absoluteURL
            else { throw Self.err(.providerUnavailable, "error.release.invalid_redirect", "Missing Location.") }
            headers = SSRFGuard.sanitizeHeadersForRedirect(from: url, to: next, headers: headers)
            url = next
        }
        throw Self.err(.providerUnavailable, "error.release.invalid_response", "No final response.")
    }

    static func validateHTTPSDestination(_ url: URL, resolver: any HostResolver) async throws {
        guard url.scheme?.lowercased() == "https" else {
            throw err(.securitySSRFBlocked, "error.security.ssrf_blocked", "Update checker requires https.")
        }
        _ = try await SSRFGuard.validateResolvedEndpoint(for: url, resolver: resolver)
    }

    static func err(_ code: KithErrorCode, _ key: String, _ detail: String, retry: Bool = false) -> KithDomainError {
        KithDomainError(code: code, userFacingSummaryKey: key, diagnosticDetail: detail, isRetryable: retry)
    }
}

private struct GitHubReleasePayload: Decodable {
    let tagName: String, htmlURL: String, draft: Bool, prerelease: Bool, publishedAt: String?
    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name", htmlURL = "html_url", draft, prerelease, publishedAt = "published_at"
    }
}
