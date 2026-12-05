import AfterimageEngine
import AppKit
import SwiftUI

/// Where a day went: one sentence, one ribbon, a few rows. Sites stand beside apps.
// AIDEV-NOTE: reads only what the activity log kept (`Engine::day`); nothing here looks at the screen.
// AIDEV-NOTE: `showing`/`week` let afterimage-checks draw it without an engine call (see `day` in main.swift).
// AIDEV-NOTE: the scrolling looks (Ribbon, Film, Lanes, Playhead) live in Timeline.swift; their arithmetic in TimelineMath.swift.
public struct DayScreen: View {
    public enum Mode: String, CaseIterable { case day = "Day", week = "Week" }

    let engine: Engine
    /// Open this picture in the library.
    let open: (Shot) -> Void
    let tracking: Bool

    @State private var date: Date
    @State private var mode: Mode
    @State private var day: Day?
    @State private var week: [Day]
    @State private var chosen: Day?
    @State private var selection: Range<Int64>?
    @State private var lit: String?
    @State private var expanded: Set<String> = []
    @State private var all = false
    @State private var look: DayLook
    /// The day's pictures, for the looks that show them. Nil in Summary and Week, which don't.
    @State private var pictures: DayPictures?
    /// Points an hour is drawn across in the looks drawn to scale.
    @State private var scale: Double
    @State private var pointer = TimePointer()
    @State private var go: Int64?

    public init(engine: Engine, tracking: Bool = true, date: Date = Date(), mode: Mode = .day, look: DayLook? = nil, showing: Day? = nil, week: [Day] = [],
                pictures: DayPictures? = nil, open: @escaping (Shot) -> Void) {
        let d = UserDefaults.standard
        _look = State(initialValue: look ?? DayLook(rawValue: d.string(forKey: "dayLook") ?? "") ?? .summary)
        _scale = State(initialValue: d.double(forKey: "dayScale") > 0 ? TimelineMath.zoom(d.double(forKey: "dayScale"), by: 1) : 300)
        _pictures = State(initialValue: pictures)
        self.engine = engine
        self.open = open
        self.tracking = tracking
        _date = State(initialValue: date)
        _mode = State(initialValue: mode)
        _day = State(initialValue: showing)
        _week = State(initialValue: week)
    }

    private var calendar: Calendar { Calendar.current }
    private func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }
    private var bounds: Range<Int64> {
        if mode == .week, let w = calendar.dateInterval(of: .weekOfYear, for: date) { return ms(w.start)..<ms(w.end) }
        let start = calendar.startOfDay(for: date)
        return ms(start)..<ms(calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400))
    }
    /// What the sentence and the rows describe: the stretch dragged over, or the whole day or week.
    private var shown: Day? { selection == nil ? day : chosen ?? day }
    /// A look that scrolls is drawn: asked for, in Day, and there is something to draw.
    private var scrolling: Bool { mode == .day && look != .summary && day?.spans.isEmpty == false }
    private var ranks: [String: Int] {
        Dictionary(uniqueKeysWithValues: (day?.rows ?? []).prefix(DayPalette.colors.count).enumerated().map { ($1.key, $0) })
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let d = shown {
                Text(DayWords.headline(d)).font(.title2).fontWeight(.medium).padding(.top, 14).textSelection(.enabled)
                HStack(spacing: 10) {
                    Text(DayWords.footnote(d, time: mode == .week && selection == nil ? nil : Self.clock)).foregroundStyle(.secondary)
                    if let s = selection {
                        Button { (selection, chosen) = (nil, nil) } label: {
                            Label("\(Self.clock(s.lowerBound)) to \(Self.clock(s.upperBound))", systemImage: "xmark.circle.fill").labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.bordered).controlSize(.small).help("Show the whole day again")
                    }
                }
                .padding(.top, 4).frame(minHeight: 22)
            }
            if let d = day {
                Group {
                    if scrolling {
                        if let p = pictures { timeline(d, p) } else { Color.clear.frame(height: 96) }
                    } else if mode == .day {
                        let window = DayWords.window(d.spans, day: bounds)
                        Ribbon(spans: d.spans, window: window, ranks: ranks, lit: lit, selection: selection, engine: engine, labels: true) { t in
                            Task { if let s = try? await Task.detached(operation: { [engine] in try engine.shotNear(at: t) }).value { open(s) } }
                        } select: { choose($0) }
                        .frame(height: 96)
                    } else {
                        weekRibbons
                    }
                }
                .padding(.top, 22)
                if d.spans.isEmpty {
                    ContentUnavailableView(tracking ? "Nothing Recorded" : "The Log Is Off",
                                           systemImage: tracking ? "moon.zzz" : "pause.circle",
                                           description: Text(tracking ? "Afterimage wasn’t watching, or nobody was here." : "Turn on “Keep a log of the window in front” in Settings."))
                        .frame(maxHeight: .infinity)
                } else if !scrolling || look == .ribbon || look == .film {
                    rows(shown ?? d)
                } else if look == .lanes {
                    Spacer(minLength: 0)
                }
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 28).padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .focusable().focusEffectDisabled()
        .onKeyPress(.leftArrow) { arrow(-1); return .handled }
        .onKeyPress(.rightArrow) { arrow(1); return .handled }
        .onKeyPress(.escape) { (selection, chosen) = (nil, nil); return .handled }
        .onChange(of: look) { _, l in UserDefaults.standard.set(l.rawValue, forKey: "dayLook") }
        .onChange(of: scale) { _, v in UserDefaults.standard.set(v, forKey: "dayScale") }
        .task(id: "\(bounds.lowerBound)-\(mode.rawValue)-\(look == .summary)") {
            (selection, chosen, pictures) = (nil, nil, nil)
            while !Task.isCancelled {
                await load()
                // A day still going on is looked at again; a past one doesn't change.
                guard bounds.contains(ms(Date())) else { return }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(.largeTitle).fontWeight(.bold)
            Spacer()
            if mode == .day {
                if look.zooms {
                    ControlGroup {
                        Button("Zoom Out", systemImage: "minus.magnifyingglass") { scale = TimelineMath.zoom(scale, by: 1 / 1.5) }.disabled(scale <= TimelineMath.widest)
                        Button("Zoom In", systemImage: "plus.magnifyingglass") { scale = TimelineMath.zoom(scale, by: 1.5) }.disabled(scale >= TimelineMath.closest)
                    }
                    .fixedSize().help("Show more or less of the day at once. Pinching does the same.")
                }
                Picker("Look", selection: $look) { ForEach(DayLook.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .help("Summary fits the day to the window. The others scroll left to right.")
            }
            Picker("Show", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
            ControlGroup {
                Button("Earlier", systemImage: "chevron.left") { step(-1) }.help(mode == .day ? "The day before" : "The week before")
                Button("Today") { date = Date() }.disabled(bounds.contains(ms(Date())))
                Button("Later", systemImage: "chevron.right") { step(1) }.disabled(bounds.upperBound > ms(Date())).help(mode == .day ? "The day after" : "The week after")
            }
            .fixedSize()
        }
    }

    private var title: String {
        let start = Date(timeIntervalSince1970: Double(bounds.lowerBound) / 1000)
        guard mode == .week else {
            if calendar.isDateInToday(start) { return "Today" }
            if calendar.isDateInYesterday(start) { return "Yesterday" }
            return start.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
        let end = Date(timeIntervalSince1970: Double(bounds.upperBound - 1) / 1000)
        return bounds.contains(ms(Date())) ? "This Week" : "\(start.formatted(.dateTime.month(.abbreviated).day())) to \(end.formatted(.dateTime.month(.abbreviated).day()))"
    }

    /// Seven days under one another on the same hours, so the shape of the week shows.
    private var weekRibbons: some View {
        let dayMs: Int64 = 86_400_000
        let offsets = week.flatMap { d in d.spans.flatMap { [$0.start - d.from, $0.end - d.from] } }
        let hour: Int64 = 3_600_000
        let from = max(0, (offsets.min() ?? 9 * hour) / hour * hour), to = min(dayMs, ((offsets.max() ?? 17 * hour) + hour - 1) / hour * hour)
        return VStack(spacing: 6) {
            ForEach(Array(week.enumerated()), id: \.offset) { i, d in
                let start = Date(timeIntervalSince1970: Double(d.from) / 1000)
                HStack(alignment: .top, spacing: 12) {
                    Text(start.formatted(.dateTime.weekday(.abbreviated).day())).foregroundStyle(calendar.isDateInToday(start) ? .primary : .secondary)
                        .fontWeight(calendar.isDateInToday(start) ? .semibold : .regular).frame(width: 64, height: 31, alignment: .leading)
                    Ribbon(spans: d.spans, window: (d.from + from)..<(d.from + max(to, from + hour)), ranks: ranks, lit: lit, selection: nil, engine: engine, labels: i == week.count - 1) { _ in
                        if start <= Date() { (date, mode) = (start, .day) }
                    } select: { _ in if start <= Date() { (date, mode) = (start, .day) } }
                    .frame(height: i == week.count - 1 ? 59 : 31)
                    Text(d.activeMs >= 60_000 ? DayWords.length(d.activeMs) : "").monospacedDigit().foregroundStyle(.secondary).frame(width: 70, height: 31, alignment: .trailing)
                }
                .help("Show \(start.formatted(.dateTime.weekday(.wide)))")
            }
        }
    }

    private func rows(_ d: Day) -> some View {
        let most = all ? d.rows.count : 7
        let rest = d.rows.dropFirst(most)
        let top = max(d.rows.first?.ms ?? 1, 1)
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(d.rows.prefix(most), id: \.key) { r in
                    DayRowView(row: r, color: DayPalette.color(ranks[r.key]), share: Double(r.ms) / Double(top), open: expanded.contains(r.key)) {
                        if expanded.contains(r.key) { expanded.remove(r.key) } else { expanded.insert(r.key) }
                    }
                    .onHover { lit = $0 ? r.key : (lit == r.key ? nil : lit) }
                }
                if !rest.isEmpty {
                    Button { all = true } label: {
                        HStack {
                            Text("\(rest.count) more").foregroundStyle(.secondary)
                            Spacer()
                            Text(DayWords.length(rest.map(\.ms).reduce(0, +))).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 9).padding(.leading, 46).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Show everything")
                }
            }
            .padding(.vertical, 8)
        }
        .padding(.top, 14)
    }

    /// A stretch was dragged over: add it up.
    private func choose(_ r: Range<Int64>) {
        (selection, chosen) = (r, nil)
        Task {
            let d = try? await Task.detached { [engine] in try engine.day(from: r.lowerBound, to: r.upperBound) }.value
            // Only if this is still the stretch chosen.
            if selection == r { chosen = d }
        }
    }

    /// The day in the look chosen, scrolling left to right.
    @ViewBuilder private func timeline(_ d: Day, _ p: DayPictures) -> some View {
        let window = DayWords.window(d.spans, day: bounds)
        // A day still going on opens at now; one that is over, at its beginning.
        let now = bounds.contains(ms(Date())) ? min(ms(Date()), window.upperBound) : nil
        switch look {
        case .summary: EmptyView()
        case .ribbon:
            LongRibbon(day: d, pictures: p, window: window, ranks: ranks, lit: lit, pointsPerHour: $scale, pointer: pointer, go: $go, start: now, selection: selection, open: open) { choose($0) }
        case .film:
            FilmLook(day: d, pictures: p, window: window, ranks: ranks, lit: lit, fromEnd: now != nil, open: open)
        case .lanes:
            LanesLook(day: d, pictures: p, window: window, ranks: ranks, lit: lit, pointsPerHour: $scale, pointer: pointer, go: $go, start: now, open: open)
        case .playhead:
            PlayheadLook(day: d, pictures: p, window: window, ranks: ranks, lit: lit, pointsPerHour: $scale, pointer: pointer, go: $go, start: now ?? p.shots.first?.moment.takenAt, open: open)
        }
    }

    /// The arrow keys: one picture along under the playhead, otherwise a day or a week.
    private func arrow(_ by: Int) {
        guard scrolling, look == .playhead, let d = day, let p = pictures else { return step(by) }
        let times = p.shots.map(\.moment.takenAt)
        let under = TimelineMath.moment(offset: pointer.offset, pointsPerHour: scale, window: DayWords.window(d.spans, day: bounds))
        let from = TimelineMath.nearest(under, in: times, within: 300_000).map { times[$0] } ?? under
        if let i = TimelineMath.step(from: from, by: by, in: times) { go = times[i] }
    }

    private func step(_ by: Int) {
        // Forward only as far as a day or week that has begun: the same test the button is disabled by.
        guard by < 0 || bounds.upperBound <= ms(Date()), let d = calendar.date(byAdding: mode == .day ? .day : .weekOfYear, value: by, to: date) else { return }
        date = d
    }

    private func load() async {
        let b = bounds
        // Each day from its own midnight to the next: a day the clocks change is an hour longer or shorter.
        var nights: [Int64] = []
        if mode == .week {
            var at = Date(timeIntervalSince1970: Double(b.lowerBound) / 1000)
            while ms(at) < b.upperBound, nights.count < 8 {
                nights.append(ms(at))
                at = calendar.date(byAdding: .day, value: 1, to: at).map { calendar.startOfDay(for: $0.addingTimeInterval(3600)) } ?? at.addingTimeInterval(86_400)
            }
            nights.append(b.upperBound)
        }
        let edges = nights
        let wanted = mode == .day && look != .summary
        let got = await Task.detached { [engine] () -> (Day?, [Day], [Shot]) in
            let whole = try? engine.day(from: b.lowerBound, to: b.upperBound)
            let shots = wanted ? (try? engine.list(filter: Filter(text: "", bundleId: nil, from: b.lowerBound, to: b.upperBound, onlyKept: false, onlyHidden: false), limit: 5000, offset: 0)) ?? [] : []
            return (whole, zip(edges, edges.dropFirst()).compactMap { try? engine.day(from: $0, to: $1) }, shots)
        }.value
        guard b == bounds else { return }
        (day, week) = (got.0, got.1)
        if wanted { pictures = got.0.map { DayPictures(shots: got.2, spans: $0.spans) } }
    }

    static func clock(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .omitted, time: .shortened)
    }
}

enum DayPalette {
    static let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .yellow]
    /// The few biggest lines have a colour each; everything after them is one quiet grey.
    static func color(_ rank: Int?) -> Color {
        rank.flatMap { colors.indices.contains($0) ? colors[$0] : nil } ?? Color(nsColor: .tertiaryLabelColor)
    }
}

/// One day as a band of colour. Hover for the picture of that minute, click to open it, drag to add a stretch up.
struct Ribbon: View {
    let spans: [ActivitySpan]
    let window: Range<Int64>
    let ranks: [String: Int]
    let lit: String?
    let selection: Range<Int64>?
    let engine: Engine
    /// Hours written underneath.
    let labels: Bool
    let click: (Int64) -> Void
    let select: (Range<Int64>) -> Void

    @State private var hover: CGFloat?
    @State private var drag: (from: CGFloat, to: CGFloat)?
    @State private var near: (minute: Int64, image: NSImage?)?

    private let band: CGFloat = 26
    /// Room above the band for the line that marks a call.
    private let top: CGFloat = 5

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, height = labels ? max(g.size.height - 28, band) : g.size.height
            let x = { (t: Int64) in CGFloat(Double(t - window.lowerBound) / Double(max(window.upperBound - window.lowerBound, 1))) * w }
            ZStack(alignment: .topLeading) {
                Canvas { c, size in
                    let shape = Path(roundedRect: CGRect(x: 0, y: top, width: size.width, height: height - top), cornerRadius: 7)
                    RibbonPaint.band(&c, spans: spans, x: x, width: size.width, top: top, bottom: height, ranks: ranks, lit: lit, shape: shape)
                    if let s = selection ?? drag.map({ DayWords.moment(x: min($0.from, $0.to), width: w, window: window)..<DayWords.moment(x: max($0.from, $0.to), width: w, window: window) }) {
                        let r = CGRect(x: x(s.lowerBound), y: top, width: max(x(s.upperBound) - x(s.lowerBound), 1), height: height - top)
                        c.fill(Path(r), with: .color(.accentColor.opacity(0.25)))
                        c.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(.accentColor), lineWidth: 1.5)
                    }
                }
                .frame(height: height)
                if let h = hover, drag == nil { Rectangle().fill(Color.primary.opacity(0.7)).frame(width: 1, height: height + 4).offset(x: h, y: top - 2) }
                if labels { hours(width: w, x: x).offset(y: height + 6) }
            }
            .contentShape(Rectangle())
            .onContinuousHover { p in
                switch p {
                case .active(let at): hover = min(max(at.x, 0), w)
                case .ended: hover = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if abs(v.translation.width) > 4 { drag = (v.startLocation.x, v.location.x) }
            }.onEnded { v in
                defer { drag = nil }
                guard let d = drag else { return click(DayWords.moment(x: v.location.x, width: w, window: window)) }
                let a = DayWords.moment(x: min(d.from, d.to), width: w, window: window), b = DayWords.moment(x: max(d.from, d.to), width: w, window: window)
                if b - a >= 60_000 { select(a..<b) }
            })
            .overlay(alignment: .topLeading) {
                if let h = hover, drag == nil, labels {
                    let t = DayWords.moment(x: h, width: w, window: window)
                    HoverCard(time: t, span: DayWords.span(at: t, in: spans), image: near?.minute == t / 60_000 ? near?.image : nil)
                        .fixedSize()
                        .alignmentGuide(.leading) { d in -min(max(h - d.width / 2, 0), max(w - d.width, 0)) }
                        .alignmentGuide(.top) { d in d.height + 6 - top }
                        .allowsHitTesting(false)
                        .task(id: t / 60_000) {
                            // A moment's rest before asking: the pointer is usually on its way somewhere.
                            try? await Task.sleep(for: .milliseconds(120))
                            guard !Task.isCancelled else { return }
                            let image = await Task.detached { [engine] () -> NSImage? in
                                guard let s = try? engine.shotNear(at: t) else { return nil }
                                return NSImage(contentsOfFile: s.thumbPath)
                            }.value
                            if !Task.isCancelled { near = (t / 60_000, image) }
                        }
                }
            }
        }
    }

    private func hours(width: CGFloat, x: @escaping (Int64) -> CGFloat) -> some View {
        let hour: Int64 = 3_600_000
        let count = Int((window.upperBound - window.lowerBound) / hour)
        // As many labels as fit without touching.
        let every = max(1, Int((Double(count) / max(Double(width) / 72, 1)).rounded(.up)))
        return ZStack(alignment: .topLeading) {
            ForEach(Array(stride(from: 0, through: count, by: every)), id: \.self) { i in
                let t = window.lowerBound + Int64(i) * hour
                Text(Date(timeIntervalSince1970: Double(t) / 1000).formatted(.dateTime.hour()))
                    .font(.caption).foregroundStyle(.secondary).fixedSize()
                    .alignmentGuide(.leading) { d in -(i == 0 ? 0 : min(x(t) - d.width / 2, width - d.width)) }
            }
        }
        .frame(width: width, alignment: .topLeading)
    }
}

/// What was in front at the minute under the pointer, with the picture nearest it.
struct HoverCard: View {
    let time: Int64
    let span: ActivitySpan?
    let image: NSImage?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let i = image {
                Image(nsImage: i).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 220, maxHeight: 130).clipShape(RoundedRectangle(cornerRadius: 5))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(DayScreen.clock(time)).font(.caption).foregroundStyle(.secondary)
                if let s = span {
                    Text(s.privateTime ? "Private" : s.url.isEmpty ? s.app : s.url).fontWeight(.semibold)
                    if !s.title.isEmpty { Text(s.title).font(.callout).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: 240, alignment: .leading) }
                    Text(DayWords.length(s.end - s.start) + (s.call ? " · in a call" : "")).font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Away").fontWeight(.semibold)
                }
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
    }
}

struct DayRowView: View {
    let row: DayRow
    let color: Color
    /// Of the longest row.
    let share: Double
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 24)
                    icon.frame(width: 22, height: 22)
                    Text(row.name).fontWeight(.medium).lineLimit(1)
                    if !row.titles.isEmpty { Image(systemName: "chevron.right").font(.caption2).fontWeight(.bold).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0)) }
                    Spacer(minLength: 16)
                    GeometryReader { g in
                        Capsule().fill(color.opacity(0.85)).frame(width: max(g.size.width * share, 3), height: 6).frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(width: 220, height: 24)
                    Text(DayWords.length(row.ms)).monospacedDigit().frame(width: 76, alignment: .trailing)
                }
                .padding(.vertical, 7).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(row.titles.isEmpty)
            if open {
                ForEach(row.titles, id: \.title) { t in
                    HStack {
                        Text(t.title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 16)
                        Text(DayWords.length(t.ms)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout).padding(.leading, 50).padding(.vertical, 3)
                }
            }
            Divider().padding(.leading, 50)
        }
    }

    @ViewBuilder private var icon: some View {
        if row.site {
            Image(systemName: "globe").resizable().scaledToFit().foregroundStyle(color).padding(2)
        } else if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: row.bundleId) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable()
        } else {
            Image(systemName: "app.dashed").resizable().scaledToFit().foregroundStyle(.secondary).padding(2)
        }
    }
}
