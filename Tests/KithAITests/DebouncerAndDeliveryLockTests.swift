// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import Testing

private actor SignalGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        opened = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if opened { return }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }
}

private actor OrderedLog {
    private(set) var events: [String] = []
    func append(_ event: String) { events.append(event) }
}

private actor HookRecorder {
    private(set) var reasons: [TurnInterruptionReason] = []
    func record(_ reason: TurnInterruptionReason) { reasons.append(reason) }
}

@Suite("TurnDebouncer & DeliveryLockCoordinator Deterministic Suite")
struct DebouncerAndDeliveryLockTests {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    private func atOffset(_ seconds: TimeInterval) -> Date {
        baseTime.addingTimeInterval(seconds)
    }

    // MARK: - 1. 2.5s Sliding Extension, 8.0s Hard Cap, Recall Removal & Group Owner Purity

    @Test
    func `TurnDebouncer slides 2.5s quiet window, enforces 8.0s hard cap, strips recalls, and tracks allFromOwner`(
    ) async throws {
        let debouncer = TurnDebouncer(config: TurnDebounceConfig(debounceWindow: 2.5, maxWindow: 8.0))
        let dmKey = "telegram:dm:owner"

        // t=0.0s, 2.0s, 4.0s fragmented messages -> deadline slides to 6.5s.
        #expect(await debouncer.enqueue(
            DebouncedInboundMessage(
                messageID: "m1",
                senderID: "owner",
                isFromOwner: true,
                text: "在吗",
                receivedAt: atOffset(0),
            ),
            channelKey: dmKey, now: atOffset(0),
        ) == nil)
        #expect(await debouncer.nextDeadline() == atOffset(2.5))

        #expect(await debouncer.enqueue(
            DebouncedInboundMessage(
                messageID: "m2",
                senderID: "owner",
                isFromOwner: true,
                text: "错字撤回",
                receivedAt: atOffset(2.0),
            ),
            channelKey: dmKey, now: atOffset(2.0),
        ) == nil)
        #expect(await debouncer.nextDeadline() == atOffset(4.5))

        // Owner recalls m2 during debounce wait -> removed cleanly before flush.
        #expect(await debouncer.removeRecalledMessage(messageID: "m2", channelKey: dmKey) == true)

        #expect(await debouncer.enqueue(
            DebouncedInboundMessage(
                messageID: "m3",
                senderID: "owner",
                isFromOwner: true,
                text: "今晚吃火锅",
                receivedAt: atOffset(4.0),
            ),
            channelKey: dmKey, now: atOffset(4.0),
        ) == nil)
        #expect(await debouncer.nextDeadline() == atOffset(6.5))

        // t=6.4s -> NOT ready yet.
        #expect(await debouncer.flushReadyBatches(now: atOffset(6.4)).isEmpty)

        // t=6.5s -> flushes exactly m1 + m3 (m2 recalled) with .quietWindowElapsed and allFromOwner == true.
        let flushed = await debouncer.flushReadyBatches(now: atOffset(6.5))
        #expect(flushed.count == 1)
        let dmBatch = try #require(flushed.first)
        #expect(dmBatch.flushReason == .quietWindowElapsed)
        #expect(dmBatch.allFromOwner == true)
        #expect(dmBatch.messages.map(\.messageID) == ["m1", "m3"])

        // Continuous typing extensions hit 8.0s hard cap and never starve.
        let groupKey = "onebot:group:1001"
        _ = await debouncer.enqueue(
            DebouncedInboundMessage(
                messageID: "g1",
                senderID: "owner",
                isFromOwner: true,
                text: "大家",
                receivedAt: atOffset(10.0),
            ),
            channelKey: groupKey, now: atOffset(10.0),
        )
        for typingAt in [12.0, 14.0, 16.0, 17.5] {
            await debouncer.extendForTyping(channelKey: groupKey, now: atOffset(typingAt))
        }
        // Single non-owner message mixed into group batch immediately sets allFromOwner == false.
        _ = await debouncer.enqueue(
            DebouncedInboundMessage(
                messageID: "g2",
                senderID: "friend-9",
                isFromOwner: false,
                text: "我也来",
                receivedAt: atOffset(17.8),
            ),
            channelKey: groupKey, now: atOffset(17.8),
        )
        #expect(await debouncer.nextDeadline() == atOffset(18.0))
        #expect(await debouncer.flushReadyBatches(now: atOffset(17.9)).isEmpty)

        let hardFlushed = await debouncer.flushReadyBatches(now: atOffset(18.0))
        let groupBatch = try #require(hardFlushed.first)
        #expect(groupBatch.flushReason == .maxWindowReached)
        #expect(groupBatch.allFromOwner == false)
        #expect(groupBatch.messages.map(\.messageID) == ["g1", "g2"])
    }

    // MARK: - 2. Mid-Delivery Barge-In / Recall Aborts Remaining Bubbles

    @Test
    func `DeliveryLockCoordinator aborts remaining bubbles immediately on ownerBargeIn and fires cancel hook`(
    ) async throws {
        let coordinator = DeliveryLockCoordinator()
        let channel = "telegram:dm:owner"
        let hookRecorder = HookRecorder()
        let hookFired = SignalGate()
        let firstBubbleSent = SignalGate()
        let allowNextCheck = SignalGate()
        let sentBubbles = OrderedLog()

        let token = await coordinator.beginTurnDelivery(channelKey: channel) { reason in
            Task {
                await hookRecorder.record(reason)
                await hookFired.signal()
            }
        }

        let deliveryTask = Task {
            try await coordinator.withChannelSendLock(channelKey: channel) {
                let bubbles = ["第一泡", "第二泡", "第三泡", "第四泡"]
                for (index, bubble) in bubbles.enumerated() {
                    guard await coordinator.isEpochActive(token) else { break }
                    await sentBubbles.append(bubble)
                    if index == 0 {
                        await firstBubbleSent.signal()
                        await allowNextCheck.wait()
                    }
                }
            }
        }

        // Wait deterministically until bubble 1 is sent, then barge in!
        await firstBubbleSent.wait()
        let record = await coordinator.interruptDelivery(
            channelKey: channel, reason: .ownerBargeIn, now: atOffset(100),
        )
        await hookFired.wait()
        #expect(record.interruptedEpoch == token.epoch)
        #expect(record.reason == .ownerBargeIn)
        #expect(await coordinator.isEpochActive(token) == false)
        #expect(await coordinator.lastInterruption(for: channel) == record)
        #expect(await hookRecorder.reasons == [.ownerBargeIn])

        // Resume delivery loop -> bubbles 2..4 MUST be skipped.
        await allowNextCheck.signal()
        try await deliveryTask.value
        #expect(await sentBubbles.events == ["第一泡"])
    }

    // MARK: - 3. Per-Channel FIFO Mutual Exclusion & Cancellation-Safe Queue

    @Test
    func `DeliveryLockCoordinator serializes concurrent channel sends FIFO and survives cancelled waiters`(
    ) async throws {
        let coordinator = DeliveryLockCoordinator()
        let channel = "onebot:dm:42"
        let log = OrderedLog()

        let task1Started = SignalGate()
        let releaseTask1 = SignalGate()
        let task2Queued = SignalGate()
        let task3Queued = SignalGate()

        let task1 = Task {
            try await coordinator.withChannelSendLock(channelKey: channel) {
                await log.append("t1-start")
                await task1Started.signal()
                await releaseTask1.wait()
                await log.append("t1-end")
            }
        }
        await task1Started.wait()

        // Task 2 queues behind Task 1, then gets cancelled before acquiring lock.
        let task2 = Task {
            try await coordinator.withChannelSendLock(
                channelKey: channel,
                onQueued: { Task { await task2Queued.signal() } },
            ) {
                await log.append("t2-should-not-run")
            }
        }
        await task2Queued.wait()

        // Task 3 queues behind Task 2 and MUST still acquire the lock cleanly after Task 2 cancels.
        let task3 = Task {
            try await coordinator.withChannelSendLock(
                channelKey: channel,
                onQueued: { Task { await task3Queued.signal() } },
            ) {
                await log.append("t3-start")
                await log.append("t3-end")
            }
        }
        await task3Queued.wait()

        task2.cancel()
        await #expect(throws: CancellationError.self) {
            try await task2.value
        }

        await releaseTask1.signal()
        try await task1.value
        try await task3.value

        #expect(await log.events == ["t1-start", "t1-end", "t3-start", "t3-end"])
    }
}
