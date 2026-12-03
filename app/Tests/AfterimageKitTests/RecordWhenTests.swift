import Foundation
import Testing
@testable import AfterimageKit

struct RecordWhenTests {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    /// 2026-12-02 is a Wednesday (weekday 4).
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func why(_ r: RecordWhen, _ now: Date? = nil, network: Reading<String?> = .known(nil), place: Reading<Spot> = .unknown) -> String? {
        r.whyNot(now: now ?? at(2, 12), calendar: utc, network: network, place: place)
    }

    @Test func withNothingChosenRecordingIsNeverHeldBack() {
        #expect(why(RecordWhen()) == nil)
        #expect(why(RecordWhen(), network: .unknown, place: .unknown) == nil)
    }

    @Test func hoursApplyOnTheChosenDaysOnly() {
        var r = RecordWhen()
        r.hours = true; r.days = [2, 3, 4, 5, 6]; r.from = 8 * 60; r.to = 18 * 60
        #expect(why(r, at(2, 8)) == nil)
        #expect(why(r, at(2, 17, 59)) == nil)
        #expect(why(r, at(2, 7, 59)) == RecordWhen.offHours)
        #expect(why(r, at(2, 18)) == RecordWhen.offHours)
        // Saturday the 5th.
        #expect(why(r, at(5, 12)) == RecordWhen.offHours)
        // The same time twice means the whole of each chosen day.
        r.from = 0; r.to = 0
        #expect(why(r, at(2, 23, 59)) == nil && why(r, at(5, 12)) == RecordWhen.offHours)
    }

    @Test func hoursPastMidnightBelongToTheDayTheyBeganOn() {
        var r = RecordWhen()
        r.hours = true; r.days = [4]; r.from = 22 * 60; r.to = 6 * 60
        #expect(why(r, at(2, 23)) == nil)
        #expect(why(r, at(3, 5, 59)) == nil)
        #expect(why(r, at(3, 6)) == RecordWhen.offHours)
        #expect(why(r, at(2, 5)) == RecordWhen.offHours)
        #expect(why(r, at(3, 23)) == RecordWhen.offHours)
    }

    @Test func aNetworkCanBeTheOnlyPlaceToRecordOrTheOneNotTo() {
        var r = RecordWhen()
        r.wifi = .only; r.networks = ["Office"]
        #expect(why(r, network: .known("Office")) == nil)
        #expect(why(r, network: .known("Cafe")) == RecordWhen.notThisNetwork)
        #expect(why(r, network: .known(nil)) == RecordWhen.notThisNetwork)
        r.wifi = .except
        #expect(why(r, network: .known("Office")) == RecordWhen.leftOutNetwork)
        #expect(why(r, network: .known("Cafe")) == nil)
        #expect(why(r, network: .known(nil)) == nil)
    }

    @Test func aNetworkOrPlaceThatCannotBeToldMeansNoRecording() {
        var r = RecordWhen()
        r.wifi = .except; r.networks = ["Home"]
        #expect(why(r, network: .unknown) == RecordWhen.networkUnknown)
        r.wifi = .only
        #expect(why(r, network: .unknown) == RecordWhen.networkUnknown)
        r = RecordWhen()
        r.place = .except; r.places = [Place(name: "Home", spot: Spot(latitude: 40, longitude: -75), radius: 200)]
        #expect(why(r, place: .unknown) == RecordWhen.placeUnknown)
    }

    @Test func aPlaceIsACircleOnTheMap() {
        var r = RecordWhen()
        let office = Spot(latitude: 40.0, longitude: -75.0)
        r.place = .only; r.places = [Place(name: "Office", spot: office, radius: 200)]
        // A thousandth of a degree of latitude is about 111 m.
        #expect(why(r, place: .known(Spot(latitude: 40.001, longitude: -75.0))) == nil)
        #expect(why(r, place: .known(Spot(latitude: 40.003, longitude: -75.0))) == RecordWhen.notThisPlace)
        r.place = .except
        #expect(why(r, place: .known(Spot(latitude: 40.001, longitude: -75.0))) == RecordWhen.leftOutPlace)
        #expect(why(r, place: .known(Spot(latitude: 40.003, longitude: -75.0))) == nil)
        #expect(abs(office.metres(to: Spot(latitude: 40.001, longitude: -75.0)) - 111) < 2)
    }

    @Test func aRoughFixIsNotTakenForAnExactSpot() {
        var r = RecordWhen()
        let home = Spot(latitude: 40.0, longitude: -75.0), near = Spot(latitude: 40.003, longitude: -75.0)
        r.place = .except; r.places = [Place(name: "Home", spot: home, radius: 200)]
        // About 333 m away, sure to within 50 m: outside. Sure only to within 1 km: it may well be home.
        #expect(r.whyNot(now: at(2, 12), calendar: utc, network: .unknown, place: .known(near), accuracy: 50) == nil)
        #expect(r.whyNot(now: at(2, 12), calendar: utc, network: .unknown, place: .known(near), accuracy: 1000) == RecordWhen.leftOutPlace)
        r.place = .only
        let inside = Spot(latitude: 40.001, longitude: -75.0)
        #expect(r.whyNot(now: at(2, 12), calendar: utc, network: .unknown, place: .known(inside), accuracy: 50) == nil)
        #expect(r.whyNot(now: at(2, 12), calendar: utc, network: .unknown, place: .known(inside), accuracy: 500) == RecordWhen.placeUnknown)
        #expect(r.whyNot(now: at(2, 12), calendar: utc, network: .unknown, place: .known(near), accuracy: 50) == RecordWhen.notThisPlace)
    }

    @Test func aNetworkNameThatCouldNotBeReadIsNotTakenForNoNetwork() {
        // No Wi-Fi in the Mac, or Wi-Fi switched off: certainly on no network.
        #expect(Whereabouts.network(power: nil, name: nil, connected: false, settled: true) == .known(nil))
        #expect(Whereabouts.network(power: false, name: nil, connected: false, settled: false) == .known(nil))
        #expect(Whereabouts.network(power: true, name: "Office", connected: true, settled: false) == .known("Office"))
        // On, no name: not joined, but only once it has had time to join after waking or a change.
        #expect(Whereabouts.network(power: true, name: nil, connected: false, settled: true) == .known(nil))
        #expect(Whereabouts.network(power: true, name: nil, connected: false, settled: false) == .unknown)
        // Joined to something whose name didn't come back.
        #expect(Whereabouts.network(power: true, name: nil, connected: true, settled: true) == .unknown)
    }

    @Test func anOldFixSaysNothingAboutWhereTheMacIsNow() {
        let moved = Date(timeIntervalSince1970: 1_000_000)
        #expect(!Whereabouts.counts(fix: moved.addingTimeInterval(-1), since: moved, now: moved.addingTimeInterval(5)))
        #expect(Whereabouts.counts(fix: moved.addingTimeInterval(2), since: moved, now: moved.addingTimeInterval(5)))
        #expect(!Whereabouts.counts(fix: moved.addingTimeInterval(2), since: moved, now: moved.addingTimeInterval(2 + Whereabouts.fixLasts + 1)))
    }

    @MainActor @Test func rulesThatCannotBeReadStopRecordingAndOlderOnesStillLoad() throws {
        let name = "afterimage.tests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let d = UserDefaults(suiteName: name)!
        // Saved by a version that knew fewer settings.
        d.set(Data(#"{"hours":true,"days":[2],"networks":["Home"],"wifi":"except"}"#.utf8), forKey: "recordWhen")
        let old = AppSettings(d).recordWhen
        #expect(old.hours && old.days == [2] && old.wifi == .except && old.networks == ["Home"] && old.place == .anywhere && !old.unreadable)
        // Saved by a version that knows a rule this one doesn't.
        d.set(Data(#"{"wifi":"nearby"}"#.utf8), forKey: "recordWhen")
        let s = AppSettings(d)
        #expect(s.recordWhen.unreadable)
        #expect(why(s.recordWhen) == RecordWhen.unreadableRules)
        s.recordWhen = RecordWhen()
        #expect(why(AppSettings(d).recordWhen) == nil)
    }

    @Test func everyRuleSwitchedOnHasToAgree() {
        var r = RecordWhen()
        r.hours = true; r.days = [4]; r.from = 8 * 60; r.to = 18 * 60
        r.wifi = .only; r.networks = ["Office"]
        #expect(why(r, at(2, 12), network: .known("Office")) == nil)
        #expect(why(r, at(2, 20), network: .known("Office")) == RecordWhen.offHours)
        #expect(why(r, at(2, 12), network: .known("Cafe")) == RecordWhen.notThisNetwork)
    }

    @MainActor @Test func theRulesSurviveARestart() {
        let name = "afterimage.tests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: name) }
        var r = RecordWhen()
        r.hours = true; r.days = [2]; r.wifi = .except; r.networks = ["Home"]
        r.places = [Place(name: "Office", spot: Spot(latitude: 1, longitude: 2), radius: 300)]
        AppSettings(UserDefaults(suiteName: name)!).recordWhen = r
        #expect(AppSettings(UserDefaults(suiteName: name)!).recordWhen == r)
    }
}
