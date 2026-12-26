// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts

/// Pure `Sendable` abstraction for local MLX or remote HTTP embedding providers (injected by upper layers).
public protocol EmbeddingProvider: Sendable {
    var providerID: String { get }
    var endpoint: String { get }
    var modelName: String { get }
    var isLocal: Bool { get }
    func embed(texts: [String]) async throws -> [[Float]]
}

/// Pure `Sendable` abstraction for local MLX or remote reranker providers (injected by upper layers).
public protocol RerankerProvider: Sendable {
    var providerID: String { get }
    var isLocal: Bool { get }
    func rerank(query: String, candidates: [String]) async throws -> [Double]
}

/// Classified failure category driving `EmbeddingProviderGuard`'s timeout & auth/billing cooldown breaker.
public enum EmbeddingProviderFailureKind: Sendable, Equatable {
    case authOrBillingHTTPStatus(Int)
    case timeout
    case transient(String)
}

/// Conformance hook allowing upstream HTTP/MLX errors to expose structured circuit-breaker failure kinds.
public protocol EmbeddingProviderClassifiableError: Error, Sendable {
    var embeddingFailureKind: EmbeddingProviderFailureKind { get }
}

/// Concrete `Error` wrapper carrying a structured `EmbeddingProviderFailureKind`.
public struct EmbeddingProviderError: EmbeddingProviderClassifiableError, Equatable {
    public let embeddingFailureKind: EmbeddingProviderFailureKind
    public init(_ kind: EmbeddingProviderFailureKind) { embeddingFailureKind = kind }
}

/// Reason why a remote/local embedding or reranker call smoothly degraded to FTS5 fallback.
public enum EmbeddingDegradeReason: Sendable, Equatable {
    case timeout
    case authCooldown(statusCode: Int, until: Date)
    case authOrBillingFailure(statusCode: Int)
    case transientFailure(String)
}

public enum GuardedEmbeddingResult: Sendable, Equatable {
    case vectors([[Float]])
    case degraded(reason: EmbeddingDegradeReason)
}

public enum GuardedRerankResult: Sendable, Equatable {
    case scores([Double])
    case degraded(reason: EmbeddingDegradeReason)
}

/// Fact row requiring background vector backfill or re-indexing after an embedding model switch.
public struct FactReindexCandidate: Sendable, Equatable {
    public let factID: String
    public let gist: String

    public init(factID: String, gist: String) {
        self.factID = factID
        self.gist = gist
    }
}

/// Circuit breaker and hard-timeout guard for dual-track (local MLX + remote HTTP) embedding and reranker calls.
/// Enforces a 4-second remote hard timeout and 30-minute cooldown on HTTP 401/402/403 so retrieval
/// smoothly degrades to local FTS5 without stalling conversation latency.
public actor EmbeddingProviderGuard {
    public static let defaultRemoteTimeoutNanoseconds: UInt64 = 4_000_000_000
    public static let defaultAuthCooldownSeconds: TimeInterval = 1800
    private static let cooldownTriggerStatuses: Set<Int> = [401, 402, 403]

    private struct CooldownEntry {
        let statusCode: Int
        let until: Date
    }

    public let remoteTimeoutNanoseconds: UInt64
    public let authCooldownSeconds: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private var cooldowns: [String: CooldownEntry] = [:]

    public init(
        remoteTimeoutNanoseconds: UInt64 = defaultRemoteTimeoutNanoseconds,
        authCooldownSeconds: TimeInterval = defaultAuthCooldownSeconds,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.remoteTimeoutNanoseconds = max(1_000_000, remoteTimeoutNanoseconds)
        self.authCooldownSeconds = max(1, authCooldownSeconds)
        self.nowProvider = nowProvider
    }

    public func isInCooldown(providerID: String) -> Bool {
        activeCooldown(for: providerID) != nil
    }

    /// Immediately clears any active cooldown for `providerID` (invoked whenever user replaces API credentials).
    public func invalidateCooldownOnCredentialChange(providerID: String) {
        cooldowns.removeValue(forKey: providerID)
    }

    public func embed(texts: [String], using provider: any EmbeddingProvider) async -> GuardedEmbeddingResult {
        guard !texts.isEmpty else { return .vectors([]) }
        if !provider.isLocal, let entry = activeCooldown(for: provider.providerID) {
            return .degraded(reason: .authCooldown(statusCode: entry.statusCode, until: entry.until))
        }
        do {
            let vectors: [[Float]] = if provider.isLocal {
                try await provider.embed(texts: texts)
            } else {
                try await runWithTimeout(nanoseconds: remoteTimeoutNanoseconds) {
                    try await provider.embed(texts: texts)
                }
            }
            guard vectors.count == texts.count,
                  vectors.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isFinite) })
            else {
                return .degraded(
                    reason: .transientFailure(
                        "Embedding provider returned invalid shape (expected \(texts.count) finite vectors, got \(vectors.count)).",
                    ),
                )
            }
            return .vectors(vectors)
        } catch {
            return .degraded(reason: handleFailure(error, providerID: provider.providerID, isLocal: provider.isLocal))
        }
    }

    public func rerank(
        query: String,
        candidates: [String],
        using provider: any RerankerProvider,
    ) async -> GuardedRerankResult {
        guard !candidates.isEmpty else { return .scores([]) }
        if !provider.isLocal, let entry = activeCooldown(for: provider.providerID) {
            return .degraded(reason: .authCooldown(statusCode: entry.statusCode, until: entry.until))
        }
        do {
            let scores: [Double] = if provider.isLocal {
                try await provider.rerank(query: query, candidates: candidates)
            } else {
                try await runWithTimeout(nanoseconds: remoteTimeoutNanoseconds) {
                    try await provider.rerank(query: query, candidates: candidates)
                }
            }
            guard scores.count == candidates.count, scores.allSatisfy(\.isFinite) else {
                return .degraded(
                    reason: .transientFailure(
                        "Reranker provider returned invalid scores (expected \(candidates.count) finite values, got \(scores.count)).",
                    ),
                )
            }
            return .scores(scores)
        } catch {
            return .degraded(reason: handleFailure(error, providerID: provider.providerID, isLocal: provider.isLocal))
        }
    }

    /// Fetches a bounded batch of facts missing embeddings or carrying a stale `embedding_space_hash`.
    public static func factsNeedingReindex(
        in db: Database, characterID: String, targetSpaceHash: String, limit: Int = 100,
    ) throws -> [FactReindexCandidate] {
        guard limit > 0, !characterID.isEmpty, !targetSpaceHash.isEmpty else { return [] }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT id, gist
            FROM memory_facts
            WHERE character_id = ?
              AND (embedding IS NULL OR embedding_space_hash IS NULL OR embedding_space_hash != ?)
            ORDER BY updated_at DESC, id ASC
            LIMIT ?
            """,
            arguments: [characterID, targetSpaceHash, limit],
        )
        return rows.compactMap { row in
            guard let id: String = row["id"], let gist: String = row["gist"] else { return nil }
            return FactReindexCandidate(factID: id, gist: gist)
        }
    }

    // MARK: - Timeout & Cooldown Internals

    private func activeCooldown(for providerID: String) -> CooldownEntry? {
        guard let entry = cooldowns[providerID] else { return nil }
        if nowProvider() < entry.until { return entry }
        cooldowns.removeValue(forKey: providerID)
        return nil
    }

    private func handleFailure(_ error: Error, providerID: String, isLocal: Bool) -> EmbeddingDegradeReason {
        switch classifyError(error) {
        case .timeout:
            return .timeout
        case let .authOrBillingHTTPStatus(statusCode):
            if !isLocal, Self.cooldownTriggerStatuses.contains(statusCode) {
                cooldowns[providerID] = CooldownEntry(
                    statusCode: statusCode,
                    until: nowProvider().addingTimeInterval(authCooldownSeconds),
                )
            }
            return .authOrBillingFailure(statusCode: statusCode)
        case let .transient(detail):
            return .transientFailure(detail)
        }
    }

    private func classifyError(_ error: Error) -> EmbeddingProviderFailureKind {
        if let classifiable = error as? any EmbeddingProviderClassifiableError {
            return classifiable.embeddingFailureKind
        }
        if let urlError = error as? URLError, urlError.code == .timedOut { return .timeout }
        return .transient(error.localizedDescription)
    }

    private func runWithTimeout<T: Sendable>(
        nanoseconds: UInt64, operation: @escaping @Sendable () async throws -> T,
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: nanoseconds)
                throw EmbeddingProviderError(.timeout)
            }
            guard let first = try await group.next() else { throw EmbeddingProviderError(.timeout) }
            group.cancelAll()
            return first
        }
    }
}
