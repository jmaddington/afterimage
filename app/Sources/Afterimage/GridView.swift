import AfterimageEngine
import AfterimageKit
import SwiftUI

struct GridView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    private let columns = [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 18)]

    var body: some View {
        if model.loaded && model.shots.isEmpty && model.waiting.isEmpty {
            empty
        } else {
            GeometryReader { g in
            ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 22, pinnedViews: []) {
                    if model.isSearching {
                        ForEach(model.shots) { cell($0) }
                    } else {
                        if !model.waiting.isEmpty {
                            Section {
                                ForEach(model.waiting, id: \.name) { WaitingCell(shot: $0) }
                            } header: { waitingHeader }
                        }
                        ForEach(model.groups) { g in
                            Section {
                                ForEach(g.shots) { cell($0) }
                            } header: {
                                Text(Words.day(g.id)).font(.title2.weight(.semibold)).padding(.top, 10)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 16)
            }
            .background { Color.clear.contentShape(.rect).onTapGesture { model.selection = []; focused = true } }
            // Edit > Select All reaches whatever has focus.
            .focusable().focusEffectDisabled().focused($focused)
            .onCommand(#selector(NSResponder.selectAll(_:))) { model.selection = Set(model.shots.map(\.id)) }
            .onAppear { focused = true; model.perRow = perRow(g.size.width) }
            .onChange(of: g.size.width) { model.perRow = perRow(g.size.width) }
            .onChange(of: model.keyed) { if let id = model.selection.first { withAnimation(.smooth(duration: 0.15)) { proxy.scrollTo(id) } } }
            .onKeyPress(.leftArrow) { move(-1, proxy) }
            .onKeyPress(.rightArrow) { move(1, proxy) }
            .onKeyPress(.upArrow) { move(-perRow(g.size.width), proxy) }
            .onKeyPress(.downArrow) { move(perRow(g.size.width), proxy) }
            .onKeyPress(.return) { open() }
            .onKeyPress(.space) { open() }
            }
            }
        }
    }

    private var waitingHeader: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Not Checked for Secrets Yet", systemImage: "hourglass").font(.title2.weight(.semibold))
            Text("Set aside for the model. Only the built-in rules have hidden anything so far. These stay encrypted, out of search and away from agents until they are checked.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(.top, 10)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    /// How many pictures fit across, by the same arithmetic the grid uses.
    private func perRow(_ width: CGFloat) -> Int { max(1, Int((width - 48 + 18) / (230 + 18))) }
    private func move(_ n: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        model.moveSelection(by: n)
        if let id = model.selection.first { withAnimation(.smooth(duration: 0.15)) { proxy.scrollTo(id) } }
        return .handled
    }
    private func open() -> KeyPress.Result {
        guard model.selection.count == 1, let id = model.selection.first else { return .ignored }
        model.open = id
        return .handled
    }

    private func cell(_ s: Shot) -> some View {
        ShotCell(shot: s, selected: model.selection.contains(s.id), searching: model.isSearching)
            .id(s.id)
            .onTapGesture(count: 2) { model.selection = [s.id]; model.open = s.id }
            .simultaneousGesture(TapGesture().onEnded { select(s) })
            .contextMenu { ShotMenu(shot: s) }
            .accessibilityAddTraits(model.selection.contains(s.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.open = s.id }
            .onAppear { model.loadMore(after: s) }
    }

    private func select(_ s: Shot) {
        focused = true
        let f = NSEvent.modifierFlags
        if f.contains(.command) {
            model.selection.formSymmetricDifference([s.id])
        } else if f.contains(.shift), let anchor = model.shots.firstIndex(where: { model.selection.contains($0.id) }),
                  let here = model.shots.firstIndex(where: { $0.id == s.id }) {
            model.selection.formUnion(model.shots[min(anchor, here)...max(anchor, here)].map(\.id))
        } else {
            model.selection = [s.id]
        }
    }

    @ViewBuilder private var empty: some View {
        if model.isSearching {
            ContentUnavailableView.search(text: model.query)
        } else {
            switch model.place {
            case .kept: ContentUnavailableView("Nothing Kept", systemImage: "bookmark", description: Text("Keep a picture and it stays until you delete it."))
            case .hidden: ContentUnavailableView("No Secrets Found", systemImage: "eye.slash", description: Text("Pictures with something hidden will appear here."))
            default:
                if model.scope == .any {
                    ContentUnavailableView("Your day will appear here", systemImage: "circle.circle", description: Text("Afterimage takes a picture as you move between apps, windows and tabs."))
                } else {
                    ContentUnavailableView("Nothing from \(model.scope.rawValue.lowercased())", systemImage: "calendar")
                }
            }
        }
    }
}

struct ShotCell: View {
    let shot: Shot
    let selected: Bool
    let searching: Bool
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picture(path: shot.thumbPath, edge: 720)
                .aspectRatio(Double(max(shot.width, 1)) / Double(max(shot.height, 1)), contentMode: .fit)
                .clipShape(.rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)) }
                .overlay { if selected { RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 3).padding(-2) } }
                .shadow(color: .black.opacity(hover ? 0.22 : 0.1), radius: hover ? 12 : 5, y: hover ? 5 : 2)
                .overlay(alignment: .topTrailing) {
                    if shot.kept { Image(systemName: "bookmark.fill").font(.caption).padding(6).glassEffect(.regular, in: .circle).padding(7) }
                }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                AppIcon(bundleId: shot.moment.bundleId, size: 15).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                Text(headline).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 6)
                Text(when).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
            .font(.callout)
        }
        .contentShape(.rect)
        .onHover { hover = $0 }
        .animation(.smooth(duration: 0.18), value: hover)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shot.moment.appName), \(headline), \(shot.date.formatted(date: .abbreviated, time: .shortened))\(shot.regions.isEmpty ? "" : ", secrets hidden")")
        .help(shot.description.isEmpty ? headline : shot.description)
    }
    private var headline: String { shot.moment.windowTitle.isEmpty ? shot.moment.appName : shot.moment.windowTitle }
    private var when: String {
        searching && !Calendar.current.isDateInToday(shot.date)
            ? shot.date.formatted(.dateTime.month(.abbreviated).day()) : shot.date.formatted(date: .omitted, time: .shortened)
    }
}

struct ShotMenu: View {
    let shot: Shot
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    private var targets: Set<Int64> { model.selection.contains(shot.id) ? model.selection : [shot.id] }
    private var excluded: Bool { settings.excludedApps.contains(shot.moment.bundleId) }

    var body: some View {
        Button("Open") { model.selection = [shot.id]; model.open = shot.id }
        Button("Copy Picture") {
            if let i = NSImage(contentsOfFile: shot.path) { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([i]) }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: shot.path)]) }
        Divider()
        Button(shot.kept ? "Don’t Keep" : "Keep") { model.toggleKept(targets) }
        if !shot.moment.bundleId.isEmpty {
            Button(excluded ? "\(shot.moment.appName) Is Excluded" : "Never Capture \(shot.moment.appName)") { settings.excludedApps.append(shot.moment.bundleId) }.disabled(excluded)
        }
        if let h = URL(string: shot.moment.url)?.host() {
            let site = normalizeSite(raw: h)
            if let site { Button("Never Capture \(site)") { if !settings.excludedSites.contains(site) { settings.excludedSites.append(site) } } }
        }
        Divider()
        Button(targets.count == 1 ? "Delete…" : "Delete \(targets.count) Pictures…", role: .destructive) { model.askDelete(targets) }
    }
}

/// A picture still waiting for the model's secret check: looked at in memory, never opened, selected or searched.
struct WaitingCell: View {
    let shot: WaitingShot
    @Environment(AppModel.self) private var model
    @State private var look: WaitingLook?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                if let look {
                    Image(decorative: look.image, scale: 1).resizable().interpolation(.high)
                        .aspectRatio(Double(look.preview.width) / Double(max(look.preview.height, 1)), contentMode: .fit)
                } else {
                    Rectangle().fill(.quaternary).aspectRatio(16 / 10, contentMode: .fit)
                        .overlay { if failed { Image(systemName: "lock").foregroundStyle(.secondary) } else { ProgressView().controlSize(.small) } }
                }
            }
            .clipShape(.rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.orange.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
            .overlay(alignment: .bottomLeading) {
                Label("Not checked yet", systemImage: "hourglass").font(.caption.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 4).glassEffect(.regular, in: .capsule).padding(7)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let b = look?.preview.bundleId, !b.isEmpty { AppIcon(bundleId: b, size: 15).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 } }
                Text(headline).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 6)
                Text(date.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
            .font(.callout)
        }
        .task(id: shot.name) {
            look = await model.look(at: shot)
            failed = look == nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Not checked for secrets yet, \(headline), \(date.formatted(date: .abbreviated, time: .shortened))")
        .help("Waiting for the model to check it for secrets. Only the built-in rules have hidden anything so far. It isn't in search or shared with agents until it's checked.")
    }
    private var date: Date { Date(timeIntervalSince1970: Double(shot.takenAt) / 1000) }
    private var headline: String {
        guard let p = look?.preview else { return "Waiting" }
        return p.windowTitle.isEmpty ? p.appName : p.windowTitle
    }
}
