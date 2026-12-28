// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Per-character DST-safe quiet-hours configuration supporting both daytime and cross-midnight ranges.
/// Quiet hours defer proactive followups only and NEVER block user-initiated conversations.
public struct QuietHoursWindow: Sendable, Equatable, Codable {
    public let isEnabled: Bool
    public let startHour: Int
    public let startMinute: Int
    public let endHour: Int
    public let endMinute: Int
    public let allowAlarmsDuringQuietHours: Bool

    public static let disabled = QuietHoursWindow(
        isEnabled: false, startHour: 23, startMinute: 0, endHour: 7, endMinute: 30,
    )

    public init(
        isEnabled: Bool,
        startHour: Int,
        startMinute: Int,
        endHour: Int,
        endMinute: Int,
        allowAlarmsDuringQuietHours: Bool = true,
    ) {
        self.isEnabled = isEnabled
        self.startHour = min(23, max(0, startHour))
        self.startMinute = min(59, max(0, startMinute))
        self.endHour = min(23, max(0, endHour))
        self.endMinute = min(59, max(0, endMinute))
        self.allowAlarmsDuringQuietHours = allowAlarmsDuringQuietHours
    }

    private var startMinutes: Int { startHour * 60 + startMinute }
    private var endMinutes: Int { endHour * 60 + endMinute }

    /// Returns whether `date` falls inside this quiet window in `timeZone`.
    public func isQuiet(at date: Date, timeZone: TimeZone) -> Bool {
        guard isEnabled, startMinutes != endMinutes else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.hour, .minute], from: date)
        guard let h = comps.hour, let m = comps.minute else { return false }
        let current = h * 60 + m
        if startMinutes < endMinutes {
            return current >= startMinutes && current < endMinutes
        }
        return current >= startMinutes || current < endMinutes
    }

    /// Returns `date` if not quiet, or the exact DST-safe local end of the active quiet window
    /// (clamped to at least `date + 10s` so rescheduled tasks stay valid).
    public func nextAllowedDate(after date: Date, timeZone: TimeZone) -> Date {
        guard isQuiet(at: date, timeZone: timeZone) else { return date }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day,
              let h = comps.hour, let min = comps.minute else {
            return date.addingTimeInterval(ReminderTimeParser.minimumLeadSeconds)
        }
        let current = h * 60 + min
        let dayOffset = (startMinutes > endMinutes && current >= startMinutes) ? 1 : 0

        let minimumAllowed = date.addingTimeInterval(ReminderTimeParser.minimumLeadSeconds)
        guard let noon = cal.date(from: DateComponents(timeZone: timeZone, year: y, month: m, day: d, hour: 12)),
              let shifted = cal.date(byAdding: .day, value: dayOffset, to: noon) else {
            return minimumAllowed
        }
        let target = cal.dateComponents([.year, .month, .day], from: shifted)
        guard let ty = target.year, let tm = target.month, let td = target.day,
              let endDate = cal.date(from: DateComponents(
                  timeZone: timeZone, year: ty, month: tm, day: td, hour: endHour, minute: endMinute, second: 0,
              )) else {
            return minimumAllowed
        }
        return max(endDate, minimumAllowed)
    }

    /// Returns whether a scheduled task of `kind` should be deferred at `date`.
    public func shouldDefer(kind: ScheduledTaskKind, at date: Date, timeZone: TimeZone) -> Bool {
        guard isQuiet(at: date, timeZone: timeZone) else { return false }
        return switch kind {
        case .followup: true
        case .alarm: !allowAlarmsDuringQuietHours
        }
    }

    /// Quiet hours NEVER block user-initiated messages or conversations.
    public func allowsUserInitiatedChat(at _: Date, timeZone _: TimeZone) -> Bool {
        true
    }
}
