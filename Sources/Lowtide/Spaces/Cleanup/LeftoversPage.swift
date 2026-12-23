import LowtideKit
import SwiftUI

/// Leftovers: what deleted apps left, as files (with the footprint map of
/// each) and as permissions and start-up items.
struct LeftoversPage: View {
    enum Tab: String { case files, permissions }

    @Environment(\.palette) private var palette
    var store = LeftoversStore.shared
    @AppStorage("leftovers.tab") private var asked: Tab?
    @State private var chose = false

    var body: some View {
        // Opened from the sidebar: land where there's something to clean.
        let tab = asked ?? (store.leftovers.isEmpty && !(store.gone?.apps.isEmpty ?? true) ? .permissions : .files)
        let tabs = Segmented(Binding(get: { tab }, set: { asked = $0 }),
                             [(.files, "Files"), (.permissions, "Permissions")],
                             counts: [.files: store.leftovers.count, .permissions: store.gone?.apps.count ?? 0])
        Group {
            switch tab {
            case .files: LeftoverFiles(store: store, tabs: tabs)
            case .permissions: LeftoverPermissionsView(store: store, tabs: tabs)
            }
        }
        .task { store.startIfStale() }
    }
}

private struct LeftoverFiles<Tabs: View>: View {
    enum Sort: Hashable { case size, recent, name }

    @Environment(\.palette) private var palette
    @Bindable var store: LeftoversStore
    let tabs: Tabs
    @State private var query = ""
    @State private var sort: Sort = .size
    @State private var confirm: ConfirmRequest?

    private var visible: [Leftover] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return store.leftovers
            .filter { needle.isEmpty || "\($0.name) \($0.id)".lowercased().contains(needle) }
            .sorted { a, b in
                switch sort {
                case .name: a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                case .recent: (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
                case .size: (a.bytes ?? 0, b.name) > (b.bytes ?? 0, a.name)
                }
            }
    }

    private func bytes(_ list: [Leftover]) -> Int64 { list.compactMap(\.bytes).reduce(0, +) }

    var body: some View {
        let visible = self.visible
        let order = visible.map(\.id)
        let total = bytes(store.leftovers)
        let description = store.scanned == nil ? "Comparing your Library with the apps you have"
            : store.leftovers.isEmpty ? "Nothing left behind"
            : total == 0 ? "\(LowtideFormat.count(store.leftovers.count, "deleted app")) left files behind"
            : "\(LowtideFormat.count(store.leftovers.count, "deleted app")) left \(LowtideFormat.bytes(total))\(store.measuring.isEmpty ? "" : " so far")"
        VStack(spacing: 0) {
            PageHeader("Leftovers", description: description) { tabs } action: {
                IconButton("arrow.clockwise", help: store.scanning ? "Looking" : "Look again") { store.refresh(quiet: false) }.disabled(store.scanning)
            }
            if store.scanned != nil, store.leftovers.isEmpty {
                EmptyState("Nothing left behind", art: "cleanup", message: "Everything in your Library belongs to an app that’s here.").hairline(.top)
            } else {
                SplitList(query: $query, searchPrompt: "Search leftovers",
                          selectAll: visible.isEmpty ? nil : (store.checks.state(of: order), LowtideFormat.count(visible.count, "app") + (bytes(visible) > 0 ? " · \(LowtideFormat.bytes(bytes(visible)))" : ""),
                                                              { store.checks.set(order, on: store.checks.state(of: order) != .on) })) {
                    Segmented($sort, [(.size, "Largest"), (.recent, "Recent"), (.name, "Name")])
                } list: {
                    list(visible, order: order)
                } detail: {
                    detail(visible)
                }
            }
        }
        .confirmation($confirm)
        .modifier(Clean.Keys(space: nil, delete: {
            let chosen = visible.filter { store.checks.has($0.id) }
            if !chosen.isEmpty { confirm = request(chosen) }
        }))
        .onExitCommand { if store.selectedID != nil { close() } else { store.checks.clear() } }
    }

    private func close() { withAnimation(Motion.base) { store.selectedID = nil } }

    private func list(_ visible: [Leftover], order: [String]) -> some View {
        let chosen = visible.filter { store.checks.has($0.id) }
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(visible) { leftover in row(leftover, order: order) }
            }
            .padding(.vertical, Space.xs)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !chosen.isEmpty {
                SelectionBar(count: chosen.count, noun: "app", status: LowtideFormat.bytes(bytes(chosen)), clear: { store.checks.clear() }) {
                    Button("Move to Trash") { confirm = request(chosen) }.buttonStyle(.lowtide(.destructive, size: .small))
                }
                .padding(Space.sm)
            }
        }
        .overlay {
            if store.scanned == nil {
                SkeletonRows(count: 8, rowHeight: 44).frame(maxHeight: .infinity, alignment: .top)
            } else if visible.isEmpty {
                EmptyState("No matches", symbol: "magnifyingglass")
            }
        }
        .animation(Motion.spring, value: chosen.isEmpty)
    }

    private func row(_ leftover: Leftover, order: [String]) -> some View {
        SplitRow(checked: store.checks.has(leftover.id), checkLabel: "Select \(leftover.name)", selected: store.selectedID == leftover.id,
                 onCheck: { store.checks.toggle(leftover.id, in: order) },
                 onSelect: { withAnimation(Motion.base) { store.selectedID = leftover.id } }) {
            Clean.Tile(glyph: "leftovers", size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(leftover.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                Text(leftover.modified.map { Clean.relative($0) } ?? LowtideFormat.count(leftover.paths.count, "item"))
                    .font(.ui(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            }
            Spacer(minLength: Space.xs)
            Clean.SizeLabel(bytes: leftover.bytes, measuring: store.measuring.contains(leftover.id))
        }
        .help(leftover.modified.map { "Last changed \(LowtideFormat.ago($0))" } ?? "")
        .contextMenu { menu(leftover, order: order) }
    }

    @ViewBuilder private func menu(_ leftover: Leftover, order: [String]) -> some View {
        Button("Show in Finder") { Files.reveal(leftover.paths) }
        Button(leftover.byName ? "Copy Path" : "Copy Bundle ID") { Files.copy(leftover.byName ? leftover.paths[0] : leftover.id) }
        Divider()
        let targets = store.checks.targets(leftover.id, in: order)
        Button(targets.count > 1 ? "Move \(targets.count) Leftovers to Trash…" : "Move to Trash…", role: .destructive) {
            confirm = request(store.leftovers.filter { targets.contains($0.id) })
        }
    }

    @ViewBuilder private func detail(_ visible: [Leftover]) -> some View {
        if let leftover = store.leftovers.first(where: { $0.id == store.selectedID }) {
            let map = store.map(for: leftover)
            FootprintMap(model: map, name: "what \(leftover.name) left", onRemoved: { result, bytes in
                Clean.Removal.report(moved: result.removed.count, bytes: bytes,
                                     refused: result.failed.map { (Clean.shown(CleanupFS.name($0.path), "An item"), $0.reason) },
                                     undo: result.undo, restored: { map.reload() })
                if leftover.paths.allSatisfy({ result.removed.contains($0) || !CleanupFS.exists($0) }) { store.forget([leftover.id]) }
            }, onClose: close) {
                HStack(alignment: .center, spacing: Space.lg) {
                    Clean.Tile(glyph: "leftovers", size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(leftover.name).font(.title(.lg)).foregroundStyle(palette.ink.color).lineLimit(1)
                        Text(leftover.byName ? "No app goes by this name" : leftover.id)
                            .font(leftover.byName ? .ui(.xs) : .mono(.xxs)).foregroundStyle(palette.ink3.color).textSelection(.enabled)
                        if let modified = leftover.modified {
                            Text("Last changed \(modified.formatted(date: .long, time: .omitted))").font(.ui(.xs)).foregroundStyle(palette.ink4.color)
                        }
                    }
                }
            }
            .id(leftover.id)
            .transition(.opacity)
        } else if store.scanned == nil || (bytes(visible) == 0 && !store.measuring.isEmpty) {
            SpaceMapSkeleton().padding(Space.lg)
        } else if !visible.isEmpty {
            overview(visible).transition(.opacity)
        } else {
            Color.clear
        }
    }

    /// Every deleted app by what it left, and the one action for all.
    private func overview(_ visible: [Leftover]) -> some View {
        let biggest = Double(max(visible.compactMap(\.bytes).max() ?? 1, 1))
        let floor = biggest * 0.002
        let tiles = visible.prefix(80).map { leftover in
            MapTile(id: leftover.id, name: leftover.name, bytes: leftover.bytes, weight: max(Double(leftover.bytes ?? 0), floor),
                    look: store.checks.has(leftover.id) ? .chosen : .lit((Double(leftover.bytes ?? 0) / biggest).squareRoot()),
                    path: leftover.paths.first, live: store.measuring.contains(leftover.id),
                    note: leftover.modified.map { "Last changed \(LowtideFormat.ago($0))" })
        }
        return VStack(alignment: .leading, spacing: Space.lg) {
            HStack(alignment: .center, spacing: Space.md) {
                Text(LowtideFormat.bytes(bytes(visible))).font(.title(.display)).tracking(-1).monospacedDigit().foregroundStyle(palette.ink.color)
                    .contentTransition(.numericText()).lineLimit(1).fixedSize()
                Text("from \(LowtideFormat.count(visible.count, "deleted app"))").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                    .lineLimit(2)
                Spacer(minLength: Space.sm)
                Button("Remove all") { confirm = request(visible) }.buttonStyle(.secondary).fixedSize().disabled(store.scanning)
            }
            SpaceMap(Array(tiles), caption: "Pick one to see its files") { tile, _ in
                if NSEvent.modifierFlags.contains(.command) {
                    store.checks.toggle(tile.id, in: visible.map(\.id), shift: false)
                } else {
                    withAnimation(Motion.base) { store.selectedID = tile.id }
                }
            } menu: { tile in
                if let leftover = visible.first(where: { $0.id == tile.id }) { menu(leftover, order: visible.map(\.id)) }
            }
        }
        .padding(Space.lg)
    }

    private func request(_ list: [Leftover]) -> ConfirmRequest {
        ConfirmRequest(
            title: list.count == 1 ? "Remove what \(list[0].name) left?" : "Remove \(list.count) leftovers?",
            message: "\(appsNames(list.map(\.name))): settings, caches and support files go to the Trash. Files other apps share stay.",
            confirm: "Move to Trash") { store.remove(list) }
    }
}

/// What macOS still holds for deleted apps: privacy grants and things that
/// start with the Mac.
private struct LeftoverPermissionsView<Tabs: View>: View {
    @Environment(\.palette) private var palette
    let store: LeftoversStore
    let tabs: Tabs
    @State private var confirm: ConfirmRequest?

    var body: some View {
        let apps = store.gone?.apps ?? []
        let broken = apps.flatMap(\.startup).count
        let description: String? = store.gone == nil ? "Reading permissions and start-up items"
            : apps.isEmpty ? (store.gone?.grantsReadable == false ? nil : "Nothing left behind")
            : "\(LowtideFormat.count(apps.count, "deleted app")) still \(apps.count == 1 ? "has" : "have") permissions"
                + (broken > 0 ? ", \(broken) \(broken == 1 ? "fails" : "fail") at login" : "")
        VStack(spacing: 0) {
            PageHeader("Leftovers", description: description) { tabs } action: {
                IconButton("arrow.clockwise", help: store.goneScanning ? "Looking" : "Look again") {
                    store.scanPermissions(loginItems: store.gone?.loginItemsRead != nil)
                }
                .disabled(store.goneScanning)
                if !apps.isEmpty {
                    Button("Clean up all") {
                        confirm = ConfirmRequest(
                            title: "Clean up after \(LowtideFormat.count(apps.count, "deleted app"))?",
                            message: "Permissions are reset and broken start-up items go to the Trash.",
                            confirm: "Clean Up") { store.cleanAll() }
                    }
                    .buttonStyle(.primary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    if store.gone == nil {
                        SkeletonRows(count: 6, rowHeight: 56).card()
                    } else if apps.isEmpty, store.gone?.grantsReadable == false {
                        // Not having looked isn't the same as finding nothing.
                        EmptyState("Permissions of deleted apps", art: "cleanup", message: "macOS shows them once Lowtide has Full Disk Access.") { unread }
                            .frame(minHeight: 380)
                    } else if apps.isEmpty {
                        EmptyState("Nothing left behind", art: "cleanup", message: "No deleted app still has a permission or starts with your Mac.") { unread }
                            .frame(minHeight: 380)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(apps) { app in
                                row(app)
                                if app.id != apps.last?.id { Hairline(inset: 60) }
                            }
                        }
                        .card()
                        HStack(spacing: Space.sm) { unread }
                    }
                }
                .padding(.horizontal, Space.page + 4).padding(.top, Space.xs).padding(.bottom, Space.page * 2)
                .frame(maxWidth: 1180, alignment: .leading).frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
        }
        .confirmation($confirm)
    }

    /// What couldn't be looked at yet, each with the way to allow it.
    @ViewBuilder private var unread: some View {
        if let gone = store.gone {
            if !gone.grantsReadable {
                Button("Allow Full Disk Access") { NSWorkspace.shared.open(Permission.fullDiskAccess.settingsURL) }
                    .buttonStyle(.secondary).help("To see permissions deleted apps still have")
            }
            if gone.loginItemsRead == nil {
                Button("Check login items too") { store.scanPermissions(loginItems: true) }.buttonStyle(.secondary).disabled(store.goneScanning)
            } else if gone.loginItemsRead == false {
                Button("Allow reading login items") { NSWorkspace.shared.open(Permission.automation.settingsURL) }.buttonStyle(.secondary)
            }
        }
    }

    private func row(_ app: GoneApp) -> some View {
        let revocable = app.grants.contains(where: \.revocable)
        return HStack(alignment: .center, spacing: Space.md) {
            Clean.Tile(glyph: "leftovers", size: 32)
            VStack(alignment: .leading, spacing: 5) {
                Text(app.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1).help(app.bundleID ?? "")
                FlowLayout(spacing: 4) {
                    ForEach(app.startup) { item in
                        Badge(item.kind == .openAtLogin ? "Opens at login" : item.kind == .daemon ? "Launch daemon" : "Launch agent", tone: .warn,
                              symbol: item.needsAdmin ? "lock.fill" : nil)
                            .help(Clean.hint("Runs \(Clean.tilde(item.executable ?? item.name)), which is gone"))
                            .contextMenu { if let plist = item.plist { PathMenu(plist) } }
                    }
                    ForEach(app.grants) { grant in
                        Badge(grant.target.map { "\(grant.label): \($0)" } ?? grant.label + (grant.limited ? " (limited)" : ""))
                            .help(grant.revocable ? grant.modified.map { "Granted \(LowtideFormat.ago($0))" } ?? "" : "Only System Settings can remove it")
                    }
                }
            }
            Spacer(minLength: Space.md)
            HStack(spacing: 6) {
                if !app.startup.isEmpty {
                    Button("Remove start-up items") {
                        confirm = ConfirmRequest(title: "Remove \(app.name)’s start-up items?", message: "They stop and go to the Trash.",
                                                 confirm: "Move to Trash") { store.removeStartup(app.startup) }
                    }
                    .buttonStyle(.lowtide(.secondary, size: .small))
                }
                if revocable {
                    Button("Reset") {
                        confirm = ConfirmRequest(title: "Reset \(app.name)’s permissions?",
                                                 message: "\(LowtideFormat.count(app.grants.filter(\.revocable).count, "permission")) removed from Privacy & Security.",
                                                 confirm: "Reset") { store.revoke(app) }
                    }
                    .buttonStyle(.lowtide(.secondary, size: .small))
                } else if !app.grants.isEmpty {
                    Button("Open Settings") { NSWorkspace.shared.open(LeftoverPermissions.settingsURL(service: app.grants.first?.service)) }
                        .buttonStyle(.lowtide(.quiet, size: .small))
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
        .contentShape(.rect)
        .contextMenu {
            if let id = app.bundleID { Button("Copy Bundle ID") { Files.copy(id) } }
            Button("Open Privacy & Security") { NSWorkspace.shared.open(LeftoverPermissions.settingsURL(service: app.grants.first?.service)) }
            if !app.startup.isEmpty { Button("Open Login Items Settings") { NSWorkspace.shared.open(LeftoverPermissions.loginItemsURL) } }
        }
    }
}
