import AfterimageEngine
import AppKit
import SwiftUI

/// The ways a day can be looked at. Summary is the day fitted to the window; the others scroll left to right.
public enum DayLook: String, CaseIterable, Sendable {
    case summary = "Summary", ribbon = "Ribbon", film = "Film", lanes = "Lanes", playhead = "Playhead"
    /// Drawn to scale, so it can be zoomed.
    var zooms: Bool { self == .ribbon || self == .lanes || self == .playhead }
}

/// What the scrolling looks draw from: a day's pictures beside its stretches, worked out once for each load.
// AIDEV-NOTE: privacy-critical. Reads only pictures already in the library; a picture taken during private time, or of a
// AIDEV-NOTE: window in the background, is left out here, so a timeline never shows more than the Day log says.
public struct DayPictures {
    /// Oldest first.
    public let shots: [Shot]
    let times: [Int64]
    let quiet: [TimelineMath.Quiet]
    let film: TimelineMath.Film
    /// For each picture: its app's name where that changes from the picture before, else empty.
    let labels: [String]

    static let picture = CGSize(width: 150, height: 94), gap: CGFloat = 110, spacing: CGFloat = 10

    /// `shots` in any order; `spans` oldest first.
    public init(shots: [Shot], spans: [ActivitySpan]) {
        let hidden = spans.filter(\.privateTime)
        var kept: [Shot] = [], j = 0
        for s in shots.sorted(by: { ($0.moment.takenAt, $0.id) < ($1.moment.takenAt, $1.id) }) where s.moment.windowKey.isEmpty || s.moment.windowFront {
            let t = s.moment.takenAt
            while j < hidden.count, hidden[j].end <= t { j += 1 }
            if j < hidden.count, hidden[j].start <= t { continue }
            kept.append(s)
        }
        let times = kept.map(\.moment.takenAt)
        let quiet = TimelineMath.quiet(spans: spans, atLeast: 10 * 60_000)
        var labels: [String] = []
        for (i, s) in kept.enumerated() {
            let apart = i > 0 && quiet.contains { $0.from >= times[i - 1] && $0.from <= times[i] }
            labels.append(i == 0 || apart || kept[i - 1].moment.appName != s.moment.appName ? s.moment.appName : "")
        }
        (self.shots, self.times, self.quiet, self.labels) = (kept, times, quiet, labels)
        film = TimelineMath.Film(times: times, quiet: quiet, picture: Self.picture.width, gap: Self.gap, spacing: Self.spacing)
    }
}

/// Where the pointer is and how far the day is scrolled. A class, so only the small views that read it are drawn again.
@Observable final class TimePointer {
    var hover: Int64?
    var offset: CGFloat = 0
    var viewport: CGFloat = 0
}

/// Decoded pictures for the timeline, kept only as long as they're useful.
@MainActor final class ThumbStore {
    static let shared = ThumbStore()
    private let cache = NSCache<NSString, NSImage>()
    private init() { cache.totalCostLimit = 200 << 20 }

    func cached(_ path: String, _ edge: Int) -> NSImage? { cache.object(forKey: "\(edge)|\(path)" as NSString) }
    func load(_ path: String, _ edge: Int) async -> NSImage? {
        if let i = cached(path, edge) { return i }
        let cg = await Task.detached(priority: .userInitiated) { Pixels.load(path, maxEdge: edge) }.value
        guard let cg, !Task.isCancelled else { return nil }
        let i = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(i, forKey: "\(edge)|\(path)" as NSString, cost: cg.width * cg.height * 4)
        return i
    }
}

struct Thumb: View {
    let path: String
    let edge: Int
    /// Draw nothing until the picture is read, for one laid over a smaller copy of itself.
    var blank = false
    @State private var image: NSImage?
    @State private var shown = ""

    var body: some View {
        ZStack {
            if let i = shown == path ? image : ThumbStore.shared.cached(path, edge) {
                Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else if !blank {
                RoundedRectangle(cornerRadius: 3).fill(.quaternary)
            }
        }
        .task(id: path) {
            let i = await ThumbStore.shared.load(path, edge)
            if !Task.isCancelled { (image, shown) = (i, path) }
        }
    }
}

/// How a ribbon's stretches are painted, wherever one is drawn.
enum RibbonPaint {
    /// Private time: hatched. Something was there, and it isn't said what.
    static func hidden(_ c: inout GraphicsContext, _ r: CGRect, dim: Bool) {
        c.fill(Path(r), with: .color(Color(nsColor: .secondaryLabelColor).opacity(dim ? 0.08 : 0.22)))
        var lines = Path()
        var at = r.minX - r.height
        while at < r.maxX {
            lines.move(to: CGPoint(x: at, y: r.maxY))
            lines.addLine(to: CGPoint(x: at + r.height, y: r.minY))
            at += 6
        }
        c.drawLayer { l in
            l.clip(to: Path(r))
            l.stroke(lines, with: .color(Color(nsColor: .secondaryLabelColor).opacity(dim ? 0.15 : 0.45)), lineWidth: 1)
        }
    }

    /// The band between `top` and `bottom`, clipped to `shape`, with a line above each stretch spent in a call.
    /// `spans` must all touch the canvas. Leaves the context clipped to `shape`.
    static func band(_ c: inout GraphicsContext, spans: [ActivitySpan], x: (Int64) -> CGFloat, width: CGFloat, top: CGFloat, bottom: CGFloat,
                     ranks: [String: Int], lit: String?, shape: Path) {
        c.fill(shape, with: .color(Color(nsColor: .quaternaryLabelColor).opacity(0.35)))
        for s in spans where s.call {
            let a = max(x(s.start), 0), b = min(max(x(s.end), a + 1), width)
            c.fill(Path(roundedRect: CGRect(x: a, y: 0, width: b - a, height: 2.5), cornerRadius: 1.25), with: .color(Color(nsColor: .labelColor).opacity(0.75)))
        }
        c.clip(to: shape)
        for s in spans {
            let a = max(x(s.start), 0), b = min(max(x(s.end), a + 1), width)
            let r = CGRect(x: a, y: top, width: b - a, height: bottom - top)
            let key = DayWords.rowKey(s)
            let dim = lit != nil && lit != key
            if s.privateTime { hidden(&c, r, dim: dim) } else { c.fill(Path(r), with: .color(DayPalette.color(ranks[key]).opacity(dim ? 0.18 : 1))) }
        }
    }
}

private let hourMs: Int64 = 3_600_000
private func hours(_ window: Range<Int64>) -> [Int64] { Array(stride(from: window.lowerBound, to: window.upperBound, by: Int64.Stride(hourMs))) }

/// A ribbon drawn to scale, an hour to a canvas, so a long day never needs one enormous drawing.
struct TimeBand: View {
    let spans: [ActivitySpan]
    let window: Range<Int64>
    let ranks: [String: Int]
    let lit: String?
    let pointsPerHour: Double
    /// Moments to tick under the band: the pictures.
    var marks: [Int64] = []

    /// Room above the band for the line that marks a call, the band, and room under it for ticks.
    static let top: CGFloat = 5, band: CGFloat = 30, foot: CGFloat = 8

    var body: some View {
        HStack(spacing: 0) {
            ForEach(hours(window), id: \.self) { from in
                let to = min(from + hourMs, window.upperBound)
                let mine = spans.filter { $0.end > from && $0.start < to }
                let ticks = marks.isEmpty ? [] : Array(marks[TimelineMath.firstAtOrAfter(from, in: marks)..<TimelineMath.firstAtOrAfter(to, in: marks)])
                Canvas { c, size in
                    let x = { (t: Int64) in CGFloat(Double(t - from) / Double(hourMs) * pointsPerHour) }
                    for t in ticks {
                        c.fill(Path(CGRect(x: x(t), y: Self.top + Self.band + 2, width: 1, height: Self.foot - 2)), with: .color(Color(nsColor: .secondaryLabelColor)))
                    }
                    let first: CGFloat = from == window.lowerBound ? 7 : 0, last: CGFloat = to == window.upperBound ? 7 : 0
                    let shape = UnevenRoundedRectangle(topLeadingRadius: first, bottomLeadingRadius: first, bottomTrailingRadius: last, topTrailingRadius: last)
                        .path(in: CGRect(x: 0, y: Self.top, width: size.width, height: Self.band))
                    RibbonPaint.band(&c, spans: mine, x: x, width: size.width, top: Self.top, bottom: Self.top + Self.band, ranks: ranks, lit: lit, shape: shape)
                }
                .frame(width: CGFloat(Double(to - from) / Double(hourMs) * pointsPerHour), height: Self.top + Self.band + (marks.isEmpty ? 0 : Self.foot))
            }
        }
    }
}

/// The hours written under a scrolling band, as often as they fit.
struct HourLabels: View {
    let window: Range<Int64>
    let pointsPerHour: Double

    var body: some View {
        let step = TimelineMath.hourStep(pointsPerHour: pointsPerHour)
        HStack(spacing: 0) {
            ForEach(Array(hours(window).enumerated()), id: \.element) { i, from in
                ZStack(alignment: .leading) {
                    if i % step == 0 {
                        Text(Date(timeIntervalSince1970: Double(from) / 1000).formatted(.dateTime.hour())).font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
                .frame(width: CGFloat(Double(min(from + hourMs, window.upperBound) - from) / Double(hourMs) * pointsPerHour), height: 16, alignment: .leading)
            }
        }
    }
}

/// "Away 45m" and "Private" written across the stretches where a band shows nothing.
struct QuietLabels: View {
    let quiet: [TimelineMath.Quiet]
    let x: (Int64) -> CGFloat
    let height: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(quiet, id: \.self) { q in
                let w = x(q.to) - x(q.from)
                if w >= 70 {
                    Text(q.hidden ? "Private" : "Away \(DayWords.length(q.to - q.from))").font(.caption).foregroundStyle(q.hidden ? .primary : .secondary).lineLimit(1)
                        .frame(width: w, height: height).offset(x: x(q.from))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// A day drawn to scale that scrolls sideways: pinch to zoom, opens at `start`, goes where `go` says.
struct TimeScroll<Content: View>: View {
    let window: Range<Int64>
    @Binding var pointsPerHour: Double
    let pointer: TimePointer
    /// Either end of the day can be brought to the middle (the playhead); otherwise the day stops at the edges.
    var centred = false
    /// The moment to open at: most of the way across, or in the middle. Nil: the beginning.
    let start: Int64?
    /// Set to a moment to scroll there; cleared once on its way.
    @Binding var go: Int64?
    @ViewBuilder let content: () -> Content

    @State private var position = ScrollPosition(edge: .leading)
    @State private var placed = false
    @State private var pinch: Double?

    private func x(_ t: Int64) -> CGFloat { CGFloat(Double(t - window.lowerBound) / Double(hourMs) * pointsPerHour) }
    private func show(_ t: Int64) { position.scrollTo(x: max(centred ? x(t) : x(t) - pointer.viewport * 0.8, 0)) }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 0) {
                if centred { Color.clear.frame(width: pointer.viewport / 2, height: 1) }
                content()
                if centred { Color.clear.frame(width: pointer.viewport / 2, height: 1) }
            }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, v in pointer.offset = max(v, 0) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            pointer.viewport = w
            guard !placed, w > 0 else { return }
            placed = true
            // After this pass: the margins of a centred day are only now being laid out.
            if let s = start { DispatchQueue.main.async { show(s) } }
        }
        .onChange(of: pointsPerHour) { old, new in
            position.scrollTo(x: TimelineMath.offset(afterZoomFrom: old, to: new, offset: pointer.offset, anchor: centred ? 0 : pointer.viewport / 2))
        }
        .onChange(of: go) { _, t in
            guard let t else { return }
            withAnimation(.smooth(duration: 0.2)) { show(t) }
            go = nil
        }
        .gesture(MagnifyGesture().onChanged { v in
            let base = pinch ?? pointsPerHour
            pinch = base
            pointsPerHour = TimelineMath.zoom(base, by: v.magnification)
        }.onEnded { _ in pinch = nil })
        .onAppear { (pointer.offset, pointer.hover) = (0, nil) }
    }
}

/// Makes a band drawn to scale answer the pointer: a line under it, a click on a moment, a drag across a stretch.
struct TimeSurface: ViewModifier {
    let window: Range<Int64>
    let pointsPerHour: Double
    let pointer: TimePointer
    var selection: Range<Int64>?
    let click: (Int64) -> Void
    var select: ((Range<Int64>) -> Void)?

    @State private var drag: (from: CGFloat, to: CGFloat)?

    private func t(_ x: CGFloat) -> Int64 { TimelineMath.moment(offset: x, pointsPerHour: pointsPerHour, window: window) }
    private func x(_ t: Int64) -> CGFloat { CGFloat(Double(t - window.lowerBound) / Double(hourMs) * pointsPerHour) }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                GeometryReader { g in
                    if let s = selection ?? drag.map({ t(min($0.from, $0.to))..<t(max($0.from, $0.to)) }) {
                        Rectangle().fill(Color.accentColor.opacity(0.25)).overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5))
                            .frame(width: max(x(s.upperBound) - x(s.lowerBound), 1), height: g.size.height).offset(x: x(s.lowerBound))
                    }
                    HoverLine(pointer: pointer, x: x, height: g.size.height).opacity(drag == nil ? 1 : 0)
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { p in
                switch p {
                case .active(let at): pointer.hover = t(at.x)
                case .ended: pointer.hover = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if select != nil, abs(v.translation.width) > 4 { drag = (v.startLocation.x, v.location.x) }
            }.onEnded { v in
                defer { drag = nil }
                guard let d = drag else { return click(t(v.location.x)) }
                let a = t(min(d.from, d.to)), b = t(max(d.from, d.to))
                if b - a >= 60_000 { select?(a..<b) }
            })
    }
}

private struct HoverLine: View {
    let pointer: TimePointer
    let x: (Int64) -> CGFloat
    let height: CGFloat
    var body: some View {
        if let h = pointer.hover { Rectangle().fill(Color.primary.opacity(0.7)).frame(width: 1, height: height).offset(x: x(h)) }
    }
}

/// The card over the moment under the pointer, held inside the part of the day on screen.
private struct TimeCard: View {
    let pointer: TimePointer
    let spans: [ActivitySpan]
    let pictures: DayPictures
    let x: (Int64) -> CGFloat

    var body: some View {
        if let h = pointer.hover {
            let span = DayWords.span(at: h, in: spans)
            let shot = span?.privateTime == true ? nil : TimelineMath.nearest(h, in: pictures.times, within: 300_000).map { pictures.shots[$0] }
            NearCard(time: h, span: span, shot: shot)
                .fixedSize()
                .alignmentGuide(.leading) { d in -min(max(x(h) - pointer.offset - d.width / 2, 0), max(pointer.viewport - d.width, 0)) }
                .alignmentGuide(.top) { d in d.height + 6 }
                .allowsHitTesting(false)
        }
    }
}

private struct NearCard: View {
    let time: Int64
    let span: ActivitySpan?
    let shot: Shot?
    @State private var image: (id: Int64, image: NSImage)?

    var body: some View {
        HoverCard(time: time, span: span, image: shot.flatMap { s in image?.id == s.id ? image?.image : ThumbStore.shared.cached(s.thumbPath, 480) })
            .task(id: shot?.id) {
                guard let s = shot, let i = await ThumbStore.shared.load(s.thumbPath, 480), !Task.isCancelled else { return }
                image = (s.id, i)
            }
    }
}

private struct Hatch: View {
    var body: some View { Canvas { c, size in RibbonPaint.hidden(&c, CGRect(origin: .zero, size: size), dim: false) } }
}

// MARK: Ribbon

/// The day's ribbon given room: an hour is a hand's width, pictures are pinned above the minute they were taken.
struct LongRibbon: View {
    let day: Day
    let pictures: DayPictures
    let window: Range<Int64>
    let ranks: [String: Int]
    let lit: String?
    @Binding var pointsPerHour: Double
    let pointer: TimePointer
    @Binding var go: Int64?
    let start: Int64?
    let selection: Range<Int64>?
    let open: (Shot) -> Void
    let select: (Range<Int64>) -> Void

    static let pin = CGSize(width: 128, height: 80)

    private func x(_ t: Int64) -> CGFloat { CGFloat(Double(t - window.lowerBound) / Double(hourMs) * pointsPerHour) }

    var body: some View {
        TimeScroll(window: window, pointsPerHour: $pointsPerHour, pointer: pointer, start: start, go: $go) {
            VStack(alignment: .leading, spacing: 0) {
                PinRow(pictures: pictures, window: window, width: x(window.upperBound), pointer: pointer, x: x, open: open)
                ZStack(alignment: .topLeading) {
                    TimeBand(spans: day.spans, window: window, ranks: ranks, lit: lit, pointsPerHour: pointsPerHour)
                    QuietLabels(quiet: pictures.quiet, x: x, height: TimeBand.band).offset(y: TimeBand.top)
                }
                .modifier(TimeSurface(window: window, pointsPerHour: pointsPerHour, pointer: pointer, selection: selection, click: { t in
                    if let i = TimelineMath.nearest(t, in: pictures.times, within: 300_000) { open(pictures.shots[i]) }
                }, select: select))
                HourLabels(window: window, pointsPerHour: pointsPerHour).padding(.top, 5)
            }
        }
        .overlay(alignment: .topLeading) {
            TimeCard(pointer: pointer, spans: day.spans, pictures: pictures, x: x).offset(y: Self.pin.height + 14)
        }
    }
}

/// The pictures above a long ribbon: as many as fit side by side, and only those near what is on screen.
private struct PinRow: View {
    let pictures: DayPictures
    let window: Range<Int64>
    let width: CGFloat
    let pointer: TimePointer
    let x: (Int64) -> CGFloat
    let open: (Shot) -> Void

    var body: some View {
        let size = LongRibbon.pin
        let near = (pointer.offset - size.width - 300)...(pointer.offset + pointer.viewport + 300)
        let shown = TimelineMath.pins(times: pictures.times, window: window, width: width, every: size.width + 12).filter { near.contains(x(pictures.times[$0])) }
        ZStack(alignment: .topLeading) {
            ForEach(shown, id: \.self) { i in
                let s = pictures.shots[i]
                Button { open(s) } label: {
                    Thumb(path: s.thumbPath, edge: 480).clipShape(RoundedRectangle(cornerRadius: 4)).frame(width: size.width, height: size.height, alignment: .bottomLeading)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottomLeading) { Rectangle().fill(.tertiary).frame(width: 1, height: 14).offset(y: 14) }
                .offset(x: x(pictures.times[i]))
                .help("\(DayScreen.clock(pictures.times[i])) · \(s.moment.appName)")
            }
        }
        .frame(width: width, height: size.height + 14, alignment: .topLeading)
    }
}

// MARK: Film

/// Every picture of the day in a row, the same size, with the ribbon above as a map of where you are.
struct FilmLook: View {
    let day: Day
    let pictures: DayPictures
    let window: Range<Int64>
    let ranks: [String: Int]
    let lit: String?
    /// Open at the latest picture: for a day still going on.
    let fromEnd: Bool
    let open: (Shot) -> Void

    @State private var position = ScrollPosition(edge: .leading)
    @State private var pointer = TimePointer()
    @State private var placed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FilmMap(spans: day.spans, window: window, ranks: ranks, lit: lit, film: pictures.film, pointer: pointer) { t in
                withAnimation(.smooth(duration: 0.2)) { position.scrollTo(x: pictures.film.offset(of: t)) }
            }
            .frame(height: 24)
            if pictures.shots.isEmpty {
                Text("No pictures were saved in these hours.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: DayPictures.picture.height, alignment: .center)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: DayPictures.spacing) {
                        ForEach(Array(pictures.film.items.enumerated()), id: \.offset) { _, item in cell(item) }
                    }
                    .padding(.bottom, 10)
                }
                .frame(height: DayPictures.picture.height + 52)
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, v in pointer.offset = max(v, 0) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                    pointer.viewport = w
                    guard !placed, w > 0 else { return }
                    placed = true
                    if fromEnd { DispatchQueue.main.async { position.scrollTo(edge: .trailing) } }
                }
            }
        }
    }

    @ViewBuilder private func cell(_ item: TimelineMath.Film.Item) -> some View {
        let size = DayPictures.picture
        switch item {
        case .picture(let i):
            let s = pictures.shots[i]
            Button { open(s) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(pictures.labels[i]).font(.caption).fontWeight(.semibold).lineLimit(1).frame(height: 14)
                    Thumb(path: s.thumbPath, edge: 480).clipShape(RoundedRectangle(cornerRadius: 4)).frame(width: size.width, height: size.height)
                    Text(DayScreen.clock(pictures.times[i])).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                .frame(width: size.width, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(s.moment.windowTitle.isEmpty ? s.moment.appName : s.moment.windowTitle)
        case .quiet(let q):
            VStack(spacing: 2) {
                Text(q.hidden ? "Private" : "Away").fontWeight(.medium)
                Text(DayWords.length(q.to - q.from)).monospacedDigit()
                if q.hidden { Text("nothing kept") }
            }
            .font(.caption).foregroundStyle(.secondary)
            .frame(width: DayPictures.gap, height: size.height)
            .background { if q.hidden { Hatch().opacity(0.6).clipShape(RoundedRectangle(cornerRadius: 6)) } }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.tertiary))
            .padding(.top, 18)
        }
    }
}

/// The whole day as a small ribbon, with a box round the part the filmstrip is showing. Click or drag to go there.
private struct FilmMap: View {
    let spans: [ActivitySpan]
    let window: Range<Int64>
    let ranks: [String: Int]
    let lit: String?
    let film: TimelineMath.Film
    let pointer: TimePointer
    let jump: (Int64) -> Void

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, inset: CGFloat = 4
            let x = { (t: Int64) in CGFloat(Double(t - window.lowerBound) / Double(max(window.upperBound - window.lowerBound, 1))) * w }
            ZStack(alignment: .topLeading) {
                Canvas { c, size in
                    let shape = Path(roundedRect: CGRect(x: 0, y: inset, width: size.width, height: size.height - 2 * inset), cornerRadius: 5)
                    RibbonPaint.band(&c, spans: spans, x: x, width: size.width, top: inset, bottom: size.height - inset, ranks: ranks, lit: lit, shape: shape)
                }
                FilmBox(film: film, pointer: pointer, x: x, height: g.size.height)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in jump(DayWords.moment(x: v.location.x, width: w, window: window)) })
        }
        .help("Click or drag to move through the day")
    }
}

private struct FilmBox: View {
    let film: TimelineMath.Film
    let pointer: TimePointer
    let x: (Int64) -> CGFloat
    let height: CGFloat
    var body: some View {
        if let r = film.showing(offset: pointer.offset, width: pointer.viewport) {
            RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2)
                .frame(width: max(x(r.upperBound) - x(r.lowerBound), 8), height: height).offset(x: x(r.lowerBound)).allowsHitTesting(false)
        }
    }
}

// MARK: Lanes

/// A row for each app or site, time running left to right: going back and forth shows as a zigzag.
struct LanesLook: View {
    let day: Day
    let pictures: DayPictures
    let window: Range<Int64>
    let ranks: [String: Int]
    let lit: String?
    @Binding var pointsPerHour: Double
    let pointer: TimePointer
    @Binding var go: Int64?
    let start: Int64?
    let open: (Shot) -> Void

    static let row: CGFloat = 28

    private func x(_ t: Int64) -> CGFloat { CGFloat(Double(t - window.lowerBound) / Double(hourMs) * pointsPerHour) }

    var body: some View {
        let lanes = TimelineMath.lanes(rows: day.rows, privateMs: day.privateMs, most: 12)
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lanes) { l in
                    HStack(spacing: 8) {
                        LaneIcon(lane: l, color: DayPalette.color(ranks[l.key])).frame(width: 16, height: 16)
                        Text(l.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(DayWords.length(l.ms)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .frame(height: Self.row)
                }
            }
            .frame(width: 230).padding(.trailing, 14)
            TimeScroll(window: window, pointsPerHour: $pointsPerHour, pointer: pointer, start: start, go: $go) {
                VStack(alignment: .leading, spacing: 0) {
                    LaneTiles(spans: day.spans, quiet: pictures.quiet, lanes: lanes, window: window, ranks: ranks, lit: lit, pointsPerHour: pointsPerHour)
                        .modifier(TimeSurface(window: window, pointsPerHour: pointsPerHour, pointer: pointer, click: { t in
                            if let i = TimelineMath.nearest(t, in: pictures.times, within: 300_000) { open(pictures.shots[i]) }
                        }))
                    HourLabels(window: window, pointsPerHour: pointsPerHour).padding(.top, 5)
                }
            }
            .overlay(alignment: .topLeading) { TimeCard(pointer: pointer, spans: day.spans, pictures: pictures, x: x) }
        }
    }
}

private struct LaneIcon: View {
    let lane: TimelineMath.Lane
    let color: Color
    var body: some View {
        if lane.key.isEmpty {
            Image(systemName: "eye.slash").resizable().scaledToFit().foregroundStyle(.secondary)
        } else if lane.site {
            Image(systemName: "globe").resizable().scaledToFit().foregroundStyle(color)
        } else if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: lane.bundleId) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable()
        } else {
            Image(systemName: lane.key == "rest" ? "ellipsis.circle" : "app.dashed").resizable().scaledToFit().foregroundStyle(.secondary)
        }
    }
}

private struct LaneTiles: View {
    let spans: [ActivitySpan]
    let quiet: [TimelineMath.Quiet]
    let lanes: [TimelineMath.Lane]
    let window: Range<Int64>
    let ranks: [String: Int]
    let lit: String?
    let pointsPerHour: Double

    var body: some View {
        let row = LanesLook.row
        HStack(spacing: 0) {
            ForEach(hours(window), id: \.self) { from in
                let to = min(from + hourMs, window.upperBound)
                let mine = spans.filter { $0.end > from && $0.start < to }
                let away = quiet.filter { !$0.hidden && $0.to > from && $0.from < to }
                Canvas { c, size in
                    let x = { (t: Int64) in CGFloat(Double(t - from) / Double(hourMs) * pointsPerHour) }
                    for q in away {
                        let a = max(x(q.from), 0), b = min(x(q.to), size.width)
                        c.fill(Path(CGRect(x: a, y: 0, width: b - a, height: size.height)), with: .color(Color(nsColor: .quaternaryLabelColor).opacity(0.3)))
                    }
                    for i in lanes.indices {
                        c.fill(Path(CGRect(x: 0, y: CGFloat(i + 1) * row - 0.5, width: size.width, height: 0.5)), with: .color(Color(nsColor: .separatorColor)))
                    }
                    for s in mine {
                        guard let i = TimelineMath.lane(of: s, in: lanes) else { continue }
                        // Not cut at the hour: the canvas clips it, so only a stretch's own ends are rounded.
                        let a = x(s.start), b = max(x(s.end), a + 1)
                        let r = CGRect(x: a, y: CGFloat(i) * row + 8, width: b - a, height: row - 16)
                        let key = DayWords.rowKey(s)
                        let dim = lit != nil && lit != key
                        if s.privateTime {
                            RibbonPaint.hidden(&c, r, dim: dim)
                        } else {
                            c.fill(Path(roundedRect: r, cornerRadius: min(3, r.width / 2)), with: .color(DayPalette.color(ranks[key]).opacity(dim ? 0.18 : 1)))
                        }
                        if s.call { c.fill(Path(CGRect(x: a, y: r.minY - 4, width: b - a, height: 2)), with: .color(Color(nsColor: .labelColor).opacity(0.75))) }
                    }
                }
                .frame(width: CGFloat(Double(to - from) / Double(hourMs) * pointsPerHour), height: CGFloat(lanes.count) * row)
            }
        }
    }
}

// MARK: Playhead

/// One large picture, and under it the day sliding past a fixed line: whatever is under the line is what you see.
struct PlayheadLook: View {
    let day: Day
    let pictures: DayPictures
    let window: Range<Int64>
    let ranks: [String: Int]
    let lit: String?
    @Binding var pointsPerHour: Double
    let pointer: TimePointer
    @Binding var go: Int64?
    let start: Int64?
    let open: (Shot) -> Void

    var body: some View {
        VStack(spacing: 12) {
            PlayheadStage(day: day, pictures: pictures, window: window, pointsPerHour: pointsPerHour, pointer: pointer, open: open)
            TimeScroll(window: window, pointsPerHour: $pointsPerHour, pointer: pointer, centred: true, start: start, go: $go) {
                VStack(alignment: .leading, spacing: 0) {
                    TimeBand(spans: day.spans, window: window, ranks: ranks, lit: lit, pointsPerHour: pointsPerHour, marks: pictures.times)
                        .modifier(TimeSurface(window: window, pointsPerHour: pointsPerHour, pointer: pointer, click: { go = $0 }))
                    HourLabels(window: window, pointsPerHour: pointsPerHour).padding(.top, 2)
                }
            }
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(width: 2, height: TimeBand.top + TimeBand.band + TimeBand.foot + 4).offset(y: -2).allowsHitTesting(false)
            }
            .help("Scroll the day past the line. Click a moment to go there; the arrow keys step one picture.")
        }
    }
}

/// The picture nearest the moment under the line, and what was in front then.
private struct PlayheadStage: View {
    let day: Day
    let pictures: DayPictures
    let window: Range<Int64>
    let pointsPerHour: Double
    let pointer: TimePointer
    let open: (Shot) -> Void

    var body: some View {
        let t = TimelineMath.moment(offset: pointer.offset, pointsPerHour: pointsPerHour, window: window)
        let span = DayWords.span(at: t, in: day.spans)
        let hidden = span?.privateTime == true
        let shot = hidden ? nil : TimelineMath.nearest(t, in: pictures.times, within: 300_000).map { pictures.shots[$0] }
        VStack(spacing: 10) {
            ZStack {
                if let s = shot {
                    Button { open(s) } label: {
                        ZStack {
                            Thumb(path: s.thumbPath, edge: 480)
                            Thumb(path: s.path, edge: 2200, blank: true)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain).help("Open this picture in the library")
                } else {
                    VStack(spacing: 4) {
                        Text(hidden ? "Private time" : span == nil ? "Nobody was here" : "No picture near this moment").font(.title3).fontWeight(.medium)
                        if hidden { Text("Nothing was kept.") }
                    }
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { if hidden { Hatch().opacity(0.5) } else { Color(nsColor: .quaternaryLabelColor).opacity(0.25) } }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(DayScreen.clock(t)).font(.title2).fontWeight(.semibold).monospacedDigit()
                if let s = span {
                    Text(s.privateTime ? "Private" : s.url.isEmpty ? s.app : s.url).fontWeight(.medium)
                    if s.call { Text("in a call").foregroundStyle(.secondary) }
                    if !s.title.isEmpty { Text(s.title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                } else {
                    Text("Away").fontWeight(.medium)
                }
                Spacer(minLength: 12)
                if let s = shot { Text("Picture from \(DayScreen.clock(s.moment.takenAt))").foregroundStyle(.secondary) }
            }
        }
    }
}
