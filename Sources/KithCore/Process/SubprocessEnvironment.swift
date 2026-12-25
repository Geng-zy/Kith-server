// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts

/// Explicit proxy settings optionally forwarded to isolated external subprocesses.
public struct SubprocessProxyConfig: Sendable, Equatable {
    public let httpProxy: String?
    public let httpsProxy: String?
    public let noProxy: String?

    public init(
        httpProxy: String? = nil,
        httpsProxy: String? = nil,
        noProxy: String? = nil
    ) {
        self.httpProxy = httpProxy
        self.httpsProxy = httpsProxy
        self.noProxy = noProxy
    }
}

/// Sanitized, sandboxed environment variable table for external subprocesses (`uv`, Python, `ffmpeg`).
/// Strips unrelated host environment variables and hijacks all 9 isolation paths into `KithPaths`.
public struct SubprocessEnvironment: Sendable, Equatable {
    public static let protectedKeys: Set<String> = [
        "HOME",
        "TMPDIR",
        "XDG_CONFIG_HOME",
        "XDG_CACHE_HOME",
        "HF_HOME",
        "UV_CACHE_DIR",
        "UV_PYTHON_INSTALL_DIR",
        "UV_PYTHON_PREFERENCE",
        "PYTHONNOUSERSITE",
    ]

    public let variables: [String: String]

    public init(
        paths: KithPaths,
        proxy: SubprocessProxyConfig? = nil,
        extraVariables: [String: String] = [:],
        locale: String = "en_US.UTF-8"
    ) throws {
        var env: [String: String] = [
            "PATH": "\(paths.managedBinDir.path):\(paths.uvRootDir.path):/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": locale,
            "LC_ALL": locale,
            "HOME": paths.sandboxHomeDir.path,
            "TMPDIR": paths.tmpDir.path,
            "XDG_CONFIG_HOME": paths.sandboxConfigDir.path,
            "XDG_CACHE_HOME": paths.xdgCacheDir.path,
            "HF_HOME": paths.hfCacheDir.path,
            "UV_CACHE_DIR": paths.uvCacheDir.path,
            "UV_PYTHON_INSTALL_DIR": paths.uvPythonInstallDir.path,
            "UV_PYTHON_PREFERENCE": "only-managed",
            "PYTHONNOUSERSITE": "1",
        ]

        if let proxy {
            if let httpProxy = proxy.httpProxy, !httpProxy.isEmpty {
                env["HTTP_PROXY"] = httpProxy
                env["http_proxy"] = httpProxy
            }
            if let httpsProxy = proxy.httpsProxy, !httpsProxy.isEmpty {
                env["HTTPS_PROXY"] = httpsProxy
                env["https_proxy"] = httpsProxy
            }
            if let noProxy = proxy.noProxy, !noProxy.isEmpty {
                env["NO_PROXY"] = noProxy
                env["no_proxy"] = noProxy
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
                    diagnosticDetail: "Attempted to override protected isolation environment variable '\(key)'."
                )
            }
            env[key] = value
        }

        for (key, value) in env {
            try Self.validateEnvToken(key, isKey: true)
            try Self.validateEnvToken(value, isKey: false)
        }

        self.variables = env
    }

    /// Deterministically formats environment pairs as `KEY=VALUE` strings for `posix_spawn`.
    public func formattedEntries() -> [String] {
        variables.keys.sorted().map { key in
            "\(key)=\(variables[key] ?? "")"
        }
    }

    private static func validateEnvToken(_ token: String, isKey: Bool) throws {
        if isKey, token.isEmpty || token.contains("=") {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.subprocess.invalid_env",
                diagnosticDetail: "Environment variable key must be non-empty and must not contain '='."
            )
        }
        guard !token.utf8.contains(0) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.subprocess.invalid_env",
                diagnosticDetail: "Environment variable key or value contains NUL byte."
            )
        }
    }
}
