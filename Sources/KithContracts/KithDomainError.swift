// SPDX-License-Identifier: LicenseRef-MITNC-1.1

/// Stable domain error codes shared across daemon, core, channels, memory, AI, and desktop app.
public enum KithErrorCode: String, Sendable, Hashable, Codable {
    case invalidContractFormat = "contract.invalid_format"
    case securityPathTraversal = "security.path_traversal"
    case securitySSRFBlocked = "security.ssrf_blocked"
    case securityToolForbidden = "security.tool_forbidden"
    case permissionDenied = "security.permission_denied"
    case secretStoreFailure = "secret.store_failure"
    case storageExternalVolumeOffline = "storage.external_volume_offline"
    case storagePersistenceFailure = "storage.persistence_failure"
    case budgetExceeded = "ai.budget_exceeded"
    case providerUnavailable = "ai.provider_unavailable"
    case channelDisconnected = "channel.disconnected"
    case channelWrongAccount = "channel.wrong_account"
    case daemonIPCProtocolMismatch = "daemon.ipc_protocol_mismatch"
    case daemonAlreadyRunning = "daemon.already_running"
    case daemonUnavailable = "daemon.unavailable"
    case subprocessFailed = "runtime.subprocess_failed"
    case rateLimited = "runtime.rate_limited"
}

/// Dual-layer domain error supporting localized user summaries (.xcstrings key) and sanitized diagnostics.
public struct KithDomainError: Error, Sendable, Equatable, Codable {
    public let code: KithErrorCode
    public let userFacingSummaryKey: String
    public let diagnosticDetail: String
    public let isRetryable: Bool

    public init(
        code: KithErrorCode,
        userFacingSummaryKey: String,
        diagnosticDetail: String,
        isRetryable: Bool = false,
    ) {
        self.code = code
        self.userFacingSummaryKey = userFacingSummaryKey
        self.diagnosticDetail = diagnosticDetail
        self.isRetryable = isRetryable
    }
}
