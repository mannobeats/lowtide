import LowtideKit
import SwiftUI

/// Everything one app, plug-in or deleted app put on the Mac: found,
/// measured as sizes land, chosen, and moved to the Trash. Apps → Installed,
/// Add-ons › Audio plug-ins and Cleanup → Leftovers each hand it their own
/// `locate` and removal.
@Observable
final class FootprintModel {
    struct Contents {
        var list: [Footprint.Child]?
        var selected: Set<String> = []
    }

    struct Plan {
        var paths: [String] = []
        var bytes: Int64 = 0
        var admin = 0
    }

    /// Where a removal is: what's happening, how far (0…1).
    typealias Progress = @Sendable (_ text: String, _ fraction: Double) -> Void

    private let locate: () async throws -> [Footprint.Item]
    private let removal: (_ paths: [String], _ progress: @escaping Progress) async -> Footprint.RemoveResult
    private(set) var items: [Footprint.Item] = []
    private(set) var loading = false
    private(set) var loaded = false
    /// Sizes are still landing.
    private(set) var sizing = false
    private(set) var failure: String?
    /// What a running removal is doing, and how far; nil when none runs.
    private(set) var removing: (text: String, fraction: Double)?
    var selected: Set<String> = []
    private(set) var contents: [String: Contents] = [:]
    var collapsed: Set<Footprint.Category> = []

    /// `remove` moves the chosen paths (`Footprint.remove` with the right
    /// password prompt, or `AppRemover`: quit the app first, Homebrew…).
    init(locate: @escaping () async throws -> [Footprint.Item],
         remove: @escaping (_ paths: [String], _ progress: @escaping Progress) async -> Footprint.RemoveResult) {
        self.locate = locate
        self.removal = remove
    }

    func start() {
        guard !loading, !loaded else { return }
        reload()
    }

    func reload() { Task { await load() } }

    /// Finds the files, then sizes them.
    func load() async {
        guard !loading else { return }
        loading = true
        failure = nil
        let found: [Footprint.Item]
        do { found = try await locate() } catch {
            failure = error.localizedDescription
            loading = false
            return
        }
        items = found
        selected = Set(found.filter(\.preselected).map(\.path))
        contents = [:]
        loading = false
        loaded = true
        sizing = true
        for await batch in DiskSize.stream(found.map(\.path)) {
            // Mapped again meanwhile: these belong to the old list.
            guard items.map(\.path) == found.map(\.path) else { return }
            var next = items
            for report in batch { next[report.index].bytes = report.bytes }
            items = next
        }
        sizing = false
    }

    var total: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }

    /// Categories, biggest first, each with its items biggest first.
    typealias Group = (category: Footprint.Category, items: [Footprint.Item], bytes: Int64)
    var groups: [Group] {
        let order = Footprint.Category.allCases
        return Dictionary(grouping: items, by: \.category)
            .map { ($0.key, $0.value.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }, $0.value.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }) }
            .sorted { ($0.2, order.firstIndex(of: $1.0) ?? 99) > ($1.2, order.firstIndex(of: $0.0) ?? 99) }
    }

    /// The app bundle itself: leaving it out resets the app instead.
    var bundles: [Footprint.Item] { items.filter { $0.category == .app } }
    var resetting: Bool { !bundles.isEmpty && bundles.allSatisfy { !selected.contains($0.path) } }

    func state(_ item: Footprint.Item) -> CheckState {
        let on = selected.contains(item.path)
        if on, let inner = contents[item.path], let list = inner.list, inner.selected.count < list.count {
            return inner.selected.isEmpty ? .off : .mixed
        }
        return on ? .on : .off
    }

    func toggle(_ item: Footprint.Item, to force: Bool? = nil) {
        let on = force ?? !selected.contains(item.path)
        if on { selected.insert(item.path) } else { selected.remove(item.path) }
        if let list = contents[item.path]?.list {
            contents[item.path]?.selected = on ? Set(list.map(\.path)) : []
        }
    }

    func toggleGroup(_ items: [Footprint.Item]) {
        let target = items.contains { !selected.contains($0.path) }
        for item in items { toggle(item, to: target) }
    }

    func expand(_ item: Footprint.Item) {
        if contents[item.path] != nil {
            contents[item.path] = nil
            return
        }
        contents[item.path] = Contents()
        Task {
            do {
                let list = try await Footprint.children(item.path)
                guard contents[item.path] != nil else { return }
                contents[item.path] = Contents(list: list, selected: selected.contains(item.path) ? Set(list.map(\.path)) : [])
            } catch {
                contents[item.path] = nil
                Toasts.shared.failure("Couldn’t open \(Clean.shown(item.name, "this folder"))", error)
            }
        }
    }

    func toggleChild(_ item: Footprint.Item, _ path: String) {
        guard var inner = contents[item.path], inner.list != nil else { return }
        if inner.selected.contains(path) { inner.selected.remove(path) } else { inner.selected.insert(path) }
        contents[item.path] = inner
        if inner.selected.isEmpty { selected.remove(item.path) } else { selected.insert(item.path) }
    }

    /// Reset keeps the app and removes its settings, caches and data.
    func switchReset() {
        var next = Set(items.filter(\.preselected).map(\.path))
        if !resetting { next.subtract(bundles.map(\.path)) }
        selected = next
        contents = [:]
    }

    /// What removal gets: whole items, or only the chosen parts of one.
    var plan: Plan {
        var plan = Plan()
        for item in items where selected.contains(item.path) {
            if let inner = contents[item.path], let list = inner.list, inner.selected.count < list.count {
                for child in list where inner.selected.contains(child.path) {
                    plan.paths.append(child.path)
                    plan.bytes += child.bytes ?? 0
                }
            } else {
                plan.paths.append(item.path)
                plan.bytes += item.bytes ?? 0
            }
            if item.needsAdmin { plan.admin += 1 }
        }
        return plan
    }

    /// Moves the plan to the Trash, then hands `done` what happened and the
    /// bytes that went (to say so, with Undo).
    func remove(done: @escaping (Footprint.RemoveResult, Int64) -> Void) {
        let plan = self.plan
        guard !plan.paths.isEmpty else { return }
        removing = ("Moving \(LowtideFormat.bytes(plan.bytes)) to the Trash", 0)
        Jobs.shared.start("Moving \(LowtideFormat.count(plan.paths.count, "item")) to the Trash", page: AppModel.shared.page) { [self] job in
            defer { removing = nil }
            let result = await removal(plan.paths) { text, fraction in
                Task { @MainActor in
                    job.detail = text
                    job.progress = fraction
                    if self.removing != nil { self.removing = (text, fraction) }
                }
            }
            let gone = Set(result.removed)
            var freed = items.filter { gone.contains($0.path) }.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
            for child in contents.values.flatMap({ $0.list ?? [] }) where gone.contains(child.path) { freed += child.bytes ?? 0 }
            done(result, freed)
            reload()
        }
    }
}

/// One app's (plug-in's, deleted app's) files: the map, then each kind as a
/// list with checkboxes and folders that open one level, and a footer that
/// says what goes. Leaving the app itself out resets it instead.
struct FootprintMap<Header: View>: View {
    @Environment(\.palette) private var palette
    @State private var model: FootprintModel
    /// What it all belongs to: "Figma".
    let name: String
    /// What the button does: "Uninstall", "Remove".
    var verb: String
    /// After a removal: what happened and the bytes that went.
    var onRemoved: (Footprint.RemoveResult, Int64) -> Void
    /// Back to the page's overview.
    var onClose: () -> Void
    @ViewBuilder var header: Header
    @State private var confirm: ConfirmRequest?

    /// Give each subject its own view identity (`.id`): the model is kept
    /// for the life of the view.
    init(model: @autoclosure @escaping () -> FootprintModel, name: String, verb: String = "Remove",
         onRemoved: @escaping (Footprint.RemoveResult, Int64) -> Void, onClose: @escaping () -> Void,
         @ViewBuilder header: () -> Header) {
        _model = State(wrappedValue: model())
        self.name = name
        self.verb = verb
        self.onRemoved = onRemoved
        self.onClose = onClose
        self.header = header()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                header.padding(.trailing, 36)
                content
            }
            .padding(Space.page)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .overlay(alignment: .topTrailing) {
            IconButton("xmark", help: "Close (Esc)", action: onClose).padding(Space.lg)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !model.items.isEmpty { footer } }
        .confirmation($confirm)
        .task { model.start() }
    }

    @ViewBuilder private var content: some View {
        if let failure = model.failure {
            EmptyState("Couldn’t look for its files", symbol: "exclamationmark.triangle", message: failure) {
                Button("Try Again") { model.reload() }.buttonStyle(.secondary)
            }
            .frame(minHeight: 260)
        } else if !model.loaded {
            VStack(spacing: Space.xl) {
                SpaceMapSkeleton().frame(height: 236).padding(5).card()
                SkeletonRows(count: 5, rowHeight: 42).card()
            }
        } else if model.items.isEmpty {
            EmptyState("Already gone", symbol: "checkmark.circle", message: "Nothing of it is left on disk.").frame(minHeight: 260)
        } else {
            let groups = model.groups
            map(groups)
            LazyVStack(spacing: 0) {
                ForEach(groups, id: \.category) { group in
                    section(group)
                    if group.category != groups.last?.category { Hairline() }
                }
            }
            .card()
        }
    }

    /// Area follows √size: a 150 GB container would otherwise leave every
    /// other file an unclickable sliver. Labels keep the real sizes.
    private func map(_ groups: [FootprintModel.Group]) -> some View {
        let total = Double(max(model.total, 1))
        let biggest = Double(max(model.items.compactMap(\.bytes).max() ?? 1, 1)).squareRoot()
        func weight(_ bytes: Int64?) -> Double { max(Double(bytes ?? 0).squareRoot(), total.squareRoot() * 0.02) }
        let mapped = groups.map { group in
            MapGroup(id: group.category.rawValue, title: group.category.label, bytes: group.bytes,
                     tiles: group.items.map { item in
                         MapTile(id: item.path, name: item.name, bytes: item.bytes, weight: weight(item.bytes),
                                 look: !model.selected.contains(item.path) ? .kept : item.confidence == .shared ? .shared
                                     : .lit(Double(item.bytes ?? 0).squareRoot() / biggest),
                                 path: item.path, icon: item.category == .app, personal: item.category != .app,
                                 note: model.selected.contains(item.path) ? item.reason : "Stays")
                     })
        }
        return SpaceMap(mapped, caption: "Click a tile to keep it", key: MapKey(dim: "Stays", bright: "Goes")) { tile, _ in
            if let item = model.items.first(where: { $0.path == tile.id }) { withAnimation(Motion.base) { model.toggle(item) } }
        } menu: { tile in
            if let path = tile.path { PathMenu(path) }
        }
        .frame(height: 272)
        .padding(5)
        .card()
    }

    private func section(_ group: FootprintModel.Group) -> some View {
        let open = !model.collapsed.contains(group.category)
        let on = group.items.filter { model.selected.contains($0.path) }.count
        let label = group.category.label
        return VStack(spacing: 0) {
            HStack(spacing: Space.sm) {
                Disclosure(open: open) {
                    withAnimation(Motion.base) {
                        if open { model.collapsed.insert(group.category) } else { model.collapsed.remove(group.category) }
                    }
                }
                Checkbox(on == 0 ? .off : on == group.items.count ? .on : .mixed, label: "Remove all \(label.lowercased())") { model.toggleGroup(group.items) }
                Text(label).font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                Text(on == group.items.count ? "\(on)" : "\(on) of \(group.items.count)").font(.ui(.xs)).foregroundStyle(palette.ink4.color).monospacedDigit()
                Spacer(minLength: Space.sm)
                Text(LowtideFormat.bytes(group.bytes)).font(.mono(.xs)).monospacedDigit().foregroundStyle(palette.ink.color)
                    .contentTransition(.numericText())
            }
            .padding(.leading, Space.sm).padding(.trailing, Space.lg)
            .frame(height: 42)
            if open {
                ForEach(group.items) { item in FootprintRow(model: model, item: item) }
                Color.clear.frame(height: Space.sm)
            }
        }
    }

    private var footer: some View {
        let plan = model.plan
        return Group {
            if let removing = model.removing {
                VStack(alignment: .leading, spacing: 8) {
                    Text(removing.text).font(.ui(.xs)).foregroundStyle(palette.ink2.color).lineLimit(1)
                    Meter(value: max(removing.fraction, 0.03), height: 4)
                }
                .padding(.vertical, Space.md)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.md) {
                        facts(plan).fixedSize()
                        Spacer(minLength: Space.sm)
                        buttons(plan).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: Space.sm) {
                        facts(plan)
                        HStack(spacing: Space.sm) { buttons(plan) }.environment(\.buttonsFillWidth, true)
                    }
                    .padding(.vertical, Space.md)
                }
            }
        }
        .padding(.horizontal, Space.page)
        .frame(minHeight: 60)
        .background(.bar)
        .hairline(.top)
    }

    private func facts(_ plan: FootprintModel.Plan) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(LowtideFormat.bytes(plan.bytes)).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).contentTransition(.numericText())
                Text("in \(LowtideFormat.count(plan.paths.count, "item"))").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
            }
            .monospacedDigit()
            if plan.admin > 0, PrivilegedHelper.state != .on {
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.system(size: 9))
                    Text("Needs your password")
                    SkipPasswordLink()
                }
                .font(.ui(.xxs)).foregroundStyle(palette.ink3.color)
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func buttons(_ plan: FootprintModel.Plan) -> some View {
        if !model.bundles.isEmpty {
            Button(model.resetting ? "Uninstall instead" : "Reset instead") { withAnimation(Motion.base) { model.switchReset() } }
                .buttonStyle(.quiet)
                .help("Keep the app, remove its settings and data")
        }
        Button("\(model.resetting ? "Reset" : verb) · \(LowtideFormat.bytes(plan.bytes))") { ask(plan) }
            .buttonStyle(.destructive)
            .disabled(plan.paths.isEmpty)
    }

    private func ask(_ plan: FootprintModel.Plan) {
        let resetting = model.resetting
        confirm = ConfirmRequest(
            title: resetting ? "Reset \(name)?" : "\(verb) \(name)?",
            message: "\(LowtideFormat.count(plan.paths.count, "item")), \(LowtideFormat.bytes(plan.bytes)), \(plan.paths.count == 1 ? "goes" : "go") to the Trash."
                + (resetting ? " The app stays, as if just installed." : ""),
            confirm: resetting ? "Reset" : verb
        ) { [model, onRemoved] in model.remove(done: onRemoved) }
    }
}

/// The chevron that opens a group or a folder.
struct Disclosure: View {
    @Environment(\.palette) private var palette
    let open: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.ink4.color)
                .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 20, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(open ? "Collapse" : "Expand")
    }
}

/// One file or folder of the footprint, and what's in it once opened.
private struct FootprintRow: View {
    @Environment(\.palette) private var palette
    let model: FootprintModel
    let item: Footprint.Item
    @State private var hovering = false

    var body: some View {
        let inner = model.contents[item.path]
        let on = model.selected.contains(item.path)
        VStack(spacing: 0) {
            HStack(spacing: Space.sm) {
                Disclosure(open: inner != nil) { model.expand(item) }.opacity(item.isDir ? 1 : 0).disabled(!item.isDir)
                Checkbox(model.state(item), label: "Remove \(Clean.shown(item.name))") { model.toggle(item) }
                FileIcon(path: item.path, size: 20)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(item.name).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1).truncationMode(.middle).privacyBlur()
                        if item.hidden { mark("eye.slash", "Hidden in Finder") }
                        if item.needsAdmin { mark("lock.fill", "Needs your password") }
                        if item.confidence == .shared { Badge("Shared", tone: .warn).help(item.reason) }
                    }
                    Text(Paths.tilde(CleanupFS.parent(item.path))).font(.mono(.xxs)).foregroundStyle(palette.ink4.color)
                        .lineLimit(1).truncationMode(.middle).privacyBlur()
                }
                Spacer(minLength: Space.sm)
                Clean.SizeLabel(bytes: item.bytes, measuring: item.bytes == nil && model.sizing).frame(width: 80, alignment: .trailing)
            }
            .opacity(on ? 1 : 0.55)
            .padding(.leading, Space.xl).padding(.trailing, Space.lg)
            .frame(minHeight: 40)
            .background((hovering ? palette.hover : Clean.clear).color)
            .contentShape(.rect)
            .onTapGesture { model.toggle(item) }
            .onHover { hovering = $0 }
            .contextMenu { PathMenu(item.path) }
            .help(Clean.hint(item.reason))
            if let inner { children(inner) }
        }
        .animation(Motion.fast, value: hovering)
        .animation(Motion.fast, value: on)
    }

    private func mark(_ symbol: String, _ help: String) -> some View {
        Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(palette.ink4.color).help(help).accessibilityLabel(help)
    }

    private func children(_ inner: FootprintModel.Contents) -> some View {
        VStack(spacing: 0) {
            if let list = inner.list {
                ForEach(list) { child in
                    HStack(spacing: Space.sm) {
                        Checkbox(inner.selected.contains(child.path), label: "Remove \(Clean.shown(child.name))") { model.toggleChild(item, child.path) }
                        Image(systemName: child.isDir ? "folder" : "doc").font(.system(size: 10)).foregroundStyle(palette.ink4.color).frame(width: 14)
                        Text(child.name).font(.ui(.xs)).foregroundStyle(palette.ink2.color).lineLimit(1).truncationMode(.middle).privacyBlur()
                        Spacer(minLength: Space.sm)
                        Clean.SizeLabel(bytes: child.bytes)
                    }
                    .padding(.trailing, Space.lg).frame(minHeight: 28)
                    .contentShape(.rect)
                    .onTapGesture { model.toggleChild(item, child.path) }
                    .contextMenu { PathMenu(child.path) }
                }
            } else {
                ProgressView().controlSize(.mini).frame(height: 28).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, 74)
        .padding(.bottom, Space.xs)
    }
}

/// Where a removal would ask for the password: approve the helper once in
/// Login Items and it never asks again. Nothing once it's on, or in a
/// development build.
struct SkipPasswordLink: View {
    @Environment(\.palette) private var palette
    @State private var state = PrivilegedHelper.state

    var body: some View {
        Group {
            if state == .off || state == .approval {
                Button(state == .approval ? "Allow in Login Items" : "Stop asking") {
                    state = (try? PrivilegedHelper.enable()) ?? PrivilegedHelper.state
                }
                .buttonStyle(.plain)
                .font(.ui(.xxs, .medium))
                .foregroundStyle(palette.brand.color)
                .help("Approve Lowtide’s helper once in Login Items")
            }
        }
        // Approval happens in System Settings: look again on coming back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state = PrivilegedHelper.state
        }
    }
}
