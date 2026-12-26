// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithCore
import KithMemory
import Testing

private actor HangingSpeechGenerator: ReminderSpeechGenerator {
    private var waiter: CheckedContinuation<String, any Error>?
    private(set) var wasCancelled = false

    func generateSpokenReminder(for _: ScheduledTaskRecord) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                if Task.isCancelled || wasCancelled {
                    wasCancelled = true
                    cont.resume(throwing: CancellationError())
                    return
                }
                waiter = cont
            }
        } onCancel: {
            Task { await self.cancelPending() }
        }
    }

    private func cancelPending() {
        wasCancelled = true
        waiter?.resume(throwing: CancellationError())
        waiter = nil
    }
}

private struct StaticSpeechGenerator: ReminderSpeechGenerator {
    let reply: String
    func generateSpokenReminder(for _: ScheduledTaskRecord) async throws -> String { reply }
}

private actor RecordingDeliverer: ScheduledTaskDeliverer {
    var shouldFail = false
    private(set) var delivered: [(taskID: String, text: String)] = []

    func setShouldFail(_ fail: Bool) { shouldFail = fail }

    func deliver(task: ScheduledTaskRecord, text: String) async throws {
        if shouldFail { throw URLError(.networkConnectionLost) }
        delivered.append((task.id, text))
    }
}

@Suite("QuietHoursWindow & FollowupScheduler Anti-Nag / Fallback Suite")
struct FollowupSchedulerTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step15b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup failed: \(error)") }
    }

    private func makeDate(y: Int, m: Int, d: Int, h: Int, min: Int = 0, tz: TimeZone) throws -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return try #require(cal.date(from: DateComponents(
            timeZone: tz,
            year: y,
            month: m,
            day: d,
            hour: h,
            minute: min,
        )))
    }

    // MARK: - 1. Speech Timeout Fallback & Delivery Failure -> Uncertain

    @Test
    func `Speech timeout cancels generator and falls back to fallbackText, while deliver error marks uncertain`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-sched-1", paths: paths)
        let t0 = Date(timeIntervalSince1970: 1_782_000_000)
        let due = t0.addingTimeInterval(60)
        let slowGen = HangingSpeechGenerator()
        let deliverer = RecordingDeliverer()
        let scheduler = FollowupScheduler(
            config: FollowupSchedulerConfig(speechTimeout: .milliseconds(30)),
            speechGenerator: slowGen, deliverer: deliverer,
        )

        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "t-timeout", characterID: "char-sched-1", originChannelID: "telegram:dm:1",
                targetChannelID: "telegram:dm:1", kind: .alarm, promptOrText: "提醒喝水",
                fallbackText: "时间到啦，记得喝口水", fireAt: due, createdByOwner: true,
            ),
            now: t0,
        )

        let outcomes1 = try await scheduler.processDueTasks(in: store, characterID: "char-sched-1", now: due)
        #expect(outcomes1 == [.sent(taskID: "t-timeout", text: "时间到啦，记得喝口水", usedFallback: true)])
        #expect(await slowGen.wasCancelled == true)
        let status1 = try await store.read { db in
            try String.fetchOne(db, sql: "SELECT status FROM scheduled_tasks WHERE id = 't-timeout'")
        }
        #expect(status1 == "sent")

        // Outbound delivery error transitions sending -> uncertain (never auto-resent).
        await deliverer.setShouldFail(true)
        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "t-err", characterID: "char-sched-1", originChannelID: "telegram:dm:1",
                targetChannelID: "telegram:dm:1", kind: .alarm, promptOrText: "提醒取快递",
                fallbackText: "别忘取快递", fireAt: due, createdByOwner: true,
            ),
            now: t0,
        )
        let outcomes2 = try await scheduler.processDueTasks(in: store, characterID: "char-sched-1", now: due)
        #expect(outcomes2 == [.uncertain(taskID: "t-err")])
        let status2 = try await store.read { db in
            try String.fetchOne(db, sql: "SELECT status FROM scheduled_tasks WHERE id = 't-err'")
        }
        #expect(status2 == "uncertain")
    }

    // MARK: - 2. [沉默] Abstention Without Backoff Penalty vs Alarm Mandatory Fallback

    @Test
    func `Followup silent token abstains with zero sends and no backoff penalty, while alarm falls back to fallbackText`(
    ) async throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-silent")
        let t0 = Date(timeIntervalSince1970: 1_782_100_000)
        let due = t0.addingTimeInterval(60)
        let deliverer = RecordingDeliverer()
        let scheduler = FollowupScheduler(
            speechGenerator: StaticSpeechGenerator(reply: "[沉默]"), deliverer: deliverer,
        )

        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "f-quiet", characterID: "char-silent", originChannelID: "telegram:dm:1",
                targetChannelID: "telegram:dm:1", kind: .followup, promptOrText: "看看要不要问候",
                fallbackText: "在忙吗", fireAt: due, createdByOwner: true,
            ),
            now: t0,
        )
        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "a-must", characterID: "char-silent", originChannelID: "telegram:dm:1",
                targetChannelID: "telegram:dm:1", kind: .alarm, promptOrText: "吃药闹钟",
                fallbackText: "该吃药啦", fireAt: due, createdByOwner: true,
            ),
            now: t0,
        )

        let outcomes = try await scheduler.processDueTasks(in: store, characterID: "char-silent", now: due)
        #expect(outcomes.contains(.abstainedSilent(taskID: "f-quiet")))
        #expect(outcomes.contains(.sent(taskID: "a-must", text: "该吃药啦", usedFallback: true)))
        #expect(await scheduler.currentBackoffLevel(for: "telegram:dm:1") == 0)
        #expect(await deliverer.delivered.map(\.taskID) == ["a-must"])

        let fStatus = try await store.read { db in
            try String.fetchOne(db, sql: "SELECT status FROM scheduled_tasks WHERE id = 'f-quiet'")
        }
        #expect(fStatus == "cancelled")
    }

    // MARK: - 3. Exponential Backoff (1x->2x->4x->8x) & Reconnect-Safe resetMisses

    @Test
    func `Followup backoff scales 1x-2x-4x-8x capped, ignores stale reconnect messages, and preserves alarms on reset`(
    ) async throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-backoff")
        let t0 = Date(timeIntervalSince1970: 1_782_200_000)
        let chan = "telegram:dm:owner"
        let deliverer = RecordingDeliverer()
        let scheduler = FollowupScheduler(
            config: FollowupSchedulerConfig(baseFollowupInterval: 1000, maxBackoffLevel: 3),
            speechGenerator: StaticSpeechGenerator(reply: "轻轻问候一下"), deliverer: deliverer,
        )

        var intervals: [Int64] = []
        for idx in 1 ... 4 {
            let task = try await scheduler.scheduleFollowupWithBackoff(
                in: store, id: "fu-\(idx)", characterID: "char-backoff", channelEntityID: chan,
                promptOrText: "随访 \(idx)", fallbackText: "随访兜底 \(idx)", now: t0,
            )
            intervals.append(task.fireAt - Int64(t0.timeIntervalSince1970))
        }
        #expect(intervals == [1000, 2000, 4000, 8000])
        #expect(await scheduler.currentBackoffLevel(for: chan) == 3)

        // Dispatch fu-1 at t0 + 1000 so lastMissAt is recorded as t0 + 1000.
        let missTime = t0.addingTimeInterval(1000)
        _ = try await scheduler.processDueTasks(in: store, characterID: "char-backoff", now: missTime)

        // Also schedule an explicit alarm that MUST survive resetMisses.
        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "alarm-keep", characterID: "char-backoff", originChannelID: chan, targetChannelID: chan,
                kind: .alarm, promptOrText: "明早闹钟", fallbackText: "起床啦",
                fireAt: missTime.addingTimeInterval(3600), createdByOwner: true,
            ),
            now: missTime,
        )

        // Stale reconnected message older than lastMissAt MUST be ignored.
        let ignored = try await scheduler.resetMisses(
            in: store, characterID: "char-backoff", channelEntityID: chan,
            messageTimestamp: missTime.addingTimeInterval(-30), now: missTime.addingTimeInterval(5),
        )
        #expect(ignored == false)
        #expect(await scheduler.currentBackoffLevel(for: chan) == 3)

        // Fresh owner message >= lastMissAt resets backoff & cancels pending followups while keeping alarm-keep.
        let reset = try await scheduler.resetMisses(
            in: store, characterID: "char-backoff", channelEntityID: chan,
            messageTimestamp: missTime.addingTimeInterval(10), now: missTime.addingTimeInterval(10),
        )
        #expect(reset == true)
        #expect(await scheduler.currentBackoffLevel(for: chan) == 0)
        let remaining = try await ScheduledTaskStore.listPendingTasks(
            in: store, characterID: "char-backoff", channelEntityID: chan,
        )
        #expect(remaining.map(\.id) == ["alarm-keep"])
    }

    // MARK: - 4. Cross-Midnight Quiet Hours (DST-Safe) & Never Blocks User Chat

    @Test
    func `Cross-midnight quiet hours defer followup DST-safely without backoff penalty, fire alarms on time, and allow user chat`(
    ) async throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-quiet")
        let ny = try #require(TimeZone(identifier: "America/New_York"))
        let quiet = QuietHoursWindow(
            isEnabled: true, startHour: 23, startMinute: 0, endHour: 7, endMinute: 30,
            allowAlarmsDuringQuietHours: true,
        )
        // US spring-forward DST night: 2026-03-07 23:30 EST -> next allowed is 2026-03-08 07:30 EDT (7h, not 8h).
        let quietNow = try makeDate(y: 2026, m: 3, d: 7, h: 23, min: 30, tz: ny)
        #expect(quiet.isQuiet(at: quietNow, timeZone: ny) == true)
        #expect(quiet.allowsUserInitiatedChat(at: quietNow, timeZone: ny) == true)

        let deliverer = RecordingDeliverer()
        let scheduler = FollowupScheduler(
            config: FollowupSchedulerConfig(quietHours: quiet, timeZone: ny),
            speechGenerator: StaticSpeechGenerator(reply: "准时响铃"), deliverer: deliverer,
        )

        let createdAt = quietNow.addingTimeInterval(-600)
        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "fu-night", characterID: "char-quiet", originChannelID: "telegram:dm:1",
                targetChannelID: "telegram:dm:1", kind: .followup, promptOrText: "深夜随访",
                fallbackText: "晚安随访", fireAt: quietNow, backoffLevel: 1, createdByOwner: true,
            ),
            now: createdAt,
        )
        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "alarm-night", characterID: "char-quiet", originChannelID: "telegram:dm:1",
                targetChannelID: "telegram:dm:1", kind: .alarm, promptOrText: "深夜闹钟",
                fallbackText: "闹钟响啦", fireAt: quietNow, createdByOwner: true,
            ),
            now: createdAt,
        )

        let outcomes = try await scheduler.processDueTasks(in: store, characterID: "char-quiet", now: quietNow)
        #expect(outcomes.contains(.sent(taskID: "alarm-night", text: "准时响铃", usedFallback: false)))

        guard case let .deferredForQuietHours(_, nextFireAt) = outcomes.first(where: {
            if case .deferredForQuietHours("fu-night", _) = $0 { return true }
            return false
        }) else {
            Issue.record("Expected fu-night to defer for quiet hours, got \(outcomes)"); return
        }
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = ny
        let comps = nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: nextFireAt)
        #expect(comps.year == 2026 && comps.month == 3 && comps.day == 8 && comps.hour == 7 && comps.minute == 30)
        #expect(nextFireAt.timeIntervalSince(quietNow) == 7 * 3600)

        let deferredTask = try #require(
            try await ScheduledTaskStore.listPendingTasks(in: store, characterID: "char-quiet").first,
        )
        #expect(deferredTask.id == "fu-night" && deferredTask.backoffLevel == 1)
    }
}
