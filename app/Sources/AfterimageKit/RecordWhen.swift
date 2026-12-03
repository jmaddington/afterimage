import CoreLocation
import CoreWLAN
import Foundation
import Observation

/// Something about where the Mac is that either was read or couldn't be.
public enum Reading<T: Equatable & Sendable>: Equatable, Sendable { case unknown, known(T) }

public struct Spot: Codable, Equatable, Sendable {
    public var latitude: Double, longitude: Double
    public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude }

    public func metres(to o: Spot) -> Double {
        let r = 6_371_000.0, rad = Double.pi / 180
        let a = sin((o.latitude - latitude) * rad / 2), b = sin((o.longitude - longitude) * rad / 2)
        let h = a * a + cos(latitude * rad) * cos(o.latitude * rad) * b * b
        return 2 * r * asin(min(1, h.squareRoot()))
    }
}

public struct Place: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String, spot: Spot, radius: Double
    public init(name: String, spot: Spot, radius: Double) { self.name = name; self.spot = spot; self.radius = radius }
}

/// The hours, Wi-Fi networks and places a person records at. Each rule switched on has to agree; one that can't be
/// told (no permission, no fix) holds recording back.
// AIDEV-NOTE: privacy-critical. Unsure means no recording; Recorder.current() asks this before every look.
public struct RecordWhen: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case anywhere, only, except }

    public var hours = false
    /// Calendar weekdays (1 is Sunday) on which the hours begin.
    public var days: Set<Int> = [2, 3, 4, 5, 6]
    /// Minutes after midnight. `to` at or before `from` runs past midnight; equal means the whole day.
    public var from = 8 * 60, to = 18 * 60
    public var wifi = Mode.anywhere
    public var networks: [String] = []
    public var place = Mode.anywhere
    public var places: [Place] = []
    /// What was saved couldn't be read (a newer version wrote it, say): nothing is recorded until the rules are set again.
    public var unreadable = false
    public init() {}

    // AIDEV-NOTE: privacy-critical. Every key is optional so an older save still loads; a save that can't be read at all
    // AIDEV-NOTE: must stop recording (`unreadable`), never fall back to "always".
    private enum Key: String, CodingKey { case hours, days, from, to, wifi, networks, place, places }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self), d = RecordWhen()
        hours = try c.decodeIfPresent(Bool.self, forKey: .hours) ?? d.hours
        days = try c.decodeIfPresent(Set<Int>.self, forKey: .days) ?? d.days
        from = try c.decodeIfPresent(Int.self, forKey: .from) ?? d.from
        to = try c.decodeIfPresent(Int.self, forKey: .to) ?? d.to
        wifi = try c.decodeIfPresent(Mode.self, forKey: .wifi) ?? d.wifi
        networks = try c.decodeIfPresent([String].self, forKey: .networks) ?? d.networks
        place = try c.decodeIfPresent(Mode.self, forKey: .place) ?? d.place
        places = try c.decodeIfPresent([Place].self, forKey: .places) ?? d.places
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(hours, forKey: .hours); try c.encode(days, forKey: .days)
        try c.encode(from, forKey: .from); try c.encode(to, forKey: .to)
        try c.encode(wifi, forKey: .wifi); try c.encode(networks, forKey: .networks)
        try c.encode(place, forKey: .place); try c.encode(places, forKey: .places)
    }

    /// What was saved, or rules that record nothing if it can't be read. No save: no rules.
    public static func saved(_ data: Data?) -> RecordWhen {
        guard let data else { return RecordWhen() }
        if let r = try? JSONDecoder().decode(RecordWhen.self, from: data) { return r }
        var r = RecordWhen()
        r.unreadable = true
        return r
    }

    public var needsNetwork: Bool { wifi != .anywhere }
    public var needsPlace: Bool { place != .anywhere }

    public static let unreadableRules = "The rules for when to record couldn’t be read"
    public static let offHours = "Outside the hours you record"
    public static let notThisNetwork = "Not on a Wi-Fi network you record on"
    public static let leftOutNetwork = "On a Wi-Fi network you don’t record on"
    public static let networkUnknown = "Can’t tell which Wi-Fi network this is"
    public static let notThisPlace = "Not at a place you record at"
    public static let leftOutPlace = "At a place you don’t record at"
    public static let placeUnknown = "Can’t tell where this Mac is"

    /// Why nothing may be recorded right now; nil when it may. `accuracy`: how far off the place may be, in metres.
    public func whyNot(now: Date, calendar: Calendar, network: Reading<String?>, place here: Reading<Spot>, accuracy: Double = 0) -> String? {
        if unreadable { return Self.unreadableRules }
        if hours && !inHours(now, calendar) { return Self.offHours }
        if wifi != .anywhere {
            guard case .known(let name) = network else { return Self.networkUnknown }
            let listed = name.map(networks.contains) ?? false
            if wifi == .only && !listed { return Self.notThisNetwork }
            if wifi == .except && listed { return Self.leftOutNetwork }
        }
        if place != .anywhere {
            guard case .known(let spot) = here else { return Self.placeUnknown }
            let off = max(0, accuracy)
            // Surely inside: the whole of the doubt lies within a place. Maybe inside: any of it does.
            let surely = places.contains { $0.spot.metres(to: spot) + off <= $0.radius }
            let maybe = places.contains { $0.spot.metres(to: spot) - off <= $0.radius }
            if place == .only && !surely { return maybe ? Self.placeUnknown : Self.notThisPlace }
            if place == .except && maybe { return Self.leftOutPlace }
        }
        return nil
    }

    private func inHours(_ now: Date, _ calendar: Calendar) -> Bool {
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: now)
        let day = c.weekday ?? 1, minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if from < to { return days.contains(day) && (from..<to).contains(minute) }
        if from == to { return days.contains(day) }
        return (days.contains(day) && minute >= from) || (days.contains(day == 1 ? 7 : day - 1) && minute < to)
    }
}

/// Which Wi-Fi network the Mac is on and where it is. Touches CoreLocation only once a rule asks for it.
// AIDEV-NOTE: privacy-critical. A reading that is old, from before the Mac may have moved, or that failed is `.unknown`,
// AIDEV-NOTE: which stops recording. macOS gives the Wi-Fi name only to apps allowed Location Services. Finding the place
// AIDEV-NOTE: makes macOS ask Apple's location service; the name alone doesn't. Never ask for a fix without a place rule.
@MainActor @Observable public final class Whereabouts: NSObject, CLLocationManagerDelegate, CWEventDelegate {
    public private(set) var network: Reading<String?> = .unknown
    public private(set) var place: Reading<Spot> = .unknown
    /// How far off the last fix may be, in metres.
    public private(set) var accuracy = 0.0
    public private(set) var allowed = false
    public private(set) var refused = false

    /// A fix older than this says nothing; a new one is asked for well before (`askAgain`).
    public nonisolated static let fixLasts: TimeInterval = 45 * 60
    nonisolated static let askAgain: TimeInterval = 10 * 60
    /// A network name older than this says nothing (it is read every 5 seconds).
    nonisolated static let nameLasts: TimeInterval = 30
    /// After waking or a change, how long Wi-Fi gets to join before "no name" is believed.
    nonisolated static let settle: TimeInterval = 12

    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var locating = false
    @ObservationIgnored private var lastAsked = Date.distantPast
    @ObservationIgnored private var fixAt = Date.distantPast
    /// Only a fix made after this counts: before it, the Mac may have been somewhere else.
    @ObservationIgnored private var since = Date()
    @ObservationIgnored private var lastNetworkCheck = Date.distantPast
    @ObservationIgnored private var networkAt = Date.distantPast
    @ObservationIgnored private var settledAt = Date.distantPast
    @ObservationIgnored private var reading = false

    /// Called often; cheap unless something changed.
    public func follow(network wantNetwork: Bool, place wantPlace: Bool) {
        let now = Date()
        // Assigned only on a change: this is observed, and asked four times a second.
        if !wantPlace {
            if locating { manager?.stopUpdatingLocation(); locating = false }
            if place != .unknown { place = .unknown }
        }
        if !wantNetwork, network != .unknown { network = .unknown }
        guard wantNetwork || wantPlace else { return }
        let m = started()
        if wantPlace && allowed {
            if !locating {
                since = now
                m.startUpdatingLocation(); locating = true; lastAsked = now
            } else if now.timeIntervalSince(lastAsked) >= Self.askAgain {
                // A Mac that hasn't moved hears nothing new by itself; starting again has macOS look afresh.
                m.stopUpdatingLocation(); m.startUpdatingLocation(); lastAsked = now
            }
            if place != .unknown, !Self.counts(fix: fixAt, since: since, now: now) { place = .unknown }
        }
        if wantNetwork {
            if network != .unknown, now.timeIntervalSince(networkAt) > Self.nameLasts { network = .unknown }
            readNetwork()
        }
    }

    /// The system asks the person; only they can answer.
    public func ask() { started().requestWhenInUseAuthorization() }

    /// The Mac may have moved (it woke, or Wi-Fi changed): what was known no longer counts.
    public func moved() {
        let now = Date()
        since = now
        settledAt = now.addingTimeInterval(Self.settle)
        if place != .unknown { place = .unknown }
        if network != .unknown { network = .unknown }
        lastNetworkCheck = .distantPast
        if locating { manager?.stopUpdatingLocation(); manager?.startUpdatingLocation(); lastAsked = now }
    }

    public nonisolated static func counts(fix: Date, since: Date, now: Date) -> Bool {
        fix >= since && now.timeIntervalSince(fix) <= fixLasts
    }

    /// What a look at the Wi-Fi says. `power` nil: this Mac has no Wi-Fi. `connected`: the interface is carrying traffic.
    public nonisolated static func network(power: Bool?, name: String?, connected: Bool, settled: Bool) -> Reading<String?> {
        guard let power, power else { return .known(nil) }
        if let name { return .known(name) }
        // Joined to something whose name didn't come back, or not given time to join yet: can't say.
        return connected || !settled ? .unknown : .known(nil)
    }

    private func started() -> CLLocationManager {
        if let manager { return manager }
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyHundredMeters
        m.distanceFilter = 50
        manager = m
        permission(m.authorizationStatus)
        // Told at once when Wi-Fi changes, so a new network isn't recorded on while the next look is due.
        let wifi = CWWiFiClient.shared()
        wifi.delegate = self
        for e in [CWEventType.ssidDidChange, .linkDidChange, .powerDidChange] {
            do { try wifi.startMonitoringEvent(with: e) } catch { NSLog("Wi-Fi changes can't be watched: %ld [AIMG-WHERE-WATCH]", (error as NSError).code) }
        }
        return m
    }

    private func permission(_ s: CLAuthorizationStatus) {
        let was = allowed
        allowed = s == .authorizedAlways
        refused = s == .denied || s == .restricted
        if !allowed {
            if locating { manager?.stopUpdatingLocation(); locating = false }
            if network != .unknown { network = .unknown }
            if place != .unknown { place = .unknown }
        } else if !was {
            lastNetworkCheck = .distantPast
        }
    }

    private func readNetwork() {
        guard allowed else { if network != .unknown { network = .unknown }; return }
        let now = Date()
        guard !reading, now.timeIntervalSince(lastNetworkCheck) >= 5 else { return }
        lastNetworkCheck = now
        reading = true
        let asked = now
        Task.detached(priority: .utility) {
            let i = CWWiFiClient.shared().interface()
            let power = i.map { $0.powerOn() }, name = i?.ssid(), connected = i?.serviceActive() ?? false
            await MainActor.run {
                self.reading = false
                // Something changed while this was being read: it describes how things were.
                guard self.allowed, asked >= self.since else { return }
                let read = Self.network(power: power, name: name, connected: connected, settled: Date() >= self.settledAt)
                if case .known(let was) = self.network, case .known(let n) = read, was != n {
                    // A different network: the place is in doubt too, and "no network" has to hold for a while to be believed.
                    self.moved()
                    if n == nil { return }
                }
                self.networkAt = Date()
                if self.network != read { self.network = read }
            }
        }
    }

    private nonisolated func wifiChanged() { Task { @MainActor in self.moved() } }
    public nonisolated func ssidDidChangeForWiFiInterface(withName interfaceName: String) { wifiChanged() }
    public nonisolated func linkDidChangeForWiFiInterface(withName interfaceName: String) { wifiChanged() }
    public nonisolated func powerStateDidChangeForWiFiInterface(withName interfaceName: String) { wifiChanged() }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in self.permission(s) }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0 else { return }
        let spot = Spot(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude), sure = l.horizontalAccuracy, at = l.timestamp
        Task { @MainActor in
            // macOS first hands back the fix it remembers: one from before the Mac may have moved is no fix.
            guard self.locating, Self.counts(fix: at, since: self.since, now: Date()), at >= self.fixAt else { return }
            self.fixAt = at
            if self.accuracy != sure { self.accuracy = sure }
            if self.place != .known(spot) { self.place = .known(spot) }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let code = (error as NSError).code
        NSLog("Location could not be found: %ld [AIMG-WHERE-FAIL]", code)
        // No fix now: what was known may no longer be so.
        Task { @MainActor in if self.place != .unknown { self.place = .unknown } }
    }
}
