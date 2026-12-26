// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts

/// Unified SQLite repository for explicit alarms and proactive followups enforcing strict
/// `[10s, 365d]` bounds, non-owner cross-chat blocking, per-channel/global quotas, disambiguated
/// cancellation, and atomic 4-state (`pending -> sending -> sent/uncertain`) anti-double-send delivery.
public enum ScheduledTaskStore: Sendable {
    public static let maxPendingPerChannel = 10
    public static let maxPendingPerCharacter = 50

    public static func scheduleTask(
        in store: CharacterDatabaseStore, input: CreateScheduledTaskInput, now: Date = Date(),
    ) async throws -> ScheduledTaskRecord {
        if let timeErr = ReminderTimeParser.validateLeadTime(fireAt: input.fireAt, now: now) {
            throw KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "schedule.error.invalid_time_window",
                diagnosticDetail: "Scheduled time out of [10s, 365d] bounds: \(timeErr).",
            )
        }
        if !input.createdByOwner, input.targetChannelID != input.originChannelID {
            throw KithDomainError(
                code: .securityToolForbidden, userFacingSummaryKey: "schedule.error.cross_chat_forbidden",
                diagnosticDetail: "Non-owner cannot schedule tasks targeting another channel.",
            )
        }
        guard !MemoryPrivacyGuard.inspectSensitive(input.promptOrText).isBlocked,
              !MemoryPrivacyGuard.inspectSensitive(input.fallbackText).isBlocked else {
            throw KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "schedule.error.sensitive_content_blocked",
                diagnosticDetail: "Sensitive content rejected in scheduled task.",
            )
        }
        let cleanPrompt = MemoryPrivacyGuard.sanitizeMemoryGist(input.promptOrText)
        let cleanFallback = MemoryPrivacyGuard.sanitizeMemoryGist(input.fallbackText)
        guard !cleanPrompt.isEmpty, !cleanFallback.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "schedule.error.empty_content",
                diagnosticDetail: "Scheduled task text is empty after sanitization.",
            )
        }

        let fireUnix = Int64(input.fireAt.timeIntervalSince1970.rounded(.down))
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        let safeBackoff = max(0, input.backoffLevel)
        return try await store.write { db in
            let chanCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM scheduled_tasks WHERE character_id = ? AND channel_entity_id = ? AND status = 'pending'",
                arguments: [input.characterID, input.targetChannelID],
            ) ?? 0
            guard chanCount < maxPendingPerChannel else {
                throw KithDomainError(
                    code: .budgetExceeded, userFacingSummaryKey: "schedule.error.channel_quota_exceeded",
                    diagnosticDetail: "Channel pending task quota (\(maxPendingPerChannel)) reached.",
                )
            }
            let totalCount = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM scheduled_tasks WHERE character_id = ? AND status = 'pending'",
                arguments: [input.characterID],
            ) ?? 0
            guard totalCount < maxPendingPerCharacter else {
                throw KithDomainError(
                    code: .budgetExceeded, userFacingSummaryKey: "schedule.error.global_quota_exceeded",
                    diagnosticDetail: "Character pending task quota (\(maxPendingPerCharacter)) reached.",
                )
            }
            try db.execute(
                sql: """
                INSERT INTO scheduled_tasks (
                    id, character_id, channel_entity_id, kind, prompt_or_text, fallback_text,
                    fire_at, status, backoff_level, created_by_owner, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?)
                """,
                arguments: [
                    input.id, input.characterID, input.targetChannelID, input.kind.rawValue,
                    cleanPrompt, cleanFallback, fireUnix, safeBackoff, input.createdByOwner ? 1 : 0, nowUnix,
                ],
            )
            return ScheduledTaskRecord(
                id: input.id, characterID: input.characterID, channelEntityID: input.targetChannelID,
                promptOrText: cleanPrompt, fallbackText: cleanFallback, kind: input.kind, status: .pending,
                fireAt: fireUnix, updatedAt: nowUnix, backoffLevel: safeBackoff, createdByOwner: input.createdByOwner,
            )
        }
    }

    /// Cancels a unique pending task matching `keyword`; refuses blind deletion when `>= 2` match.
    public static func closeReminderByKeyword(
        in store: CharacterDatabaseStore, characterID: String, keyword: String,
        channelEntityID: String? = nil, now: Date = Date(),
    ) async throws -> CloseReminderResult {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notFound }
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))

        return try await store.write { db in
            let pending = try fetchPending(in: db, characterID: characterID, channelEntityID: channelEntityID)
            let matches = pending.filter {
                $0.promptOrText.localizedCaseInsensitiveContains(trimmed)
                    || $0.fallbackText.localizedCaseInsensitiveContains(trimmed)
            }
            if matches.isEmpty { return .notFound }
            if matches.count > 1 { return .ambiguous(matches) }

            let target = matches[0]
            try db.execute(
                sql: "UPDATE scheduled_tasks SET status = 'cancelled', updated_at = ? WHERE id = ? AND character_id = ? AND status = 'pending'",
                arguments: [nowUnix, target.id, characterID],
            )
            return .cancelled(target.withStatus(.cancelled, updatedAt: nowUnix))
        }
    }

    public static func cancelTask(
        in store: CharacterDatabaseStore, characterID: String, taskID: String, now: Date = Date(),
    ) async throws -> Bool {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            try db.execute(
                sql: "UPDATE scheduled_tasks SET status = 'cancelled', updated_at = ? WHERE id = ? AND character_id = ? AND status = 'pending'",
                arguments: [nowUnix, taskID, characterID],
            )
            return db.changesCount > 0
        }
    }

    /// Atomically transitions due `pending` tasks to `sending` inside one write transaction.
    public static func claimDueTasks(
        in store: CharacterDatabaseStore, characterID: String, now: Date = Date(), limit: Int = 20,
    ) async throws -> [ScheduledTaskRecord] {
        guard limit > 0 else { return [] }
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, character_id, channel_entity_id, kind, prompt_or_text, fallback_text,
                       fire_at, status, backoff_level, created_by_owner, updated_at
                FROM scheduled_tasks
                WHERE character_id = ? AND status = 'pending' AND fire_at <= ?
                ORDER BY fire_at ASC, id ASC LIMIT ?
                """,
                arguments: [characterID, nowUnix, limit],
            )
            var claimed: [ScheduledTaskRecord] = []
            for row in rows {
                guard let rec = decodeRecord(row) else { continue }
                try db.execute(
                    sql: "UPDATE scheduled_tasks SET status = 'sending', updated_at = ? WHERE id = ? AND character_id = ? AND status = 'pending'",
                    arguments: [nowUnix, rec.id, characterID],
                )
                if db.changesCount > 0 { claimed.append(rec.withStatus(.sending, updatedAt: nowUnix)) }
            }
            return claimed
        }
    }

    public static func markSent(
        in store: CharacterDatabaseStore, characterID: String, taskID: String, now: Date = Date(),
    ) async throws -> Bool {
        try await transitionSending(in: store, characterID: characterID, taskID: taskID, to: .sent, now: now)
    }

    public static func markUncertain(
        in store: CharacterDatabaseStore, characterID: String, taskID: String, now: Date = Date(),
    ) async throws -> Bool {
        try await transitionSending(in: store, characterID: characterID, taskID: taskID, to: .uncertain, now: now)
    }

    /// Startup crash recovery: converts stale `sending` rows into `uncertain` so they never auto-resend.
    public static func recoverStaleSendingOnStartup(
        in store: CharacterDatabaseStore, characterID: String, now: Date = Date(),
    ) async throws -> [String] {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            let ids = try String.fetchAll(
                db,
                sql: "SELECT id FROM scheduled_tasks WHERE character_id = ? AND status = 'sending' ORDER BY fire_at ASC, id ASC",
                arguments: [characterID],
            )
            guard !ids.isEmpty else { return [] }
            try db.execute(
                sql: "UPDATE scheduled_tasks SET status = 'uncertain', updated_at = ? WHERE character_id = ? AND status = 'sending'",
                arguments: [nowUnix, characterID],
            )
            return ids
        }
    }

    public static func listPendingTasks(
        in store: CharacterDatabaseStore, characterID: String, channelEntityID: String? = nil,
    ) async throws -> [ScheduledTaskRecord] {
        try await store
            .read { db in try fetchPending(in: db, characterID: characterID, channelEntityID: channelEntityID) }
    }

    /// Requeues a `sending` task back to `pending` at `newFireAt` (e.g. quiet-hours deferral).
    public static func requeueSendingTask(
        in store: CharacterDatabaseStore, characterID: String, taskID: String,
        newFireAt: Date, newBackoffLevel: Int? = nil, now: Date = Date(),
    ) async throws -> ScheduledTaskRecord? {
        try await updateTaskFireTime(
            in: store, characterID: characterID, taskID: taskID, fromStatus: .sending,
            newFireAt: newFireAt, newBackoffLevel: newBackoffLevel, now: now,
        )
    }

    /// Cancels a `sending` task prior to outbound delivery (e.g. `[沉默]` abstention).
    public static func cancelSendingTask(
        in store: CharacterDatabaseStore, characterID: String, taskID: String, now: Date = Date(),
    ) async throws -> Bool {
        try await transitionSending(in: store, characterID: characterID, taskID: taskID, to: .cancelled, now: now)
    }

    /// Cancels all pending `.followup` tasks for `channelEntityID`, strictly preserving `.alarm` tasks.
    public static func cancelPendingFollowups(
        in store: CharacterDatabaseStore, characterID: String, channelEntityID: String, now: Date = Date(),
    ) async throws -> Int {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            try db.execute(
                sql: """
                UPDATE scheduled_tasks SET status = 'cancelled', updated_at = ?
                WHERE character_id = ? AND channel_entity_id = ? AND kind = 'followup' AND status = 'pending'
                """,
                arguments: [nowUnix, characterID, channelEntityID],
            )
            return db.changesCount
        }
    }

    public static func reschedulePendingTask(
        in store: CharacterDatabaseStore, characterID: String, taskID: String,
        newFireAt: Date, newBackoffLevel: Int? = nil, now: Date = Date(),
    ) async throws -> ScheduledTaskRecord? {
        try await updateTaskFireTime(
            in: store, characterID: characterID, taskID: taskID, fromStatus: .pending,
            newFireAt: newFireAt, newBackoffLevel: newBackoffLevel, now: now,
        )
    }

    // MARK: - Internal Helpers

    private static func updateTaskFireTime(
        in store: CharacterDatabaseStore, characterID: String, taskID: String,
        fromStatus: ScheduledTaskStatus, newFireAt: Date, newBackoffLevel: Int?, now: Date,
    ) async throws -> ScheduledTaskRecord? {
        if let timeErr = ReminderTimeParser.validateLeadTime(fireAt: newFireAt, now: now) {
            throw KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "schedule.error.invalid_time_window",
                diagnosticDetail: "Scheduled time out of [10s, 365d] bounds: \(timeErr).",
            )
        }
        let fireUnix = Int64(newFireAt.timeIntervalSince1970.rounded(.down))
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            try db.execute(
                sql: """
                UPDATE scheduled_tasks
                SET status = 'pending', fire_at = ?, backoff_level = COALESCE(?, backoff_level), updated_at = ?
                WHERE id = ? AND character_id = ? AND status = ?
                """,
                arguments: [
                    fireUnix,
                    newBackoffLevel.map { max(0, $0) },
                    nowUnix,
                    taskID,
                    characterID,
                    fromStatus.rawValue,
                ],
            )
            guard db.changesCount > 0 else { return nil }
            return try fetchByID(in: db, characterID: characterID, taskID: taskID)
        }
    }

    private static func fetchByID(in db: Database, characterID: String, taskID: String) throws -> ScheduledTaskRecord? {
        guard let row = try Row.fetchOne(
            db,
            sql: """
            SELECT id, character_id, channel_entity_id, kind, prompt_or_text, fallback_text,
                   fire_at, status, backoff_level, created_by_owner, updated_at
            FROM scheduled_tasks WHERE id = ? AND character_id = ?
            """,
            arguments: [taskID, characterID],
        ) else { return nil }
        return decodeRecord(row)
    }

    private static func transitionSending(
        in store: CharacterDatabaseStore, characterID: String, taskID: String,
        to target: ScheduledTaskStatus, now: Date,
    ) async throws -> Bool {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        return try await store.write { db in
            try db.execute(
                sql: "UPDATE scheduled_tasks SET status = ?, updated_at = ? WHERE id = ? AND character_id = ? AND status = 'sending'",
                arguments: [target.rawValue, nowUnix, taskID, characterID],
            )
            return db.changesCount > 0
        }
    }

    private static func fetchPending(
        in db: Database, characterID: String, channelEntityID: String?,
    ) throws -> [ScheduledTaskRecord] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT id, character_id, channel_entity_id, kind, prompt_or_text, fallback_text,
                   fire_at, status, backoff_level, created_by_owner, updated_at
            FROM scheduled_tasks
            WHERE character_id = ? AND status = 'pending' AND (? IS NULL OR channel_entity_id = ?)
            ORDER BY fire_at ASC, id ASC
            """,
            arguments: [characterID, channelEntityID, channelEntityID],
        )
        return rows.compactMap(decodeRecord)
    }

    private static func decodeRecord(_ row: Row) -> ScheduledTaskRecord? {
        guard let kind = ScheduledTaskKind(rawValue: row["kind"] as String),
              let status = ScheduledTaskStatus(rawValue: row["status"] as String) else { return nil }
        return ScheduledTaskRecord(
            id: row["id"], characterID: row["character_id"], channelEntityID: row["channel_entity_id"],
            promptOrText: row["prompt_or_text"], fallbackText: row["fallback_text"], kind: kind,
            status: status, fireAt: row["fire_at"], updatedAt: row["updated_at"],
            backoffLevel: row["backoff_level"], createdByOwner: (row["created_by_owner"] as Int) == 1,
        )
    }
}
