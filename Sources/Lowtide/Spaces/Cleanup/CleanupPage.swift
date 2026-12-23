import LowtideKit
import SwiftUI
import UniformTypeIdentifiers

/// Cleanup: space a developer can take back. Two views: caches and build
/// files (package and tool caches, Xcode, project build folders, Docker),
/// and Downloads and installers.
struct CleanupPage: View {
    enum Tab: String { case caches, downloads }
    @AppStorage("cleanup.tab") private var tab: Tab = .caches

    var body: some View {
        switch tab {
        case .caches: CachesView(tabs: tabs)
        case .downloads: DownloadsView(tabs: tabs)
        }
    }

    private var tabs: some View {
        Segmented($tab, [(.caches, "Caches and build files"), (.downloads, "Downloads")])
    }
}

private struct CachesView<Tabs: View>: View {
    enum Scope: String, CaseIterable {
        case all, projects, caches, xcode, docker
        var label: String {
            switch self {
            case .all: "Everything"
            case .projects: "Projects"
            case .caches: "Caches"
            case .xcode: "Xcode"
            case .docker: "Docker"
            }
        }
    }

    enum Narrow: String, CaseIterable {
        case any, safe, stale, large
        var label: String {
            switch self {
            case .any: "Any"
            case .safe: "Safe only"
            case .stale: "Unused projects"
            case .large: "Over 1 GB"
            }
        }
    }

    @Environment(\.palette) private var palette
    var store = CleanupStore.shared
    var settings = CleanupSettings.shared
    let tabs: Tabs
    @State private var scope: Scope = .all
    @State private var narrow: Narrow = .any
    @State private var search = ""
    @State private var confirm: ConfirmRequest?
    /// The hero's own Clean button is on screen: the bar would repeat it.
    @State private var heroShown = true

    static var groups: [(group: Reclaimable.Group, title: String, noun: String)] {
        [(.projects, "Project build folders", "build folder"), (.caches, "Package and tool caches", "cache"), (.xcode, "Xcode", "Xcode item")]
    }

    private func matches(_ item: Reclaimable, _ needle: String) -> Bool {
        guard scope == .all || scope.rawValue == item.group.rawValue else { return false }
        // Measured and empty: nothing to show or do.
        if item.bytes == 0, store.state(item.id) == .idle, !store.unsized.contains(item.id) { return false }
        let narrowed = switch narrow {
        case .any: true
        case .safe: item.safety == .safe
        case .stale: item.group == .projects && item.isStale()
        case .large: (item.bytes ?? 0) >= 1_000_000_000
        }
        return narrowed && (needle.isEmpty || "\(item.name) \(item.project ?? "") \(item.path)".lowercased().contains(needle))
    }

    var body: some View {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = store.all.filter { matches($0, needle) }
        // Only what's on screen gets cleaned: a filter hides, it doesn't select.
        let targets = visible.filter { store.checks.has($0.id) && $0.bytes != 0 }
        let bytes = targets.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let ready = !targets.isEmpty && !targets.contains { store.unsized.contains($0.id) }
        let (title, detail) = headline(selected: bytes)
        PageScaffold {
            PageHero(title, detail: detail, art: "cleanup") {
                HStack(spacing: Space.sm) {
                    if store.cleaning || store.freed == 0 || !targets.isEmpty {
                        cleanButton(targets, bytes: bytes, ready: ready, size: .large)
                    }
                    Button { store.rescan() } label: { Label("Measure again", systemImage: "arrow.clockwise") }
                        .buttonStyle(.lowtide(.quiet, size: .large))
                        .disabled(store.scanning || store.cleaning)
                }
                .onScrollVisibilityChange(threshold: 0.5) { heroShown = $0 }
            }
        } content: {
            DiskStrip(disk: store.disk, parts: Self.groups.map { group in
                (group.title, targets.filter { $0.group == group.group }.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) })
            })
            PageToolbar {
                tabs
            } trailing: {
                if scope != .all { Clean.Chip(scope.label, symbol: "xmark", on: true) { scope = .all } }
                if narrow != .any { Clean.Chip(narrow.label, symbol: "xmark", on: true) { narrow = .any } }
                FilterField(text: $search, prompt: "Name or path")
                IconMenu("line.3.horizontal.decrease", help: "Filter") {
                    Picker("Show", selection: $scope) { ForEach(Scope.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.inline)
                    Picker("Only", selection: $narrow) { ForEach(Narrow.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.inline)
                }
            }
            groups(visible: visible)
            if scope == .all || scope == .docker, narrow == .any {
                DockerPanel(search: search)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let shown = !heroShown && !targets.isEmpty
            SelectionBar(count: shown ? targets.count : 0, noun: "place", clear: { store.checks.set(targets.map(\.id), on: false) }) {
                cleanButton(targets, bytes: bytes, ready: ready, size: .small)
            }
            .frame(maxWidth: 560).padding(shown ? Space.lg : 0)
            .animation(Motion.spring, value: shown)
        }
        .confirmation($confirm)
        .task {
            store.start()
            // Here, not in the panel: it's empty until Docker has answered.
            DockerStore.shared.start()
            while !Task.isCancelled {
                await store.refreshDisk()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func cleanButton(_ targets: [Reclaimable], bytes: Int64, ready: Bool, size: LowtideButtonStyle.Size) -> some View {
        Button { confirm = request(targets) } label: {
            HStack(spacing: 6) {
                if store.cleaning { ProgressView().controlSize(size == .large ? .small : .mini) }
                Text(store.cleaning ? "Cleaning" : ready ? "Clean \(LowtideFormat.bytes(bytes))" : targets.isEmpty ? "Clean" : "Measuring")
                    .contentTransition(.numericText())
            }
        }
        .buttonStyle(.lowtide(.primary, size: size))
        .disabled(!ready || store.cleaning)
    }

    @ViewBuilder
    private func groups(visible: [Reclaimable]) -> some View {
        if store.all.isEmpty, store.scanning {
            SkeletonRows(count: 7, rowHeight: 48).card()
        } else if visible.isEmpty, !store.all.isEmpty, scope != .docker {
            EmptyState("Nothing matches", symbol: "line.3.horizontal.decrease") {
                Button("Show everything") {
                    scope = .all
                    narrow = .any
                    search = ""
                }
                .buttonStyle(.secondary)
            }
            .frame(minHeight: 240)
        } else {
            ForEach(Self.groups.filter { scope == .all || scope.rawValue == $0.group.rawValue }, id: \.group) { group in
                let items = visible.filter { $0.group == group.group }
                let projects = group.group == .projects
                if projects ? narrow != .large || !items.isEmpty : !items.isEmpty {
                    PlaceGroup(title: group.title, items: items, scanning: projects ? store.scanningProjects : store.scanningCaches,
                               store: store, clean: { confirm = request([$0]) }) {
                        if projects { ProjectFolders(store: store, settings: settings) }
                    }
                }
            }
        }
    }

    private func request(_ targets: [Reclaimable]) -> ConfirmRequest {
        let bytes = targets.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let counts = Self.groups.compactMap { group -> String? in
            let n = targets.filter { $0.group == group.group }.count
            return n > 0 ? LowtideFormat.count(n, group.noun) : nil
        }
        let review = targets.filter { $0.safety == .review }
        let name = targets.count == 1 ? targets[0].project.map { "\(Clean.shown($0, "this project"))’s \(targets[0].name)" } ?? targets[0].name
            : LowtideFormat.count(targets.count, "place")
        return ConfirmRequest(
            title: "Clean \(name)?",
            message: (targets.count == 1 ? "\(targets[0].action)." : "\(counts.formatted(.list(type: .and))). Tools download or build it again when they need it.")
                + (review.isEmpty || targets.count == 1 ? "" : " Look twice at \(appsNames(review.map(\.name)))."),
            confirm: "Clean \(LowtideFormat.bytes(bytes))", destructive: false) {
                store.clean(targets.map(\.id))
            }
    }

    /// The hero's sentence and detail, from what the scans and cleans did.
    private func headline(selected: Int64) -> (String, String?) {
        let waiting = store.waiting
        let total = waiting.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let docker = DockerStore.shared.inventory?.unusedImageBytes ?? 0
        if store.cleaning { return ("\(LowtideFormat.bytes(store.freed)) freed so far", "You can keep working") }
        if store.freed > 0, selected == 0 { return ("\(LowtideFormat.bytes(store.freed)) freed", total > 0 ? "\(LowtideFormat.bytes(total)) more if you need it" : nil) }
        if store.counting || (waiting.isEmpty && !store.scannedCaches) {
            let left = waiting.filter { store.unsized.contains($0.id) }.count
            return (total > 0 ? "\(LowtideFormat.bytes(total)) so far" : "Measuring",
                    waiting.isEmpty ? "Looking through caches and projects" : "\(waiting.count - left) of \(LowtideFormat.count(waiting.count, "place")) measured")
        }
        if total == 0 { return ("Nothing to clean", "No caches or build folders worth removing") }
        if store.safeBytes == 0 { return ("\(LowtideFormat.bytes(total)) to look through", "\(LowtideFormat.count(waiting.count, "place")), none cleared for you") }
        return ("\(LowtideFormat.bytes(store.safeBytes)) you can safely remove",
                "\(LowtideFormat.bytes(total)) in \(LowtideFormat.count(waiting.count, "place"))" + (docker > 0 ? ", and \(LowtideFormat.bytes(docker)) of unused Docker images" : ""))
    }
}

/// The disk, and what cleaning gives back: what's ticked lights up at the
/// edge of the used part, and the free number after it follows.
private struct DiskStrip: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let disk: (available: Int64, total: Int64)?
    /// What's ticked, by group.
    let parts: [(name: String, bytes: Int64)]

    var body: some View {
        if let disk, disk.total > 0 {
            let used = disk.total - disk.available
            let back = min(parts.reduce(0) { $0 + $1.bytes }, used)
            let low = Double(disk.available) / Double(disk.total) < 0.1
            VStack(alignment: .leading, spacing: Space.sm) {
                GeometryReader { geo in
                    let unit = geo.size.width / Double(disk.total)
                    HStack(spacing: 2) {
                        Rectangle().fill(palette.ink4.opacity(0.55).color).frame(width: max(0, Double(used - back) * unit))
                        ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                            if part.bytes > 0 {
                                Rectangle().fill(tone(index).color)
                                    .overlay { LinearGradient(colors: [palette.edgeTop.opacity(0.22).color, .clear], startPoint: .top, endPoint: .bottom) }
                                    .frame(width: max(3, Double(part.bytes) * unit))
                            }
                        }
                        Rectangle().fill(palette.fill.color)
                    }
                    .clipShape(.rect(cornerRadius: Radius.md, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Radius.md, style: .continuous).strokeBorder(palette.edge) }
                    .animation(Motion.slow, value: back)
                }
                .frame(height: 26)
                .accessibilityElement()
                .accessibilityLabel("Disk")
                .accessibilityValue("\(LowtideFormat.bytes(disk.available)) free of \(LowtideFormat.bytes(disk.total))")
                HStack(spacing: Space.lg) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                        if part.bytes > 0 {
                            HStack(spacing: 6) {
                                Circle().fill(tone(index).color).frame(width: 7, height: 7)
                                Text(part.name).foregroundStyle(palette.ink3.color)
                                Text(LowtideFormat.bytes(part.bytes)).foregroundStyle(palette.ink2.color).contentTransition(.numericText())
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        Text("\(LowtideFormat.bytes(disk.available)) free").foregroundStyle((low ? palette.warn : palette.ink2).color)
                        if back > 0 {
                            Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(palette.ink4.color).accessibilityLabel("then")
                            Text(LowtideFormat.bytes(disk.available + back)).foregroundStyle(palette.ink.color).contentTransition(.numericText())
                        }
                    }
                }
                .font(.ui(.xs)).monospacedDigit().lineLimit(1)
            }
        } else {
            Color.clear.frame(height: 50)
        }
    }

    private func tone(_ index: Int) -> ColorValue { palette.place(hue + [0, 28, 56][min(index, 2)]).opacity([0.95, 0.75, 0.6][min(index, 2)]) }
}

/// One group of places: its box, name and size, then its rows.
private struct PlaceGroup<Extra: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    let items: [Reclaimable]
    let scanning: Bool
    @Bindable var store: CleanupStore
    let clean: (Reclaimable) -> Void
    @ViewBuilder let extra: Extra
    @State private var limit = 40

    var body: some View {
        let ids = items.filter { $0.bytes != 0 }.map(\.id)
        let on = ids.count(where: store.checks.has)
        let biggest = items.first?.bytes ?? 0
        LazyVStack(spacing: 0) {
            HStack(spacing: Space.md) {
                Checkbox(store.checks.state(of: ids), label: "Select all in \(title)", enabled: !ids.isEmpty) {
                    store.checks.set(ids, on: store.checks.state(of: ids) != .on)
                }
                Text(title).font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                if !ids.isEmpty {
                    Text(on > 0 ? "\(on) of \(ids.count)" : "\(ids.count)").font(.ui(.xs)).foregroundStyle(palette.ink3.color).contentTransition(.numericText())
                }
                Spacer(minLength: Space.sm)
                if scanning { ProgressView().controlSize(.mini) }
                Text(items.isEmpty ? "" : LowtideFormat.bytes(items.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }))
                    .font(.mono(.xs)).foregroundStyle(palette.ink2.color).contentTransition(.numericText())
            }
            .monospacedDigit()
            .padding(.leading, Space.sm).padding(.trailing, Space.lg)
            .frame(height: 44)
            extra
            ForEach(items.prefix(limit)) { item in
                Hairline(inset: 42)
                PlaceRow(item: item, state: store.state(item.id), checked: store.checks.has(item.id), biggest: biggest, clean: { clean(item) }) {
                    store.checks.toggle(item.id, in: ids)
                }
            }
            if items.count > limit {
                Hairline(inset: 42)
                Button("Show \(items.count - limit) smaller") { limit = .max }.buttonStyle(.lowtide(.quiet, size: .small)).padding(Space.sm)
            }
        }
        .card()
    }
}

private struct PlaceRow: View {
    @Environment(\.palette) private var palette
    let item: Reclaimable
    let state: CleanupStore.ItemState
    let checked: Bool
    let biggest: Int64
    let clean: () -> Void
    let onCheck: () -> Void

    private var cleaned: Bool { if case .cleaned = state { true } else { false } }

    var body: some View {
        Clean.CheckRow(checked: checked, disabled: state == .cleaning || cleaned || item.bytes == 0,
                       label: "Select \(item.project.map { Clean.shown($0, "project") } ?? item.name)", onCheck: onCheck) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.sm) {
                    if let project = item.project {
                        Text(project).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).privacyBlur()
                        Text(item.name).font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                    } else {
                        Text(item.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                    }
                    if item.safety == .review { Badge("Review", tone: .warn) }
                }
                .lineLimit(1)
                if case .failed(let error) = state {
                    Text(error.masked).font(.ui(.xs)).foregroundStyle(palette.bad.color).lineLimit(2).textSelection(.enabled)
                } else if item.project != nil {
                    Text(Clean.tilde(item.path)).font(.mono(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.middle).privacyBlur()
                } else {
                    Text(item.description).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                }
            }
            .padding(.vertical, 6)
            Spacer(minLength: Space.sm)
            if let last = item.lastActive {
                Text(Clean.relative(last, "Used")).font(.ui(.xs)).foregroundStyle((item.isStale() ? palette.ink2 : palette.ink4).color).lineLimit(1)
                    .frame(width: 118, alignment: .trailing)
            }
            Clean.Share(cleaned ? 0 : item.bytes, of: biggest, quiet: !checked).frame(width: 84)
            size.frame(width: 92, alignment: .trailing)
        } menu: {
            Button("Clean This…", action: clean).disabled(state == .cleaning || cleaned || (item.bytes ?? 0) == 0)
            Divider()
            PathMenu(item.path, onTrash: nil) {
                Button("Open in Space Lens") { LensStore.shared.show(item.path) }
            }
        }
        .help(Clean.hint(item.action))
        .opacity(cleaned ? 0.55 : 1)
    }

    @ViewBuilder private var size: some View {
        switch state {
        case .cleaning: ProgressView().controlSize(.mini)
        case .cleaned(let bytes):
            Label(LowtideFormat.bytes(bytes), systemImage: "checkmark").font(.mono(.xs)).foregroundStyle(palette.ok.color).accessibilityLabel("Freed \(LowtideFormat.bytes(bytes))")
        case .failed: Text("Failed").font(.ui(.xs)).foregroundStyle(palette.bad.color)
        case .idle: Clean.SizeLabel(bytes: item.bytes, strong: checked, measuring: item.bytes == nil)
        }
    }
}

/// The folders searched for build output: chips to remove, and one to add
/// (picked, or dropped from Finder).
private struct ProjectFolders: View {
    @Environment(\.palette) private var palette
    let store: CleanupStore
    let settings: CleanupSettings
    @State private var targeted = false

    var body: some View {
        let roots = settings.roots ?? []
        FlowLayout(spacing: 6) {
            ForEach(roots, id: \.self) { root in Folder(path: root) { store.removeRoot(root) } }
            Clean.Chip(roots.isEmpty ? "Add a project folder" : "Add", symbol: "plus", on: targeted) {
                if let path = CleanupSettings.chooseFolder(prompt: "Look Here") { store.addRoot(path) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Under the group's name, past its checkbox.
        .padding(.leading, 42).padding(.trailing, Space.lg).padding(.bottom, Space.md)
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.map(\.path).filter(CleanupFS.isFolder)
            folders.forEach(store.addRoot)
            return !folders.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private struct Folder: View {
        @Environment(\.palette) private var palette
        @State private var hovering = false
        let path: String
        let remove: () -> Void

        var body: some View {
            HStack(spacing: 5) {
                Image(systemName: "folder").font(.system(size: 9, weight: .medium)).foregroundStyle(palette.ink4.color)
                Text(Clean.tilde(path)).font(.ui(.xs)).foregroundStyle(palette.ink2.color).lineLimit(1).truncationMode(.middle).privacyBlur()
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle((hovering ? palette.ink2 : palette.ink4).color)
                        .frame(width: 18, height: 24).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop looking in \(Clean.shown(CleanupFS.name(path), "this folder"))")
            }
            .padding(.leading, 11).padding(.trailing, 5)
            .frame(height: 24)
            .background((hovering ? palette.selected : palette.fill).color, in: .capsule)
            .onHover { hovering = $0 }
            .contextMenu { PathMenu(path) }
        }
    }
}
