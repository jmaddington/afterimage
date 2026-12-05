import AfterimageEngine
import AfterimageKit
import AppKit
import SwiftUI

/// day <dir> <out>: fill a throwaway library's activity log with a made-up week and draw the Day view to <out>-day.png,
/// <out>-week.png, one for each scrolling look (ribbon, film, lanes, playhead) and their dark twins, so the screen can be looked at without the app or anyone's real day.
@MainActor func dayShot(dir: String, out: String, fixtures: String = "../fixtures") throws {
    let config = Config(lmUrl: "http://127.0.0.1:9", model: "", embedModel: "", requireAi: false, describe: .never, maxAgeDays: 0, maxBytes: 0, unloadAfterSecs: 0,
                        detail: AppSettings.detail("brief", developer: true), customLong: false, customTokens: 900, customChars: 4000, customEdge: 1280, reasoning: "off", idleModel: "", idleReasoning: "off", deferAi: false)
    let engine = try Engine(root: dir, config: config, host: ImageHost(vault: .file(URL(fileURLWithPath: dir).appending(path: "waiting.key"))))
    let ex = Exclusions(apps: [], sites: [], passwordManagers: true, privateWindows: true, unreadableBrowsers: true, tor: true)
    let chrome = ("Google Chrome", "com.google.Chrome")
    // (minutes, app, bundle, site, call)
    let script: [(Int, String, String, String, Bool)] = [
        (52, "iTerm2", "com.googlecode.iterm2", "", false), (18, chrome.0, chrome.1, "github.com", false), (9, "Mail", "com.apple.mail", "", false),
        (41, "iTerm2", "com.googlecode.iterm2", "", false), (30, "zoom.us", "us.zoom.xos", "", true), (0, "", "", "", false),
        (6, "Bitwarden", "com.bitwarden.desktop", "", false), (35, chrome.0, chrome.1, "github.com", false), (22, "Xcode", "com.apple.dt.Xcode", "", false),
        (14, chrome.0, chrome.1, "news.ycombinator.com", false), (48, "iTerm2", "com.googlecode.iterm2", "", false), (12, "Notes", "com.apple.Notes", "", false),
        (0, "", "", "", false), (27, chrome.0, chrome.1, "docs.rs", false), (16, "Mail", "com.apple.mail", "", false), (38, "Xcode", "com.apple.dt.Xcode", "", false),
        (8, "Slack", "com.tinyspeck.slackmacgap", "", false), (5, "Finder", "com.apple.finder", "", false), (4, "Calendar", "com.apple.iCal", "", false),
    ]
    let cal = Calendar.current
    let today = cal.startOfDay(for: Date())
    for back in (1...7).reversed() {
        let day = cal.date(byAdding: .day, value: -back, to: today)!
        guard !cal.isDateInWeekend(day) || back == 3 else { continue }
        var at = day.addingTimeInterval(Double(8 * 3600 + 20 * 60 + back * 420))
        for (i, s) in script.enumerated() {
            // A gap in the script is lunch, or the end of a shorter day.
            guard s.0 > 0 else { at.addTimeInterval(Double(35 + back * 4) * 60); continue }
            let minutes = max(2, s.0 + (i * 3 + back * 5) % 13 - 6 + (i % back == 0 ? back * 3 : 0))
            for tick in 0..<(minutes * 2) {
                let url = s.3.isEmpty ? "" : "https://\(s.3)/x"
                let sample = ActivitySample(at: Int64(at.addingTimeInterval(Double(tick) * 30).timeIntervalSince1970 * 1000), front: OpenWindow(app: s.1, bundleId: s.2, title: "w"), titleOk: false, others: [],
                                            pages: s.3.isEmpty ? [] : [BrowserWindow(title: "w", urls: [url], controlLabels: ["Reload"], fieldDescriptions: [])], pageUrl: url, call: s.4)
                try engine.noteActivity(ex: ex, sample: sample)
            }
            at.addTimeInterval(Double(minutes) * 60)
        }
        engine.endActivity()
    }
    func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }
    let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
    let one = try engine.day(from: ms(yesterday), to: ms(today))
    // Pictures for the scrolling looks, when the fixtures are at hand: one every few minutes of yesterday's stretches.
    var n: UInt64 = 0
    let pictures = ["onboarding", "terminal", "notes", "checkout", "clean"].compactMap { Pixels.load("\(fixtures)/\($0).png") }
    for s in one.spans where !s.privateTime && !pictures.isEmpty {
        for t in stride(from: s.start + 40_000, to: s.end, by: 7 * 60_000) {
            let img = pictures[Int(n) % pictures.count]
            guard let b = Pixels.bitmap(img) else { continue }
            let m = Moment(takenAt: t, trigger: "interval", display: "Built-in Display", appName: s.app, bundleId: s.bundleId, windowTitle: "w", url: "", userName: "dana", fullName: "Dana Whitfield", host: "Demo Mac", sessions: [], runningApps: [])
            engine.ingest(frame: Frame(rgba: b.data, width: UInt32(b.width), height: UInt32(b.height), stride: UInt32(b.stride), lines: try Recognizer.lines(in: img), moment: m, displayKey: "day-\(n)"))
            n += 1
            while try engine.stats().count < n && engine.status().discarded == 0 { Thread.sleep(forTimeInterval: 0.05) }
        }
    }
    let all = try engine.list(filter: Filter(text: "", bundleId: nil, from: ms(yesterday), to: ms(today), onlyKept: false, onlyHidden: false), limit: 5000, offset: 0)
    let shown = DayPictures(shots: all, spans: one.spans)
    print("\(shown.shots.count) pictures of \(all.count) on the timeline")
    let w = cal.dateInterval(of: .weekOfYear, for: yesterday)!
    let whole = try engine.day(from: ms(w.start), to: ms(w.end))
    let days = try stride(from: ms(w.start), to: ms(w.end), by: 86_400_000).map { try engine.day(from: $0, to: $0 + 86_400_000) }
    for (scheme, tag) in [(ColorScheme.light, ""), (.dark, "-dark")] {
        let shots: [(String, AnyView)] = [
            ("day", AnyView(DayScreen(engine: engine, date: yesterday, showing: one) { _ in })),
            ("week", AnyView(DayScreen(engine: engine, date: yesterday, mode: .week, showing: whole, week: days) { _ in })),
        ] + [DayLook.ribbon, .film, .lanes, .playhead].map { l in
            (l.rawValue.lowercased(), AnyView(DayScreen(engine: engine, date: yesterday, look: l, showing: one, pictures: shown) { _ in }))
        }
        for (name, view) in shots {
            // In a window that is never shown: controls and scrolling lists draw as they would on screen.
            let host = NSHostingView(rootView: view.frame(width: 1040, height: 720).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { print("couldn't draw \(name)"); continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)-\(name)\(tag).png"))
        }
    }
    print(DayWords.headline(one))
    engine.shutdown()
}
