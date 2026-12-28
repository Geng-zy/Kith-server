// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Half-open `[startTimestamp, endTimestamp)` Unix-second time window resolved from colloquial time phrases.
public struct TemporalWindow: Sendable, Equatable, Codable {
    public let startTimestamp: Int64
    public let endTimestamp: Int64
    public let matchedExpression: String

    public init(startTimestamp: Int64, endTimestamp: Int64, matchedExpression: String) {
        self.startTimestamp = startTimestamp
        self.endTimestamp = endTimestamp
        self.matchedExpression = matchedExpression
    }
}

/// Deterministic Chinese colloquial relative-time parser supporting character-scoped IANA time zones,
/// the `04:00` late-night logical day rollover, and noon-anchored DST-safe calendar arithmetic.
public enum TimelineParser: Sendable {
    public static let logicalDayStartHour = 4

    private static let recentDaysRegex: NSRegularExpression = {
        do {
            return try NSRegularExpression(
                pattern: #"(?:最近|过去|这)\s*([1-9]\d{0,2}|[一二两三四五六七八九十]+)\s*天"#,
            )
        } catch {
            preconditionFailure("Invalid static recentDaysRegex pattern: \(error)")
        }
    }()

    /// Parses the first matching colloquial Chinese relative time window in `text` using `now` and `timeZone`.
    public static func parse(_ text: String, now: Date, timeZone: TimeZone) -> TemporalWindow? {
        guard !text.isEmpty else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2 // Monday-start week
        guard let todayNoon = logicalTodayNoonAnchor(now: now, calendar: calendar) else { return nil }

        let relativeDays: [(String, Int)] = [
            ("大前天", -3), ("前天", -2), ("昨天", -1), ("昨日", -1), ("今天", 0), ("今日", 0),
        ]
        for (token, offset) in relativeDays where text.contains(token) {
            return dayWindow(offsetDays: offset, spanDays: 1, from: todayNoon, calendar: calendar, label: token)
        }

        if let rolling = parseRecentDays(in: text, todayNoon: todayNoon, calendar: calendar) {
            return rolling
        }

        for token in ["上周", "上星期", "上礼拜"] where text.contains(token) {
            return weekWindow(weekOffset: -1, from: todayNoon, calendar: calendar, label: token)
        }
        for token in ["本周", "这周", "这星期", "这礼拜"] where text.contains(token) {
            return weekWindow(weekOffset: 0, from: todayNoon, calendar: calendar, label: token)
        }
        for token in ["上个月", "上月"] where text.contains(token) {
            return monthWindow(monthOffset: -1, from: todayNoon, calendar: calendar, label: token)
        }
        for token in ["本月", "这个月"] where text.contains(token) {
            return monthWindow(monthOffset: 0, from: todayNoon, calendar: calendar, label: token)
        }
        if let season = parseSeasonWindow(in: text, todayNoon: todayNoon, calendar: calendar) {
            return season
        }
        if text.contains("去年") {
            return yearWindow(yearOffset: -1, from: todayNoon, calendar: calendar, label: "去年")
        }
        if text.contains("今年") {
            return yearWindow(yearOffset: 0, from: todayNoon, calendar: calendar, label: "今年")
        }
        return nil
    }

    // MARK: - DST-Safe Noon Anchoring & 04:00 Logical Day Boundaries

    private static func logicalTodayNoonAnchor(now: Date, calendar: Calendar) -> Date? {
        let comps = calendar.dateComponents([.year, .month, .day, .hour], from: now)
        guard let y = comps.year, let m = comps.month, let d = comps.day, let h = comps.hour,
              let noon = noonAnchor(year: y, month: m, day: d, calendar: calendar)
        else { return nil }
        return h < logicalDayStartHour ? calendar.date(byAdding: .day, value: -1, to: noon) : noon
    }

    private static func noonAnchor(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(
            timeZone: calendar.timeZone, year: year, month: month, day: day, hour: 12, minute: 0, second: 0,
        ))
    }

    /// Resolves `04:00:00` local time for the calendar day represented by `noonDate`.
    /// If `04:00:00` falls inside a spring-forward DST gap, advances safely to the next valid local instant.
    private static func logicalDayStart(forNoon noonDate: Date, calendar: Calendar) -> Date? {
        let c = calendar.dateComponents([.year, .month, .day], from: noonDate)
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        let target = DateComponents(
            timeZone: calendar.timeZone, year: y, month: m, day: d, hour: logicalDayStartHour, minute: 0, second: 0,
        )
        if let exact = calendar.date(from: target) {
            let r = calendar.dateComponents([.year, .month, .day, .hour], from: exact)
            if r.year == y, r.month == m, r.day == d, r.hour == logicalDayStartHour {
                return exact
            }
        }
        let dayFloor = calendar.startOfDay(for: noonDate).addingTimeInterval(-1)
        return calendar.nextDate(
            after: dayFloor,
            matching: DateComponents(hour: logicalDayStartHour, minute: 0, second: 0),
            matchingPolicy: .nextTime,
        )
    }

    private static func makeWindow(
        startNoon: Date,
        endNoon: Date,
        calendar: Calendar,
        label: String,
    ) -> TemporalWindow? {
        guard let start = logicalDayStart(forNoon: startNoon, calendar: calendar),
              let end = logicalDayStart(forNoon: endNoon, calendar: calendar),
              end > start
        else { return nil }
        return TemporalWindow(
            startTimestamp: Int64(start.timeIntervalSince1970.rounded(.down)),
            endTimestamp: Int64(end.timeIntervalSince1970.rounded(.down)),
            matchedExpression: label,
        )
    }

    private static func dayWindow(
        offsetDays: Int, spanDays: Int, from todayNoon: Date, calendar: Calendar, label: String,
    ) -> TemporalWindow? {
        guard let s = calendar.date(byAdding: .day, value: offsetDays, to: todayNoon),
              let e = calendar.date(byAdding: .day, value: offsetDays + spanDays, to: todayNoon)
        else { return nil }
        return makeWindow(startNoon: s, endNoon: e, calendar: calendar, label: label)
    }

    private static func parseRecentDays(in text: String, todayNoon: Date, calendar: Calendar) -> TemporalWindow? {
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = recentDaysRegex.firstMatch(in: text, range: range),
              let fullRange = Range(match.range(at: 0), in: text),
              let numRange = Range(match.range(at: 1), in: text),
              let rawDays = parsePositiveDayCount(String(text[numRange]))
        else { return nil }
        let days = min(365, max(1, rawDays))
        return dayWindow(
            offsetDays: -(days - 1),
            spanDays: days,
            from: todayNoon,
            calendar: calendar,
            label: String(text[fullRange]),
        )
    }

    private static func weekWindow(
        weekOffset: Int,
        from todayNoon: Date,
        calendar: Calendar,
        label: String,
    ) -> TemporalWindow? {
        let daysSinceMonday = (calendar.component(.weekday, from: todayNoon) + 5) % 7
        guard let thisMon = calendar.date(byAdding: .day, value: -daysSinceMonday, to: todayNoon),
              let startMon = calendar.date(byAdding: .day, value: weekOffset * 7, to: thisMon),
              let endMon = calendar.date(byAdding: .day, value: 7, to: startMon)
        else { return nil }
        return makeWindow(startNoon: startMon, endNoon: endMon, calendar: calendar, label: label)
    }

    private static func monthWindow(
        monthOffset: Int,
        from todayNoon: Date,
        calendar: Calendar,
        label: String,
    ) -> TemporalWindow? {
        let c = calendar.dateComponents([.year, .month], from: todayNoon)
        guard let y = c.year, let m = c.month,
              let first = noonAnchor(year: y, month: m, day: 1, calendar: calendar),
              let s = calendar.date(byAdding: .month, value: monthOffset, to: first),
              let e = calendar.date(byAdding: .month, value: 1, to: s)
        else { return nil }
        return makeWindow(startNoon: s, endNoon: e, calendar: calendar, label: label)
    }

    private static func parseSeasonWindow(in text: String, todayNoon: Date, calendar: Calendar) -> TemporalWindow? {
        let currentYear = calendar.component(.year, from: todayNoon)
        let seasons: [([String], Int, Int)] = [
            (["春天", "春季"], 3, 6), (["夏天", "夏季"], 6, 9), (["秋天", "秋季"], 9, 12), (["冬天", "冬季"], 12, 3),
        ]
        for (prefix, yearOffset) in [("去年", -1), ("今年", 0)] {
            for (names, startM, endM) in seasons {
                for name in names where text.contains(prefix + name) {
                    let sy = currentYear + yearOffset
                    let ey = (endM < startM) ? (sy + 1) : sy
                    guard let s = noonAnchor(year: sy, month: startM, day: 1, calendar: calendar),
                          let e = noonAnchor(year: ey, month: endM, day: 1, calendar: calendar)
                    else { return nil }
                    return makeWindow(startNoon: s, endNoon: e, calendar: calendar, label: prefix + name)
                }
            }
        }
        return nil
    }

    private static func yearWindow(
        yearOffset: Int,
        from todayNoon: Date,
        calendar: Calendar,
        label: String,
    ) -> TemporalWindow? {
        let y = calendar.component(.year, from: todayNoon) + yearOffset
        guard let s = noonAnchor(year: y, month: 1, day: 1, calendar: calendar),
              let e = noonAnchor(year: y + 1, month: 1, day: 1, calendar: calendar)
        else { return nil }
        return makeWindow(startNoon: s, endNoon: e, calendar: calendar, label: label)
    }

    private static func parsePositiveDayCount(_ token: String) -> Int? {
        if let arabic = Int(token), arabic > 0 { return arabic }
        let digits = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        if let single = digits[token] { return single }
        if token == "十" { return 10 }
        guard token.contains("十") else { return nil }
        let parts = token.components(separatedBy: "十")
        guard parts.count == 2 else { return nil }
        let tens: Int = if parts[0].isEmpty {
            1
        } else if let t = digits[parts[0]] {
            t
        } else {
            0
        }
        guard tens > 0 else { return nil }
        if parts[1].isEmpty { return tens * 10 }
        guard let ones = digits[parts[1]] else { return nil }
        return tens * 10 + ones
    }
}
