import AfterimageEngine
import Foundation

/// The arithmetic and wording of the Day view, apart from any drawing.
public enum DayWords {
    /// "6h 40m", "12m", "under a minute".
    public static func length(_ ms: Int64) -> String {
        let minutes = Int((Double(ms) / 60_000).rounded())
        guard minutes >= 1 else { return ms > 0 ? "under a minute" : "no time" }
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }

    /// One sentence for a span of time: how long, and on what.
    public static func headline(_ d: Day) -> String {
        guard d.activeMs >= 60_000 else { return "Nothing recorded." }
        let named = d.rows.filter { $0.ms >= 60_000 }.prefix(3).map(\.name)
        let total = "\(length(d.activeMs)) at your Mac."
        guard let first = named.first, let top = d.rows.first else { return total + " All of it private." }
        let mostly = Double(top.ms) >= 0.3 * Double(d.activeMs)
        switch named.count {
        case 1: return total + (Double(top.ms) >= 0.9 * Double(d.activeMs) ? " All of it in \(first)." : " Mostly \(first).")
        case 2: return total + (mostly ? " Mostly \(first), then \(named[1])." : " \(first) and \(named[1]).")
        default: return total + (mostly ? " Mostly \(first), then \(named[1]) and \(named[2])." : " Spread across \(first), \(named[1]) and \(named[2]).")
        }
    }

    /// The quieter line under it: when it began and ended, calls, private time.
    /// `time` writes a clock time; nil for a span of several days, where first and last mean nothing.
    public static func footnote(_ d: Day, time: ((Int64) -> String)?) -> String {
        guard let first = d.spans.first, let last = d.spans.map(\.end).max() else { return "" }
        var parts = time.map { ["\($0(first.start)) to \($0(last))"] } ?? []
        if d.callMs >= 60_000 { parts.append("\(length(d.callMs)) in calls") }
        if d.privateMs >= 60_000 { parts.append("\(length(d.privateMs)) private") }
        return parts.joined(separator: " · ")
    }

    /// The hours the ribbon shows: whole hours around what was recorded, at least four of them, inside the day.
    public static func window(_ spans: [ActivitySpan], day: Range<Int64>) -> Range<Int64> {
        let hour: Int64 = 3_600_000
        guard let a = spans.map(\.start).min(), let b = spans.map(\.end).max() else {
            let nine = min(day.lowerBound + 9 * hour, day.upperBound - hour)
            return nine..<min(nine + 8 * hour, day.upperBound)
        }
        var from = day.lowerBound + (max(a, day.lowerBound) - day.lowerBound) / hour * hour
        var to = min(day.upperBound, day.lowerBound + ((min(b, day.upperBound) - day.lowerBound) + hour - 1) / hour * hour)
        // Short days are widened evenly, as far as the day allows.
        while to - from < 4 * hour, from > day.lowerBound || to < day.upperBound {
            if from > day.lowerBound { from -= hour }
            if to - from < 4 * hour, to < day.upperBound { to = min(to + hour, day.upperBound) }
        }
        return from..<max(to, from + 1)
    }

    /// Which line of the day a stretch belongs to: the engine's `row_key`, said again for drawing.
    public static func rowKey(_ s: ActivitySpan) -> String {
        if s.privateTime { return "" }
        if !s.url.isEmpty { return "site:\(s.url)" }
        return "app:\((s.bundleId.isEmpty ? s.app : s.bundleId).lowercased())"
    }

    /// The stretch going on at a moment, if any.
    public static func span(at t: Int64, in spans: [ActivitySpan]) -> ActivitySpan? {
        spans.first { $0.start <= t && t < $0.end }
    }

    /// The moment a point on the ribbon stands for.
    public static func moment(x: Double, width: Double, window: Range<Int64>) -> Int64 {
        guard width > 0 else { return window.lowerBound }
        return window.lowerBound + Int64(min(max(x / width, 0), 1) * Double(window.upperBound - window.lowerBound))
    }
}
