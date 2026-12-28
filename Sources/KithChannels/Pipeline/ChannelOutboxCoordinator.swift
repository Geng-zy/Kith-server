// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Lifecycle state tracked per outbound `idempotencyKey` under At-most-once delivery semantics.
public enum OutboxEntryState: Sendable, Equatable {
    case pending
    case sending
    case sent(remoteMessageID: String)
    case failed(retryable: Bool, reasonCode: String)
    case uncertain(reasonCode: String)
    case cancelled
}

/// Audit record persisted in memory for each tracked outbound idempotency key.
public struct OutboxDispatchRecord: Sendable, Equatable {
    public let idempotencyKey: String
    public let channelID: ChannelEntityID
    public let state: OutboxEntryState
    public let attemptCount: Int
    public let updatedAt: Date

    public init(
        idempotencyKey: String,
        channelID: ChannelEntityID,
        state: OutboxEntryState,
        attemptCount: Int,
        updatedAt: Date,
    ) {
        self.idempotencyKey = idempotencyKey
        self.channelID = channelID
        self.state = state
        self.attemptCount = attemptCount
        self.updatedAt = updatedAt
    }
}

/// At-most-once outbound coordinator enforcing idempotent send keys and strictly forbidding
/// automatic retries after `.sending` or `.uncertain` network ambiguity.
public actor ChannelOutboxCoordinator {
    public let maxTrackedKeys: Int

    private var records: [String: OutboxDispatchRecord] = [:]
    private var insertionOrder: [String] = []

    public init(maxTrackedKeys: Int = 2048) {
        self.maxTrackedKeys = max(1, maxTrackedKeys)
    }

    /// Dispatches an outbound send under At-most-once semantics keyed by `idempotencyKey`.
    /// Marks `.sending` synchronously inside the actor before awaiting `send`, and converts
    /// thrown transport/cancellation errors into non-retryable `.uncertain`.
    public func dispatch(
        idempotencyKey: String,
        channelID: ChannelEntityID,
        now: Date = Date(),
        send: @Sendable () async throws -> DeliveryOutcome,
    ) async -> DeliveryOutcome {
        if let existing = records[idempotencyKey] {
            switch existing.state {
            case let .sent(remoteMessageID):
                return .sent(remoteMessageID: remoteMessageID)
            case .sending, .uncertain:
                return .uncertain(reasonCode: "at_most_once_no_auto_retry")
            case let .failed(retryable, reasonCode) where !retryable:
                return .failed(retryable: false, reasonCode: reasonCode)
            case .cancelled:
                return .cancelled
            case .pending, .failed:
                break
            }
        }

        let attempt = (records[idempotencyKey]?.attemptCount ?? 0) + 1
        upsert(OutboxDispatchRecord(
            idempotencyKey: idempotencyKey,
            channelID: channelID,
            state: .sending,
            attemptCount: attempt,
            updatedAt: now,
        ))

        let outcome: DeliveryOutcome
        let finalState: OutboxEntryState
        do {
            outcome = try await send()
            finalState = Self.state(from: outcome)
        } catch is CancellationError {
            outcome = .uncertain(reasonCode: "send_cancelled_in_flight")
            finalState = .uncertain(reasonCode: "send_cancelled_in_flight")
        } catch {
            outcome = .uncertain(reasonCode: "transport_timeout_or_unknown")
            finalState = .uncertain(reasonCode: "transport_timeout_or_unknown")
        }

        upsert(OutboxDispatchRecord(
            idempotencyKey: idempotencyKey,
            channelID: channelID,
            state: finalState,
            attemptCount: attempt,
            updatedAt: now,
        ))
        return outcome
    }

    /// Returns the latest dispatch record for `idempotencyKey`, if still retained.
    public func record(for idempotencyKey: String) -> OutboxDispatchRecord? {
        records[idempotencyKey]
    }

    /// Returns current tracked key count for bounded memory observability.
    public func trackedKeyCount() -> Int {
        records.count
    }

    // MARK: - Private Helpers

    private func upsert(_ record: OutboxDispatchRecord) {
        if records[record.idempotencyKey] == nil {
            insertionOrder.append(record.idempotencyKey)
        }
        records[record.idempotencyKey] = record
        while records.count > maxTrackedKeys, !insertionOrder.isEmpty {
            let evictIndex = insertionOrder.firstIndex { key in
                guard let existing = records[key] else { return true }
                return existing.state != .sending
            } ?? 0
            let oldest = insertionOrder.remove(at: evictIndex)
            records.removeValue(forKey: oldest)
        }
    }

    private static func state(from outcome: DeliveryOutcome) -> OutboxEntryState {
        switch outcome {
        case let .sent(remoteMessageID):
            .sent(remoteMessageID: remoteMessageID)
        case let .failed(retryable, reasonCode):
            .failed(retryable: retryable, reasonCode: reasonCode)
        case let .uncertain(reasonCode):
            .uncertain(reasonCode: reasonCode)
        case .cancelled:
            .cancelled
        }
    }
}
