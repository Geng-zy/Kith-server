// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Controlled reverse WebSocket acceptor abstraction requiring explicit Bearer token validation.
public protocol OneBotReverseWebSocketAcceptor: Sendable {
    func acceptAuthenticatedSession(expectedBearerToken: String?) async throws -> any ChannelWebSocketSession
}

/// Connection mode for `OneBotChannelAdapter` (forward dial or authenticated reverse accept).
public enum OneBotConnectionMode: Sendable {
    case forward(endpointURL: URL, allowLoopback: Bool)
    case reverse(acceptor: any OneBotReverseWebSocketAcceptor)
}

/// Deterministic exponential backoff policy for WebSocket reconnection.
public struct OneBotBackoffPolicy: Sendable, Equatable {
    public let initialDelaySeconds: TimeInterval
    public let maxDelaySeconds: TimeInterval
    public let maxReconnectAttempts: Int?

    public init(
        initialDelaySeconds: TimeInterval = 1.0,
        maxDelaySeconds: TimeInterval = 60.0,
        maxReconnectAttempts: Int? = nil,
    ) {
        self.initialDelaySeconds = max(0, initialDelaySeconds)
        self.maxDelaySeconds = max(self.initialDelaySeconds, maxDelaySeconds)
        self.maxReconnectAttempts = maxReconnectAttempts.map { max(0, $0) }
    }

    /// Computes capped exponential delay for 1-indexed reconnect `attempt`.
    public func delay(forAttempt attempt: Int) -> TimeInterval {
        let clampedAttempt = max(1, attempt)
        let exponent = min(clampedAttempt - 1, 20)
        return min(maxDelaySeconds, initialDelaySeconds * pow(2.0, Double(exponent)))
    }
}

/// Configuration for an equal `OneBotChannelAdapter` instance (1:1 bound to one account/character).
public struct OneBotAdapterConfig: Sendable {
    public let adapterID: String
    public let mode: OneBotConnectionMode
    public let expectedAccountID: String
    public let ownerUserIDs: Set<String>
    public let accessTokenProvider: (@Sendable () async throws -> String?)?
    public let actionTimeoutSeconds: TimeInterval
    public let backoff: OneBotBackoffPolicy
    public let timeZone: TimeZone
    public let mediaPaths: KithPaths?

    public init(
        adapterID: String,
        mode: OneBotConnectionMode,
        expectedAccountID: String,
        ownerUserIDs: Set<String> = [],
        accessTokenProvider: (@Sendable () async throws -> String?)? = nil,
        actionTimeoutSeconds: TimeInterval = 10.0,
        backoff: OneBotBackoffPolicy = OneBotBackoffPolicy(),
        timeZone: TimeZone = .gmt,
        mediaPaths: KithPaths? = nil,
    ) {
        self.adapterID = adapterID
        self.mode = mode
        self.expectedAccountID = expectedAccountID
        self.ownerUserIDs = ownerUserIDs
        self.accessTokenProvider = accessTokenProvider
        self.actionTimeoutSeconds = max(0.05, actionTimeoutSeconds)
        self.backoff = backoff
        self.timeZone = timeZone
        self.mediaPaths = mediaPaths
    }
}

/// Bounded FIFO quote context cache scoped by `(selfID, channelID, messageID)` to prevent
/// cross-account or cross-chat quote excerpt leakage during inbound reply decoding.
struct OneBotQuoteCache: Sendable {
    private struct ScopeKey: Hashable, Sendable {
        let selfID: String
        let channelID: ChannelEntityID
        let messageID: String
    }

    let capacity: Int
    private var entries: [ScopeKey: OneBotQuotedMessageContext] = [:]
    private var order: [ScopeKey] = []
    private var latestKeyByMessageID: [String: ScopeKey] = [:]

    init(capacity: Int = 512) {
        self.capacity = max(1, capacity)
    }

    mutating func record(
        selfID: String,
        channelID: ChannelEntityID,
        messageID: String,
        senderDisplayName: String?,
        excerpt: String?,
    ) {
        guard !messageID.isEmpty else { return }
        let key = ScopeKey(selfID: selfID, channelID: channelID, messageID: messageID)
        let ctx = OneBotQuotedMessageContext(
            selfID: selfID,
            channelID: channelID,
            senderDisplayName: senderDisplayName,
            excerpt: excerpt,
        )
        if entries[key] == nil {
            order.append(key)
        }
        entries[key] = ctx
        latestKeyByMessageID[messageID] = key
        while entries.count > capacity, !order.isEmpty {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
            if latestKeyByMessageID[evicted.messageID] == evicted {
                latestKeyByMessageID.removeValue(forKey: evicted.messageID)
            }
        }
    }

    func lookup(messageID: String) -> OneBotQuotedMessageContext? {
        guard let key = latestKeyByMessageID[messageID] else { return nil }
        return entries[key]
    }
}
