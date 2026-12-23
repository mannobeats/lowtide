import LowtideKit
import SwiftUI

/// A duplicate scan, kept outside the page so a long one survives
/// navigation (and shows in the status bar).
@Observable
final class DuplicatesStore {
    static let shared = DuplicatesStore()

    enum MinSize: Int64, CaseIterable, Hashable {
        case k100 = 100_000, m1 = 1_000_000, m10 = 10_000_000, m100 = 100_000_000
        var label: String {
            switch self {
            case .k100: "100 KB"
            case .m1: "1 MB"
            case .m10: "10 MB"
            case .m100: "100 MB"
            }
        }
    }

    var roots: Set<String> = []
    var minSize: MinSize = .m1
    var keep: DuplicateFinder.KeepRule = .oldest
    private(set) var groups: [DuplicateGroup] = []
    private(set) var progress: DuplicateProgress?
    private(set) var scanning = false
    private(set) var finished: Date?
    /// Paths marked for the Trash.
    var selected: Set<String> = []
    private var job: Jobs.Job?

    var wasted: Int64 { groups.reduce(0) { $0 + $1.wasted } }
    /// Files listed so far.
    private(set) var listed = 0

    func start() {
        if roots.isEmpty { roots = Set(CleanupSettings.shared.tracked) }
    }

    func scan() {
        job?.cancel()
        groups = []
        selected = []
        progress = nil
        listed = 0
        finished = nil
        scanning = true
        let roots = Array(self.roots), minBytes = minSize.rawValue
        job = Jobs.shared.start("Finding duplicates", page: .duplicates) { [self] job in
            defer { scanning = false }
            // Groups can arrive by the hundred a second: the page takes
            // them in batches.
            let events = AsyncStream<Event> { continuation in
                let task = Task.detached(priority: .utility) {
                    _ = await DuplicateFinder.scan(roots, minBytes: minBytes, progress: { continuation.yield(.progress($0)) },
                                                   onGroup: { continuation.yield(.group($0)) })
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            var pending: [DuplicateGroup] = []
            var flushed = ContinuousClock.now
            for await event in events {
                switch event {
                case .progress(let next):
                    progress = next
                    if case .hashing(let done, let total) = next, total > 0 {
                        job.progress = Double(done) / Double(total)
                        job.detail = "Comparing \(LowtideFormat.bytes(done)) of \(LowtideFormat.bytes(total))"
                    } else if case .walking(let files) = next {
                        listed = files
                        job.detail = "\(files.formatted()) files listed"
                    }
                case .group(let group):
                    pending.append(group)
                }
                if ContinuousClock.now - flushed > .milliseconds(150), !pending.isEmpty {
                    groups += pending
                    pending = []
                    flushed = .now
                }
            }
            groups += pending
            if !Task.isCancelled { finished = Date() }
        }
    }

    private enum Event: Sendable {
        case progress(DuplicateProgress)
        case group(DuplicateGroup)
    }

    func cancel() {
        job?.cancel()
        scanning = false
    }

    func autoSelect(_ rule: DuplicateFinder.KeepRule) {
        keep = rule
        selected = DuplicateFinder.extras(groups, rule: rule)
    }

    /// The last unselected copy of a group can't be selected: one stays.
    func toggle(_ path: String, in group: DuplicateGroup) {
        if selected.contains(path) {
            selected.remove(path)
        } else if group.files.filter({ !selected.contains($0.path) }).count > 1 {
            selected.insert(path)
        }
    }

    /// Copies put back from the Trash.
    func restore(_ before: [DuplicateGroup]) { groups = before }

    /// Drops trashed files; a group left with one file is no longer a dupe.
    func prune(_ removed: [String]) {
        let gone = Set(removed)
        selected.subtract(gone)
        groups = groups.compactMap { group in
            var group = group
            group.files.removeAll { gone.contains($0.path) }
            return group.files.count > 1 ? group : nil
        }
    }
}

/// Identical files anywhere in the folders picked: compared by size, then
/// byte for byte; a rule keeps one copy of each and selects the rest.
struct DuplicatesPage: View {
    @Environment(\.palette) private var palette
    @Bindable var store = DuplicatesStore.shared
    var settings = CleanupSettings.shared
    @State private var limit = 60
    @State private var confirm: ConfirmRequest?

    var body: some View {
        let sorted = store.groups.sorted { ($0.wasted, $1.id) > ($1.wasted, $0.id) }
        let marked = store.selected
        let freed = marked.isEmpty ? 0 : sorted.reduce(Int64(0)) { $0 + $1.freed(marked) }
        VStack(spacing: 0) {
            PageHeader("Duplicates", description: description) {
                EmptyView()
            } action: {
                if store.scanning {
                    Button("Stop") { store.cancel() }.buttonStyle(.secondary)
                } else if store.finished != nil || !sorted.isEmpty {
                    Button { store.scan() } label: { Label("Scan again", systemImage: "arrow.clockwise") }
                        .buttonStyle(.secondary).disabled(store.roots.isEmpty)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.lg) {
                        if store.scanning { Scanning(store: store) }
                        if !sorted.isEmpty {
                            results(sorted, proxy: proxy)
                        } else if !store.scanning {
                            setup
                        }
                    }
                    .padding(.horizontal, Space.page + 4)
                    .padding(.top, Space.xs)
                    .padding(.bottom, Space.page)
                    .frame(maxWidth: 1180, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SelectionBar(count: marked.count, noun: "copy", plural: "copies", status: LowtideFormat.bytes(freed), clear: { store.selected = [] }) {
                Button("Move to Trash") { confirm = trash(marked) }.buttonStyle(.lowtide(.destructive, size: .small))
            }
            .frame(maxWidth: 560).padding(marked.isEmpty ? 0 : Space.lg)
            .animation(Motion.spring, value: marked.isEmpty)
        }
        .modifier(Clean.Keys(space: nil, delete: { if !marked.isEmpty { confirm = trash(marked) } }))
        .confirmation($confirm)
        .task { store.start() }
    }

    private var description: String? {
        if store.groups.isEmpty { return store.scanning ? "Looking for identical files" : store.finished != nil ? "No two files are identical" : nil }
        return "\(LowtideFormat.count(store.groups.count, "file")) stored more than once, \(LowtideFormat.bytes(store.wasted)) in copies"
    }

    // MARK: - Before a scan

    private var setup: some View {
        VStack(spacing: Space.page) {
            VStack(spacing: Space.md) {
                HeroArt("cleanup", size: 96)
                Text(store.finished == nil ? "The same file, twice?" : "No duplicates here").font(.title(.xl)).tracking(-0.3).foregroundStyle(palette.ink.color)
                Text(store.finished == nil ? "Pick where to look. Files are compared byte for byte." : "Try other folders or smaller files.")
                    .font(.ui(.sm)).foregroundStyle(palette.ink3.color)
            }
            .multilineTextAlignment(.center)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 180), spacing: Space.md)], spacing: Space.md) {
                ForEach(Array(Set(settings.tracked).union(store.roots)).sorted { CleanupFS.name($0) < CleanupFS.name($1) }, id: \.self) { folder in
                    FolderCard(path: folder, on: store.roots.contains(folder)) {
                        if store.roots.contains(folder) { store.roots.remove(folder) } else { store.roots.insert(folder) }
                    } forget: {
                        store.roots.remove(folder)
                        settings.untrack(folder)
                    }
                }
                AddCard {
                    if let path = CleanupSettings.chooseFolder(prompt: "Look Here") { add(path) }
                }
            }
            .frame(maxWidth: 660)
            HStack(spacing: Space.md) {
                Text("Files over").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                Segmented($store.minSize, DuplicatesStore.MinSize.allCases.map { ($0, $0.label) })
            }
            Button("Find duplicates") { store.scan() }
                .buttonStyle(.lowtide(.primary, size: .large)).disabled(store.roots.isEmpty)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.page)
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.map(\.path).filter(CleanupFS.isFolder)
            folders.forEach(add)
            return !folders.isEmpty
        }
    }

    private func add(_ path: String) {
        settings.track(path)
        store.roots.insert(path)
    }

    private struct FolderCard: View {
        @Environment(\.palette) private var palette
        let path: String
        let on: Bool
        let toggle: () -> Void
        let forget: () -> Void

        var body: some View {
            Button(action: toggle) {
                VStack(spacing: Space.sm) {
                    FileIcon(path: path, size: 48).opacity(on ? 1 : 0.45)
                    let name = Text(path == Paths.home.path ? "Home" : CleanupFS.name(path)).font(.ui(.sm, .medium))
                        .foregroundStyle((on ? palette.ink : palette.ink3).color).lineLimit(1).truncationMode(.middle)
                    if CleanupSettings.standardFolders.contains(path) { name } else { name.privacyBlur() }
                }
                .frame(maxWidth: .infinity).frame(height: 104)
                .overlay(alignment: .topTrailing) { CheckMark(state: on ? .on : .off).padding(Space.sm) }
            }
            .buttonStyle(.card)
            .contextMenu {
                PathMenu(path)
                Divider()
                Button("Remove from This List", action: forget)
            }
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    private struct AddCard: View {
        @Environment(\.palette) private var palette
        @State private var hovering = false
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                VStack(spacing: Space.sm) {
                    Image(systemName: "plus").font(.system(size: 18, weight: .medium)).frame(height: 48)
                    Text("Add a folder").font(.ui(.sm))
                }
                .foregroundStyle((hovering ? palette.ink2 : palette.ink4).color)
                .frame(maxWidth: .infinity).frame(height: 104)
                .overlay { RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(palette.line.color, style: StrokeStyle(lineWidth: 1, dash: [4, 4])) }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        }
    }

    // MARK: - Results

    @ViewBuilder private func results(_ sorted: [DuplicateGroup], proxy: ScrollViewProxy) -> some View {
        let biggest = Double(max(sorted.first?.wasted ?? 1, 1))
        let tiles = sorted.prefix(60).filter { $0.wasted > 0 }.map { group in
            MapTile(id: group.id, name: group.files[0].name, bytes: group.wasted, weight: Double(group.wasted),
                    look: group.files.contains { store.selected.contains($0.path) } ? .chosen : .lit((Double(group.wasted) / biggest).squareRoot()),
                    path: group.files[0].path, icon: true, personal: true, note: "\(group.files.count) copies")
        }
        if tiles.count > 2 {
            SpaceMap(Array(tiles), caption: "What the extra copies take") { tile, _ in
                if let at = sorted.firstIndex(where: { $0.id == tile.id }) { limit = max(limit, at + 1) }
                withAnimation(Motion.slow) { proxy.scrollTo(tile.id, anchor: .center) }
            } menu: { tile in
                if let group = sorted.first(where: { $0.id == tile.id }) { PathMenu(group.files[0].path) }
            }
            .frame(height: 240)
            .padding(5)
            .card()
        }
        HStack(spacing: Space.md) {
            Text("Keep the").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
            // Picking a rule is a preference; the button selects by it.
            Segmented($store.keep, DuplicateFinder.KeepRule.allCases.map { ($0, $0.label) })
            Spacer(minLength: 0)
            Button("Select the rest") { store.autoSelect(store.keep) }
                .buttonStyle(.lowtide(store.selected.isEmpty ? .primary : .secondary, size: .regular)).disabled(store.scanning)
        }
        .onChange(of: store.keep) { if !store.selected.isEmpty { store.autoSelect(store.keep) } }
        LazyVStack(spacing: Space.md) {
            ForEach(sorted.prefix(limit)) { group in
                GroupCard(group: group, store: store) { file in confirm = trash([file.path]) }.id(group.id)
            }
        }
        if sorted.count > limit {
            Button("Show \(min(100, sorted.count - limit)) more of \(sorted.count - limit)") { limit += 100 }
                .buttonStyle(.lowtide(.quiet)).frame(maxWidth: .infinity)
        }
    }

    private func trash(_ paths: Set<String>) -> ConfirmRequest {
        let before = store.groups
        let items = before.flatMap { group -> [Clean.Removal.Item] in
            let mine = group.files.filter { paths.contains($0.path) }
            // What the group gives back, on its first copy: clones give nothing.
            return mine.enumerated().map { index, file in
                Clean.Removal.Item(path: file.path, name: file.name, bytes: index == 0 ? group.freed(paths) : 0)
            }
        }
        return Clean.Removal.request(items) {
            Clean.Removal.run(items, mover: { await FolderScan.trash($0) }, done: { store.prune($0) }, restored: { store.restore(before) })
        }
    }
}

/// A scan under way: three numbers that climb, and how far it is.
private struct Scanning: View {
    @Environment(\.palette) private var palette
    let store: DuplicatesStore

    var body: some View {
        let compared: (done: Int64, total: Int64)? = if case .hashing(let done, let total) = store.progress, total > 0 { (done, total) } else { nil }
        VStack(alignment: .leading, spacing: Space.lg) {
            HStack(alignment: .top, spacing: Space.page) {
                number(store.listed.formatted(), "files listed")
                number(compared.map { LowtideFormat.bytes($0.done) } ?? "–", compared.map { "of \(LowtideFormat.bytes($0.total)) compared" } ?? "compared")
                number(LowtideFormat.bytes(store.wasted), "in copies")
                Spacer(minLength: 0)
            }
            if let compared {
                Meter(value: Double(compared.done) / Double(compared.total), height: 6)
            } else {
                ProgressView().progressViewStyle(.linear).tint(palette.brand.color)
            }
        }
        .padding(Space.xl)
        .card()
    }

    private func number(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title(.xxl)).tracking(-0.5).foregroundStyle(palette.ink.color).contentTransition(.numericText())
                .animation(Motion.base, value: value)
            Text(label).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
        }
        .monospacedDigit().lineLimit(1)
    }
}

private struct GroupCard: View {
    @Environment(\.palette) private var palette
    let group: DuplicateGroup
    let store: DuplicatesStore
    let onTrash: (DuplicateFile) -> Void

    var body: some View {
        let first = group.files[0]
        let marked = group.files.count { store.selected.contains($0.path) }
        HStack(alignment: .top, spacing: 0) {
            Button { Files.quickLook([first.path]) } label: { Thumbnail(path: first.path, size: 72) }
                .buttonStyle(.plain)
                .help("Quick Look")
                .padding(Space.lg)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Text(first.name).font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color).lineLimit(1).truncationMode(.middle).privacyBlur()
                    Text("\(group.files.count) × \(LowtideFormat.bytes(group.bytes))").font(.ui(.xs)).foregroundStyle(palette.ink3.color).fixedSize()
                    Spacer(minLength: Space.sm)
                    if group.wasted > 0 {
                        Text(LowtideFormat.bytes(group.wasted)).font(.mono(.sm)).foregroundStyle(palette.ink.color).fixedSize()
                    } else {
                        Badge("Takes no extra space").help("The copies share their storage")
                    }
                }
                .monospacedDigit()
                .padding(.trailing, Space.lg)
                .frame(height: 46)
                ForEach(group.files) { file in
                    Hairline(inset: 0)
                    copy(file, marked: marked)
                }
            }
        }
        .card()
    }

    private func copy(_ file: DuplicateFile, marked: Int) -> some View {
        let on = store.selected.contains(file.path)
        // The last copy not selected can't be: one always stays.
        let last = !on && marked == group.files.count - 1
        return Clean.CheckRow(checked: on, disabled: last, label: "Remove the copy in \(Clean.shown(CleanupFS.name(CleanupFS.parent(file.path)), "a folder"))",
                              help: last ? "One copy always stays" : nil, onCheck: { store.toggle(file.path, in: group) }) {
            // Copies differ by folder: long paths lose their start, not their end.
            Text(Clean.tilde(CleanupFS.parent(file.path)))
                .font(.ui(.xs)).foregroundStyle((on ? palette.ink4 : palette.ink2).color).strikethrough(on, color: palette.ink4.color)
                .lineLimit(1).truncationMode(.head).privacyBlur()
            if file.name != group.files[0].name {
                Text(file.name).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.middle).privacyBlur().layoutPriority(-1)
            }
            Spacer(minLength: Space.sm)
            Text(Clean.relative(file.modified)).font(.ui(.xs)).foregroundStyle(palette.ink4.color).fixedSize()
        } menu: {
            PathMenu(file.path, onTrash: last ? nil : { onTrash(file) }) {
                Button(on ? "Keep This Copy" : "Select This Copy") { store.toggle(file.path, in: group) }.disabled(last)
            }
        }
    }
}
