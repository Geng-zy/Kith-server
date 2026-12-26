// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts
import KithCore
import KithMemory
import Testing

@Suite("ReminderTimeParser & ScheduledTaskStore 4-State Anti-Double-Send Suite")
struct ScheduledTaskStoreTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step15a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup failed: \(error)") }
    }

    private func makeDate(
        y: Int, m: Int, d: Int, h: Int, min: Int = 0, tz: TimeZone,
    ) throws -> Date {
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

    // MARK: - 1. ReminderTimeParser Formats, DST Rollover & [10s, 365d] Bounds

    @Test
    func `ReminderTimeParser parses relative and absolute formats, rolls over DST-safely, and rejects out-of-range times`(
    ) throws {
        let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let now = try makeDate(y: 2026, m: 6, d: 20, h: 14, min: 0, tz: shanghai)

        #expect(try ReminderTimeParser.parse("+15m", now: now, timeZone: shanghai).get().fireAt == now
            .addingTimeInterval(900))
        #expect(try ReminderTimeParser.parse("30分钟后", now: now, timeZone: shanghai).get().fireAt == now
            .addingTimeInterval(1800))
        #expect(try ReminderTimeParser.parse("半小时后", now: now, timeZone: shanghai).get().fireAt == now
            .addingTimeInterval(1800))
        #expect(try ReminderTimeParser.parse("1小时30分钟后", now: now, timeZone: shanghai).get().fireAt == now
            .addingTimeInterval(5400))

        let tomorrow830 = try makeDate(y: 2026, m: 6, d: 21, h: 8, min: 30, tz: shanghai)
        #expect(try ReminderTimeParser.parse("明天 08:30", now: now, timeZone: shanghai).get().fireAt == tomorrow830)

        let jul1 = try makeDate(y: 2026, m: 7, d: 1, h: 9, min: 0, tz: shanghai)
        #expect(try ReminderTimeParser.parse("2026-07-01 09:00", now: now, timeZone: shanghai).get().fireAt == jul1)

        // Past HH:mm rolls to tomorrow across US spring-forward DST (2026-03-08 02:00 EST -> 03:00 EDT).
        let ny = try #require(TimeZone(identifier: "America/New_York"))
        let beforeDST = try makeDate(y: 2026, m: 3, d: 7, h: 22, min: 0, tz: ny)
        let rolled = try ReminderTimeParser.parse("08:30", now: beforeDST, timeZone: ny).get().fireAt
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = ny
        let rc = nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: rolled)
        #expect(rc.year == 2026 && rc.month == 3 && rc.day == 8 && rc.hour == 8 && rc.minute == 30)
        // Elapsed duration across the 23h spring-forward night is 9.5h (34,200s), not 10.5h.
        #expect(rolled.timeIntervalSince(beforeDST) == 34200)

        // Hard boundary rejections: < 10s (.tooSoon) and > 365d (.tooFar).
        #expect(ReminderTimeParser.parse("+5s", now: now, timeZone: shanghai) == .failure(.tooSoon(minimumSeconds: 10)))
        #expect(ReminderTimeParser.parse("+400d", now: now, timeZone: shanghai) == .failure(.tooFar(maximumDays: 365)))
    }

    // MARK: - 2. Cross-Chat Authority, Dual Quotas & Disambiguated Keyword Cancellation

    @Test
    func `ScheduledTaskStore blocks non-owner cross-chat, enforces 10-channel and 50-global quotas, and rejects ambiguous keyword delete`(
    ) async throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-quota")
        let now = Date(timeIntervalSince1970: 1_781_000_000)
        let future = now.addingTimeInterval(3600)

        // Non-owner targeting another channel MUST fail with .securityToolForbidden.
        do {
            _ = try await ScheduledTaskStore.scheduleTask(
                in: store,
                input: CreateScheduledTaskInput(
                    characterID: "char-quota", originChannelID: "onebot:group:1", targetChannelID: "telegram:dm:owner",
                    kind: .alarm, promptOrText: "提醒开会", fallbackText: "开会啦", fireAt: future, createdByOwner: false,
                ),
                now: now,
            )
            Issue.record("Expected non-owner cross-chat schedule to throw")
        } catch let error as KithDomainError {
            #expect(error.code == .securityToolForbidden)
        }

        // Same-channel non-owner alarm is allowed.
        let allowed = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "t-same", characterID: "char-quota", originChannelID: "onebot:group:1",
                targetChannelID: "onebot:group:1",
                kind: .alarm, promptOrText: "提醒喝水一次", fallbackText: "记得喝水", fireAt: future, createdByOwner: false,
            ),
            now: now,
        )
        #expect(allowed.status == .pending)

        // Fill channel 1 to 10 pending (1 already inserted -> add 9 more).
        for i in 2 ... 10 {
            let text = i == 2 ? "提醒喝水二次" : "唯一关键词任务-\(i)"
            _ = try await ScheduledTaskStore.scheduleTask(
                in: store,
                input: CreateScheduledTaskInput(
                    id: "c1-\(i)", characterID: "char-quota", originChannelID: "onebot:group:1",
                    targetChannelID: "onebot:group:1", kind: .alarm, promptOrText: text,
                    fallbackText: text, fireAt: future.addingTimeInterval(Double(i * 60)), createdByOwner: true,
                ),
                now: now,
            )
        }
        // 11th pending task in same channel MUST throw .budgetExceeded.
        do {
            _ = try await ScheduledTaskStore.scheduleTask(
                in: store,
                input: CreateScheduledTaskInput(
                    characterID: "char-quota", originChannelID: "onebot:group:1", targetChannelID: "onebot:group:1",
                    kind: .alarm, promptOrText: "超限第11条", fallbackText: "超限", fireAt: future, createdByOwner: true,
                ),
                now: now,
            )
            Issue.record("Expected channel quota overflow")
        } catch let error as KithDomainError {
            #expect(error.code == .budgetExceeded)
        }

        // Ambiguous keyword "喝水" matches 2 tasks -> MUST NOT delete either.
        let ambig = try await ScheduledTaskStore.closeReminderByKeyword(
            in: store, characterID: "char-quota", keyword: "喝水", channelEntityID: "onebot:group:1", now: now,
        )
        guard case let .ambiguous(matches) = ambig else {
            Issue.record("Expected ambiguous result, got \(ambig)"); return
        }
        #expect(matches.count == 2)
        #expect(try await ScheduledTaskStore.listPendingTasks(in: store, characterID: "char-quota").count == 10)

        // Unique keyword cancels cleanly.
        let unique = try await ScheduledTaskStore.closeReminderByKeyword(
            in: store, characterID: "char-quota", keyword: "唯一关键词任务-5", channelEntityID: "onebot:group:1", now: now,
        )
        guard case let .cancelled(cancelledTask) = unique else {
            Issue.record("Expected unique cancel, got \(unique)"); return
        }
        #expect(cancelledTask.id == "c1-5")

        // Fill remaining global capacity up to 50 across channels 2..6 (9 currently pending -> add 41).
        for idx in 1 ... 41 {
            let chan = "telegram:dm:c\((idx / 9) + 2)"
            _ = try await ScheduledTaskStore.scheduleTask(
                in: store,
                input: CreateScheduledTaskInput(
                    id: "g-\(idx)", characterID: "char-quota", originChannelID: chan, targetChannelID: chan,
                    kind: .alarm, promptOrText: "全局-\(idx)", fallbackText: "全局-\(idx)",
                    fireAt: future.addingTimeInterval(Double(idx * 60)), createdByOwner: true,
                ),
                now: now,
            )
        }
        // 51st pending task globally MUST throw .budgetExceeded.
        do {
            _ = try await ScheduledTaskStore.scheduleTask(
                in: store,
                input: CreateScheduledTaskInput(
                    characterID: "char-quota", originChannelID: "telegram:dm:fresh",
                    targetChannelID: "telegram:dm:fresh",
                    kind: .alarm, promptOrText: "第51条", fallbackText: "第51条", fireAt: future, createdByOwner: true,
                ),
                now: now,
            )
            Issue.record("Expected global 50-task quota overflow")
        } catch let error as KithDomainError {
            #expect(error.code == .budgetExceeded)
        }
    }

    // MARK: - 3. 4-State Atomic Delivery & Crash Recovery (sending -> uncertain Never Resends)

    @Test
    func `ClaimDueTasks claims atomically once and crash recovery marks stale sending as uncertain never to resend`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-wal-task", paths: paths)
        let t0 = Date(timeIntervalSince1970: 1_781_100_000)
        let dueAt = t0.addingTimeInterval(60)

        _ = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: "alarm-1", characterID: "char-wal-task", originChannelID: "telegram:dm:owner",
                targetChannelID: "telegram:dm:owner", kind: .alarm, promptOrText: "该吃药啦",
                fallbackText: "时间到啦，记得吃药", fireAt: dueAt, createdByOwner: true,
            ),
            now: t0,
        )

        // Claim at due time -> atomically transitions pending -> sending.
        let claimed1 = try await ScheduledTaskStore.claimDueTasks(
            in: store, characterID: "char-wal-task", now: dueAt,
        )
        #expect(claimed1.map(\.id) == ["alarm-1"] && claimed1.first?.status == .sending)

        // Second claim immediately returns empty (no double-claim).
        let claimed2 = try await ScheduledTaskStore.claimDueTasks(
            in: store, characterID: "char-wal-task", now: dueAt.addingTimeInterval(5),
        )
        #expect(claimed2.isEmpty)

        // Simulate daemon crash & restart -> stale sending becomes uncertain and NEVER re-claims.
        let recovered = try await ScheduledTaskStore.recoverStaleSendingOnStartup(
            in: store, characterID: "char-wal-task", now: dueAt.addingTimeInterval(30),
        )
        #expect(recovered == ["alarm-1"])

        let afterRecoveryClaims = try await ScheduledTaskStore.claimDueTasks(
            in: store, characterID: "char-wal-task", now: dueAt.addingTimeInterval(3600),
        )
        #expect(afterRecoveryClaims.isEmpty)

        let dbStatus = try await store.read { db in
            try String.fetchOne(db, sql: "SELECT status FROM scheduled_tasks WHERE id = 'alarm-1'")
        }
        #expect(dbStatus == "uncertain")
    }
}
