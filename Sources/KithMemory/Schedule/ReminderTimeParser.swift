// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Failure reasons returned by `ReminderTimeParser.parse(...)`.
public enum ReminderTimeParseError: Error, Sendable, Equatable {
    case unparseable
    case tooSoon(minimumSeconds: Int)
    case tooFar(maximumDays: Int)
}

/// Deterministic parsed schedule timestamp with the normalized matched expression.
public struct ParsedReminderTime: Sendable, Equatable {
    public let fireAt: Date
    public let matchedExpression: String

    public init(fireAt: Date, matchedExpression: String) {
        self.fireAt = fireAt
        self.matchedExpression = matchedExpression
    }
}

/// Deterministic, DST-safe reminder time parser supporting explicit relative offsets and absolute clock expressions.
public enum ReminderTimeParser: Sendable {
    public static let minimumLeadSeconds: TimeInterval = 10
    public static let maximumHorizonDays = 365
    public static let maximumLeadSeconds: TimeInterval = .init(maximumHorizonDays) * 86400

    /// Validates that `fireAt` is within `[10s, 365d]` ahead of `now`.
    public static func validateLeadTime(fireAt: Date, now: Date) -> ReminderTimeParseError? {
        let delta = fireAt.timeIntervalSince(now)
        if delta < minimumLeadSeconds { return .tooSoon(minimumSeconds: Int(minimumLeadSeconds)) }
        if delta > maximumLeadSeconds { return .tooFar(maximumDays: maximumHorizonDays) }
        return nil
    }

    /// Parses `expression` relative to `now` in `timeZone` with strict `[10s, 365d]` bounds.
    public static func parse(
        _ expression: String,
        now: Date,
        timeZone: TimeZone,
    ) -> Result<ParsedReminderTime, ReminderTimeParseError> {
        let normalized = expression
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":")
        guard !normalized.isEmpty,
              let candidate = parseRelative(normalized, now: now)
              ?? parseAbsolute(normalized, now: now, timeZone: timeZone) else {
            return .failure(.unparseable)
        }
        if let err = validateLeadTime(fireAt: candidate, now: now) {
            return .failure(err)
        }
        return .success(ParsedReminderTime(fireAt: candidate, matchedExpression: normalized))
    }

    // MARK: - Relative Offsets

    private static func parseRelative(_ text: String, now: Date) -> Date? {
        if let m = text.wholeMatch(of: /\+(\d+)\s*([sSmMhHdD])/),
           let amount = Int(m.1) {
            let mult: TimeInterval = switch m.2.lowercased() {
            case "s": 1
            case "m": 60
            case "h": 3600
            case "d": 86400
            default: 0
            }
            return now.addingTimeInterval(TimeInterval(amount) * mult)
        }
        if text == "半小时后" || text == "半个小时后" {
            return now.addingTimeInterval(1800)
        }
        if let m = text.wholeMatch(of: /([0-9一二两三四五六七八九十]+)\s*个?小时\s*([0-9一二两三四五六七八九十]+)\s*分钟?后?/),
           let hours = parseNumber(String(m.1)), let mins = parseNumber(String(m.2)) {
            return now.addingTimeInterval(TimeInterval(hours * 3600 + mins * 60))
        }
        if let m = text.wholeMatch(of: /([0-9一二两三四五六七八九十]+)\s*个?小时半后?/),
           let hours = parseNumber(String(m.1)) {
            return now.addingTimeInterval(TimeInterval(hours * 3600 + 1800))
        }
        if let m = text.wholeMatch(of: /([0-9一二两三四五六七八九十]+)\s*秒钟?后/),
           let secs = parseNumber(String(m.1)) {
            return now.addingTimeInterval(TimeInterval(secs))
        }
        if let m = text.wholeMatch(of: /([0-9一二两三四五六七八九十]+)\s*分钟?后/),
           let mins = parseNumber(String(m.1)) {
            return now.addingTimeInterval(TimeInterval(mins * 60))
        }
        if let m = text.wholeMatch(of: /([0-9一二两三四五六七八九十]+)\s*个?小时后/),
           let hours = parseNumber(String(m.1)) {
            return now.addingTimeInterval(TimeInterval(hours * 3600))
        }
        if let m = text.wholeMatch(of: /([0-9一二两三四五六七八九十]+)\s*天后/),
           let days = parseNumber(String(m.1)) {
            return now.addingTimeInterval(TimeInterval(days) * 86400)
        }
        return nil
    }

    // MARK: - Absolute & DST-Safe Rollover

    private static func parseAbsolute(_ text: String, now: Date, timeZone: TimeZone) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone

        if let m = text.wholeMatch(of: /(\d{4})[-\/](\d{1,2})[-\/](\d{1,2})\s+(\d{1,2}):(\d{2})/),
           let year = Int(m.1), let month = Int(m.2), let day = Int(m.3),
           let hour = Int(m.4), let minute = Int(m.5) {
            return resolveStrictDate(cal: cal, timeZone: timeZone, y: year, m: month, d: day, h: hour, min: minute)
        }
        if let m = text.wholeMatch(of: /(\d{1,2})月(\d{1,2})[日号]\s+(\d{1,2}):(\d{2})/),
           let month = Int(m.1), let day = Int(m.2), let hour = Int(m.3), let minute = Int(m.4) {
            let curYear = cal.component(.year, from: now)
            if let sameYear = resolveStrictDate(
                cal: cal, timeZone: timeZone, y: curYear, m: month, d: day, h: hour, min: minute,
            ) {
                if sameYear.timeIntervalSince(now) >= minimumLeadSeconds { return sameYear }
                return resolveStrictDate(
                    cal: cal, timeZone: timeZone, y: curYear + 1, m: month, d: day, h: hour, min: minute,
                )
            }
            return nil
        }
        if let m = text.wholeMatch(of: /(今天|明天|后天)\s*(\d{1,2}):(\d{2})/),
           let hour = Int(m.2), let minute = Int(m.3) {
            let offset = m.1 == "今天" ? 0 : (m.1 == "明天" ? 1 : 2)
            return resolveDayOffsetClock(
                cal: cal,
                timeZone: timeZone,
                now: now,
                dayOffset: offset,
                h: hour,
                min: minute,
            )
        }
        if let m = text.wholeMatch(of: /(\d{1,2}):(\d{2})/),
           let hour = Int(m.1), let minute = Int(m.2) {
            guard let today = resolveDayOffsetClock(
                cal: cal, timeZone: timeZone, now: now, dayOffset: 0, h: hour, min: minute,
            ) else { return nil }
            if today.timeIntervalSince(now) >= minimumLeadSeconds { return today }
            return resolveDayOffsetClock(cal: cal, timeZone: timeZone, now: now, dayOffset: 1, h: hour, min: minute)
        }
        return nil
    }

    private static func resolveDayOffsetClock(
        cal: Calendar, timeZone: TimeZone, now: Date, dayOffset: Int, h: Int, min: Int,
    ) -> Date? {
        guard (0 ... 23).contains(h), (0 ... 59).contains(min) else { return nil }
        let nowComps = cal.dateComponents([.year, .month, .day], from: now)
        guard let y = nowComps.year, let m = nowComps.month, let d = nowComps.day,
              let noon = cal.date(from: DateComponents(timeZone: timeZone, year: y, month: m, day: d, hour: 12)),
              let shifted = cal.date(byAdding: .day, value: dayOffset, to: noon) else { return nil }
        let target = cal.dateComponents([.year, .month, .day], from: shifted)
        guard let ty = target.year, let tm = target.month, let td = target.day else { return nil }
        let comps = DateComponents(timeZone: timeZone, year: ty, month: tm, day: td, hour: h, minute: min, second: 0)
        return cal.date(from: comps)
    }

    private static func resolveStrictDate(
        cal: Calendar, timeZone: TimeZone, y: Int, m: Int, d: Int, h: Int, min: Int,
    ) -> Date? {
        guard (1 ... 12).contains(m), (1 ... 31).contains(d), (0 ... 23).contains(h), (0 ... 59).contains(min) else {
            return nil
        }
        let comps = DateComponents(timeZone: timeZone, year: y, month: m, day: d, hour: h, minute: min, second: 0)
        guard let date = cal.date(from: comps) else { return nil }
        let check = cal.dateComponents([.year, .month, .day], from: date)
        guard check.year == y, check.month == m, check.day == d else { return nil }
        return date
    }

    private static func parseNumber(_ raw: String) -> Int? {
        if let n = Int(raw), n > 0 { return n }
        let digits: [Character: Int] = [
            "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
        ]
        if raw == "十" { return 10 }
        let chars = Array(raw)
        if chars.count == 1 { return digits[chars[0]] }
        if chars.count == 2, chars[0] == "十", let ones = digits[chars[1]] { return 10 + ones }
        if chars.count == 2, chars[1] == "十", let tens = digits[chars[0]] { return tens * 10 }
        if chars.count == 3, chars[1] == "十", let tens = digits[chars[0]], let ones = digits[chars[2]] {
            return tens * 10 + ones
        }
        return nil
    }
}
