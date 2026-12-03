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
    public init() {}

    public var needsNetwork: Bool { wifi != .anywhere }
    public var needsPlace: Bool { place != .anywhere }

    public static let offHours = "Outside the hours you record"
    public static let notThisNetwork = "Not on a Wi-Fi network you record on"
    public static let leftOutNetwork = "On a Wi-Fi network you don’t record on"
    public static let networkUnknown = "Can’t tell which Wi-Fi network this is"
    public static let notThisPlace = "Not at a place you record at"
    public static let leftOutPlace = "At a place you don’t record at"
    public static let placeUnknown = "Can’t tell where this Mac is"

    /// Why nothing may be recorded right now; nil when it may.
    public func whyNot(now: Date, calendar: Calendar, network: Reading<String?>, place here: Reading<Spot>) -> String? {
        if hours && !inHours(now, calendar) { return Self.offHours }
        if wifi != .anywhere {
            guard case .known(let name) = network else { return Self.networkUnknown }
            let listed = name.map(networks.contains) ?? false
            if wifi == .only && !listed { return Self.notThisNetwork }
            if wifi == .except && listed { return Self.leftOutNetwork }
        }
        if place != .anywhere {
            guard case .known(let spot) = here else { return Self.placeUnknown }
            let inside = places.contains { $0.spot.metres(to: spot) <= $0.radius }
            if place == .only && !inside { return Self.notThisPlace }
            if place == .except && inside { return Self.leftOutPlace }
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
// AIDEV-NOTE: macOS gives the Wi-Fi name only to apps allowed Location Services. Finding the place makes macOS ask
// AIDEV-NOTE: Apple's location service; the Wi-Fi name alone doesn't. Never ask for a fix unless a place rule is on.
@MainActor @Observable public final class Whereabouts: NSObject, CLLocationManagerDelegate {
    public private(set) var network: Reading<String?> = .unknown
    public private(set) var place: Reading<Spot> = .unknown
    /// How sure the last fix was, in metres.
    public private(set) var accuracy = 0.0
    public private(set) var allowed = false
    public private(set) var refused = false

    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var locating = false
    @ObservationIgnored private var lastNetworkCheck = Date.distantPast
    @ObservationIgnored private var reading = false

    /// Called often; cheap unless something changed.
    public func follow(network wantNetwork: Bool, place wantPlace: Bool) {
        // Assigned only on a change: this is observed, and asked four times a second.
        if !wantPlace {
            if locating { manager?.stopUpdatingLocation(); locating = false }
            if place != .unknown { place = .unknown }
        }
        if !wantNetwork, network != .unknown { network = .unknown }
        guard wantNetwork || wantPlace else { return }
        let m = started()
        if wantPlace && allowed && !locating { m.startUpdatingLocation(); locating = true }
        if wantNetwork { readNetwork() }
    }

    /// The system asks the person; only they can answer.
    public func ask() { started().requestWhenInUseAuthorization() }

    /// The Mac may have moved (it woke, or changed network): what was known about the place no longer counts.
    public func moved() {
        place = .unknown
        if locating { manager?.stopUpdatingLocation(); manager?.startUpdatingLocation() }
    }

    private func started() -> CLLocationManager {
        if let manager { return manager }
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyHundredMeters
        m.distanceFilter = 50
        manager = m
        permission(m.authorizationStatus)
        return m
    }

    private func permission(_ s: CLAuthorizationStatus) {
        allowed = s == .authorizedAlways || s == .authorized
        refused = s == .denied || s == .restricted
        if !allowed { network = .unknown; place = .unknown; locating = false }
    }

    private func readNetwork() {
        guard allowed else { if network != .unknown { network = .unknown }; return }
        guard !reading, Date().timeIntervalSince(lastNetworkCheck) >= 5 else { return }
        lastNetworkCheck = Date()
        reading = true
        Task.detached(priority: .utility) {
            let name = CWWiFiClient.shared().interface()?.ssid()
            await MainActor.run {
                self.reading = false
                guard self.allowed else { return }
                if case .known(let was) = self.network, was != name { self.moved() }
                if self.network != .known(name) { self.network = .known(name) }
            }
        }
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in self.permission(s) }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0 else { return }
        let spot = Spot(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude), sure = l.horizontalAccuracy
        Task { @MainActor in
            guard self.locating else { return }
            self.place = .known(spot)
            self.accuracy = sure
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // No fix: whatever was known stays until the Mac is thought to have moved.
        NSLog("Location could not be found: %@ [AIMG-WHERE-FAIL]", (error as NSError).domain + " \((error as NSError).code)")
    }
}
