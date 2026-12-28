// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Unified interruption causes that abort in-flight generation and remaining outbound bubbles.
public enum TurnInterruptionReason: String, Sendable, Equatable, Codable {
    case ownerBargeIn, userRecall, networkTimeout, daemonRestart, userStop
}

/// Monotonic per-channel delivery epoch token checked prior to emitting each segmented bubble.
public struct DeliveryEpochToken: Sendable, Equatable {
    public let channelKey: String
    public let epoch: UInt64

    public init(channelKey: String, epoch: UInt64) {
        self.channelKey = channelKey
        self.epoch = epoch
    }
}

/// Audit record capturing the most recent delivery interruption on a channel.
public struct DeliveryInterruptionRecord: Sendable, Equatable {
    public let channelKey: String
    public let interruptedEpoch: UInt64
    public let reason: TurnInterruptionReason
    public let interruptedAt: Date

    public init(channelKey: String, interruptedEpoch: UInt64, reason: TurnInterruptionReason, interruptedAt: Date) {
        self.channelKey = channelKey
        self.interruptedEpoch = interruptedEpoch
        self.reason = reason
        self.interruptedAt = interruptedAt
    }
}

/// Coordinates per-channel FIFO send mutual exclusion (preventing proactive followups from
/// interleaving mid-reply) and epoch-based immediate interruption on barge-in or recall.
public actor DeliveryLockCoordinator {
    private var lockedChannels: Set<String> = []
    private var lockWaiters: [String: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)]] = [:]
    private var epochs: [String: UInt64] = [:]
    private var interruptHandlers: [String: (epoch: UInt64, handler: @Sendable (TurnInterruptionReason) -> Void)] = [:]
    private var interruptions: [String: DeliveryInterruptionRecord] = [:]

    public init() {}

    /// Executes `operation` under an exclusive per-channel FIFO send lock with cancellation-safe queueing.
    public func withChannelSendLock<T: Sendable>(
        channelKey: String,
        onQueued: (@Sendable () -> Void)? = nil,
        operation: @Sendable () async throws -> T,
    ) async throws -> T {
        try await acquireSendLock(for: channelKey, onQueued: onQueued)
        defer { releaseSendLock(for: channelKey) }
        try Task.checkCancellation()
        return try await operation()
    }

    /// Starts a new delivery epoch for `channelKey`, optionally registering an in-flight cancel hook.
    public func beginTurnDelivery(
        channelKey: String,
        onInterrupt: (@Sendable (TurnInterruptionReason) -> Void)? = nil,
    ) -> DeliveryEpochToken {
        let nextEpoch = (epochs[channelKey] ?? 0) + 1
        epochs[channelKey] = nextEpoch
        if let onInterrupt {
            interruptHandlers[channelKey] = (nextEpoch, onInterrupt)
        } else {
            interruptHandlers.removeValue(forKey: channelKey)
        }
        return DeliveryEpochToken(channelKey: channelKey, epoch: nextEpoch)
    }

    /// Attaches an interrupt hook to an already-issued token; fires immediately if the token is already stale.
    public func registerInterruptHandler(
        for token: DeliveryEpochToken,
        handler: @escaping @Sendable (TurnInterruptionReason) -> Void,
    ) {
        guard epochs[token.channelKey] == token.epoch else {
            handler(interruptions[token.channelKey]?.reason ?? .ownerBargeIn)
            return
        }
        interruptHandlers[token.channelKey] = (token.epoch, handler)
    }

    /// Returns `true` only while `token` remains the latest active epoch for its channel.
    public func isEpochActive(_ token: DeliveryEpochToken) -> Bool { epochs[token.channelKey] == token.epoch }

    /// Immediately invalidates the active epoch, records the interruption, and fires any in-flight cancel hook.
    @discardableResult
    public func interruptDelivery(
        channelKey: String, reason: TurnInterruptionReason, now: Date = Date(),
    ) -> DeliveryInterruptionRecord {
        let interruptedEpoch = epochs[channelKey] ?? 0
        epochs[channelKey] = interruptedEpoch + 1
        let record = DeliveryInterruptionRecord(
            channelKey: channelKey, interruptedEpoch: interruptedEpoch, reason: reason, interruptedAt: now,
        )
        interruptions[channelKey] = record
        if let entry = interruptHandlers.removeValue(forKey: channelKey) {
            entry.handler(reason)
        }
        return record
    }

    /// Clears the registered interrupt hook after a turn completes normally.
    public func finishTurnDelivery(_ token: DeliveryEpochToken) {
        if let entry = interruptHandlers[token.channelKey], entry.epoch == token.epoch {
            interruptHandlers.removeValue(forKey: token.channelKey)
        }
    }

    /// Returns the most recent interruption record for `channelKey`, if any.
    public func lastInterruption(for channelKey: String) -> DeliveryInterruptionRecord? { interruptions[channelKey] }

    // MARK: - Cancellation-Safe FIFO Lock Queue

    private func acquireSendLock(for channelKey: String, onQueued: (@Sendable () -> Void)?) async throws {
        try Task.checkCancellation()
        if !lockedChannels.contains(channelKey) {
            lockedChannels.insert(channelKey)
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { cont.resume(throwing: CancellationError()); return }
                if !lockedChannels.contains(channelKey) {
                    lockedChannels.insert(channelKey)
                    cont.resume()
                    return
                }
                lockWaiters[channelKey, default: []].append((waiterID, cont))
                onQueued?()
            }
        } onCancel: {
            Task { await self.cancelWaiter(channelKey: channelKey, waiterID: waiterID) }
        }
    }

    private func releaseSendLock(for channelKey: String) {
        guard var queue = lockWaiters[channelKey], !queue.isEmpty else {
            lockedChannels.remove(channelKey)
            return
        }
        let next = queue.removeFirst()
        lockWaiters[channelKey] = queue.isEmpty ? nil : queue
        next.continuation.resume()
    }

    private func cancelWaiter(channelKey: String, waiterID: UUID) {
        guard var queue = lockWaiters[channelKey],
              let idx = queue.firstIndex(where: { $0.id == waiterID }) else { return }
        let removed = queue.remove(at: idx)
        lockWaiters[channelKey] = queue.isEmpty ? nil : queue
        removed.continuation.resume(throwing: CancellationError())
    }
}
