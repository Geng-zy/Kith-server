// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Outcome of inbound event deduplication.
public enum DeduplicationDecision: Sendable, Equatable {
    case unique
    case duplicate
}

/// Bounded LRU dual-key (`(adapterID, platformMessageID)` + optional `(adapterID, eventID)`)
/// inbound deduplicator with deterministic TTL eviction preventing reconnect replay storms.
public actor InboundEventDeduplicator {
    public let capacity: Int
    public let ttlSeconds: TimeInterval

    private var recordedAtByKey: [String: Date] = [:]
    private var lruOrder: [String] = []

    public init(capacity: Int = 4096, ttlSeconds: TimeInterval = 3600) {
        self.capacity = max(1, capacity)
        self.ttlSeconds = max(1, ttlSeconds)
    }

    /// Checks whether either message key or optional event key is already live; refreshes LRU on hit,
    /// or records both keys and enforces bounded LRU capacity on miss.
    public func checkAndRecord(
        adapterID: String,
        platformMessageID: String,
        eventID: String? = nil,
        now: Date = Date(),
    ) -> DeduplicationDecision {
        purgeExpiredHead(now: now)

        var keys = ["msg:\(adapterID)\0\(platformMessageID)"]
        if let eventID, !eventID.isEmpty {
            keys.append("evt:\(adapterID)\0\(eventID)")
        }

        var matchedKeys: [String] = []
        for key in keys {
            guard let recordedAt = recordedAtByKey[key] else { continue }
            if now.timeIntervalSince(recordedAt) >= ttlSeconds {
                removeKey(key)
            } else {
                matchedKeys.append(key)
            }
        }

        if !matchedKeys.isEmpty {
            for key in matchedKeys {
                touchLRU(key)
            }
            return .duplicate
        }

        for key in keys {
            recordedAtByKey[key] = now
            touchLRU(key)
        }
        evictOverflowIfNeeded()
        return .unique
    }

    /// Returns current count of live tracked keys for bounded-capacity observability.
    public func trackedKeyCount() -> Int {
        recordedAtByKey.count
    }

    // MARK: - LRU Maintenance

    private func purgeExpiredHead(now: Date) {
        while let oldest = lruOrder.first {
            guard let recordedAt = recordedAtByKey[oldest] else {
                lruOrder.removeFirst()
                continue
            }
            if now.timeIntervalSince(recordedAt) >= ttlSeconds {
                lruOrder.removeFirst()
                recordedAtByKey.removeValue(forKey: oldest)
            } else {
                break
            }
        }
    }

    private func touchLRU(_ key: String) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func removeKey(_ key: String) {
        recordedAtByKey.removeValue(forKey: key)
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
    }

    private func evictOverflowIfNeeded() {
        while recordedAtByKey.count > capacity, !lruOrder.isEmpty {
            let evicted = lruOrder.removeFirst()
            recordedAtByKey.removeValue(forKey: evicted)
        }
    }
}
