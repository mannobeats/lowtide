import LowtideKit
import SwiftUI

/// Docker's disk data as objects to filter, select and delete, through the
/// docker CLI. Docker keeps no trash, so every delete is confirmed.
struct DockerPanel: View {
    @Environment(\.palette) private var palette
    var store = DockerStore.shared
    let search: String

    var body: some View {
        Group {
            switch store.inventory?.state {
            case nil:
                if store.loading { SkeletonRows(count: 3, rowHeight: 44).card() }
            case .missing:
                EmptyView()
            case .stopped:
                HStack(spacing: Space.md) {
                    Clean.Tile(symbol: "shippingbox")
                    Text("Docker").font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                    Text(store.starting ? "Starting" : "Not running").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                    Spacer()
                    if store.starting { ProgressView().controlSize(.small) } else {
                        Button("Start") { store.startDocker() }.buttonStyle(.lowtide(.secondary, size: .small))
                    }
                }
                .padding(.horizontal, Space.lg).frame(height: 56)
                .card()
            case .running:
                if let inventory = store.inventory { DockerManager(inventory: inventory, store: store, search: search) }
            }
        }
        .task { store.start() }
    }
}

private struct DockerManager: View {
    enum Tab: Hashable { case images, containers, volumes, cache }
    enum Filter: Hashable { case all, unused, dangling, used, stopped, running, anonymous }

    /// One row of any Docker table, normalised for selection and sizing.
    struct Row: Identifiable {
        let id: String
        let title: String
        var dimTitle = false
        let subtitle: String
        let status: String
        var statusTone: Tone = .neutral
        let bytes: Int64
        /// Why it can't be deleted, or nil.
        let blocked: String?
        let search: String
    }

    @Environment(\.palette) private var palette
    let inventory: DockerInventory
    @Bindable var store: DockerStore
    let search: String
    @State private var tab: Tab = .images
    @State private var filter: Filter = .unused
    @State private var localSearch = ""
    @State private var confirm: ConfirmRequest?

    var body: some View {
        let rows = self.rows
        let removable = rows.filter { $0.blocked == nil }.map(\.id)
        let chosen = rows.filter { store.checks.has($0.id) }
        Pane("Docker", subtitle: "\(LowtideFormat.bytes(inventory.unusedImageBytes)) in unused images") {
            HStack(spacing: Space.xs) {
                if store.loading { ProgressView().controlSize(.mini) }
                IconButton("arrow.clockwise", help: "Look again") { store.refresh() }.disabled(store.loading)
            }
        } content: {
            VStack(spacing: 0) {
                PageToolbar {
                    Segmented($tab, [(.images, "Images"), (.containers, "Containers"), (.volumes, "Volumes"), (.cache, "Build cache")],
                              counts: [.images: inventory.images.count, .containers: inventory.containers.count, .volumes: inventory.volumes.count])
                } trailing: {
                    if tab != .cache {
                        if filter != .all { Clean.Chip(label(filter), symbol: "xmark", on: true) { filter = .all } }
                        FilterField(text: $localSearch, prompt: "Name or ID")
                        IconMenu("line.3.horizontal.decrease", help: "Filter") {
                            Picker("Show", selection: $filter) { ForEach(filters, id: \.self) { Text(label($0)).tag($0) } }.pickerStyle(.inline)
                        }
                    }
                }
                .padding(.horizontal, Space.lg).padding(.bottom, Space.md)
                Hairline()
                if tab == .cache {
                    BuildCache(inventory: inventory, store: store)
                } else if rows.isEmpty {
                    EmptyState(filter == .all && localSearch.isEmpty ? "No \(kind.rawValue)s" : "Nothing matches", symbol: "shippingbox").frame(height: 180)
                } else {
                    let bytes = chosen.reduce(Int64(0)) { $0 + $1.bytes }
                    HStack(spacing: Space.md) {
                        Checkbox(store.checks.state(of: removable), label: "Select all", enabled: !removable.isEmpty) {
                            store.checks.set(removable, on: store.checks.state(of: removable) != .on)
                        }
                        Text(chosen.isEmpty ? LowtideFormat.count(rows.count, kind.rawValue)
                             : "\(LowtideFormat.count(chosen.count, kind.rawValue)) · \(LowtideFormat.bytes(bytes))")
                            .font(.ui(.xs)).monospacedDigit().foregroundStyle((chosen.isEmpty ? palette.ink3 : palette.ink).color)
                        Spacer(minLength: Space.sm)
                        if !chosen.isEmpty {
                            Button("Delete") { confirm = request(chosen.map(\.id)) }.buttonStyle(.lowtide(.destructive, size: .small))
                        }
                    }
                    .padding(.leading, Space.sm).padding(.trailing, Space.lg)
                    .frame(height: 40)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            let biggest = rows.first?.bytes ?? 0
                            ForEach(rows) { row in
                                Hairline(inset: 42)
                                rowView(row, order: removable, biggest: biggest)
                            }
                        }
                    }
                    .frame(height: min(CGFloat(rows.count) * 47, 384))
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .confirmation($confirm)
        .onChange(of: tab) {
            filter = tab == .containers ? .stopped : .unused
            store.checks.clear()
        }
        .onChange(of: filter) { store.checks.clear() }
    }

    private var kind: Docker.Kind {
        switch tab {
        case .containers: .container
        case .volumes: .volume
        default: .image
        }
    }

    private var filters: [Filter] {
        switch tab {
        case .images: [.all, .unused, .dangling, .used]
        case .containers: [.all, .stopped, .running]
        case .volumes: [.all, .unused, .anonymous, .used]
        case .cache: []
        }
    }

    private func label(_ filter: Filter) -> String {
        switch filter {
        case .all: "All"
        case .unused: "Unused"
        case .dangling: "Untagged"
        case .used: "In use"
        case .stopped: "Stopped"
        case .running: "Running"
        case .anonymous: "Anonymous"
        }
    }

    private func short(_ id: String) -> String { String(id.replacingOccurrences(of: "sha256:", with: "").prefix(12)) }

    private var rows: [Row] {
        var list: [Row] = []
        switch tab {
        case .images:
            list = inventory.images.filter { image in
                switch filter {
                case .unused: image.containers == 0
                case .dangling: image.dangling
                case .used: image.containers > 0
                default: true
                }
            }.map { image in
                Row(id: image.reference, title: image.dangling ? "Untagged" : "\(image.repository):\(image.tag)", dimTitle: image.dangling,
                    subtitle: "\(short(image.imageID)) · \(image.created)",
                    status: image.containers > 0 ? LowtideFormat.count(image.containers, "container") : "Unused",
                    bytes: image.uniqueBytes ?? image.bytes,
                    blocked: image.containers > 0 ? "In use by \(LowtideFormat.count(image.containers, "container"))" : nil,
                    search: "\(image.repository):\(image.tag) \(image.imageID)".lowercased())
            }
        case .containers:
            list = inventory.containers.filter { container in
                switch filter {
                case .running: container.running
                case .stopped: !container.running
                default: true
                }
            }.map { container in
                Row(id: container.id, title: container.name, subtitle: "\(container.image) · \(container.created)",
                    status: container.status, statusTone: container.running ? .ok : .neutral, bytes: container.bytes,
                    blocked: container.running ? "Running. Stop it to delete it" : nil,
                    search: "\(container.name) \(container.image) \(container.id)".lowercased())
            }
        case .volumes:
            list = inventory.volumes.filter { volume in
                let used = (volume.links ?? 0) > 0
                switch filter {
                case .unused: return !used
                case .used: return used
                case .anonymous: return volume.anonymous
                default: return true
                }
            }.map { volume in
                let links = volume.links ?? 0
                return Row(id: volume.name, title: volume.anonymous ? String(volume.name.prefix(12)) : volume.name, dimTitle: volume.anonymous,
                           subtitle: (volume.anonymous ? "Anonymous · " : "") + volume.driver,
                           status: links > 0 ? LowtideFormat.count(links, "container") : "Unused", bytes: volume.bytes ?? 0,
                           blocked: links > 0 ? "Mounted by \(LowtideFormat.count(links, "container"))" : nil,
                           search: volume.name.lowercased())
            }
        case .cache:
            return []
        }
        let words = "\(search) \(localSearch)".lowercased().split(separator: " ")
        return list.filter { row in words.allSatisfy { row.search.contains($0) } }.sorted { $0.bytes > $1.bytes }
    }

    private func rowView(_ row: Row, order: [String], biggest: Int64) -> some View {
        Clean.CheckRow(checked: store.checks.has(row.id), disabled: row.blocked != nil, label: "Select \(Clean.shown(row.title, kind.rawValue))", help: row.blocked,
                       onCheck: { store.checks.toggle(row.id, in: order) }) {
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(row.dimTitle ? .ui(.xs) : .mono(.xs))
                    .foregroundStyle((row.dimTitle ? palette.ink3 : palette.ink).color).lineLimit(1).truncationMode(.middle).privacyBlur()
                Text(row.subtitle).font(.mono(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1).privacyBlur()
            }
            Spacer(minLength: Space.sm)
            Text(row.status).font(.ui(.xs)).foregroundStyle((row.statusTone == .ok ? palette.ok : row.blocked == nil ? palette.ink2 : palette.ink3).color)
                .lineLimit(1).frame(width: 120, alignment: .trailing)
            Clean.Share(row.bytes, of: biggest, quiet: row.blocked != nil).frame(width: 84)
            Clean.SizeLabel(bytes: row.bytes).frame(width: 80, alignment: .trailing)
        } menu: {
            if let blocked = row.blocked {
                Text(blocked)
            } else {
                Button(store.checks.has(row.id) ? "Deselect" : "Select") { store.checks.toggle(row.id, in: order, shift: false) }
                Button("Delete…", role: .destructive) { confirm = request(store.checks.targets(row.id, in: order)) }
            }
            Divider()
            Button("Copy ID") { Files.copy(row.id) }
        }
        .opacity(row.blocked == nil ? 1 : 0.55)
    }

    private func request(_ ids: [String]) -> ConfirmRequest {
        let kind = self.kind
        let sizes = Dictionary(rows.map { ($0.id, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        let bytes = ids.compactMap { sizes[$0] }.reduce(0, +)
        return ConfirmRequest(
            title: "Delete \(LowtideFormat.count(ids.count, "Docker \(kind.rawValue)"))?",
            message: "\(LowtideFormat.bytes(bytes)), for good: Docker has no trash."
                + (kind == .volume ? " Volumes hold data such as databases." : ""),
            confirm: "Delete \(LowtideFormat.count(ids.count, kind.rawValue))") {
                store.remove(kind, ids, sizes: sizes)
            }
    }
}

private struct BuildCache: View {
    @Environment(\.palette) private var palette
    let inventory: DockerInventory
    let store: DockerStore
    @State private var confirm: ConfirmRequest?

    var body: some View {
        HStack(spacing: Space.lg) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(LowtideFormat.bytes(inventory.buildCacheBytes)) of build layers").font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                Text("\(LowtideFormat.bytes(inventory.buildCacheReclaimable)) unused").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
            }
            .monospacedDigit()
            Spacer()
            Button {
                store.prune(all: false)
            } label: {
                HStack(spacing: 5) {
                    if store.pruning == false { ProgressView().controlSize(.mini) }
                    Text("Clear unused")
                }
            }
            .buttonStyle(.lowtide(.secondary, size: .small))
            .disabled(store.pruning != nil || inventory.buildCacheReclaimable == 0)
            Button {
                confirm = ConfirmRequest(
                    title: "Clear the whole build cache?",
                    message: "\(LowtideFormat.bytes(inventory.buildCacheBytes)), for good. The next build of each image starts from scratch.",
                    confirm: "Delete build cache") { store.prune(all: true) }
            } label: {
                HStack(spacing: 5) {
                    if store.pruning == true { ProgressView().controlSize(.mini) }
                    Text("Clear all")
                }
            }
            .buttonStyle(.lowtide(.destructive, size: .small))
            .disabled(store.pruning != nil || inventory.buildCacheBytes == 0)
        }
        .padding(Space.lg)
        .confirmation($confirm)
    }
}
