// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Execution urgency controlling whether work may be deferred to DeepSeek's off-peak discount window.
public enum BackgroundTaskPriority: String, Sendable, Equatable, Codable {
    case interactive
    case urgent
    case deferrableBackground
}

/// Dispatch decision returned by `OffPeakScheduler.evaluate(...)`.
public enum OffPeakDispatchDecision: Sendable, Equatable {
    case runNow(isOffPeak: Bool)
    case deferUntil(Date)
}

/// Pure-UTC scheduler for DeepSeek's 50% off-peak window: UTC 16:30 (inclusive) to UTC 00:30 (exclusive),
/// equivalent to Beijing 00:30–08:30 with zero DST ambiguity.
public enum OffPeakScheduler: Sendable {
    private static let secondsPerDay: Int64 = 86400
    /// 16:30:00 UTC in seconds from UTC midnight.
    private static let offPeakStartSecondOfDay: Int64 = 16 * 3600 + 30 * 60
    /// 00:30:00 UTC in seconds from UTC midnight.
    private static let offPeakEndSecondOfDay: Int64 = 30 * 60

    /// Returns `true` when `date` falls inside `[16:30:00 UTC, 00:30:00 UTC)`.
    public static func isOffPeak(at date: Date) -> Bool {
        let secondOfDay = utcSecondOfDay(for: date)
        return secondOfDay >= offPeakStartSecondOfDay || secondOfDay < offPeakEndSecondOfDay
    }

    /// Returns `date` immediately when already off-peak; otherwise returns the exact next `16:30:00 UTC`.
    public static func nextOffPeakWindowStart(after date: Date) -> Date {
        if isOffPeak(at: date) {
            return date
        }
        let epochSeconds = Int64(floor(date.timeIntervalSince1970))
        let secondOfDay = utcSecondOfDay(forEpochSeconds: epochSeconds)
        let utcMidnightEpoch = epochSeconds - secondOfDay
        return Date(timeIntervalSince1970: Double(utcMidnightEpoch + offPeakStartSecondOfDay))
    }

    /// Evaluates whether a task should run immediately or wait for the next off-peak discount window.
    /// `.interactive` and `.urgent` tasks are never deferred.
    public static func evaluate(
        priority: BackgroundTaskPriority,
        preferOffPeak: Bool,
        at date: Date = Date(),
    ) -> OffPeakDispatchDecision {
        let offPeak = isOffPeak(at: date)
        switch priority {
        case .interactive, .urgent:
            return .runNow(isOffPeak: offPeak)
        case .deferrableBackground:
            if preferOffPeak, !offPeak {
                return .deferUntil(nextOffPeakWindowStart(after: date))
            }
            return .runNow(isOffPeak: offPeak)
        }
    }

    private static func utcSecondOfDay(for date: Date) -> Int64 {
        utcSecondOfDay(forEpochSeconds: Int64(floor(date.timeIntervalSince1970)))
    }

    private static func utcSecondOfDay(forEpochSeconds epochSeconds: Int64) -> Int64 {
        let remainder = epochSeconds % secondsPerDay
        return remainder >= 0 ? remainder : remainder + secondsPerDay
    }
}
