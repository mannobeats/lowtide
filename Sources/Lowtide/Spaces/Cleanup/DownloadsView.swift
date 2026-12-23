import LowtideKit
import SwiftUI

/// Downloads read as a list of decisions: installers for apps already
/// installed, archives already unpacked, copies of copies, here, on the
/// Desktop and in Documents.
struct DownloadsView<Tabs: View>: View {
    enum Show: Hashable { case all, suggested, old, large }
    enum Sort: String, CaseIterable { case newest = "Newest", oldest = "Oldest", largest = "Largest", name = "Name" }

    @Environment(\.palette) private var palette
    var store = DownloadsStore.shared
    let tabs: Tabs
    @State private var show: Show = .all
    @State private var sort: Sort = .largest
    @State private var kind: Download.Kind?
    @State private var search = ""
    @State private var touched: String?
    @State private var confirm: ConfirmRequest?

    private static var large: Int64 { 100_000_000 }

    private func matches(_ item: Download, _ show: Show) -> Bool {
        switch show {
        case .all: true
        case .suggested: !item.hints.isEmpty
        case .old: item.isOld()
        case .large: (item.bytes ?? 0) >= Self.large
        }
    }

    private var visible: [Download] {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        return store.items
            .filter { matches($0, show) && (kind == nil || $0.kind == kind) }
            .filter { needle.isEmpty || "\($0.name) \($0.source ?? "")".lowercased().contains(needle) }
            .sorted { a, b in
                switch sort {
                case .newest: (a.added ?? .distantPast) > (b.added ?? .distantPast)
                case .oldest: (a.added ?? .distantPast) < (b.added ?? .distantPast)
                case .largest: (a.bytes ?? 0, b.name) > (b.bytes ?? 0, a.name)
                case .name: a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
    }

    private func bytes(_ list: [Download]) -> Int64 { list.reduce(0) { $0 + ($1.bytes ?? 0) } }

    var body: some View {
        let items = store.items
        let visible = self.visible
        let order = visible.map(\.path)
        let suggested = items.filter { !$0.hints.isEmpty }
        let chosen = visible.filter { store.checks.has($0.path) }
        let (title, detail) = headline(items: items, suggested: suggested)
        PageScaffold {
            PageHero(title, detail: detail, art: "cleanup") {
                if !suggested.isEmpty {
                    Button("Select \(suggested.count) to clear") {
                        show = .suggested
                        kind = nil
                        search = ""
                        store.checks.only(suggested.map(\.path))
                    }
                    .buttonStyle(.lowtide(.primary, size: .large))
                }
                Button { store.refresh() } label: { Label("Look again", systemImage: "arrow.clockwise") }
                    .buttonStyle(.lowtide(.quiet, size: .large))
                    .disabled(store.loading)
            }
        } content: {
            if !items.isEmpty { KindBar(items: items, kind: $kind) }
            PageToolbar {
                tabs
            } trailing: {
                if !items.isEmpty {
                    FilterField(text: $search, prompt: "Search downloads")
                    IconMenu("arrow.up.arrow.down", help: "Sort") {
                        Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                    }
                }
            }
            if store.loading, !store.loaded {
                SkeletonRows(count: 8, rowHeight: 46).card()
            } else if let error = store.error {
                ErrorState(message: error) { store.refresh() }.frame(minHeight: 240)
            } else if !items.isEmpty {
                LazyVStack(spacing: 0) {
                    HStack(spacing: Space.md) {
                        Checkbox(store.checks.state(of: order), label: "Select all", enabled: !order.isEmpty) {
                            store.checks.set(order, on: store.checks.state(of: order) != .on)
                        }
                        Segmented($show, [(.all, "All"), (.suggested, "Can go"), (.old, "Over 3 months"), (.large, "Over 100 MB")],
                                  counts: [.suggested: suggested.count])
                        Spacer(minLength: Space.sm)
                        Text("\(LowtideFormat.count(visible.count, "item")) · \(LowtideFormat.bytes(bytes(visible)))")
                            .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color).lineLimit(1)
                    }
                    .padding(.leading, Space.sm).padding(.trailing, Space.lg)
                    .frame(height: 48)
                    if visible.isEmpty {
                        EmptyState("Nothing matches", symbol: "line.3.horizontal.decrease").frame(height: 220)
                    } else {
                        let biggest = visible.compactMap(\.bytes).max() ?? 0
                        ForEach(visible) { item in
                            Hairline(inset: 42)
                            row(item, order: order, biggest: biggest)
                        }
                    }
                }
                .card()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SelectionBar(count: chosen.count, noun: "item", status: LowtideFormat.bytes(bytes(chosen)), clear: { store.checks.clear() }) {
                Button("Move to Trash") { confirm = trash(chosen) }.buttonStyle(.lowtide(.destructive, size: .small))
            }
            .frame(maxWidth: 560).padding(chosen.isEmpty ? 0 : Space.lg)
            .animation(Motion.spring, value: chosen.isEmpty)
        }
        .modifier(Clean.Keys(space: { Files.quickLook(chosen.isEmpty ? [touched].compactMap(\.self) : chosen.map(\.path)) },
                             delete: { if !chosen.isEmpty { confirm = trash(chosen) } }))
        .confirmation($confirm)
        .task { store.start() }
    }

    private func row(_ item: Download, order: [String], biggest: Int64) -> some View {
        let folder = Clean.tilde(CleanupFS.parent(item.path))
        let elsewhere = folder == "~/Downloads" ? nil : folder
        return Clean.CheckRow(checked: store.checks.has(item.path), label: "Select \(Clean.shown(item.name))", onCheck: {
            touched = item.path
            store.checks.toggle(item.path, in: order)
        }) {
            FileIcon(path: item.path, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Space.sm) {
                    Text(item.name).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1).truncationMode(.middle).privacyBlur()
                    ForEach(item.hints, id: \.self) { Badge($0.label).fixedSize() }
                }
                let line = [elsewhere, item.source].compactMap(\.self).joined(separator: " · ")
                if !line.isEmpty {
                    Text(line).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.middle).privacyBlur()
                }
            }
            .padding(.vertical, 5)
            Spacer(minLength: Space.sm)
            Text(item.added.map { Clean.relative($0) } ?? "").font(.ui(.xs)).foregroundStyle(palette.ink4.color).lineLimit(1).frame(width: 104, alignment: .trailing)
            Clean.Share(item.bytes, of: biggest, quiet: item.hints.isEmpty).frame(width: 84)
            Clean.SizeLabel(bytes: item.bytes, strong: (item.bytes ?? 0) >= Self.large, measuring: item.bytes == nil && store.measuring)
                .frame(width: 80, alignment: .trailing)
        } menu: {
            let targets = store.checks.targets(item.path, in: order)
            PathMenu(item.path, count: targets.count, onTrash: {
                confirm = trash(store.items.filter { targets.contains($0.path) })
            }) {
                if item.isDir {
                    Button("Open in Space Lens") { LensStore.shared.show(item.path) }
                }
            }
        }
        .onHover { if $0 { touched = item.path } }
    }

    private func trash(_ items: [Download]) -> ConfirmRequest {
        let list = items.map { Clean.Removal.Item(path: $0.path, name: $0.name, bytes: $0.bytes) }
        return Clean.Removal.request(list) {
            Clean.Removal.run(list, mover: { await FolderScan.trash($0) }, done: { store.forget($0) }, restored: { store.refresh() })
        }
    }

    private func headline(items: [Download], suggested: [Download]) -> (String, String?) {
        if store.loading, !store.loaded { return ("Reading Downloads", nil) }
        if store.error != nil { return ("Downloads couldn’t be read", nil) }
        if items.isEmpty { return ("Downloads is clear", "No installers on the Desktop or in Documents either") }
        let all = "\(LowtideFormat.count(items.count, "item")), \(LowtideFormat.bytes(bytes(items)))\(store.measuring ? " so far" : "")"
        guard !suggested.isEmpty else { return ("\(LowtideFormat.bytes(bytes(items))) in Downloads", LowtideFormat.count(items.count, "item")) }
        return ("\(LowtideFormat.bytes(bytes(suggested))) you can clear", "Used installers, unpacked archives and extra copies, out of \(all)")
    }
}

/// Where the folder's space goes, by kind; a segment filters the list.
private struct KindBar: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let items: [Download]
    @Binding var kind: Download.Kind?

    var body: some View {
        let totals = Dictionary(grouping: items, by: \.kind)
            .map { (kind: $0.key, bytes: $0.value.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }, count: $0.value.count) }
            .sorted { ($0.bytes, $1.kind.label) > ($1.bytes, $0.kind.label) }
        let sum = Double(max(totals.reduce(Int64(0)) { $0 + $1.bytes }, 1))
        VStack(alignment: .leading, spacing: Space.sm) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(Array(totals.enumerated()), id: \.element.kind) { index, entry in
                        Rectangle().fill(tone(index).color)
                            .opacity(kind == nil || kind == entry.kind ? 1 : 0.25)
                            .frame(width: max(4, (geo.size.width - CGFloat(totals.count * 2)) * Double(entry.bytes) / sum))
                            .onTapGesture { toggle(entry.kind) }
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.md, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Radius.md, style: .continuous).strokeBorder(palette.edge).allowsHitTesting(false) }
                .animation(Motion.slow, value: totals.map(\.bytes))
            }
            .frame(height: 26)
            .accessibilityHidden(true)
            FlowLayout(spacing: Space.lg) {
                ForEach(Array(totals.enumerated()), id: \.element.kind) { index, entry in
                    Button { toggle(entry.kind) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(tone(index).color).frame(width: 7, height: 7)
                            Text(entry.kind.label).foregroundStyle((kind == entry.kind ? palette.ink : palette.ink3).color)
                            Text(LowtideFormat.bytes(entry.bytes)).foregroundStyle(palette.ink4.color)
                        }
                        .font(.ui(.xs)).monospacedDigit().contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(kind == entry.kind ? .isSelected : [])
                }
            }
        }
        .animation(Motion.base, value: kind)
    }

    /// Biggest is brightest: one ramp in the space's hue.
    private func tone(_ index: Int) -> ColorValue { palette.place(hue).opacity([0.95, 0.7, 0.52, 0.38, 0.28, 0.2, 0.15][min(index, 6)]) }

    private func toggle(_ next: Download.Kind) { kind = kind == next ? nil : next }
}
