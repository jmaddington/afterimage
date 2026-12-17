import AfterimageKit
import Foundation
import Testing

@Suite struct ForgetSpanTests {
    // Wednesday 16 Dec 2026, 22:30 in New York.
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.firstWeekday = 1
        return c
    }()
    var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 22, minute: 30))! }
    func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }

    @Test func recentSpansReachBackFromNow() {
        let n = ms(now)
        #expect(ForgetSpan.minutes5.range(now: now, calendar: cal) == (n - 300_000, n + 1))
        #expect(ForgetSpan.minutes15.range(now: now, calendar: cal) == (n - 900_000, n + 1))
        #expect(ForgetSpan.hour.range(now: now, calendar: cal) == (n - 3_600_000, n + 1))
        #expect(ForgetSpan.hours4.range(now: now, calendar: cal) == (n - 14_400_000, n + 1))
    }

    @Test func todayStartsAtMidnight() {
        let midnight = cal.date(from: DateComponents(year: 2026, month: 12, day: 16))!
        #expect(ForgetSpan.today.range(now: now, calendar: cal) == (ms(midnight), ms(now) + 1))
    }

    @Test func thisWeekStartsOnTheCalendarsFirstDay() {
        let sunday = cal.date(from: DateComponents(year: 2026, month: 12, day: 13))!
        #expect(ForgetSpan.thisWeek.range(now: now, calendar: cal) == (ms(sunday), ms(now) + 1))
        var monday = cal
        monday.firstWeekday = 2
        let mon = cal.date(from: DateComponents(year: 2026, month: 12, day: 14))!
        #expect(ForgetSpan.thisWeek.range(now: now, calendar: monday) == (ms(mon), ms(now) + 1))
    }

    @Test func everythingHasNoEnds() {
        #expect(ForgetSpan.everything.range(now: now, calendar: cal) == (Int64.min, Int64.max))
    }

    @Test func eachSpanReadsAsTheMenuSaysIt() {
        #expect(ForgetSpan.allCases.map(\.title) == ["the last 5 minutes", "the last 15 minutes", "the last hour", "the last 4 hours", "today", "this week", "everything"])
    }
}

@Suite struct ForgetSpanMenuTests {
    @Test func menuTitles() {
        #expect(ForgetSpan.allCases.map(\.menuTitle) == ["The Last 5 Minutes…", "The Last 15 Minutes…", "The Last Hour…", "The Last 4 Hours…", "Today…", "This Week…", "Everything…"])
    }
}
