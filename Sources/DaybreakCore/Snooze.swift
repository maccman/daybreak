import Foundation

package enum Snooze {
    /// Fixed times follow the local calendar, including on days that aren't 24 hours long.
    package static func tomorrow(from now: Date = .now, calendar: Calendar = .current) -> Date? {
        time(9, daysAhead: 1, from: now, calendar: calendar)
    }

    package static func suggestions(after now: Date, calendar: Calendar = .current) -> [Date] {
        var dates = [
            time(13, daysAhead: 0, from: now, calendar: calendar),
            time(18, daysAhead: 0, from: now, calendar: calendar),
            tomorrow(from: now, calendar: calendar),
            time(13, daysAhead: 1, from: now, calendar: calendar),
        ].compactMap { $0 }.filter { $0 > now }

        // Include Saturday and Monday mornings once, in the order they arrive.
        for day in 2...6 {
            guard let date = time(9, daysAhead: day, from: now, calendar: calendar) else { continue }
            if [7, 2].contains(calendar.component(.weekday, from: date)) { dates.append(date) }
        }
        return dates
    }

    private static func time(_ hour: Int, daysAhead: Int, from now: Date, calendar: Calendar) -> Date? {
        guard let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now))
        else { return nil }
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)
    }
}
