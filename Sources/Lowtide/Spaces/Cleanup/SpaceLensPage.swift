import LowtideKit
import SwiftUI

/// Space lens: one folder as a living map of what takes the space. Going into
/// a folder zooms into its tile, going back zooms out; under the map the same
/// things as a list, with Finder, Quick Look and the Trash.
struct SpaceLensPage: View {
    enum Sort: String, CaseIterable {
        case size = "Largest", modified = "Recently Changed", name = "Name"
    }

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var store = LensStore.shared
    var settings = CleanupSettings.shared
    @State private var sort: Sort = .size
    @State private var showHidden = false
    @State private var limit = 200
    @State private var touched: String?
    @State private var anchor: UnitPoint = .center
    @State private var confirm: ConfirmRequest?

    private var home: String { Paths.home.path }

    var body: some View {
        let all = store.entries ?? []
        let visible = sorted(all.filter { showHidden || !$0.hidden }, by: sort)
        let bySize = sort == .size ? visible : sorted(visible, by: .size)
        let order = visible.map(\.path)
        let chosen = visible.filter { store.checks.has($0.path) }
        let total = all.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        ScrollView {
            VStack(alignment: .leading, spacing: Space.lg) {
                header(total: total, count: all.count)
                places
                if let error = store.error {
                    ErrorState(message: error) { store.rescan() }.frame(minHeight: 360)
                } else if store.entries != nil, all.isEmpty {
                    EmptyState("Empty folder", symbol: "folder").frame(minHeight: 360)
                } else {
                    map(sorted(all, by: .size), total: total)
                    if !visible.isEmpty {
                        list(visible: visible, all: all, max: bySize.first?.bytes ?? 0, order: order)
                    }
                    let hidden = all.filter(\.hidden)
                    if !showHidden, !hidden.isEmpty {
                        Button("Show \(hidden.count) hidden · \(LowtideFormat.bytes(hidden.compactMap(\.bytes).reduce(0, +)))") { showHidden = true }
                            .buttonStyle(.lowtide(.quiet)).frame(maxWidth: .infinity)
                    }
                    if visible.count > limit {
                        Button("Show \(min(200, visible.count - limit)) more of \(visible.count - limit)") { limit += 200 }
                            .buttonStyle(.lowtide(.quiet))
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, Space.page + 4)
            .padding(.top, Space.xl)
            .padding(.bottom, Space.page)
            .frame(maxWidth: 1400, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SelectionBar(count: chosen.count, noun: "item", status: LowtideFormat.bytes(chosen.compactMap(\.bytes).reduce(0, +)),
                         clear: { store.checks.clear() }) {
                Button("Move to Trash") { confirm = trash(chosen) }.buttonStyle(.lowtide(.destructive, size: .small))
            }
            .frame(maxWidth: 560).padding(chosen.isEmpty ? 0 : Space.lg)
            .animation(Motion.spring, value: chosen.isEmpty)
        }
        .modifier(Clean.Keys(space: {
            Files.quickLook(chosen.isEmpty ? [touched].compactMap(\.self) : chosen.map(\.path))
        }, delete: { if !chosen.isEmpty { confirm = trash(chosen) } }))
        .confirmation($confirm)
        .onChange(of: store.path) { limit = 200; touched = nil }
        .task { store.start() }
        .onDisappear { store.pause() }
    }

    // MARK: - Where

    private func open(_ path: String, from point: UnitPoint = .center) {
        anchor = point
        // The outgoing map takes the new anchor with it.
        Task { withAnimation(reduceMotion ? Motion.base : .smooth(duration: 0.42)) { store.open(path) } }
    }

    private func label(_ path: String) -> String {
        path == "/" ? "Macintosh HD" : path == home ? "Home" : CleanupFS.name(path)
    }

    /// From ~ inside HOME, else from the disk, to the folder shown.
    private var crumbs: [String] {
        let base = CleanupFS.isInside(store.path, home) ? home : "/"
        var out = [base], path = base
        for part in store.path.dropFirst(base == "/" ? 0 : base.count).split(separator: "/") {
            path = CleanupFS.join(path, String(part))
            // Every disk is under /Volumes: not a place of its own.
            if path != "/Volumes" { out.append(path) }
        }
        return out
    }

    private func header(total: Int64, count: Int) -> some View {
        let crumbs = crumbs
        let tracked = settings.tracked.contains(store.path)
        return HStack(alignment: .center, spacing: Space.md) {
            VStack(alignment: .leading, spacing: 4) {
                // A deep path keeps its end in view.
                ViewThatFits(in: .horizontal) {
                    trail(crumbs)
                    ScrollView(.horizontal, showsIndicators: false) { trail(crumbs) }.defaultScrollAnchor(.trailing)
                }
                .accessibilityLabel("Folder path")
                Text(store.entries == nil ? "Reading" : "\(LowtideFormat.bytes(total))\(store.measuring ? " so far" : "") in \(LowtideFormat.count(count, "item"))")
                    .font(.ui(.sm)).monospacedDigit().foregroundStyle(palette.ink3.color).contentTransition(.numericText())
                    .animation(Motion.base, value: total)
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                if store.path != "/" {
                    IconButton("arrow.up", help: "Enclosing folder (⌘↑)") { open(CleanupFS.parent(store.path)) }
                        .keyboardShortcut(.upArrow, modifiers: .command)
                }
                if store.path != home, store.path != "/" {
                    IconButton(tracked ? "pin.fill" : "pin", help: tracked ? "Unpin this folder" : "Keep one click away, here and in Duplicates", active: tracked) {
                        tracked ? settings.untrack(store.path) : settings.track(store.path)
                    }
                }
                IconButton("folder", help: "Show in Finder") { Files.reveal([store.path]) }
                IconButton("arrow.clockwise", help: store.measuring ? "Measuring" : "Measure again") { store.rescan() }.disabled(store.measuring)
            }
            .fixedSize()
        }
    }

    private func trail(_ crumbs: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            ForEach(crumbs, id: \.self) { crumb in
                let last = crumb == crumbs.last
                Crumb(text: label(crumb), last: last, personal: crumb != home && crumb != "/") { open(crumb) }
                if !last { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.ink4.color) }
            }
        }
        .fixedSize()
    }

    private struct Crumb: View {
        @Environment(\.palette) private var palette
        @State private var hovering = false
        let text: String
        let last: Bool
        let personal: Bool
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                let label = Text(text).font(.title(.xl)).tracking(-0.2)
                    .foregroundStyle((last ? palette.ink : hovering ? palette.ink2 : palette.ink4).color)
                if personal { label.privacyBlur() } else { label }
            }
            .buttonStyle(.plain)
            // Where you are isn't a link, but it isn't dimmed either.
            .allowsHitTesting(!last)
            .onHover { hovering = $0 }
            .animation(Motion.fast, value: hovering)
        }
    }

    /// Home, the disk and the pinned folders, one click away.
    private var places: some View {
        FlowLayout(spacing: 6) {
            ForEach([home, "/"] + settings.tracked.filter { $0 != home && $0 != "/" }, id: \.self) { place in
                Clean.Chip(label(place), on: store.path == place, personal: !Self.usual.contains(label(place))) { open(place) }
                    .help(Clean.hint(Clean.tilde(place)))
                    .contextMenu {
                        if place != home, place != "/" { Button("Unpin") { settings.untrack(place) } }
                        Button("Show in Finder") { Files.reveal([place]) }
                    }
            }
            Clean.Chip("Choose", symbol: "plus", on: false) {
                if let path = CleanupSettings.chooseFolder(prompt: "Open") { open(path) }
            }
        }
    }

    private static let usual: Set<String> = ["Home", "Macintosh HD", "Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures"]

    // MARK: - Map

    private func map(_ bySize: [FolderEntry], total: Int64) -> some View {
        let sized = bySize.filter { ($0.bytes ?? 0) > 0 }
        let whole = Double(max(total, 1))
        let shown = sized.prefix(70).filter { Double($0.bytes ?? 0) / whole > 0.0008 }
        let rest = sized.dropFirst(shown.count)
        let biggest = Double(max(shown.first?.bytes ?? 1, 1))
        var tiles = shown.map { entry in
            let share = Double(entry.bytes ?? 0)
            return MapTile(id: entry.path, name: entry.name, bytes: entry.bytes, weight: share,
                           look: store.checks.has(entry.path) ? .chosen : entry.opens ? .lit((share / biggest).squareRoot()) : .quiet,
                           path: entry.path, icon: !entry.opens, inside: entry.opens ? store.parts[entry.path] ?? [] : [], personal: true,
                           live: store.growing.contains(entry.path), note: share / whole >= 0.01 ? (share / whole).formatted(.percent.precision(.fractionLength(0))) : nil)
        }
        if !rest.isEmpty {
            let bytes = rest.compactMap(\.bytes).reduce(0, +)
            tiles.append(MapTile(id: "rest", name: "+\(rest.count)", bytes: bytes, weight: Double(bytes), look: .rest, note: "\(rest.count) small ones"))
        }
        let waiting = tiles.isEmpty && (store.measuring || store.entries == nil)
        return ZStack {
            if waiting {
                SpaceMapSkeleton().padding(.bottom, 28).transition(.opacity)
            } else {
                SpaceMap(tiles, caption: store.measuring ? "Counting" : "Click to go in, ⌘-click to pick",
                         counting: store.measuring) { tile, point in
                    guard let entry = bySize.first(where: { $0.path == tile.id }) else { return }
                    touched = entry.path
                    if entry.opens, !NSEvent.modifierFlags.contains(.command) {
                        open(entry.path, from: point)
                    } else {
                        // Picked on the map, so it has to be in the list too.
                        if entry.hidden { showHidden = true }
                        store.checks.toggle(entry.path, in: bySize.map(\.path), shift: false)
                    }
                } menu: { tile in
                    if let entry = bySize.first(where: { $0.path == tile.id }) { menu(entry, order: bySize.map(\.path)) }
                }
                .id(store.path)
                .transition(zoom)
            }
        }
        .containerRelativeFrame(.vertical) { height, _ in min(max(height * 0.6, 300), 760) }
        .padding(5)
        .clipShape(.rect(cornerRadius: Radius.lg, style: .continuous))
        .card()
    }

    /// Into a folder, its tile grows to the whole map; out of it, back.
    private var zoom: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let deeper = store.deeper
        return .asymmetric(
            insertion: .scale(scale: deeper ? 0.55 : 1.5, anchor: anchor).combined(with: .opacity),
            removal: .scale(scale: deeper ? 1.7 : 0.65, anchor: anchor).combined(with: .opacity))
    }

    // MARK: - List

    private func list(visible: [FolderEntry], all: [FolderEntry], max: Int64, order: [String]) -> some View {
        let hidden = all.filter(\.hidden).count
        return LazyVStack(spacing: 0) {
            Clean.SelectAll(state: store.checks.state(of: order),
                            text: "\(LowtideFormat.count(visible.count, "item")) · \(LowtideFormat.bytes(visible.compactMap(\.bytes).reduce(0, +)))",
                            onChange: { store.checks.set(order, on: $0) }) {
                IconMenu("line.3.horizontal.decrease", help: "Sort and hidden files") {
                    Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                    if hidden > 0 { Toggle("Show \(hidden) Hidden", isOn: $showHidden) }
                }
            }
            ForEach(visible.prefix(limit)) { entry in
                row(entry, max: max, order: order)
                if entry.id != visible.last?.id { Hairline(inset: 42) }
            }
        }
        .card()
    }

    private func row(_ entry: FolderEntry, max: Int64, order: [String]) -> some View {
        Clean.CheckRow(checked: store.checks.has(entry.path), label: "Select \(Clean.shown(entry.name))",
                       onCheck: {
                           touched = entry.path
                           store.checks.toggle(entry.path, in: order)
                       },
                       onSelect: entry.opens ? { open(entry.path) } : nil) {
            FileIcon(path: entry.path, size: 24)
            Text(entry.name).font(.ui(.sm)).foregroundStyle((entry.hidden ? palette.ink3 : palette.ink).color).lineLimit(1).truncationMode(.middle)
                .privacyBlur()
            if entry.mount { Badge("Another disk") }
            Spacer(minLength: Space.sm)
            Text(entry.modified.map { Clean.relative($0) } ?? "").font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                .frame(width: 112, alignment: .trailing)
            Clean.Share(entry.bytes, of: max, quiet: !entry.opens).frame(width: 96)
            Clean.SizeLabel(bytes: entry.bytes, measuring: entry.bytes == nil && store.measuring && !entry.mount)
                .frame(width: 76, alignment: .trailing)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(palette.ink4.color)
                .opacity(entry.opens ? 1 : 0)
        } menu: {
            menu(entry, order: order)
        }
        .onHover { if $0 { touched = entry.path } }
    }

    @ViewBuilder private func menu(_ entry: FolderEntry, order: [String]) -> some View {
        let targets = store.checks.targets(entry.path, in: order)
        PathMenu(entry.path, count: targets.count, onTrash: {
            confirm = trash((store.entries ?? []).filter { targets.contains($0.path) })
        }) {
            if entry.opens {
                Button("Open in Space Lens") { open(entry.path) }
                Button(settings.tracked.contains(entry.path) ? "Unpin" : "Pin") {
                    settings.tracked.contains(entry.path) ? settings.untrack(entry.path) : settings.track(entry.path)
                }
            }
        }
    }

    private func sorted(_ entries: [FolderEntry], by sort: Sort) -> [FolderEntry] {
        entries.sorted { a, b in
            switch sort {
            case .name: a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .modified: (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
            case .size: (a.bytes ?? -1, b.name) > (b.bytes ?? -1, a.name)
            }
        }
    }

    private func trash(_ entries: [FolderEntry]) -> ConfirmRequest {
        let list = entries.map { Clean.Removal.Item(path: $0.path, name: $0.name, bytes: $0.bytes) }
        return Clean.Removal.request(list) {
            Clean.Removal.run(list, mover: { await FolderScan.trash($0) }, done: { store.forget($0) }, restored: { store.rescan() })
        }
    }
}
