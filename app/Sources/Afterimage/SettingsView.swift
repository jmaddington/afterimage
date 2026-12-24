import AfterimageEngine
import AfterimageKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Capture", systemImage: "circle.circle") { CaptureSettings() }
            Tab("Privacy", systemImage: "eye.slash") { PrivacySettings() }
            Tab("Intelligence", systemImage: "brain") { IntelligenceSettings() }
            Tab("Storage", systemImage: "internaldrive") { StorageSettings() }
        }
        .frame(width: 560)
        .frame(minHeight: 420)
    }
}

private struct CaptureSettings: View {
    @Environment(AppSettings.self) private var settings
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("Take a picture when you") {
                Toggle("Switch apps, windows or spaces", isOn: $settings.onSwitch)
                Toggle("Open an app", isOn: $settings.onLaunch)
                Toggle("Change tabs or pages", isOn: $settings.onTab)
            }
            Section {
                Picker("And regularly", selection: $settings.interval) {
                    Text("Never").tag(0)
                    Text("Every 30 seconds").tag(30)
                    Text("Every minute").tag(60)
                    Text("Every 2 minutes").tag(120)
                    Text("Every 5 minutes").tag(300)
                    Text("Every 15 minutes").tag(900)
                }
                Picker("Displays", selection: $settings.allDisplays) {
                    Text("The one in use").tag(false)
                    Text("All of them").tag(true)
                }
                Toggle("Capture windows separately", isOn: $settings.windowsSeparately)
                if settings.windowsSeparately {
                    Picker("Whole screen as well", selection: $settings.overviewSeconds) {
                        Text("Never").tag(0)
                        Text("Every minute").tag(60)
                        Text("Every 5 minutes").tag(300)
                        Text("Every 15 minutes").tag(900)
                    }
                }
            } footer: {
                Text(settings.windowsSeparately
                     ? "Each window is its own picture, including windows behind others, and a window behind is photographed only when it has changed. A browser is photographed only while it is the window in front. Minimised windows and windows on another desktop are skipped. Identical pictures are never saved twice."
                     : "Identical pictures are never saved twice.").foregroundStyle(.secondary)
            }
            RecordWhenSection()
            Section {
                Toggle("Keep a log of the window in front", isOn: $settings.trackActivity)
                if settings.trackActivity {
                    Stepper("Away after \(settings.awayMinutes) minute\(settings.awayMinutes == 1 ? "" : "s") without a key or the pointer", value: $settings.awayMinutes, in: 1...60)
                    Toggle("A camera being on counts as a call", isOn: $settings.cameraMeansCall)
                    ListeningApps()
                }
            } footer: {
                Text("Which app and window you were in, for how long, and what else was open. In a browser, the site’s name (never the rest of the address), and nothing for private windows or sites you exclude. No pictures. Apps you exclude show only as private time. A window’s title is kept only once a picture of that window has been checked for secrets and saved. During a call, or a video in the window in front, you count as here however still the keyboard.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open at login", isOn: $login)
                    .onChange(of: login) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { loginError = error.localizedDescription }
                        login = SMAppService.mainApp.status == .enabled
                    }
                if let e = loginError { Text(e).foregroundStyle(.secondary) }
            }
        }.formStyle(.grouped)
    }
}

private struct PrivacySettings: View {
    @Environment(AppSettings.self) private var settings
    @State private var site = ""
    @State private var badSite = false
    @State private var choosing = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle("Password managers", isOn: $settings.hidePasswordManagers)
                Toggle("Private browsing", isOn: $settings.hidePrivateWindows)
                Toggle("Tor Browser", isOn: $settings.hideTor)
                Toggle("Anything while a password is being typed", isOn: $settings.skipSecureInput)
                Toggle("Browsers whose address can’t be read", isOn: $settings.hideUnreadable)
            } header: { Text("Never capture") } footer: {
                Text("“Password managers” covers Bitwarden, Keeper, 1Password, Passwords and others, along with their websites and browser extensions.").foregroundStyle(.secondary)
            }
            Section("Apps") {
                ForEach(settings.excludedApps, id: \.self) { b in
                    HStack {
                        AppIcon(bundleId: b, size: 20)
                        Text(name(b))
                        Spacer()
                        remove { settings.excludedApps.removeAll { $0 == b } }.accessibilityLabel("Remove \(name(b))")
                    }
                }
                Button("Add an App…") { choosing = true }
            }
            Section {
                ForEach(settings.excludedSites, id: \.self) { s in
                    HStack {
                        Image(systemName: "globe").foregroundStyle(.secondary).frame(width: 20)
                        Text(s)
                        Spacer()
                        remove { settings.excludedSites.removeAll { $0 == s } }.accessibilityLabel("Remove \(s)")
                    }
                }
                HStack {
                    TextField("Site", text: $site, prompt: Text("chase.com, github.com/settings, *.corp.example")).labelsHidden().onSubmit(add)
                    Button("Add", action: add).disabled(site.isEmpty)
                }
                if badSite { Text("That doesn’t look like a web address.").foregroundStyle(.red) }
            } header: { Text("Sites") } footer: {
                Text("If one of these is showing in any window, that browser is left out of the picture.").foregroundStyle(.secondary)
            }
            BrowserSection()
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.application], allowsMultipleSelection: true) { r in
            for u in (try? r.get()) ?? [] {
                if let b = Bundle(url: u)?.bundleIdentifier, !settings.excludedApps.contains(b) { settings.excludedApps.append(b) }
            }
        }
        .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications"))
    }
    private func add() {
        guard let s = normalizeSite(raw: site) else { badSite = true; return }
        badSite = false
        if !settings.excludedSites.contains(s) { settings.excludedSites.append(s) }
        site = ""
    }
    private func name(_ b: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: b).map { FileManager.default.displayName(atPath: $0.path) } ?? b
    }
    private func remove(_ go: @escaping () -> Void) -> some View {
        Button("Remove", systemImage: "minus.circle", action: go).labelStyle(.iconOnly).buttonStyle(.borderless)
    }
}

private struct IntelligenceSettings: View {
    /// What is being typed into Computer. It becomes the setting only when committed.
    @State private var hostDraft = ""
    @State private var agentDraft = ""
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow
    @State private var models: [ModelInfo] = []

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                LabeledContent("LM Studio") {
                    HStack(spacing: 6) {
                        Circle().fill(model.status?.lm == .ready ? .green : .orange).frame(width: 8, height: 8)
                        Text(model.lmTrouble ?? (model.status == nil ? "Checking" : "Ready"))
                    }
                }
                if let d = model.status?.linkedDevices, !d.isEmpty {
                    LabeledContent("Linked machines", value: d.joined(separator: ", "))
                }
                ModelPicker(models: models, vision: true, selection: $settings.model)
                // AIDEV-NOTE: privacy-critical. Typed into a draft and used only once committed: a half-typed address is
                // AIDEV-NOTE: a different machine, and screen text must never be sent to it.
                LabeledContent("Computer") {
                    HStack {
                        TextField("This Mac", text: $hostDraft).labelsHidden().frame(width: 200).autocorrectionDisabled()
                            .onSubmit { settings.lmHost = hostDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
                        if hostDraft.trimmingCharacters(in: .whitespacesAndNewlines) != settings.lmHost {
                            Button("Use") { settings.lmHost = hostDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                    }
                }
                LabeledContent("Port") { TextField("Port", value: $settings.port, format: .number.grouping(.never)).labelsHidden().frame(width: 80) }
            } footer: {
                if settings.modelIsElsewhere {
                    Text("LM Studio on another computer: the text on your screen is sent to it before anything is hidden, along with saved pictures (for descriptions), their text and titles, and what you search for. Nothing checks that the computer at that address is yours, and nothing is encrypted unless the network encrypts it. Only private addresses are accepted, but on a network you don’t control someone else’s machine can have one. A Tailscale address is the safe choice.").foregroundStyle(.orange)
                } else {
                    Text(model.status?.linkedDevices.isEmpty == false
                         ? "LM Link may run the model on one of your linked machines. Leave Computer empty to use LM Studio on this Mac."
                         : "Afterimage talks to LM Studio on this Mac. To use another computer on your own network, enter its name or address.").foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("If the model isn’t available", selection: $settings.requireAI) {
                    Text("Don’t save").tag(true)
                    Text("Use built-in rules").tag(false)
                }
            } footer: {
                Text("Built-in rules catch card numbers, Social Security numbers, keys and labelled passwords. Only the model catches a password with no label.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Describe pictures", isOn: $settings.describes)
                LabeledContent("Search model") { ModelPicker(models: models, vision: false, selection: $settings.embedModel).labelsHidden() }
                if model.stats.givenUp > 0 {
                    LabeledContent("\(Words.count(Int(model.stats.givenUp), "picture", "pictures")) couldn’t be described") {
                        Button("Describe Again") { model.describeAgain() }
                    }
                    .help("The model failed three times on these. They are tried again on their own when you choose another model.")
                }
            } footer: {
                Text("Descriptions and search by meaning are made after secrets are hidden. The model is released after five idle minutes.").foregroundStyle(.secondary)
            }
            Section {
                Picker("On battery", selection: $settings.onBattery) {
                    Text("Use the model as usual").tag(AppSettings.OnBattery.usual)
                    if settings.describes { Text("Check for secrets, describe later").tag(AppSettings.OnBattery.checks) }
                    Text("🧪 Don’t use the model").tag(AppSettings.OnBattery.nothing)
                }
            } footer: {
                Text(settings.onBattery == .nothing
                     ? "An experiment. On battery nothing is sent to the model: each screenshot is encrypted (AES-256, key in your Keychain) and set aside, out of the library and search, until the Mac is plugged in again; then it is checked for secrets, saved and described as usual. Meanwhile search is by words only."
                     : settings.onBattery == .checks ? "On battery, pictures are still checked for secrets and saved; their descriptions are written once the Mac is plugged in."
                     : "The model is used the same on battery as plugged in.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Second pass when idle", isOn: $settings.idlePass).disabled(settings.describe == "never")
                if settings.idlePass {
                    LabeledContent("Model") { ModelPicker(models: models, vision: true, selection: $settings.idleModel).labelsHidden() }
                    Picker("Thinking", selection: $settings.idleReasoning) {
                        Text("As little as the model allows").tag("off")
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                    }
                }
                Toggle("Use the model only while I'm away", isOn: $settings.deferAI)
                if settings.deferAI || settings.batteryWait {
                    Stepper("Keep up to \(settings.waitingGB) GB waiting", value: $settings.waitingGB, in: 1...500)
                }
                if settings.idlePass || settings.deferAI {
                    Stepper("Away means \(settings.idleMinutes) minute\(settings.idleMinutes == 1 ? "" : "s") without a key or the pointer", value: $settings.idleMinutes, in: 1...60)
                }
            } header: {
                Text("🧪 Labs")
            } footer: {
                Text("Experiments that may change or go. Only while I'm away: nothing is sent to the model while you work. Each screenshot is encrypted (AES-256, key in your Keychain) and set aside, out of the library and search, until you have been away that long; then it is checked for secrets, saved and described as usual. It stops when you come back. Past the amount set here (it also holds what waits for power, if the model is left alone on battery), the oldest waiting screenshots are dropped unchecked. Second pass: while nobody is at the Mac and it is plugged in, a second model, which can be bigger and slower, writes a fuller account of each saved picture, newest first. It stops when you come back.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Developer mode", isOn: $settings.developer)
                Button("Show Log") { openWindow(id: "devlog") }
                if settings.developer {
                    Picker("Descriptions", selection: $settings.describeDetail) {
                        Text("Brief").tag("brief")
                        Text("Detailed").tag("detailed")
                        Text("Both").tag("both")
                        Text("Custom").tag("custom")
                    }
                    if settings.describeDetail == "custom" {
                        Picker("Style", selection: $settings.customLong) {
                            Text("A few sentences").tag(false)
                            Text("Full account").tag(true)
                        }
                        Stepper("Answer up to \(settings.customTokens) tokens", value: $settings.customTokens, in: 200...8192, step: 100)
                        Stepper("Text given: \(settings.customChars) characters", value: $settings.customChars, in: 500...40000, step: 500)
                        Stepper("Picture up to \(settings.customEdge) pixels wide", value: $settings.customEdge, in: 640...2880, step: 160)
                    }
                    Text(Words.describeDetail(settings.describeDetail)).font(.callout).foregroundStyle(.secondary)
                    Picker("Thinking", selection: $settings.reasoning) {
                        Text("As little as the model allows").tag("off")
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                    }
                    Text("How long the model reasons before it checks or describes a picture. More is slower, often many times. Each model gets the nearest level it has; some can’t be switched off.").font(.callout).foregroundStyle(.secondary)
                    Toggle("Let an AI agent read the library", isOn: $settings.agentAccess)
                    if settings.agentAccess {
                        if let port = model.agentPort {
                            LabeledContent("Connect Claude Code") {
                                Button("Copy Command") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(settings.agentCommand(port: port, tokenFile: model.agentTokenFile), forType: .string)
                                }
                            }
                            LabeledContent("Connect another app") {
                                Button("Copy Settings") {
                                    // It holds the token: kept off other devices and out of clipboard managers' histories.
                                    let board = NSPasteboard.general
                                    board.prepareForNewContents(with: .currentHostOnly)
                                    board.setString(AppSettings.agentConfig(port: port, token: settings.agentToken), forType: .string)
                                    board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                                }.help("Contains the token. Paste it only into the app’s own settings.")
                            }
                            LabeledContent("Address", value: "http://127.0.0.1:\(port)/mcp")
                            if !settings.agentAddress.isEmpty {
                                LabeledContent("From another computer", value: "http://\(settings.agentAddress):\(port)/mcp")
                                LabeledContent("Connect an app there") {
                                    Button("Copy Its Settings") {
                                        let board = NSPasteboard.general
                                        board.prepareForNewContents(with: .currentHostOnly)
                                        board.setString(AppSettings.agentConfig(host: settings.agentAddress, port: port, token: settings.agentToken), forType: .string)
                                        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                                    }.help("Contains the token. Take it to the other computer yourself; it isn’t shared through the clipboard.")
                                }
                            }
                            DisclosureGroup("How to connect") {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("**Claude Code**\n1. Click Copy Command, paste it into Terminal and press Return.\n2. Start `claude` and type `/mcp`. “afterimage” should say connected.\n3. Ask something like “Use afterimage to tell me what I worked on today.”")
                                    Text("**Claude Desktop, Cursor and other apps**\n1. Click Copy Settings.\n2. Paste it into the app’s MCP settings file. If the file already lists servers, add just the “afterimage” part.\n3. Restart that app.")
                                    Text("**Good to know**\nAfterimage has to be open for an agent to connect. After New Token, connect again: in Terminal run `claude mcp remove afterimage`, then repeat the steps. The agent has five tools: activity, timeline, search, get_shot and get_image.")
                                }
                                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Button("New Token") { settings.newAgentToken() }.help("Cuts off any agent using the current one")
                        } else {
                            Text(model.agentProblem ?? "Starting…").foregroundStyle(.secondary)
                        }
                        // AIDEV-NOTE: privacy-critical. Used only once committed: a half-typed address is a different network.
                        LabeledContent("Also listen on") {
                            HStack {
                                TextField("This Mac only", text: $agentDraft).labelsHidden().frame(width: 200).autocorrectionDisabled()
                                    .onSubmit { settings.agentAddress = agentDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
                                if agentDraft.trimmingCharacters(in: .whitespacesAndNewlines) != settings.agentAddress {
                                    Button("Use") { settings.agentAddress = agentDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
                                }
                            }
                        }
                        Text("One of this Mac’s own addresses on your network, such as its Tailscale address (100.x.x.x) or 192.168.x.x. Agents on other computers can then connect with the token. The connection isn’t encrypted by Afterimage: over Tailscale it is protected, on ordinary Wi-Fi others on the network could read it, and that includes any other network that gives this Mac the same address. Public addresses are refused.").font(.callout).foregroundStyle(.secondary)
                        Text("An agent can search and read everything saved here, pictures included, and can’t change or delete anything. Secrets are already hidden, but if the agent runs in the cloud, what it reads leaves this Mac.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Keeps every request to LM Studio and its answer for a week, with secrets removed, along with each decision to take a picture or not. Turning it off deletes the log.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: model.status?.lm == .ready) {
            models = (try? await Task.detached { [e = model.engine] in try e.models() }.value) ?? []
        }
        .onChange(of: settings.model) { Task { await model.probe() } }
        .onChange(of: settings.port) { Task { await model.probe() } }
        .onChange(of: settings.lmHost) { Task { await model.probe() } }
        .onAppear { hostDraft = settings.lmHost; agentDraft = settings.agentAddress }
    }
}

private extension View {
    func labelsHidden(_ hide: Bool) -> some View { Group { if hide { labelsHidden() } else { self } } }
}

private struct StorageSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    /// A stricter limit waits here until the person has seen what it would remove.
    @State private var pending: (days: Int, gb: Int, count: UInt64)?

    var body: some View {
        Form {
            Section {
                LabeledContent("Pictures", value: model.stats.count.formatted())
                LabeledContent("Space used", value: Words.bytes(model.stats.bytes))
                if let o = model.stats.oldest {
                    LabeledContent("Going back to", value: Date(timeIntervalSince1970: Double(o) / 1000).formatted(date: .abbreviated, time: .omitted))
                }
            }
            Section {
                Picker("Keep pictures for", selection: limit(\.keepDays)) {
                    Text("1 day").tag(1)
                    Text("1 week").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("1 year").tag(365)
                    Text("Forever").tag(0)
                }
                Picker("Use at most", selection: limit(\.keepGB)) {
                    Text("5 GB").tag(5)
                    Text("10 GB").tag(10)
                    Text("20 GB").tag(20)
                    Text("50 GB").tag(50)
                    Text("100 GB").tag(100)
                    Text("No limit").tag(0)
                }
            } footer: { Text("The oldest go first. Pictures you keep are never removed automatically and don’t count toward the limit.").foregroundStyle(.secondary) }
            Section {
                Button("Forget Everything…", role: .destructive) { model.confirmForget = .init(title: "everything", seconds: nil); NSApp.activate() }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove \(Words.count(Int(pending?.count ?? 0), "picture", "pictures")) now?", isPresented: .init(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Remove", role: .destructive) { if let p = pending { apply(p.days, p.gb) } }
        } message: { Text("They’re outside the new limit. This can’t be undone.") }
    }

    private func limit(_ key: ReferenceWritableKeyPath<AppSettings, Int>) -> Binding<Int> {
        Binding { settings[keyPath: key] } set: { v in
            let days = key == \.keepDays ? v : settings.keepDays
            let gb = key == \.keepGB ? v : settings.keepGB
            Task {
                let n = (try? await Task.detached { [e = model.engine] in try e.wouldExpire(maxAgeDays: UInt32(days), maxBytes: UInt64(gb) * 1_000_000_000) }.value) ?? 0
                if n > 0 { pending = (days, gb, n) } else { apply(days, gb) }
            }
        }
    }
    private func apply(_ days: Int, _ gb: Int) {
        settings.keepDays = days
        settings.keepGB = gb
        let c = settings.config
        Task {
            _ = try? await Task.detached { [e = model.engine] in e.setConfig(config: c); return try e.applyRetention() }.value
            model.reload()
        }
    }
}

/// Connects browsers to the extension that tells Afterimage where secret fields are.
private struct BrowserSection: View {
    @Environment(AppModel.self) private var model
    @State private var link = BrowserLink()
    @State private var heard: Set<String> = []
    @State private var changed = 0
    @State private var problem: String?

    var body: some View {
        let browsers = link.browsers.filter(\.installed)
        Section {
            if browsers.isEmpty { Text("No supported browser found.").foregroundStyle(.secondary) }
            ForEach(browsers) { b in
                let connected = changed >= 0 && link.isConnected(b)
                HStack {
                    AppIcon(bundleId: b.bundleId, size: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b.name)
                        Text(heard.contains(b.bundleId) ? "Connected" : connected ? "Now add the extension in \(b.name)" : "Not connected").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if connected {
                        Button("Show Extension") { NSWorkspace.shared.activateFileViewerSelecting([BrowserLink.extensionFolder(gecko: link.isGecko(b))]) }
                        Button("Disconnect") { act { try link.disconnect(b) } }
                    } else {
                        Button("Connect") { act { try link.connect(b) } }
                    }
                }
            }
            if let p = problem { Text(p).foregroundStyle(.red) }
        } header: { Text("Browser Extension") } footer: {
            Text("The extension tells Afterimage where password, card and account boxes are, including ones inside a page, so only those are frosted. It sends places, never what’s typed, and only to this Mac. After connecting, open the browser’s extensions page, turn on Developer mode, choose Load unpacked and pick the folder shown.").foregroundStyle(.secondary)
        }
        .task {
            while !Task.isCancelled {
                let running = browsers.flatMap { b in NSRunningApplication.runningApplications(withBundleIdentifier: b.bundleId).map { (b.bundleId, $0.processIdentifier) } }
                heard = await Task.detached { [e = model.engine] in Set(running.filter { e.extensionHeard(pid: $0.1) }.map(\.0)) }.value
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
    private func act(_ f: () throws -> Void) {
        do { try f(); problem = nil } catch { problem = error.localizedDescription }
        changed += 1
    }
}

/// The hours, Wi-Fi networks and places recording is kept to.
struct RecordWhenSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(Recorder.self) private var recorder
    @State private var placeName = ""

    private var here: Whereabouts { recorder.whereabouts }
    private var hereNetwork: String? { if case .known(let n?) = here.network, !n.isEmpty { n } else { nil } }

    var body: some View {
        @Bindable var settings = settings
        let rules = settings.recordWhen
        Section {
            if rules.unreadable {
                LabeledContent("These rules couldn’t be read, so nothing is being recorded") {
                    Button("Start Over") { settings.recordWhen = RecordWhen() }
                }
            } else {
                choices
            }
        } header: {
            Text("When to record")
        } footer: {
            Text("Outside these, Afterimage takes no pictures and keeps no log, as if paused. Every rule you switch on has to agree, and when Afterimage can’t tell which network or place this is, it doesn’t record. macOS gives a network’s name only to apps allowed Location Services. For places, macOS works out where this Mac is with Apple’s location service; Afterimage keeps the places you add in its settings on this Mac and sends them nowhere.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var choices: some View {
        @Bindable var settings = settings
        let rules = settings.recordWhen
        Group {
            Toggle("Only at certain hours", isOn: $settings.recordWhen.hours)
            if rules.hours {
                LabeledContent("On") {
                    HStack(spacing: 4) {
                        ForEach(Self.week, id: \.self) { d in
                            Toggle(Calendar.current.veryShortWeekdaySymbols[d - 1], isOn: Binding(
                                get: { rules.days.contains(d) },
                                set: { if $0 { settings.recordWhen.days.insert(d) } else { settings.recordWhen.days.remove(d) } }))
                                .toggleStyle(.button).help(Calendar.current.weekdaySymbols[d - 1])
                        }
                    }
                }
                DatePicker("From", selection: minutes(\.from), displayedComponents: .hourAndMinute)
                DatePicker("To", selection: minutes(\.to), displayedComponents: .hourAndMinute)
                if rules.days.isEmpty { Text("No day is chosen, so nothing is recorded.").foregroundStyle(.secondary) }
            }
            Picker("Wi-Fi", selection: $settings.recordWhen.wifi) {
                Text("Record on any network").tag(RecordWhen.Mode.anywhere)
                Text("Record everywhere except the networks listed").tag(RecordWhen.Mode.except)
                Text("Record only on the networks listed").tag(RecordWhen.Mode.only)
            }
            if rules.needsNetwork {
                LabeledContent(rules.wifi == .except ? "Never record on" : "Record only on") {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(rules.networks, id: \.self) { n in
                            HStack(spacing: 6) {
                                Text(n)
                                Button("Remove", systemImage: "minus.circle") { settings.recordWhen.networks.removeAll { $0 == n } }.buttonStyle(.borderless).labelStyle(.iconOnly)
                            }
                        }
                        if let n = hereNetwork, !rules.networks.contains(n) {
                            Button("Add “\(n)”") { settings.recordWhen.networks.append(n) }
                        } else if here.allowed && hereNetwork == nil {
                            Text("This Mac isn’t on a Wi-Fi network").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if rules.wifi == .only && rules.networks.isEmpty { Text("No network is listed, so nothing is recorded.").foregroundStyle(.secondary) }
            Picker("Places", selection: $settings.recordWhen.place) {
                Text("Record anywhere").tag(RecordWhen.Mode.anywhere)
                Text("Record everywhere except the places listed").tag(RecordWhen.Mode.except)
                Text("Record only at the places listed").tag(RecordWhen.Mode.only)
            }
            if rules.needsPlace {
                ForEach(rules.places) { p in
                    LabeledContent(p.name) {
                        HStack(spacing: 6) {
                            Picker("Within", selection: Binding(
                                get: { p.radius },
                                set: { r in if let i = settings.recordWhen.places.firstIndex(where: { $0.id == p.id }) { settings.recordWhen.places[i].radius = r } })) {
                                ForEach(Self.radii(including: p.radius), id: \.self) { Text("Within \(Int($0)) m").tag($0) }
                            }.labelsHidden().fixedSize()
                            Button("Remove", systemImage: "minus.circle") { settings.recordWhen.places.removeAll { $0.id == p.id } }.buttonStyle(.borderless).labelStyle(.iconOnly)
                        }
                    }
                }
                if case .known(let spot) = here.place {
                    LabeledContent("Where this Mac is now") {
                        HStack(spacing: 6) {
                            TextField("Name", text: $placeName, prompt: Text("Office")).labelsHidden().frame(width: 140)
                            Button("Add") {
                                let name = placeName.trimmingCharacters(in: .whitespaces)
                                settings.recordWhen.places.append(AfterimageKit.Place(name: name.isEmpty ? "Place \(rules.places.count + 1)" : name, spot: spot, radius: Self.radius(for: here.accuracy)))
                                placeName = ""
                            }
                        }
                    }
                } else if here.allowed {
                    Text("Finding where this Mac is…").foregroundStyle(.secondary)
                }
            }
            if rules.place == .only && rules.places.isEmpty { Text("No place is listed, so nothing is recorded.").foregroundStyle(.secondary) }
            if (rules.needsNetwork || rules.needsPlace) && !here.allowed {
                LabeledContent(here.refused ? "Location Services is off for Afterimage" : "Afterimage needs Location Services for this") {
                    if here.refused {
                        Button("Open Settings…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!) }
                    } else {
                        Button("Ask…") { here.ask() }
                    }
                }
            }
        }
    }

    /// Monday first.
    static let week = [2, 3, 4, 5, 6, 7, 1]
    static func radius(for accuracy: Double) -> Double { [200.0, 500, 1000, 2000].first { $0 >= accuracy * 2 } ?? 2000 }
    static func radii(including r: Double) -> [Double] { Array(Set([100.0, 200, 500, 1000, 2000, r])).sorted() }

    private func minutes(_ k: WritableKeyPath<RecordWhen, Int>) -> Binding<Date> {
        Binding(
            get: { let m = settings.recordWhen[keyPath: k]; return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date() },
            set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); settings.recordWhen[keyPath: k] = (c.hour ?? 0) * 60 + (c.minute ?? 0) })
    }
}

/// Apps that hold the microphone all the time, which the activity log shouldn't take for a call.
struct ListeningApps: View {
    @Environment(AppSettings.self) private var settings
    @State private var using: [String] = []

    var body: some View {
        LabeledContent("Not a call when listening") {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(settings.alwaysListening, id: \.self) { b in
                    HStack(spacing: 6) {
                        Text(Self.name(b))
                        Button("Remove", systemImage: "minus.circle") { settings.alwaysListening.removeAll { $0 == b } }.buttonStyle(.borderless).labelStyle(.iconOnly)
                    }
                }
                Menu(using.isEmpty ? "Nothing is using the microphone" : "Add an App Using the Microphone Now") {
                    ForEach(using, id: \.self) { b in Button(Self.name(b)) { settings.alwaysListening.append(b) } }
                }
                .disabled(using.isEmpty).fixedSize()
            }
        }
        .help("A dictation or note-taking app that always listens would otherwise make every minute look like a call")
        .task {
            while !Task.isCancelled {
                let mic = await Task.detached { Presence.micUsers() }.value
                using = mic.filter { !$0.isEmpty && !settings.alwaysListening.contains($0) && $0 != Bundle.main.bundleIdentifier }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    static func name(_ bundle: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundle
    }
}
