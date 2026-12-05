import AfterimageEngine
import Foundation
import Testing
@testable import AfterimageKit

struct TimelineTests {
    let m: Int64 = 60_000
    func span(_ a: Int64, _ b: Int64, app: String = "Xcode", site: String = "", hidden: Bool = false) -> ActivitySpan {
        ActivitySpan(id: a, start: a * m, end: b * m, app: hidden ? "" : app, bundleId: hidden ? "" : "com.\(app.lowercased())", title: "", url: site, privateTime: hidden, others: [])
    }

    @Test func picturesArePinnedNoCloserThanTheyFit() {
        // One hour drawn 600 points wide: a point is 6 seconds. Pictures every 2 minutes are 20 points apart.
        let times = stride(from: Int64(0), to: 60, by: 2).map { $0 * m }
        let pins = TimelineMath.pins(times: times, window: 0..<(60 * m), width: 600, every: 100)
        #expect(pins == [0, 5, 10, 15, 20, 25])
        // Nothing to pin where there are no pictures, and a lone late picture is still pinned.
        #expect(TimelineMath.pins(times: [0, 1 * m, 50 * m], window: 0..<(60 * m), width: 600, every: 100) == [0, 2])
        #expect(TimelineMath.pins(times: [], window: 0..<(60 * m), width: 600, every: 100) == [])
        // Pictures outside the hours shown are left out.
        #expect(TimelineMath.pins(times: [-5 * m, 10 * m, 70 * m], window: 0..<(60 * m), width: 600, every: 100) == [1])
    }

    @Test func thePictureNearestAMomentIsFoundOrNone() {
        let times = [10, 20, 30, 90].map { Int64($0) * m }
        #expect(TimelineMath.nearest(21 * m, in: times, within: 5 * m) == 1)
        #expect(TimelineMath.nearest(26 * m, in: times, within: 5 * m) == 2)
        #expect(TimelineMath.nearest(60 * m, in: times, within: 5 * m) == nil)
        #expect(TimelineMath.nearest(0, in: times, within: 10 * m) == 0)
        #expect(TimelineMath.nearest(200 * m, in: times, within: 200 * m) == 3)
        #expect(TimelineMath.nearest(5, in: [], within: 5 * m) == nil)
        // One picture on: the next after a moment, the last before it, or none at the ends.
        #expect(TimelineMath.step(from: 20 * m, by: 1, in: times) == 2)
        #expect(TimelineMath.step(from: 25 * m, by: 1, in: times) == 2)
        #expect(TimelineMath.step(from: 20 * m, by: -1, in: times) == 0)
        #expect(TimelineMath.step(from: 90 * m, by: 1, in: times) == nil)
        #expect(TimelineMath.step(from: 10 * m, by: -1, in: times) == nil)
    }

    @Test func timeWithNothingInItIsAwayOrPrivate() {
        let spans = [span(0, 30), span(30, 40), span(85, 90), span(90, 100, hidden: true), span(100, 112, hidden: true), span(112, 120), span(123, 130)]
        let quiet = TimelineMath.quiet(spans: spans, atLeast: 10 * m)
        #expect(quiet == [
            TimelineMath.Quiet(from: 40 * m, to: 85 * m, hidden: false),
            TimelineMath.Quiet(from: 90 * m, to: 112 * m, hidden: true),
        ])
        #expect(TimelineMath.quiet(spans: [], atLeast: 10 * m) == [])
    }

    @Test func theFilmstripPutsQuietTimeBetweenThePictures() {
        let times = [5, 35, 86, 115].map { Int64($0) * m }
        let quiet = [TimelineMath.Quiet(from: 40 * m, to: 85 * m, hidden: false), TimelineMath.Quiet(from: 90 * m, to: 112 * m, hidden: true)]
        let film = TimelineMath.Film(times: times, quiet: quiet, picture: 150, gap: 110, spacing: 10)
        #expect(film.items == [.picture(0), .picture(1), .quiet(quiet[0]), .picture(2), .quiet(quiet[1]), .picture(3)])
        #expect(film.starts == [0, 160, 320, 440, 600, 720])
        #expect(film.width == 870)
        // What is on screen, as a stretch of the day: from the first thing showing to the last.
        #expect(film.showing(offset: 0, width: 300) == (5 * m)..<(35 * m + 1))
        #expect(film.showing(offset: 330, width: 300) == (40 * m)..<(112 * m))
        #expect(film.showing(offset: 5000, width: 300) == (115 * m)..<(115 * m + 1))
        // Where to scroll to see a moment: the first thing at or after it.
        #expect(film.offset(of: 0) == 0 && film.offset(of: 36 * m) == 320 && film.offset(of: 86 * m) == 440 && film.offset(of: 999 * m) == 720)
        #expect(TimelineMath.Film(times: [], quiet: [], picture: 150, gap: 110, spacing: 10).showing(offset: 0, width: 300) == nil)
    }

    @Test func lanesAreTheLongestRowsThenTheRestThenPrivate() {
        func row(_ n: String, _ minutes: Int64, site: Bool = false) -> DayRow { DayRow(key: site ? "site:\(n)" : "app:com.\(n.lowercased())", name: n, bundleId: "com.\(n.lowercased())", site: site, ms: minutes * m, titles: []) }
        let rows = [row("Xcode", 200), row("github.com", 90, site: true), row("Mail", 30), row("Notes", 9), row("Finder", 2)]
        let lanes = TimelineMath.lanes(rows: rows, privateMs: 12 * m, most: 3)
        #expect(lanes.map(\.name) == ["Xcode", "github.com", "Mail", "Everything else", "Private"])
        #expect(lanes.map(\.ms) == [200, 90, 30, 11, 12].map { $0 * m })
        #expect(TimelineMath.lane(of: span(0, 1), in: lanes) == 0)
        #expect(TimelineMath.lane(of: span(0, 1, app: "Chrome", site: "github.com"), in: lanes) == 1)
        #expect(TimelineMath.lane(of: span(0, 1, app: "Finder"), in: lanes) == 3)
        #expect(TimelineMath.lane(of: span(0, 1, hidden: true), in: lanes) == 4)
        // Few rows and no private time: no folded lane, no private lane.
        let few = TimelineMath.lanes(rows: Array(rows.prefix(2)), privateMs: 0, most: 3)
        #expect(few.map(\.name) == ["Xcode", "github.com"])
        #expect(TimelineMath.lane(of: span(0, 1, hidden: true), in: few) == nil && TimelineMath.lane(of: span(0, 1, app: "Mail"), in: few) == nil)
    }

    @Test func zoomingKeepsTheSameMomentUnderThePointer() {
        // 300 points an hour, scrolled 450 in, pointer 150 from the left edge: two hours in. Twice as close, still two hours in.
        #expect(TimelineMath.offset(afterZoomFrom: 300, to: 600, offset: 450, anchor: 150) == 1050)
        #expect(TimelineMath.offset(afterZoomFrom: 600, to: 300, offset: 1050, anchor: 150) == 450)
        #expect(TimelineMath.offset(afterZoomFrom: 300, to: 150, offset: 0, anchor: 400) == 0)
        #expect(TimelineMath.zoom(300, by: 2) == 600 && TimelineMath.zoom(1500, by: 2) == TimelineMath.closest && TimelineMath.zoom(80, by: 0.5) == TimelineMath.widest)
        // Hours are written only as often as they fit.
        #expect(TimelineMath.hourStep(pointsPerHour: 300) == 1 && TimelineMath.hourStep(pointsPerHour: 60) == 2 && TimelineMath.hourStep(pointsPerHour: 20) == 4)
        // The moment a scroll position stands for, held inside the hours shown.
        let h = 60 * m
        #expect(TimelineMath.moment(offset: 450, pointsPerHour: 300, window: (9 * h)..<(17 * h)) == 10 * h + 30 * m)
        #expect(TimelineMath.moment(offset: -40, pointsPerHour: 300, window: (9 * h)..<(17 * h)) == 9 * h)
        #expect(TimelineMath.moment(offset: 99_999, pointsPerHour: 300, window: (9 * h)..<(17 * h)) == 17 * h)
    }

    @Test func aTimelineLeavesOutPrivateTimeAndWindowsBehind() {
        func shot(_ id: Int64, at minute: Int64, app: String = "Xcode", key: String = "", front: Bool = false) -> Shot {
            let mo = Moment(takenAt: minute * m, trigger: "app", display: "d", appName: app, bundleId: "b", windowTitle: "", url: "", userName: "", fullName: "", host: "", sessions: [], runningApps: [],
                            windowKey: key, windowFront: front)
            return Shot(id: id, moment: mo, path: "p\(id)", thumbPath: "t\(id)", width: 1, height: 1, bytes: 1, regions: [], description: "", tags: [], kept: false, indexed: true, aiChecked: false)
        }
        let spans = [span(0, 30), span(30, 50, hidden: true), span(50, 60), span(100, 120, app: "Mail")]
        // Given newest first, as the library lists them.
        let shots = [shot(7, at: 110, app: "Mail"), shot(6, at: 55, key: "w2", front: true), shot(5, at: 52, key: "w1"), shot(4, at: 40), shot(3, at: 30), shot(2, at: 20), shot(1, at: 10)]
        let p = DayPictures(shots: shots, spans: spans)
        // 30 and 40 fell in private time; 52 was a window in the background.
        #expect(p.shots.map(\.id) == [1, 2, 6, 7])
        // The app is named where it changes, and again after time away.
        #expect(p.labels == ["Xcode", "", "Xcode", "Mail"])
        #expect(p.film.items.count == 6)
    }
}
