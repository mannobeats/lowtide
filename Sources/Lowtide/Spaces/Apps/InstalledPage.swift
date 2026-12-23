import LowtideKit
import SwiftUI

/// Every app on this Mac: how much they take, the list on the left, and on
/// the right the whole library as a map, or the picked app's files. Uninstall
/// removes an app and everything it left, to the Trash.
struct InstalledPage: View {
    @Environment(\.palette) private var palette
    private var model = InstalledAppsModel.shared
    private var updates = AppUpdatesModel.shared
    @State private var query = ""
    @State private var filter: AppsFilter = AppsFilter(rawValue: AppsLaunchView.value ?? "") ?? .all
    @State private var sort: Sort = .size
    @State private var selectedID: String?
    @State private var checks = Checks<String>()
    @State private var uninstall: UninstallPlan?
    @FocusState private var listFocused: Bool

    enum Sort: String, CaseIterable {
        case size, used, name
        var label: String {
            switch self {
            case .size: "Largest"
            case .used: "Least Used"
            case .name: "Name"
            }
        }
    }

    private var updatesByPath: [String: AppUpdate] {
        Dictionary(updates.pending.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func matches(_ app: InstalledApp, _ filter: AppsFilter, _ updates: [String: AppUpdate]) -> Bool {
        switch filter {
        case .all: true
        case .updates: updates[app.path] != nil
        case .adoptable: model.records.adoptable(app) != nil
        // Broken records have no app left to list; they come from the catalog.
        case .broken: false
        case .unused: !app.protected && app.unused()
        case .large: (app.bytes ?? 0) >= 1_000_000_000
        case .appStore: app.source == .appStore
        case .homebrew: app.source == .homebrew
        case .setapp: app.source == .setapp
        case .direct: app.source == .direct
        }
    }

    private func count(_ filter: AppsFilter, _ updates: [String: AppUpdate]) -> Int {
        filter == .broken ? model.records.broken.count : model.apps.filter { matches($0, filter, updates) }.count
    }

    private func visible(_ updates: [String: AppUpdate]) -> [InstalledApp] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return model.apps
            .filter { matches($0, filter, updates) }
            .filter { needle.isEmpty || "\($0.name) \($0.bundleID ?? "")".lowercased().contains(needle) }
            .sorted {
                switch sort {
                case .name: $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                case .used: ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast)
                case .size: ($0.bytes ?? -1) > ($1.bytes ?? -1)
                }
            }
    }

    var body: some View {
        let updates = updatesByPath
        let visible = visible(updates)
        let removable = visible.filter { !$0.protected }.map(\.id)
        VStack(spacing: 0) {
            hero
                .padding(.horizontal, Space.page + 4)
                .padding(.vertical, Space.lg)
            SplitList(
                query: $query,
                searchPrompt: "Search apps",
                selectAll: filter == .broken || removable.isEmpty ? nil : (
                    checks.state(of: removable),
                    "\(LowtideFormat.count(visible.count, "app")) · \(LowtideFormat.bytes(visible.compactMap(\.bytes).reduce(0, +)))",
                    { checks.set(removable, on: checks.state(of: removable) != .on) }
                )
            ) {
                filters(updates)
            } list: {
                list(visible, updates: updates)
            } detail: {
                detail(visible, updates: updates)
            }
        }
        .onAppear {
            model.scanIfNeeded()
            if let name = AppsLaunchView.select { selectedID = model.apps.first { $0.name == name }?.id }
            if !AppsLaunchView.check.isEmpty {
                checks.only(model.apps.filter { AppsLaunchView.check.contains($0.name) }.map(\.id))
                if AppsLaunchView.uninstalls { askUninstall(Array(checks.ids)) }
            }
        }
        .onChange(of: model.apps.map(\.id)) { _, ids in
            checks.keep(Set(ids))
            if selectedID == nil, let name = AppsLaunchView.select { selectedID = model.apps.first { $0.name == name }?.id }
        }
        .onExitCommand { if selectedID != nil { close() } else { checks.clear() } }
        .sheet(item: $uninstall) { plan in
            UninstallSheet(plan: plan) { removals in
                // The checks stay while it runs: the bar shows how far it is,
                // and what's gone drops out of them as it goes.
                model.uninstall(removals)
                if let id = selectedID, removals.contains(where: { $0.app.id == id }) { selectedID = nil }
            }
        }
    }

    private func close() { withAnimation(Motion.base) { selectedID = nil } }

    // MARK: - Hero

    private var hero: some View {
        let apps = model.apps
        let pending = updates.pending.count
        let title = apps.isEmpty ? "Looking through your apps"
            : model.totalBytes == 0 ? LowtideFormat.count(apps.count, "app")
            : "\(LowtideFormat.count(apps.count, "app")) use \(LowtideFormat.bytes(model.totalBytes))"
        let facts = model.unused.isEmpty ? nil : "\(model.unused.count) not opened in 3 months, \(LowtideFormat.bytes(model.unusedBytes))"
        return HStack(alignment: .top) {
            PageHero(title, detail: facts, art: "apps") {
                if pending > 0 {
                    Button("Review \(LowtideFormat.count(pending, "update"))") {
                        updates.view = .apps
                        AppModel.shared.open(.appsUpdates)
                    }
                    .buttonStyle(.primary)
                }
                if !model.unused.isEmpty {
                    let on = filter == .unused
                    Button(on ? "Show all apps" : "Show unused") { show(on ? .all : .unused) }.buttonStyle(.secondary)
                }
            }
            IconButton("arrow.clockwise", help: model.scanning ? "Measuring" : "Measure again") { model.scan(fresh: true) }
                .disabled(model.scanning)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: model.scanning)
        }
    }

    private func show(_ next: AppsFilter) {
        withAnimation(Motion.base) {
            filter = next
            selectedID = nil
        }
    }

    // MARK: - Filters

    private func filters(_ updates: [String: AppUpdate]) -> some View {
        // Only what has something in it, or is chosen.
        let options = AppsFilter.allCases.filter { $0 == .all || $0 == filter || count($0, updates) > 0 }
        return HStack(spacing: Space.xs) {
            Picker("Show", selection: Binding(get: { filter }, set: { show($0) })) {
                ForEach(options, id: \.self) { option in
                    if option == .appStore || option == .adoptable { Divider() }
                    Text("\(option.label) (\(count(option, updates)))").tag(option)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            IconMenu("arrow.up.arrow.down", help: "Sort: \(sort.label)") {
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            }
            .disabled(filter == .broken)
        }
    }

    // MARK: - List

    @ViewBuilder
    private func list(_ visible: [InstalledApp], updates: [String: AppUpdate]) -> some View {
        if filter == .broken {
            BrokenRecordsList()
        } else {
            let order = visible.filter { !$0.protected }.map(\.id)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { app in
                            row(app, update: updates[app.path], order: order).id(app.id)
                        }
                    }
                    .padding(.vertical, Space.xs)
                }
                // An inset, not an overlay: the last rows scroll clear of it.
                .safeAreaInset(edge: .bottom, spacing: 0) { bulkBar }
                .overlay {
                    if visible.isEmpty, model.apps.isEmpty {
                        SkeletonRows(count: 9, rowHeight: 44).frame(maxHeight: .infinity, alignment: .top)
                    } else if visible.isEmpty {
                        EmptyState(query.isEmpty ? "No apps here" : "No matches", symbol: "app.dashed")
                    }
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { move(1, in: visible, proxy) }
                .onKeyPress(.upArrow) { move(-1, in: visible, proxy) }
                .onKeyPress(.space) {
                    guard let id = selectedID, order.contains(id) else { return .ignored }
                    checks.toggle(id, in: order, shift: false)
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard selectedID != nil else { return .ignored }
                    close()
                    return .handled
                }
                .onDeleteCommand { if let id = selectedID ?? checks.ids.first { askUninstall(checks.targets(id)) } }
                .onChange(of: selectedID) { _, id in
                    // Picked on the map: bring its row along.
                    if let id, !listFocused { withAnimation(Motion.base) { proxy.scrollTo(id) } }
                }
            }
            .animation(Motion.spring, value: checks.isEmpty)
        }
    }

    private func move(_ step: Int, in visible: [InstalledApp], _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !visible.isEmpty else { return .ignored }
        let index = visible.firstIndex { $0.id == selectedID }.map { min(max($0 + step, 0), visible.count - 1) } ?? 0
        selectedID = visible[index].id
        proxy.scrollTo(visible[index].id)
        return .handled
    }

    private func row(_ app: InstalledApp, update: AppUpdate?, order: [String]) -> some View {
        let targets = checks.targets(app.id)
        let stage = model.removing[app.id]
        return SplitRow(
            checked: app.protected ? nil : checks.has(app.id),
            checkLabel: "Select \(app.name)",
            selected: selectedID == app.id,
            dimmed: stage != nil,
            onCheck: { checks.toggle(app.id, in: order) },
            onSelect: {
                listFocused = true
                withAnimation(Motion.base) { selectedID = app.id }
            }
        ) {
            AppsIcon(path: app.path, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(app.name).font(.ui(.sm, .medium)).foregroundStyle((app.protected ? palette.ink3 : palette.ink).color).lineLimit(1)
                    if app.protected {
                        Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(palette.ink4.color).help("Part of macOS")
                    }
                }
                Group {
                    if let update {
                        Text("Update to \(update.available)").foregroundStyle(palette.warn.color)
                    } else {
                        Text(appsLastOpened(app) ?? app.source.label)
                    }
                }
                .font(.ui(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            }
            Spacer(minLength: Space.xs)
            if let stage {
                HStack(spacing: 4) {
                    if stage == "Removing" { ProgressView().controlSize(.mini) }
                    Text(stage == "Done" ? "Removed" : stage).font(.ui(.xxs))
                }
                .foregroundStyle(palette.ink3.color)
            } else {
                Clean.SizeLabel(bytes: app.bytes, measuring: model.measuring > 0)
            }
        }
        .contextMenu {
            if let update {
                Button("Update to \(update.available)") { AppModel.shared.open(.appsUpdates) }
                Divider()
            }
            PathMenu(app.path)
            if let id = app.bundleID { Button("Copy Bundle ID") { Files.copy(id) } }
            if let cask = model.records.adoptable(app) {
                Button("Let Homebrew Adopt It") { model.adopt([cask]) }.disabled(model.brewBusy)
            }
            if !app.protected {
                Divider()
                Button(targets.count > 1 ? "Uninstall \(targets.count) Apps…" : "Uninstall…", role: .destructive) { askUninstall(targets) }
            }
        }
    }

    @ViewBuilder private var bulkBar: some View {
        if !checks.isEmpty {
            let checked = model.apps.filter { checks.has($0.id) }
            let adoptable = checked.compactMap { model.records.adoptable($0) }
            let working = model.bulk != nil
            SelectionBar(
                count: checks.count, noun: "app",
                status: model.bulk?.text ?? LowtideFormat.bytes(checked.compactMap(\.bytes).reduce(0, +)),
                progress: model.bulk?.fraction, working: working,
                clear: { checks.clear() }
            ) {
                if !adoptable.isEmpty {
                    Button {
                        model.adopt(adoptable)
                        checks.clear()
                    } label: {
                        Label("Adopt \(adoptable.count)", systemImage: "shippingbox")
                    }
                    .buttonStyle(.lowtide(.secondary, size: .small))
                    .disabled(model.brewBusy || working)
                    .help("Homebrew keeps them up to date from now on")
                }
                Button("Uninstall") { askUninstall(Array(checks.ids)) }
                    .buttonStyle(.lowtide(.destructive, size: .small))
                    .disabled(working)
            }
            .padding(Space.sm)
        }
    }

    private func askUninstall(_ ids: [String]) {
        let apps = model.apps.filter { ids.contains($0.id) && !$0.protected && model.removing[$0.id] == nil }
        guard !apps.isEmpty else { return }
        uninstall = UninstallPlan(apps, prefixes: model.prefixes)
    }

    // MARK: - Detail

    @ViewBuilder
    private func detail(_ visible: [InstalledApp], updates: [String: AppUpdate]) -> some View {
        if filter == .broken {
            EmptyState("Broken Homebrew records", symbol: "shippingbox", message: "Homebrew still lists these, but the apps are gone.")
        } else if let app = model.app(selectedID) {
            if app.protected {
                VStack(spacing: Space.md) {
                    AppsIcon(path: app.path, size: 72)
                    Text(app.name).font(.title(.lg)).foregroundStyle(palette.ink.color)
                    Text("Part of macOS").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                    Button("Open") { Files.open(app.path) }.buttonStyle(.secondary).padding(.top, Space.sm)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) { IconButton("xmark", help: "Close (Esc)", action: close).padding(Space.lg) }
            } else {
                FootprintMap(
                    model: FootprintModel(
                        locate: { [prefixes = model.prefixes] in
                            try await Footprint.locate(Footprint.subject(app: app.path, prefixes: prefixes))
                        },
                        remove: { paths, progress in
                            await AppRemover.remove(AppRemover.Request(name: app.name, paths: paths, quitBundleID: app.bundleID,
                                                                       brewToken: paths.contains(app.path) ? app.brewToken : nil),
                                                    progress: progress)
                        }),
                    name: app.name, verb: "Uninstall",
                    onRemoved: { result, bytes in
                        AppsReport.finish(result, bytes: bytes) { InstalledAppsModel.shared.scan() }
                        guard !FileManager.default.fileExists(atPath: app.path) else { return }
                        model.forget([app.id])
                        // Another app may have been picked meanwhile.
                        if selectedID == app.id { close() }
                    },
                    onClose: close
                ) {
                    AppHeader(app: app, update: updates[app.path], adoptable: model.records.adoptable(app))
                }
                .id(app.id)
                .transition(.opacity)
            }
        } else {
            AppsOverview(apps: visible, filter: filter, checked: checks.ids, show: show) { app in
                if NSEvent.modifierFlags.contains(.command), !app.protected {
                    withAnimation(Motion.base) { checks.toggle(app.id, in: visible.map(\.id), shift: false) }
                } else {
                    listFocused = false
                    withAnimation(Motion.base) { selectedID = app.id }
                }
            } uninstall: { app in
                askUninstall(checks.targets(app.id))
            }
            .transition(.opacity)
        }
    }
}

enum AppsFilter: String, CaseIterable {
    case all, updates, unused, large, appStore = "appstore", homebrew, setapp, direct, adoptable, broken

    var label: String {
        switch self {
        case .all: "All apps"
        case .updates: "With updates"
        case .unused: "Not opened in 3 months"
        case .large: "Over 1 GB"
        case .appStore: "From the App Store"
        case .homebrew: "From Homebrew"
        case .setapp: "From Setapp"
        case .direct: "Downloaded"
        case .adoptable: "Homebrew can adopt"
        case .broken: "Broken Homebrew records"
        }
    }

    init(_ source: InstalledApp.Source) {
        self = switch source {
        case .appStore: .appStore
        case .homebrew: .homebrew
        case .setapp: .setapp
        case .direct: .direct
        }
    }
}

/// The selected app: icon, name, version, where it came from, and what
/// can be done besides removing it.
private struct AppHeader: View {
    @Environment(\.palette) private var palette
    private var model = InstalledAppsModel.shared
    let app: InstalledApp
    let update: AppUpdate?
    let adoptable: Cask?

    @ViewBuilder private func origin(separator: Bool) -> some View {
        if let opened = appsLastOpened(app) {
            Text(separator && app.bundleID != nil ? opened + " · " : opened).foregroundStyle(palette.ink3.color)
        }
        if let id = app.bundleID { Text(id).font(.mono(.xxs)).textSelection(.enabled).help(id) }
    }

    init(app: InstalledApp, update: AppUpdate?, adoptable: Cask?) {
        self.app = app
        self.update = update
        self.adoptable = adoptable
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.lg) {
            AppsIcon(path: app.path, size: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.title(.lg)).foregroundStyle(palette.ink.color).lineLimit(1).textSelection(.enabled)
                HStack(spacing: 0) {
                    if let version = app.version { Text(version).font(.mono(.xs)); Text(" · ") }
                    Text(app.source.label)
                    if let bytes = app.bytes { Text(" · "); Text(LowtideFormat.bytes(bytes)).font(.mono(.xs)).monospacedDigit() }
                }
                .font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                // Side by side where both fit whole, else one under the other.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) { origin(separator: true) }
                    VStack(alignment: .leading, spacing: 3) { origin(separator: false) }
                }
                .font(.ui(.xxs)).foregroundStyle(palette.ink4.color).lineLimit(1)
                if update != nil || adoptable != nil {
                    HStack(spacing: 6) {
                        if let update {
                            Button("Update to \(update.available)") { AppModel.shared.open(.appsUpdates) }
                                .buttonStyle(.lowtide(.primary, size: .small))
                        }
                        if let adoptable {
                            Button {
                                model.adopt([adoptable])
                            } label: {
                                Label(model.brewPending[adoptable.token] != nil ? "Adopting…" : "Adopt", systemImage: "shippingbox")
                            }
                            .buttonStyle(.lowtide(.secondary, size: .small))
                            .disabled(model.brewBusy)
                            .help("Homebrew keeps it up to date from now on")
                        }
                    }
                    .padding(.top, Space.sm)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
