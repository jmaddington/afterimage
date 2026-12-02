import AfterimageEngine
import Foundation
import Testing
@testable import AfterimageKit

struct DayTests {
    @Test func aCallOrAVideoInFrontCountsAsBeingHere() {
        // Still for ten minutes with a two-minute limit: away, unless in a call or watching something.
        #expect(Presence.here(idleSeconds: 60, minutes: 2, call: false, videoInFront: false))
        #expect(!Presence.here(idleSeconds: 600, minutes: 2, call: false, videoInFront: false))
        #expect(Presence.here(idleSeconds: 600, minutes: 15, call: false, videoInFront: false))
        #expect(Presence.here(idleSeconds: 600, minutes: 2, call: true, videoInFront: false))
        #expect(Presence.here(idleSeconds: 600, minutes: 2, call: false, videoInFront: true))
        // A camera is a call. A microphone is, unless what holds it always listens, has no name, or was named by the person.
        #expect(Presence.inCall(camera: true, mic: [], ignoring: []))
        #expect(Presence.inCall(camera: false, mic: ["us.zoom.xos"], ignoring: []))
        #expect(!Presence.inCall(camera: false, mic: ["", "com.apple.corespeechd", "com.apple.siri.helper"], ignoring: []))
        #expect(!Presence.inCall(camera: false, mic: ["com.example.Notetaker"], ignoring: ["com.example.notetaker"]))
        #expect(Presence.inCall(camera: false, mic: ["com.example.Notetaker", "com.google.Chrome.helper"], ignoring: ["com.example.notetaker"]))
    }

    @Test func aDayIsPutInOneSentence() {
        let m: Int64 = 60_000
        func row(_ n: String, _ minutes: Int64) -> DayRow { DayRow(key: "app:\(n)", name: n, bundleId: n, site: false, ms: minutes * m, titles: []) }
        func day(_ rows: [DayRow], privateMinutes: Int64 = 0, call: Int64 = 0) -> Day {
            let spans = rows.isEmpty ? [] : [ActivitySpan(id: 1, start: 9 * 60 * m, end: 17 * 60 * m + 30 * m, app: "x", bundleId: "x", title: "", url: "", privateTime: false, others: [])]
            return Day(from: 0, to: 24 * 60 * m, activeMs: rows.map(\.ms).reduce(0, +) + privateMinutes * m, privateMs: privateMinutes * m, callMs: call * m, rows: rows, spans: spans)
        }
        #expect(DayWords.headline(day([])) == "Nothing recorded.")
        #expect(DayWords.headline(day([row("iTerm2", 200), row("github.com", 120), row("Mail", 80), row("Notes", 5)])) == "6h 45m at your Mac. Mostly iTerm2, then github.com and Mail.")
        #expect(DayWords.headline(day([row("A", 50), row("B", 45), row("C", 40), row("D", 40), row("E", 40)])) == "3h 35m at your Mac. Spread across A, B and C.")
        #expect(DayWords.headline(day([row("Xcode", 59)])) == "59m at your Mac. All of it in Xcode.")
        #expect(DayWords.headline(day([row("Xcode", 30)], privateMinutes: 30)) == "1h at your Mac. Mostly Xcode.")
        #expect(DayWords.headline(day([], privateMinutes: 30)) == "30m at your Mac. All of it private.")
        #expect(DayWords.footnote(day([row("Zoom", 60)], privateMinutes: 12, call: 45)) { "\($0 / (60 * m)):\($0 / m % 60)" } == "9:0 to 17:30 · 45m in calls · 12m private")
        #expect(DayWords.footnote(day([row("Zoom", 60)], call: 45), time: nil) == "45m in calls")
        #expect(DayWords.length(20_000) == "under a minute" && DayWords.length(0) == "no time")
    }

    @Test func theRibbonShowsWholeHoursAroundWhatWasRecorded() {
        let h: Int64 = 3_600_000, day: Range<Int64> = 0..<(24 * h)
        func span(_ a: Int64, _ b: Int64, site: String = "", hidden: Bool = false) -> ActivitySpan {
            ActivitySpan(id: a, start: a, end: b, app: "Chrome", bundleId: "com.google.Chrome", title: "", url: site, privateTime: hidden, others: [])
        }
        #expect(DayWords.window([span(9 * h + 5, 17 * h + 5)], day: day) == (9 * h)..<(18 * h))
        // A short day is widened to four hours; an empty one shows office hours; the edges of the day hold.
        #expect(DayWords.window([span(12 * h, 12 * h + 60)], day: day) == (10 * h)..<(14 * h))
        #expect(DayWords.window([], day: day) == (9 * h)..<(17 * h))
        #expect(DayWords.window([span(5, 60)], day: day) == 0..<(4 * h))
        #expect(DayWords.window([span(23 * h + 5, 24 * h + 99)], day: day) == (20 * h)..<(24 * h))
        let spans = [span(0, 100, site: "github.com"), span(100, 200), span(300, 400, hidden: true)]
        #expect(spans.map(DayWords.rowKey) == ["site:github.com", "app:com.google.chrome", ""])
        #expect(DayWords.span(at: 150, in: spans)?.id == 100 && DayWords.span(at: 250, in: spans) == nil && DayWords.span(at: 200, in: spans) == nil)
        #expect(DayWords.moment(x: 50, width: 200, window: 1000..<2000) == 1250 && DayWords.moment(x: -5, width: 200, window: 1000..<2000) == 1000 && DayWords.moment(x: 900, width: 200, window: 1000..<2000) == 2000)
    }
}
