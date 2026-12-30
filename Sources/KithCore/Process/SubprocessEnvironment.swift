// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Explicit proxy settings optionally forwarded to isolated external subprocesses.
public struct SubprocessProxyConfig: Sendable, Equatable {
    public let httpProxy: String?
    public let httpsProxy: String?
    public let allProxy: String?
    public let noProxy: String?

    public init(
        httpProxy: String? = nil,
        httpsProxy: String? = nil,
        allProxy: String? = nil,
        noProxy: String? = nil,
    ) {
        self.httpProxy = httpProxy
        self.httpsProxy = httpsProxy
        self.allProxy = allProxy
        self.noProxy = noProxy
    }
}

/// Ordered mirror fallback configuration for Hugging Face, PyPI (`uv`/`pip`), and GitHub downloads.
public struct SubprocessMirrorConfig: Sendable, Equatable {
    public let hfEndpoints: [String]
    public let pypiIndexURLs: [String]
    public let githubMirrorPrefixes: [String]

    public static let official = SubprocessMirrorConfig(
        hfEndpoints: ["https://huggingface.co"],
        pypiIndexURLs: ["https://pypi.org/simple"],
        githubMirrorPrefixes: [],
    )

    public static let chinaDefault = SubprocessMirrorConfig(
        hfEndpoints: [
            "https://hf-mirror.com",
            "https://huggingface.co",
        ],
        pypiIndexURLs: [
            "https://mirrors.tuna.tsinghua.edu.cn/pypi/web/simple",
            "https://mirrors.aliyun.com/pypi/simple",
            "https://pypi.org/simple",
        ],
        githubMirrorPrefixes: [
            "https://ghfast.top/",
            "https://gh-proxy.com/",
        ],
    )

    public static func custom(
        hfEndpoints: [String] = [],
        pypiIndexURLs: [String] = [],
        githubMirrorPrefixes: [String] = [],
    ) -> SubprocessMirrorConfig {
        SubprocessMirrorConfig(
            hfEndpoints: hfEndpoints,
            pypiIndexURLs: pypiIndexURLs,
            githubMirrorPrefixes: githubMirrorPrefixes,
        )
    }

    public init(
        hfEndpoints: [String] = [],
        pypiIndexURLs: [String] = [],
        githubMirrorPrefixes: [String] = [],
    ) {
        self.hfEndpoints = hfEndpoints
        self.pypiIndexURLs = pypiIndexURLs
        self.githubMirrorPrefixes = githubMirrorPrefixes
    }

    public var primaryHFEndpoint: String? { hfEndpoints.first }
    public var primaryPyPIIndexURL: String? { pypiIndexURLs.first }
    public var primaryGitHubMirrorPrefix: String? { githubMirrorPrefixes.first }
}

/// Sanitized, sandboxed environment variable table for external subprocesses (`uv`, Python, `ffmpeg`).
/// Strips unrelated host environment variables and hijacks all 12 isolation/runtime keys into `KithPaths`.
public struct SubprocessEnvironment: Sendable, Equatable {
    public static let protectedKeys: Set<String> = [
        "HOME",
        "TMPDIR",
        "XDG_CONFIG_HOME",
        "XDG_CACHE_HOME",
        "HF_HOME",
        "HUGGINGFACE_HUB_CACHE",
        "HF_HUB_DISABLE_XET",
        "UV_CACHE_DIR",
        "UV_PYTHON_INSTALL_DIR",
        "UV_PYTHON_PREFERENCE",
        "UV_NO_CONFIG",
        "PYTHONNOUSERSITE",
    ]

    private static let allowedNetworkSchemes: Set<String> = [
        "http",
        "https",
        "socks5",
        "socks5h",
    ]

    public let variables: [String: String]
    public let mirrors: SubprocessMirrorConfig?

    public init(
        paths: KithPaths,
        proxy: SubprocessProxyConfig? = nil,
        mirrors: SubprocessMirrorConfig? = nil,
        extraVariables: [String: String] = [:],
        locale: String = "en_US.UTF-8",
    ) throws {
        let hfHubCachePath = paths.hfCacheDir.appendingPathComponent("hub", isDirectory: true).path
        var env: [String: String] = [
            "PATH": "\(paths.managedBinDir.path):\(paths.uvRootDir.path):/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": locale,
            "LC_ALL": locale,
            "HOME": paths.sandboxHomeDir.path,
            "TMPDIR": paths.tmpDir.path,
            "XDG_CONFIG_HOME": paths.sandboxConfigDir.path,
            "XDG_CACHE_HOME": paths.xdgCacheDir.path,
            "HF_HOME": paths.hfCacheDir.path,
            "HUGGINGFACE_HUB_CACHE": hfHubCachePath,
            "HF_HUB_DISABLE_XET": "1",
            "UV_CACHE_DIR": paths.uvCacheDir.path,
            "UV_PYTHON_INSTALL_DIR": paths.uvPythonInstallDir.path,
            "UV_PYTHON_PREFERENCE": "only-managed",
            "UV_NO_CONFIG": "1",
            "PYTHONNOUSERSITE": "1",
        ]

        if let proxy {
            if let httpProxy = proxy.httpProxy, !httpProxy.isEmpty {
                try Self.validateNetworkURL(httpProxy, fieldName: "httpProxy")
                env["HTTP_PROXY"] = httpProxy
                env["http_proxy"] = httpProxy
            }
            if let httpsProxy = proxy.httpsProxy, !httpsProxy.isEmpty {
                try Self.validateNetworkURL(httpsProxy, fieldName: "httpsProxy")
                env["HTTPS_PROXY"] = httpsProxy
                env["https_proxy"] = httpsProxy
            }
            if let allProxy = proxy.allProxy, !allProxy.isEmpty {
                try Self.validateNetworkURL(allProxy, fieldName: "allProxy")
                env["ALL_PROXY"] = allProxy
                env["all_proxy"] = allProxy
            }
            if let noProxy = proxy.noProxy, !noProxy.isEmpty {
                try Self.validateNoControlCharacters(noProxy, fieldName: "noProxy")
                env["NO_PROXY"] = noProxy
                env["no_proxy"] = noProxy
            }
        }

        if let mirrors {
            for endpoint in mirrors.hfEndpoints {
                try Self.validateNetworkURL(endpoint, fieldName: "hfEndpoints")
            }
            for indexURL in mirrors.pypiIndexURLs {
                try Self.validateNetworkURL(indexURL, fieldName: "pypiIndexURLs")
            }
            for prefix in mirrors.githubMirrorPrefixes {
                try Self.validateNetworkURL(prefix, fieldName: "githubMirrorPrefixes")
            }

            if let primaryHF = mirrors.primaryHFEndpoint {
                env["HF_ENDPOINT"] = primaryHF
            }
            if let primaryPyPI = mirrors.primaryPyPIIndexURL {
                env["UV_INDEX_URL"] = primaryPyPI
                env["PIP_INDEX_URL"] = primaryPyPI
            }
            if let primaryGitHub = mirrors.primaryGitHubMirrorPrefix {
                env["KITH_GITHUB_MIRROR"] = primaryGitHub
            }
        }

        let protectedUpper = Set(Self.protectedKeys.map { $0.uppercased() })
        for (key, value) in extraVariables {
            try Self.validateEnvToken(key, isKey: true)
            try Self.validateEnvToken(value, isKey: false)
            guard !protectedUpper.contains(key.uppercased()) else {
                throw KithDomainError(
                    code: .securityPathTraversal,
                    userFacingSummaryKey: "error.subprocess.protected_env_override",
                    diagnosticDetail: "Attempted to override protected isolation environment variable '\(key)'.",
                )
            }
            env[key] = value
        }

        for (key, value) in env {
            try Self.validateEnvToken(key, isKey: true)
            try Self.validateEnvToken(value, isKey: false)
        }

        variables = env
        self.mirrors = mirrors
    }

    /// Deterministically formats environment pairs as `KEY=VALUE` strings for `posix_spawn`.
    public func formattedEntries() -> [String] {
        variables.keys.sorted().map { key in
            "\(key)=\(variables[key] ?? "")"
        }
    }

    private static func validateNetworkURL(_ raw: String, fieldName: String) throws {
        try validateNoControlCharacters(raw, fieldName: fieldName)
        guard !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.subprocess.invalid_network_url",
                diagnosticDetail: "Field '\(fieldName)' must not contain whitespace.",
            )
        }
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              allowedNetworkSchemes.contains(scheme),
              let host = components.host,
              !host.isEmpty
        else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.subprocess.invalid_network_url",
                diagnosticDetail: "Field '\(fieldName)' must use http/https/socks5/socks5h scheme with a valid host.",
            )
        }
    }

    private static func validateNoControlCharacters(_ raw: String, fieldName: String) throws {
        let hasControl = raw.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
        guard !hasControl else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.subprocess.invalid_network_url",
                diagnosticDetail: "Field '\(fieldName)' contains forbidden control characters or newlines.",
            )
        }
    }

    private static func validateEnvToken(_ token: String, isKey: Bool) throws {
        if isKey, token.isEmpty || token.contains("=") {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.subprocess.invalid_env",
                diagnosticDetail: "Environment variable key must be non-empty and must not contain '='.",
            )
        }
        guard !token.utf8.contains(0) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.subprocess.invalid_env",
                diagnosticDetail: "Environment variable key or value contains NUL byte.",
            )
        }
    }
}
