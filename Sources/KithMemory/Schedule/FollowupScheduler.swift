// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Pure `Sendable` injection protocol for rendering in-character spoken reminder/followup copy.
public protocol ReminderSpeechGenerator: Sendable {
    func generateSpokenReminder(for task: ScheduledTaskRecord) async throws -> String
}

/// Pure `Sendable` injection protocol for outbound delivery without coupling `KithMemory` to `KithChannels`.
public protocol ScheduledTaskDeliverer: Sendable {
    func deliver(task: ScheduledTaskRecord, text: String) async throws
}

/// Configuration for `FollowupScheduler` timeout fallback, exponential anti-nag backoff, and quiet hours.
public struct FollowupSchedulerConfig: Sendable, Equatable {
    public let speechTimeout: Duration
    public let baseFollowupInterval: TimeInterval
    public let maxBackoffLevel: Int
    public let quietHours: QuietHoursWindow
    public let timeZone: TimeZone

    public init(
        speechTimeout: Duration = .seconds(3),
        baseFollowupInterval: TimeInterval = 1800,
        maxBackoffLevel: Int = 3,
        quietHours: QuietHoursWindow = .disabled,
        timeZone: TimeZone = TimeZone(secondsFromGMT: 0) ?? .gmt,
    ) {
        self.speechTimeout = speechTimeout
        self.baseFollowupInterval = max(ReminderTimeParser.minimumLeadSeconds, baseFollowupInterval)
        self.maxBackoffLevel = max(0, maxBackoffLevel)
        self.quietHours = quietHours
        self.timeZone = timeZone
    }
}

/// Per-task dispatch outcome returned by `FollowupScheduler.processDueTasks(...)`.
public enum TaskDispatchOutcome: Sendable, Equatable {
    case sent(taskID: String, text: String, usedFallback: Bool)
    case deferredForQuietHours(taskID: String, nextFireAt: Date)
    case abstainedSilent(taskID: String)
    case uncertain(taskID: String)
}

/// Coordinates due alarms and proactive followups with quiet-hours deferral, 3s speech timeout fallback,
/// `[沉默]` abstention, exponential anti-nag backoff, and reconnect-safe `resetMisses`.
public actor FollowupScheduler {
    public static let silenceToken = "[沉默]"

    public let config: FollowupSchedulerConfig
    private let speechGenerator: any ReminderSpeechGenerator
    private let deliverer: any ScheduledTaskDeliverer
    private var backoffLevels: [String: Int] = [:]
    private var lastMissAt: [String: Date] = [:]

    public init(
        config: FollowupSchedulerConfig = FollowupSchedulerConfig(),
        speechGenerator: any ReminderSpeechGenerator,
        deliverer: any ScheduledTaskDeliverer,
    ) {
        self.config = config
        self.speechGenerator = speechGenerator
        self.deliverer = deliverer
    }

    public func currentBackoffLevel(for channelEntityID: String) -> Int {
        backoffLevels[channelEntityID] ?? 0
    }

    public func lastMissTimestamp(for channelEntityID: String) -> Date? {
        lastMissAt[channelEntityID]
    }

    /// Claims and dispatches due tasks through the 4-state anti-double-send pipeline.
    public func processDueTasks(
        in store: CharacterDatabaseStore,
        characterID: String,
        now: Date = Date(),
        limit: Int = 20,
    ) async throws -> [TaskDispatchOutcome] {
        let claimed = try await ScheduledTaskStore.claimDueTasks(
            in: store, characterID: characterID, now: now, limit: limit,
        )
        var outcomes: [TaskDispatchOutcome] = []

        for task in claimed {
            if config.quietHours.shouldDefer(kind: task.kind, at: now, timeZone: config.timeZone) {
                let nextFire = config.quietHours.nextAllowedDate(after: now, timeZone: config.timeZone)
                _ = try await ScheduledTaskStore.requeueSendingTask(
                    in: store, characterID: characterID, taskID: task.id,
                    newFireAt: nextFire, newBackoffLevel: nil, now: now,
                )
                outcomes.append(.deferredForQuietHours(taskID: task.id, nextFireAt: nextFire))
                continue
            }

            let resolution = await resolveSpeech(for: task)
            switch resolution {
            case .silentAbstain:
                _ = try await ScheduledTaskStore.cancelSendingTask(
                    in: store, characterID: characterID, taskID: task.id, now: now,
                )
                outcomes.append(.abstainedSilent(taskID: task.id))

            case let .deliver(text, usedFallback):
                do {
                    try await deliverer.deliver(task: task, text: text)
                    _ = try await ScheduledTaskStore.markSent(
                        in: store, characterID: characterID, taskID: task.id, now: now,
                    )
                    if task.kind == .followup {
                        if let prev = lastMissAt[task.channelEntityID] {
                            lastMissAt[task.channelEntityID] = max(prev, now)
                        } else {
                            lastMissAt[task.channelEntityID] = now
                        }
                        let bumped = min(task.backoffLevel + 1, config.maxBackoffLevel)
                        backoffLevels[task.channelEntityID] = max(backoffLevels[task.channelEntityID] ?? 0, bumped)
                    }
                    outcomes.append(.sent(taskID: task.id, text: text, usedFallback: usedFallback))
                } catch {
                    // Explicit non-retryable transition: outbound status is unknown, never auto-resend.
                    _ = try await ScheduledTaskStore.markUncertain(
                        in: store, characterID: characterID, taskID: task.id, now: now,
                    )
                    outcomes.append(.uncertain(taskID: task.id))
                }
            }
        }
        return outcomes
    }

    /// Schedules a `.followup` using exponential backoff (`1x -> 2x -> 4x -> 8x`, capped at `maxBackoffLevel`).
    public func scheduleFollowupWithBackoff(
        in store: CharacterDatabaseStore,
        id: String = UUID().uuidString,
        characterID: String,
        channelEntityID: String,
        promptOrText: String,
        fallbackText: String,
        now: Date = Date(),
    ) async throws -> ScheduledTaskRecord {
        let level = min(backoffLevels[channelEntityID] ?? 0, config.maxBackoffLevel)
        let multiplier = pow(2.0, Double(level))
        let rawInterval = config.baseFollowupInterval * multiplier
        let interval = min(
            ReminderTimeParser.maximumLeadSeconds,
            max(ReminderTimeParser.minimumLeadSeconds, rawInterval),
        )
        let fireAt = now.addingTimeInterval(interval)

        let record = try await ScheduledTaskStore.scheduleTask(
            in: store,
            input: CreateScheduledTaskInput(
                id: id, characterID: characterID, originChannelID: channelEntityID,
                targetChannelID: channelEntityID, kind: .followup, promptOrText: promptOrText,
                fallbackText: fallbackText, fireAt: fireAt, backoffLevel: level, createdByOwner: true,
            ),
            now: now,
        )
        backoffLevels[channelEntityID] = min(level + 1, config.maxBackoffLevel)
        return record
    }

    /// Resets miss backoff and cancels pending followups when the owner initiates a new message,
    /// strictly ignoring stale reconnected history older than `lastMissAt` and preserving alarms.
    public func resetMisses(
        in store: CharacterDatabaseStore,
        characterID: String,
        channelEntityID: String,
        messageTimestamp: Date,
        now: Date = Date(),
    ) async throws -> Bool {
        if let lastMiss = lastMissAt[channelEntityID], messageTimestamp < lastMiss {
            return false
        }
        backoffLevels.removeValue(forKey: channelEntityID)
        lastMissAt.removeValue(forKey: channelEntityID)
        _ = try await ScheduledTaskStore.cancelPendingFollowups(
            in: store, characterID: characterID, channelEntityID: channelEntityID, now: now,
        )
        return true
    }

    // MARK: - Speech Timeout Race

    private enum SpeechResolution: Sendable {
        case deliver(text: String, usedFallback: Bool)
        case silentAbstain
    }

    private func resolveSpeech(for task: ScheduledTaskRecord) async -> SpeechResolution {
        let generator = speechGenerator
        let timeout = config.speechTimeout
        let raw: String?
        do {
            raw = try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask { try await generator.generateSpokenReminder(for: task) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
        } catch {
            // Generator error or timeout cancellation immediately falls back to deterministic fallback_text.
            return .deliver(text: task.fallbackText, usedFallback: true)
        }

        guard let text = raw else {
            return .deliver(text: task.fallbackText, usedFallback: true)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == Self.silenceToken {
            return task.kind == .followup ? .silentAbstain : .deliver(text: task.fallbackText, usedFallback: true)
        }
        guard !trimmed.isEmpty, !MemoryPrivacyGuard.inspectSensitive(trimmed).isBlocked else {
            return .deliver(text: task.fallbackText, usedFallback: true)
        }
        let clean = MemoryPrivacyGuard.sanitizeMemoryGist(trimmed)
        guard !clean.isEmpty else {
            return .deliver(text: task.fallbackText, usedFallback: true)
        }
        return .deliver(text: clean, usedFallback: false)
    }
}
