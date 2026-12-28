// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Immutable copy-on-write runtime configuration snapshot enabling zero-restart hot reload
/// across active IM and voice sessions while preserving Prompt Cache stability.
public struct RuntimeConfigSnapshot: Sendable, Equatable, Codable {
    public let revision: UInt64
    public let ownerAuthorizationRevision: UInt64
    public let staticPrefix: StaticPromptPrefix
    public let injectDynamicPersonaLayer: Bool
    public let sortedAllowedToolNames: [String]
    public let auxiliaryRouting: AuxiliaryModelRouting
    public let budgetConfig: BudgetGuardConfig
    public let updatedAt: Date

    public init(
        revision: UInt64 = 1,
        ownerAuthorizationRevision: UInt64 = 1,
        staticPrefix: StaticPromptPrefix,
        injectDynamicPersonaLayer: Bool = true,
        allowedToolNames: [String] = [],
        auxiliaryRouting: AuxiliaryModelRouting = .allLocalZeroCost,
        budgetConfig: BudgetGuardConfig,
        updatedAt: Date = Date(),
    ) {
        let canonicalTools = Self.canonicalizeToolNames(allowedToolNames)
        let normalizedPrefix: StaticPromptPrefix = if staticPrefix.sortedToolManifestText
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !canonicalTools.isEmpty {
            StaticPromptPrefix(
                corePersonaPrompt: staticPrefix.corePersonaPrompt,
                sortedToolManifestText: "allowed_tools: \(canonicalTools.joined(separator: ", "))",
                systemInvariants: staticPrefix.systemInvariants,
            )
        } else {
            staticPrefix
        }

        self.revision = max(1, revision)
        self.ownerAuthorizationRevision = max(1, ownerAuthorizationRevision)
        self.staticPrefix = normalizedPrefix
        self.injectDynamicPersonaLayer = injectDynamicPersonaLayer
        sortedAllowedToolNames = canonicalTools
        self.auxiliaryRouting = auxiliaryRouting
        self.budgetConfig = budgetConfig
        self.updatedAt = updatedAt
    }

    /// SHA-256 hex digest of the canonical static prefix for Prompt Cache verification.
    public var staticPrefixHash: String {
        staticPrefix.staticPrefixHash
    }

    /// Deduplicates and lexicographically sorts tool names so ordering jitter never busts Prompt Cache.
    public static func canonicalizeToolNames(_ names: [String]) -> [String] {
        let cleaned = names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(Set(cleaned)).sorted()
    }
}

/// Actor holding the live `RuntimeConfigSnapshot` and broadcasting atomic hot-reload updates
/// to subscribed sessions without restarting `KithCoreDaemon` or disconnecting IM/voice streams.
public actor RuntimeConfigStore {
    private var snapshot: RuntimeConfigSnapshot
    private var subscribers: [UUID: AsyncStream<RuntimeConfigSnapshot>.Continuation] = [:]

    public init(initialSnapshot: RuntimeConfigSnapshot) {
        snapshot = initialSnapshot
    }

    /// Returns the currently active immutable configuration snapshot.
    public func current() -> RuntimeConfigSnapshot {
        snapshot
    }

    /// Atomically publishes a new snapshot (`revision + 1`), optionally bumping `ownerAuthorizationRevision`
    /// to invalidate any in-flight L2 approvals, and broadcasts immediately to all live observers.
    @discardableResult
    public func applyUpdate(
        staticPrefix: StaticPromptPrefix? = nil,
        injectDynamicPersonaLayer: Bool? = nil,
        allowedToolNames: [String]? = nil,
        auxiliaryRouting: AuxiliaryModelRouting? = nil,
        budgetConfig: BudgetGuardConfig? = nil,
        bumpOwnerAuthorization: Bool = false,
        now: Date = Date(),
    ) -> RuntimeConfigSnapshot {
        let nextTools = allowedToolNames ?? snapshot.sortedAllowedToolNames
        let basePrefix: StaticPromptPrefix = if let staticPrefix {
            staticPrefix
        } else if allowedToolNames != nil {
            StaticPromptPrefix(
                corePersonaPrompt: snapshot.staticPrefix.corePersonaPrompt,
                sortedToolManifestText: "",
                systemInvariants: snapshot.staticPrefix.systemInvariants,
            )
        } else {
            snapshot.staticPrefix
        }

        let next = RuntimeConfigSnapshot(
            revision: snapshot.revision + 1,
            ownerAuthorizationRevision: snapshot.ownerAuthorizationRevision + (bumpOwnerAuthorization ? 1 : 0),
            staticPrefix: basePrefix,
            injectDynamicPersonaLayer: injectDynamicPersonaLayer ?? snapshot.injectDynamicPersonaLayer,
            allowedToolNames: nextTools,
            auxiliaryRouting: auxiliaryRouting ?? snapshot.auxiliaryRouting,
            budgetConfig: budgetConfig ?? snapshot.budgetConfig,
            updatedAt: now,
        )
        snapshot = next
        for continuation in subscribers.values {
            continuation.yield(next)
        }
        return next
    }

    /// Subscribes to future hot-reload snapshots; automatically unsubscribes on consumer termination.
    public func updates() -> AsyncStream<RuntimeConfigSnapshot> {
        let subscriberID = UUID()
        return AsyncStream { continuation in
            subscribers[subscriberID] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id: subscriberID) }
            }
        }
    }

    /// Returns the number of active update stream subscribers (diagnostic / test observability).
    public func subscriberCount() -> Int {
        subscribers.count
    }

    private func removeSubscriber(id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}
