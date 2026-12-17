import AfterimageEngine
import AfterimageKit
import AppKit
import Observation
import SwiftUI

enum Place: Hashable {
    case all, kept, hidden
    /// Where the time went: no pictures, the activity log.
    case day
    case app(String)
    case display(String)
}

enum DateScope: String, CaseIterable, Identifiable {
    case any = "Any Time", today = "Today", yesterday = "Yesterday", week = "Past 7 Days", month = "Past 30 Days"
    var id: Self { self }
    var range: (Int64?, Int64?) {
        let c = Calendar.current, day = c.startOfDay(for: Date())
        func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }
        switch self {
        case .any: return (nil, nil)
        case .today: return (ms(day), nil)
        case .yesterday: return (ms(c.date(byAdding: .day, value: -1, to: day)!), ms(day))
        case .week: return (ms(c.date(byAdding: .day, value: -6, to: day)!), nil)
        case .month: return (ms(c.date(byAdding: .day, value: -29, to: day)!), nil)
        }
    }
}

struct WaitingLook: @unchecked Sendable {
    let image: CGImage
    let preview: WaitingPreview
}

struct DayGroup: Identifiable {
    let id: Date
    let shots: [Shot]
}

extension Shot: Identifiable {}
extension Shot {
    var date: Date { Date(timeIntervalSince1970: Double(moment.takenAt) / 1000) }
}

@MainActor @Observable final class AppModel {
    static let shared = AppModel()

    let settings: AppSettings
    let recorder: Recorder
    let engine: Engine
    /// Where the library is kept.
    let library: URL
    private let host: ImageHost

    var shots: [Shot] = []
    /// Pictures set aside for the model's secret check, newest first. Shown, marked, never openable or searchable.
    var waiting: [WaitingShot] = []
    /// Their small looks, rules-frosted, in memory only. Pruned to `waiting` on every reload.
    // AIDEV-NOTE: privacy-critical. Never written to disk or a shared cache: these haven't been through the model.
    private(set) var waitingLooks: [String: WaitingLook] = [:]
    var groups: [DayGroup] = []
    var apps: [AppCount] = []
    /// Displays that have pictures; shown in the sidebar when there is more than one.
    var displays: [AppCount] = []
    var stats = Stats(count: 0, bytes: 0, kept: 0, hidden: 0, pending: 0, reindexing: 0, oldest: nil)
    var status: Status?
    var loaded = false

    var place: Place = .all { didSet { if place != oldValue { open = nil; if place == .day { selection = [] }; reload() } } }
    var scope: DateScope = .any { didSet { if scope != oldValue { reload() } } }
    var query = "" { didSet { if query != oldValue { searchSoon() } } }
    var searching = false
    var selection: Set<Int64> = []
    var open: Int64? { didSet { if open == nil, upTo != nil { leaveMoment() } } }
    /// Opened from the Day view: the library is listed from this moment back, so a picture from long ago is in it.
    // AIDEV-NOTE: set only by show(at:), after the place is changed (changing place closes the picture, which clears this).
    private var upTo: Int64?
    private var scopeBefore: DateScope?
    var focusSearch = 0
    var confirmDelete: [Int64]?
    var confirmForget: ForgetSpan?
    var problem: String?

    private var searchTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var generation = 0
    private var limit: UInt32 = 300

    private init() {
        let env = ProcessInfo.processInfo.environment
        let defaults = env["AFTERIMAGE_DEFAULTS"].flatMap { UserDefaults(suiteName: $0) } ?? .standard
        settings = AppSettings(defaults)
        var root = env["AFTERIMAGE_HOME"].map { URL(fileURLWithPath: $0) }
            ?? URL.applicationSupportDirectory.appending(path: "Afterimage", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Deleted pictures shouldn't live on in Time Machine.
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? root.setResourceValues(v)
        // The person's own library: the key for waiting pictures is in their Keychain. A throwaway one keeps its own.
        host = ImageHost(vault: env["AFTERIMAGE_HOME"] == nil ? .keychain() : .file(root.appending(path: "waiting.key")))
        do {
            library = root
            engine = try Engine(root: root.path, config: settings.config, host: host)
        } catch {
            let a = NSAlert()
            a.messageText = "Afterimage can’t open its library."
            a.informativeText = error.localizedDescription
            a.runModal()
            exit(1)
        }
        recorder = Recorder(settings: settings, engine: engine)
    }

    func start() {
        host.onChange = { [weak self] in Task { @MainActor in self?.refreshSoon() } }
        settings.changed = { [weak self] in
            guard let self else { return }
            let c = settings.config
            Task.detached { [engine] in engine.setConfig(config: c) }
            applyAgentAccess()
        }
        applyAgentAccess()
        reload()
        Task.detached { [engine] in _ = engine.listenForPages() }
        // Any app registered to open web pages is treated as a browser, known to us or not. Checked again whenever an
        // app opens: it may have been installed since.
        registerWebApps()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.registerWebApps() }
        }
        if settings.onboarded { recorder.start() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.warnAboutPermissions()
        }
        #if DEBUG
        stage(ProcessInfo.processInfo.environment["AFTERIMAGE_STAGE"] ?? "")
        #endif
        Task { [weak self] in
            while let self {
                await self.probe()
                try? await Task.sleep(for: .seconds(8))
            }
        }
    }

    /// The port agents are being served on, or nil.
    private(set) var agentPort: Int?
    private(set) var agentProblem: String?
    /// What is running now, and the queue of changes to it. One at a time, in order.
    private var agentApplied: String?
    private var agentRetry: Task<Void, Never>?
    private var agentChange: Task<Void, Never>?
    /// Holds the token for the copy-and-paste command; readable by this user only.
    var agentTokenFile: String { library.appending(path: "agent-token").path }

    /// Start or stop the agent connection to match the settings. Off unless developer mode and the switch are both on.
    /// AIDEV-NOTE: privacy-critical. Changes are applied strictly in order and each reads the settings afresh, so
    /// AIDEV-NOTE: switching off (or changing the token) can never be overtaken by an older "on".
    private func applyAgentAccess() {
        let before = agentChange
        agentChange = Task {
            await before?.value
            let on = settings.developer && settings.agentAccess
            if on && settings.agentToken.isEmpty { settings.newAgentToken() }
            let (port, token, zone, also) = (settings.agentPort, settings.agentToken, TimeZone.current.secondsFromGMT(), settings.agentAddress)
            let want = on ? "\(port)|\(token)|\(also)" : nil
            guard want != agentApplied else { return }
            let file = agentTokenFile
            let r: Result<Int?, Error> = await Task.detached { [engine] in
                engine.mcpStop()
                try? FileManager.default.removeItem(atPath: file)
                guard on else { return .success(nil) }
                return Result {
                    let p = Int(try engine.mcpStart(port: UInt16(clamping: port), token: token, utcOffsetSecs: Int32(zone), also: also))
                    FileManager.default.createFile(atPath: file, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
                    return p
                }
            }.value
            agentApplied = want
            switch r {
            case .success(let p): (agentPort, agentProblem) = (p, nil)
            case .failure(let e):
                (agentPort, agentProblem, agentApplied) = (nil, e.localizedDescription, nil)
                // The other address may not be up yet (a VPN still connecting after login): tried again shortly.
                agentRetry?.cancel()
                agentRetry = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(30))
                    if !Task.isCancelled { self?.applyAgentAccess() }
                }
            }
        }
    }

    private func registerWebApps() {
        guard let page = URL(string: "https://example.com") else { return }
        registerBrowsers(bundleIds: NSWorkspace.shared.urlsForApplications(toOpen: page).compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { $0 != Bundle.main.bundleIdentifier })
    }

    /// How many pictures the grid shows across; the grid keeps it current.
    var perRow = 4
    /// Counts selection moves made from the keyboard, so the grid can scroll to follow.
    var keyed = 0
    private var keyMonitor: Any?

    /// Plain keys in the library window, whatever view holds focus: arrows, Return, Space, Delete.
    /// AIDEV-NOTE: SwiftUI's onKeyPress only reaches the focused view, and focus wanders (search field, sidebar).
    func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, let w = e.window, w.isKeyWindow, w.identifier?.rawValue.contains("library") == true else { return e }
                // AIDEV-NOTE: the Day view shows no pictures: no key there may move, open or delete one unseen.
                guard self.place != .day else { return e }
                let busy = w.attachedSheet != nil || self.confirmDelete != nil || self.confirmForget != nil || self.problem != nil
                guard let a = LibraryKeys.action(keyCode: e.keyCode, modifiers: e.modifierFlags, typing: w.firstResponder is NSText, busy: busy, viewing: self.open != nil) else { return e }
                switch a {
                case .move(let dx, let dy):
                    if self.open != nil { self.step(dx) } else { self.moveSelection(by: dx + dy * self.perRow); self.keyed += 1 }
                case .open:
                    guard self.selection.count == 1, let id = self.selection.first else { return e }
                    self.open = id
                case .close: self.open = nil
                case .delete:
                    guard self.open != nil || !self.selection.isEmpty else { return e }
                    self.askDelete(self.open.map { [$0] })
                case .deleteNow:
                    guard self.open != nil || !self.selection.isEmpty else { return e }
                    self.delete(self.open.map { [$0] } ?? Array(self.selection))
                }
                return nil
            }
        }
    }

    /// Arrow keys in the grid: sideways by one, up and down by a row.
    func moveSelection(by n: Int) {
        guard !shots.isEmpty else { return }
        let at = shots.firstIndex { selection.contains($0.id) }
        let to = at.map { min(max($0 + n, 0), shots.count - 1) } ?? 0
        selection = [shots[to].id]
    }

    func finishOnboarding() {
        settings.finishOnboarding()
        recorder.start()
    }

    func stop() {
        recorder.stop()
        engine.shutdown()
    }

    func probe() async {
        let s = await Task.detached { [engine] in engine.probe() }.value
        status = s
    }

    #if DEBUG
    /// Puts the window in a given state so screenshots of the UI need no clicking.
    private func stage(_ s: String) {
        Task {
            try? await Task.sleep(for: .seconds(2))
            if s.hasPrefix("search:") { query = String(s.dropFirst(7)) }
            if s.hasPrefix("open:") { query = String(s.dropFirst(5)); try? await Task.sleep(for: .seconds(2)); open = shots.first?.id; selection = Set(shots.prefix(1).map(\.id)) }
        }
    }
    #endif

    // MARK: Library

    private var filter: Filter {
        let (from, to) = scope.range
        var f = Filter(text: query, bundleId: nil, from: from, to: upTo ?? to, onlyKept: false, onlyHidden: false)
        switch place {
        case .all, .day: break
        case .kept: f.onlyKept = true
        case .hidden: f.onlyHidden = true
        case .app(let b): f.bundleId = b
        case .display(let d): f.display = d
        }
        return f
    }
    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private func refreshSoon() {
        guard refreshTask == nil else { return }
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            refreshTask = nil
            reload()
        }
    }
    private func searchSoon() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(140))
            if !Task.isCancelled { reload(meaning: true) }
        }
    }
    func loadMore(after s: Shot) {
        guard !isSearching, s.id == shots.last?.id, shots.count >= Int(limit) else { return }
        limit += 300
        reload()
    }

    func reload(meaning: Bool = false) {
        generation += 1
        let g = generation, f = filter, searching = isSearching, n = limit
        self.searching = searching && meaning
        Task {
            @MainActor func show(_ r: [Shot]) {
                guard g == generation else { return }
                shots = r
                groups = Self.group(r)
                loaded = true
                selection.formIntersection(r.map(\.id))
                // A picture that isn't in the list can't be shown: no empty pane with keys acting on it.
                if let o = open, !searching, !r.contains(where: { $0.id == o }) { open = nil }
            }
            do {
                let first = try await Task.detached { [engine] in
                    searching ? try engine.search(filter: f, semantic: false, limit: 200) : try engine.list(filter: f, limit: n, offset: 0)
                }.value
                show(first)
                let w = searching ? [] : await Task.detached { [engine] in engine.waitingList(filter: f, limit: 200) }.value
                if g == generation {
                    waiting = w
                    let names = Set(w.map(\.name))
                    waitingLooks = waitingLooks.filter { names.contains($0.key) }
                }
                let side = try await Task.detached { [engine] in (try engine.apps(), try engine.stats(), try engine.displays()) }.value
                if g == generation {
                    (apps, stats, displays) = side
                    // The last picture of an app takes its row with it.
                    if case .app(let b) = place, !apps.contains(where: { $0.bundleId == b }) { place = .all }
                    if case .display(let d) = place, !displays.contains(where: { $0.name == d }) { place = .all }
                }
                // Words now, meaning a moment later.
                if searching {
                    let full = try await Task.detached { [engine] in try engine.search(filter: f, semantic: true, limit: 200) }.value
                    show(full)
                }
            } catch { problem = error.localizedDescription }
            if g == generation { self.searching = false }
        }
    }

    /// Open a waiting picture in memory for its small look. Nil when it has just been checked, forgotten or can't be read.
    func look(at w: WaitingShot) async -> WaitingLook? {
        if let l = waitingLooks[w.name] { return l }
        let name = w.name
        let look: WaitingLook? = await Task.detached { [engine] in
            guard let p = try? engine.waitingPreview(name: name, maxEdge: 720),
                  let i = Pixels.image(Bitmap(data: p.rgba, width: Int(p.width), height: Int(p.height), stride: Int(p.width) * 4)) else { return nil }
            return WaitingLook(image: i, preview: p)
        }.value
        // Still waiting by the time it opened: otherwise let it go.
        if let look, waiting.contains(where: { $0.name == name }) { waitingLooks[name] = look }
        return look
    }

    static func group(_ s: [Shot]) -> [DayGroup] {
        let c = Calendar.current
        return Dictionary(grouping: s) { c.startOfDay(for: $0.date) }
            .map { DayGroup(id: $0.key, shots: $0.value) }.sorted { $0.id > $1.id }
    }

    var openShot: Shot? { open.flatMap { id in shots.first { $0.id == id } } }
    func canStep(_ by: Int) -> Bool {
        guard let id = open, let i = shots.firstIndex(where: { $0.id == id }) else { return false }
        return shots.indices.contains(i + by)
    }
    /// From the developer log: show this picture wherever the person was.
    func show(_ id: Int64) {
        query = ""
        place = .all
        selection = [id]
        open = id
        reload()
    }
    /// From the Day view: the picture nearest a moment, wherever in the library it is.
    func show(at shot: Shot) {
        query = ""
        place = .all
        scopeBefore = scopeBefore ?? scope
        scope = .any
        upTo = shot.moment.takenAt + 1
        selection = [shot.id]
        open = shot.id
        reload()
    }
    /// Back from that picture: the library as it was.
    private func leaveMoment() {
        upTo = nil
        let before = scopeBefore
        scopeBefore = nil
        if let before, before != scope { scope = before } else { reload() }
    }
    func step(_ by: Int) {
        guard let id = open, let i = shots.firstIndex(where: { $0.id == id }), shots.indices.contains(i + by) else { return }
        open = shots[i + by].id
        selection = [shots[i + by].id]
    }

    // MARK: Actions

    var selectionIsKept: Bool { !selection.isEmpty && shots.filter { selection.contains($0.id) }.allSatisfy(\.kept) }
    func toggleKept(_ ids: Set<Int64>? = nil) {
        let target = ids ?? selection
        let kept = !shots.filter { target.contains($0.id) }.allSatisfy(\.kept)
        run { try $0.setKept(ids: Array(target), kept: kept) }
    }
    func askDelete(_ ids: Set<Int64>? = nil) {
        let t = ids ?? selection
        if !t.isEmpty { confirmDelete = Array(t) }
    }
    func delete(_ ids: [Int64]) {
        // Land on the neighbour rather than dropping the person back at the top.
        if let o = open, ids.contains(o), let i = shots.firstIndex(where: { $0.id == o }) {
            open = (shots[(i + 1)...].first ?? shots[..<i].last)?.id
        }
        // In the grid too: the next Delete or arrow key carries on from here.
        let gone = Set(ids)
        if open == nil, !selection.isEmpty, selection.isSubset(of: gone), let i = shots.lastIndex(where: { gone.contains($0.id) }) {
            selection = Set([shots[(i + 1)...].first { !gone.contains($0.id) } ?? shots[..<i].last { !gone.contains($0.id) }].compactMap { $0?.id })
        } else {
            selection.subtract(ids)
        }
        run { _ = try $0.delete(ids: ids) }
    }
    func forget(_ span: ForgetSpan) {
        open = nil
        let (from, to) = span.range()
        run { _ = try $0.forget(from: from, to: to) }
    }
    private func run(_ f: @escaping @Sendable (Engine) throws -> Void) {
        Task {
            do { try await Task.detached { [engine] in try f(engine) }.value } catch { problem = error.localizedDescription }
            reload()
        }
    }

    // MARK: Status

    var menuSymbol: String {
        switch recorder.state {
        case .watching: lmTrouble == nil && missingPermissions.isEmpty ? "circle.circle.fill" : "exclamationmark.circle"
        case .off, .paused: "pause.circle"
        case .needsPermission: "exclamationmark.circle"
        case .waiting: "circle.circle"
        }
    }
    /// Permissions that were never given or didn't survive an update. Asked afresh each time it is read.
    var missingPermissions: [Permissions.Missing] {
        Permissions.missing(screen: Permissions.screen, accessibility: Permissions.accessibility, needsAddresses: settings.hideUnreadable)
    }
    /// Said once per launch, in a window nobody can miss: a quiet line in a menu was easy to overlook.
    func warnAboutPermissions() {
        let missing = missingPermissions
        guard settings.onboarded, !missing.isEmpty else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = missing.count == 1 ? "Afterimage is missing a permission" : "Afterimage is missing permissions"
        a.informativeText = missing.map { "\($0.cost)." }.joined(separator: "\n") + "\n\nmacOS sometimes drops these after an update. Turn Afterimage back on in System Settings; if it is already on, turn it off and on again."
        a.addButton(withTitle: "Open System Settings")
        a.addButton(withTitle: "Later")
        NSApp.activate()
        if a.runModal() == .alertFirstButtonReturn {
            if missing.contains(.screen) { Permissions.openScreenSettings() } else { Permissions.openAccessibilitySettings() }
        }
    }
    /// Non-nil when pictures can't be checked, and so aren't being saved.
    var lmTrouble: String? {
        guard let s = status else { return nil }
        switch s.lm {
        case .offline: return "LM Studio isn’t running"
        case .noModel: return "The chosen model isn’t in LM Studio"
        case .error(let m): return m
        case .ready, .unknown: return nil
        }
    }
    var statusLine: String {
        switch recorder.state {
        case .off: return "Off"
        case .needsPermission: return "Needs permission to see the screen"
        case .paused(let d): return d.map { "Paused until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Paused"
        case .waiting(let why): return why
        case .watching:
            if let m = missingPermissions.first { return m.cost }
            if let t = lmTrouble { return settings.requireAI ? "\(t), so nothing is being saved" : "\(t), using built-in rules" }
            if let t = status?.waitingTrouble, !t.isEmpty, settings.deferAI || settings.batteryWait { return t }
            if status?.busy == true { return "Checking for secrets" }
            if let n = status?.waiting, n > 0, settings.deferAI || settings.batteryWait {
                return "\(n) screenshot\(n == 1 ? "" : "s") waiting " + (settings.batteryWait && !Session.onPower ? "for power" : settings.deferAI ? "until you're away" : "to be checked")
            }
            if !recorder.lastNote.isEmpty { return recorder.lastNote }
            if let d = recorder.lastCapture { return "Last captured \(d.formatted(date: .omitted, time: .shortened))" }
            return "Watching"
        }
    }
}
