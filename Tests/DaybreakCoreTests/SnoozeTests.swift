import Foundation
import Testing

@testable import DaybreakCore

private let london: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London")!
    return calendar
}()

private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    london.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
}

@Test func snoozeSuggestionsUseUpcomingLocalTimesInOrder() {
    // Thursday, then Friday. Saturday morning should only appear once.
    let morning = Snooze.suggestions(after: local(12, 17, 11), calendar: london)
    #expect(
        morning == [
            local(12, 17, 13), local(12, 17, 18), local(12, 18, 9), local(12, 18, 13),
            local(12, 19, 9), local(12, 21, 9),
        ])
    #expect(Snooze.suggestions(after: local(12, 17, 13), calendar: london) == Array(morning.dropFirst()))
    #expect(
        Snooze.suggestions(after: local(12, 18, 18), calendar: london) == [
            local(12, 19, 9), local(12, 19, 13), local(12, 21, 9),
        ])
    #expect(
        Snooze.suggestions(after: local(12, 20, 23, 59), calendar: london) == [
            local(12, 21, 9), local(12, 21, 13), local(12, 26, 9),
        ])
}

@Test func snoozeTomorrowStaysAtNineAcrossBothClockChanges() {
    for month in [3, 10] {
        let saturday = month == 3 ? 28 : 24
        let now = local(month, saturday, 23, 45)
        let tomorrow = local(month, saturday + 1, 9)
        #expect(Snooze.tomorrow(from: now, calendar: london) == tomorrow)
        let times = Snooze.suggestions(after: now, calendar: london)
        #expect(times == [tomorrow, local(month, saturday + 1, 13), local(month, saturday + 2, 9)])
    }
}
