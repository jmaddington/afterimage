import AfterimageEngine
import Foundation

/// The arithmetic of the scrolling looks of the Day view (Timeline.swift), apart from any drawing.
/// Times are milliseconds since 1970; `times` are pictures' moments, oldest first.
public enum TimelineMath {
    /// Points an hour is drawn across: how far out and how close the zoom goes.
    public static let widest: Double = 60, closest: Double = 1800

    /// A stretch with nothing to show: nobody there, or private time.
    public struct Quiet: Equatable, Hashable, Sendable {
        public let from: Int64, to: Int64
        public let hidden: Bool
        public init(from: Int64, to: Int64, hidden: Bool) { (self.from, self.to, self.hidden) = (from, to, hidden) }
    }

    /// The pictures to pin above a ribbon `width` points wide, none closer than `every` points to the one before.
    public static func pins(times: [Int64], window: Range<Int64>, width: Double, every: Double) -> [Int] {
        let per = width / Double(max(window.upperBound - window.lowerBound, 1))
        var out: [Int] = [], last = -Double.infinity
        for (i, t) in times.enumerated() where window.contains(t) {
            let x = Double(t - window.lowerBound) * per
            if x - last >= every { out.append(i); last = x }
        }
        return out
    }

    /// The first picture at or after a moment; `times.count` when there is none.
    static func firstAtOrAfter(_ t: Int64, in times: [Int64]) -> Int {
        var lo = 0, hi = times.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The picture nearest a moment, if one is within `within` of it.
    public static func nearest(_ t: Int64, in times: [Int64], within: Int64) -> Int? {
        let i = firstAtOrAfter(t, in: times)
        let best = [i - 1, i].filter(times.indices.contains).min { abs(times[$0] - t) < abs(times[$1] - t) }
        return best.flatMap { abs(times[$0] - t) <= within ? $0 : nil }
    }

    /// One picture on from a moment (`by` > 0) or back; nil at either end.
    public static func step(from t: Int64, by: Int, in times: [Int64]) -> Int? {
        let i = by > 0 ? firstAtOrAfter(t + 1, in: times) : firstAtOrAfter(t, in: times) - 1
        return times.indices.contains(i) ? i : nil
    }

    /// Time away between stretches, and runs of private time, of at least `atLeast`. Stretches come oldest first.
    public static func quiet(spans: [ActivitySpan], atLeast: Int64) -> [Quiet] {
        var out: [Quiet] = [], end: Int64?, hidden: (from: Int64, to: Int64)?
        func close() { if let h = hidden, h.to - h.from >= atLeast { out.append(Quiet(from: h.from, to: h.to, hidden: true)) }; hidden = nil }
        for s in spans {
            if let e = end, s.start - e >= atLeast { close(); out.append(Quiet(from: e, to: s.start, hidden: false)) }
            if s.privateTime {
                if let h = hidden, s.start - h.to < atLeast { hidden = (h.from, max(h.to, s.end)) } else { close(); hidden = (s.start, s.end) }
            } else {
                close()
            }
            end = max(end ?? s.end, s.end)
        }
        close()
        return out
    }

    /// Every picture in a row, the same size, with quiet time standing between them as a narrower card.
    public struct Film: Equatable {
        public enum Item: Equatable, Hashable { case picture(Int), quiet(Quiet) }
        public let items: [Item]
        /// Where each item begins, in points.
        public let starts: [Double]
        public let width: Double
        let times: [Int64], picture: Double, gap: Double

        public init(times: [Int64], quiet: [Quiet], picture: Double, gap: Double, spacing: Double) {
            var items: [Item] = [], q = quiet[...]
            for (i, t) in times.enumerated() {
                while let g = q.first, g.from <= t { items.append(.quiet(g)); q = q.dropFirst() }
                items.append(.picture(i))
            }
            items += q.map(Item.quiet)
            var x = 0.0, starts: [Double] = []
            for i in items {
                starts.append(x)
                if case .picture = i { x += picture + spacing } else { x += gap + spacing }
            }
            (self.items, self.starts, self.width) = (items, starts, max(x - spacing, 0))
            (self.times, self.picture, self.gap) = (times, picture, gap)
        }

        private func span(_ i: Item) -> Range<Int64> {
            switch i {
            case .picture(let n): return times[n]..<(times[n] + 1)
            case .quiet(let q): return q.from..<max(q.to, q.from + 1)
            }
        }
        private func size(_ i: Item) -> Double { if case .picture = i { return picture } else { return gap } }

        /// The stretch of the day on screen when scrolled `offset` points in a view `width` wide. Nil for an empty strip.
        public func showing(offset: Double, width: Double) -> Range<Int64>? {
            guard !items.isEmpty else { return nil }
            let seen = items.indices.filter { starts[$0] + size(items[$0]) > offset && starts[$0] < offset + width }
            guard let a = seen.first, let b = seen.last else { return span(items[items.count - 1]) }
            return span(items[a]).lowerBound..<span(items[b]).upperBound
        }

        /// How far to scroll for a moment to be at the left edge: the first thing at or after it, else the last.
        public func offset(of t: Int64) -> Double {
            guard let i = items.indices.first(where: { span(items[$0]).upperBound > t }) ?? items.indices.last else { return 0 }
            return starts[i]
        }
    }

    /// One row of the lanes look.
    public struct Lane: Equatable, Identifiable {
        /// A day row's key; "rest" for everything folded together; "" for private time.
        public let key: String
        public let name: String
        public let bundleId: String
        public let site: Bool
        public let ms: Int64
        public var id: String { key }
    }

    /// The `most` longest rows, then one lane for all the others, then private time if there was any.
    public static func lanes(rows: [DayRow], privateMs: Int64, most: Int) -> [Lane] {
        var out = rows.prefix(most).map { Lane(key: $0.key, name: $0.name, bundleId: $0.bundleId, site: $0.site, ms: $0.ms) }
        let rest = rows.dropFirst(most)
        if !rest.isEmpty { out.append(Lane(key: "rest", name: "Everything else", bundleId: "", site: false, ms: rest.map(\.ms).reduce(0, +))) }
        if privateMs > 0 { out.append(Lane(key: "", name: "Private", bundleId: "", site: false, ms: privateMs)) }
        return out
    }

    /// Which lane a stretch is drawn in.
    public static func lane(of s: ActivitySpan, in lanes: [Lane]) -> Int? {
        let key = DayWords.rowKey(s)
        return lanes.firstIndex { $0.key == key } ?? (key.isEmpty ? nil : lanes.firstIndex { $0.key == "rest" })
    }

    /// Where to scroll after a zoom so the moment `anchor` points from the left edge stays where it is.
    public static func offset(afterZoomFrom old: Double, to new: Double, offset: Double, anchor: Double) -> Double {
        max((offset + anchor) * new / max(old, 1) - anchor, 0)
    }

    /// Whole points, so the hours of a band meet without a seam.
    public static func zoom(_ pointsPerHour: Double, by factor: Double) -> Double {
        min(max((pointsPerHour * factor).rounded(), widest), closest)
    }

    /// Write every how many hours, so the labels don't touch.
    public static func hourStep(pointsPerHour: Double) -> Int {
        [1, 2, 3, 4, 6, 12].first { Double($0) * pointsPerHour >= 64 } ?? 24
    }

    /// The moment at a scroll position, held inside the hours shown.
    public static func moment(offset: Double, pointsPerHour: Double, window: Range<Int64>) -> Int64 {
        min(max(window.lowerBound + Int64(offset / max(pointsPerHour, 1) * 3_600_000), window.lowerBound), window.upperBound)
    }
}
