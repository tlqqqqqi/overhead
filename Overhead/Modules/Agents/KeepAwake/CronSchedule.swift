import Foundation

/// A five-field cron expression as Claude Code schedules a session's wake-ups (`session_crons`):
/// minute, hour, day of month, month, day of week (0 or 7 is Sunday), each `*`, a value, a
/// range, a step or a list. Local time.
struct CronSchedule: Equatable, Sendable {
    private var minutes: Set<Int>
    private var hours: Set<Int>
    private var days: Set<Int>
    private var months: Set<Int>
    private var weekdays: Set<Int>
    /// With both a day of the month and a weekday given, either one is enough.
    private var eitherDay: Bool

    init?(_ text: String) {
        let fields = text.split(whereSeparator: \.isWhitespace)
        guard fields.count == 5,
              let minutes = Self.values(fields[0], in: 0...59), let hours = Self.values(fields[1], in: 0...23),
              let days = Self.values(fields[2], in: 1...31), let months = Self.values(fields[3], in: 1...12),
              let weekdays = Self.values(fields[4], in: 0...7) else { return nil }
        self.minutes = minutes
        self.hours = hours
        self.days = days
        self.months = months
        self.weekdays = Set(weekdays.map { $0 % 7 })
        eitherDay = !fields[2].hasPrefix("*") && !fields[4].hasPrefix("*")
    }

    /// The first matching minute after `date` and no later than `limit` seconds after it.
    func next(after date: Date, within limit: TimeInterval, calendar: Calendar = .current) -> Date? {
        guard var minute = calendar.dateInterval(of: .minute, for: date)?.end else { return nil }
        let end = date.addingTimeInterval(limit)
        while minute <= end {
            if matches(minute, calendar: calendar) { return minute }
            minute += 60
        }
        return nil
    }

    private func matches(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.minute, .hour, .day, .month, .weekday], from: date)
        guard let minute = parts.minute, let hour = parts.hour, let day = parts.day, let month = parts.month,
              let weekday = parts.weekday else { return false }
        guard minutes.contains(minute), hours.contains(hour), months.contains(month) else { return false }
        let (dayFits, weekdayFits) = (days.contains(day), weekdays.contains(weekday - 1))
        return eitherDay ? dayFits || weekdayFits : dayFits && weekdayFits
    }

    private static func values(_ field: Substring, in range: ClosedRange<Int>) -> Set<Int>? {
        var result: Set<Int> = []
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let halves = part.split(separator: "/", omittingEmptySubsequences: false)
            guard let base = halves.first, halves.count <= 2 else { return nil }
            var step = 1
            if halves.count == 2 {
                guard let value = Int(halves[1]), value > 0 else { return nil }
                step = value
            }
            let span: ClosedRange<Int>
            if base == "*" {
                span = range
            } else {
                let ends = base.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
                guard let first = ends.first.flatMap({ $0 }), let last = ends.last.flatMap({ $0 }), ends.count <= 2,
                      first <= last, range.contains(first), range.contains(last) else { return nil }
                // "5/15" runs from 5 to the end of the range.
                span = first...(ends.count == 1 && halves.count == 2 ? range.upperBound : last)
            }
            result.formUnion(stride(from: span.lowerBound, through: span.upperBound, by: step))
        }
        return result
    }
}
