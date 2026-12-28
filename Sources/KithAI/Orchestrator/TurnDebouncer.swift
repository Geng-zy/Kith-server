// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Reason a debounced inbound message batch was flushed for turn processing.
public enum DebounceFlushReason: String, Sendable, Equatable, Codable {
    case quietWindowElapsed, maxWindowReached, forced
}

/// Single inbound message entering the per-channel debounce buffer.
public struct DebouncedInboundMessage: Sendable, Equatable {
    public let messageID: String
    public let senderID: String
    public let isFromOwner: Bool
    public let text: String
    public let receivedAt: Date

    public init(messageID: String, senderID: String, isFromOwner: Bool, text: String, receivedAt: Date) {
        self.messageID = messageID
        self.senderID = senderID
        self.isFromOwner = isFromOwner
        self.text = text
        self.receivedAt = receivedAt
    }
}

/// Coalesced inbound turn batch ready for inference, carrying group-owner privilege status.
public struct DebouncedTurnBatch: Sendable, Equatable {
    public let channelKey: String
    public let messages: [DebouncedInboundMessage]
    public let allFromOwner: Bool
    public let flushReason: DebounceFlushReason

    public init(
        channelKey: String, messages: [DebouncedInboundMessage],
        allFromOwner: Bool, flushReason: DebounceFlushReason,
    ) {
        self.channelKey = channelKey
        self.messages = messages
        self.allFromOwner = allFromOwner
        self.flushReason = flushReason
    }
}

/// Configuration for sliding quiet-window debounce with a hard maximum wait cap.
public struct TurnDebounceConfig: Sendable, Equatable {
    public let debounceWindow: TimeInterval
    public let maxWindow: TimeInterval
    public let maxBufferedMessages: Int

    public init(debounceWindow: TimeInterval = 2.5, maxWindow: TimeInterval = 8.0, maxBufferedMessages: Int = 12) {
        let clamped = max(0, debounceWindow)
        self.debounceWindow = clamped
        self.maxWindow = max(clamped, maxWindow)
        self.maxBufferedMessages = max(1, maxBufferedMessages)
    }
}

/// Deterministic virtual-clock turn debouncer supporting 2.5s sliding extension, typing deferral,
/// 8.0s hard cap anti-starvation, recall removal, and group-owner purity tracking.
public actor TurnDebouncer {
    private struct PendingChannelBuffer {
        var messages: [DebouncedInboundMessage]
        let firstReceivedAt: Date
        let hardDeadline: Date
        var deadline: Date
    }

    public let config: TurnDebounceConfig
    private var buffers: [String: PendingChannelBuffer] = [:]

    public init(config: TurnDebounceConfig = TurnDebounceConfig()) {
        self.config = config
    }

    /// Buffers an inbound message and extends the sliding deadline up to `firstReceivedAt + maxWindow`.
    /// Immediately flushes and returns a batch if `maxBufferedMessages` or `hardDeadline` is reached.
    public func enqueue(_ message: DebouncedInboundMessage, channelKey: String, now: Date) -> DebouncedTurnBatch? {
        var buffer: PendingChannelBuffer
        if var existing = buffers[channelKey] {
            if !existing.messages.contains(where: { !$0.messageID.isEmpty && $0.messageID == message.messageID }) {
                existing.messages.append(message)
            }
            existing.deadline = min(existing.hardDeadline, now.addingTimeInterval(config.debounceWindow))
            buffer = existing
        } else {
            let hard = now.addingTimeInterval(config.maxWindow)
            let soft = min(hard, now.addingTimeInterval(config.debounceWindow))
            buffer = PendingChannelBuffer(messages: [message], firstReceivedAt: now, hardDeadline: hard, deadline: soft)
        }

        if buffer.messages.count >= config.maxBufferedMessages || now >= buffer.hardDeadline {
            buffers.removeValue(forKey: channelKey)
            return makeBatch(channelKey: channelKey, buffer: buffer, reason: .maxWindowReached)
        }
        buffers[channelKey] = buffer
        return nil
    }

    /// Extends the active quiet deadline on a typing indicator without exceeding `hardDeadline`.
    public func extendForTyping(channelKey: String, now: Date) {
        guard var buffer = buffers[channelKey] else { return }
        let extended = min(buffer.hardDeadline, now.addingTimeInterval(config.debounceWindow))
        buffer.deadline = min(buffer.hardDeadline, max(buffer.deadline, extended))
        buffers[channelKey] = buffer
    }

    /// Removes a recalled message still waiting in the debounce buffer; clears the channel if emptied.
    @discardableResult
    public func removeRecalledMessage(messageID: String, channelKey: String) -> Bool {
        guard var buffer = buffers[channelKey],
              let idx = buffer.messages.firstIndex(where: { $0.messageID == messageID })
        else { return false }
        buffer.messages.remove(at: idx)
        if buffer.messages.isEmpty { buffers.removeValue(forKey: channelKey) } else { buffers[channelKey] = buffer }
        return true
    }

    /// Flushes all channels whose deadline has elapsed at `now`, ordered deterministically.
    public func flushReadyBatches(now: Date) -> [DebouncedTurnBatch] {
        var ready: [(key: String, deadline: Date)] = []
        for (key, buf) in buffers where now >= buf.deadline {
            ready.append((key: key, deadline: buf.deadline))
        }
        ready.sort { lhs, rhs in lhs.deadline != rhs.deadline ? lhs.deadline < rhs.deadline : lhs.key < rhs.key }

        var batches: [DebouncedTurnBatch] = []
        for item in ready {
            guard let buffer = buffers.removeValue(forKey: item.key) else { continue }
            let hitCap = buffer.deadline >= buffer.hardDeadline && now >= buffer.hardDeadline
            batches.append(makeBatch(
                channelKey: item.key, buffer: buffer, reason: hitCap ? .maxWindowReached : .quietWindowElapsed,
            ))
        }
        return batches
    }

    /// Forces immediate flush of a buffered channel (e.g., on shutdown or explicit override).
    public func forceFlush(channelKey: String) -> DebouncedTurnBatch? {
        guard let buffer = buffers.removeValue(forKey: channelKey) else { return nil }
        return makeBatch(channelKey: channelKey, buffer: buffer, reason: .forced)
    }

    /// Returns the earliest pending deadline across all buffered channels for scheduler wakeups.
    public func nextDeadline() -> Date? { buffers.values.map(\.deadline).min() }

    private func makeBatch(
        channelKey: String, buffer: PendingChannelBuffer, reason: DebounceFlushReason,
    ) -> DebouncedTurnBatch {
        DebouncedTurnBatch(
            channelKey: channelKey, messages: buffer.messages,
            allFromOwner: buffer.messages.allSatisfy(\.isFromOwner), flushReason: reason,
        )
    }
}
