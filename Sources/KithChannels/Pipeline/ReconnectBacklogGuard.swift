// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Configuration guarding against reconnect history floods and stale message reply storms.
public struct ReconnectBacklogConfig: Sendable, Equatable {
    public let staleAgeThresholdSeconds: TimeInterval
    public let maxBurstMessagesPerReconnect: Int
    public let reconnectBurstWindowSeconds: TimeInterval

    public init(
        staleAgeThresholdSeconds: TimeInterval = 300,
        maxBurstMessagesPerReconnect: Int = 10,
        reconnectBurstWindowSeconds: TimeInterval = 30,
    ) {
        self.staleAgeThresholdSeconds = max(1, staleAgeThresholdSeconds)
        self.maxBurstMessagesPerReconnect = max(1, maxBurstMessagesPerReconnect)
        self.reconnectBurstWindowSeconds = max(1, reconnectBurstWindowSeconds)
    }
}

/// Decision returned by `ReconnectBacklogGuard.evaluate(...)`, always preserving `originalTimestamp`.
public enum ReconnectBacklogDecision: Sendable, Equatable {
    case accept(originalTimestamp: Date)
    case dropStaleBacklog(originalTimestamp: Date, ageSeconds: TimeInterval)
    case dropBurstCapExceeded(originalTimestamp: Date, burstCount: Int)

    public var originalTimestamp: Date {
        switch self {
        case let .accept(ts), let .dropStaleBacklog(ts, _), let .dropBurstCapExceeded(ts, _):
            ts
        }
    }
}

/// Drops stale reconnected backlog (> 5min) and caps reconnect burst floods while preserving
/// original platform message timestamps so downstream `FollowupScheduler.resetMisses` stays accurate.
public actor ReconnectBacklogGuard {
    private struct BurstWindow {
        let reconnectedAt: Date
        var acceptedCount: Int
    }

    public let config: ReconnectBacklogConfig
    private var activeWindows: [String: BurstWindow] = [:]

    public init(config: ReconnectBacklogConfig = ReconnectBacklogConfig()) {
        self.config = config
    }

    /// Marks `adapterID` as freshly reconnected at `now`, starting a new burst-capping window.
    public func markReconnected(adapterID: String, at now: Date = Date()) {
        activeWindows[adapterID] = BurstWindow(reconnectedAt: now, acceptedCount: 0)
    }

    /// Evaluates whether an inbound message should be processed or dropped as stale/excess backlog.
    /// Strictly preserves `message.timestamp` without overwriting it with local receive time.
    public func evaluate(
        adapterID: String,
        message: ChannelMessage,
        now: Date = Date(),
    ) -> ReconnectBacklogDecision {
        let originalTS = message.timestamp
        let age = now.timeIntervalSince(originalTS)
        if age > config.staleAgeThresholdSeconds {
            return .dropStaleBacklog(originalTimestamp: originalTS, ageSeconds: age)
        }

        if var window = activeWindows[adapterID] {
            let elapsedSinceReconnect = now.timeIntervalSince(window.reconnectedAt)
            if elapsedSinceReconnect <= config.reconnectBurstWindowSeconds {
                if window.acceptedCount >= config.maxBurstMessagesPerReconnect {
                    return .dropBurstCapExceeded(originalTimestamp: originalTS, burstCount: window.acceptedCount)
                }
                window.acceptedCount += 1
                activeWindows[adapterID] = window
                return .accept(originalTimestamp: originalTS)
            }
            activeWindows.removeValue(forKey: adapterID)
        }

        return .accept(originalTimestamp: originalTS)
    }
}
