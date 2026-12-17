import Foundation

/// A stretch of time the person can ask to have forgotten, from the Forget menu.
public enum ForgetSpan: String, CaseIterable, Identifiable, Sendable {
    case minutes5, minutes15, hour, hours4, today, thisWeek, everything

    public var id: String { rawValue }

    /// As it reads after "Forget".
    public var title: String {
        switch self {
        case .minutes5: "the last 5 minutes"
        case .minutes15: "the last 15 minutes"
        case .hour: "the last hour"
        case .hours4: "the last 4 hours"
        case .today: "today"
        case .thisWeek: "this week"
        case .everything: "everything"
        }
    }

    /// The menu item, ellipsis included: every one of them asks first.
    public var menuTitle: String {
        switch self {
        case .today: "Today…"
        case .thisWeek: "This Week…"
        case .everything: "Everything…"
        default: "The Last " + title.dropFirst("the last ".count).capitalized + "…"
        }
    }

    /// Epoch milliseconds, `from` inclusive, `to` exclusive. Reaches one past now so this very moment goes too.
    /// Worked out when the person confirms, not when they opened the menu.
    public func range(now: Date = Date(), calendar: Calendar = .current) -> (from: Int64, to: Int64) {
        let ms = { (d: Date) in Int64(d.timeIntervalSince1970 * 1000) }
        let end = ms(now) + 1
        switch self {
        case .minutes5: return (ms(now) - 300_000, end)
        case .minutes15: return (ms(now) - 900_000, end)
        case .hour: return (ms(now) - 3_600_000, end)
        case .hours4: return (ms(now) - 14_400_000, end)
        case .today: return (ms(calendar.startOfDay(for: now)), end)
        case .thisWeek: return (ms(calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)), end)
        case .everything: return (.min, .max)
        }
    }
}
