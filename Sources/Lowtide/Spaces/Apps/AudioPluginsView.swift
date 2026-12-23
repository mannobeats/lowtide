import LowtideKit
import SwiftUI

/// Audio plug-ins as products (one Serum, whatever its formats), and the
/// selected one's every format, preset, content library and receipt.
struct AudioPluginsView: View {
    @Environment(\.palette) private var palette
    private var model = AddonsModel.shared
    @State private var query = ""
    @State private var format = "all"
    @State private var sort: Sort = .size
    @State private var selectedID: String?
    @State private var checks = Checks<String>()
    @State private var confirm: ConfirmRequest?

    enum Sort: String, CaseIterable {
        case size, vendor, name
        var label: String {
            switch self {
            case .size: "Largest"
            case .vendor: "Vendor"
            case .name: "Name"
            }
        }
    }

    private var visible: [PluginProduct] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return model.plugins
            .filter { format == "all" || $0.formats.contains { $0.format == format } }
            .filter { needle.isEmpty || "\($0.name) \($0.vendor ?? "")".lowercased().contains(needle) }
            .sorted {
                switch sort {
                case .name: $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                case .vendor: ($0.vendor ?? "~", $0.name) < ($1.vendor ?? "~", $1.name)
                case .size: ($0.bytes ?? -1) > ($1.bytes ?? -1)
                }
            }
    }

    private func bytes(_ list: [PluginProduct]) -> Int64 { list.compactMap(\.bytes).reduce(0, +) }

    var body: some View {
        let visible = visible
        let order = visible.map(\.id)
        let summary = "\(visible.count) · \(LowtideFormat.bytes(bytes(visible)))"
        SplitList(query: $query, searchPrompt: "Search plug-ins or vendors",
                  selectAll: visible.isEmpty ? nil : (checks.state(of: order), summary, { checks.set(order, on: checks.state(of: order) != .on) })) {
            HStack(spacing: Space.sm) {
                Segmented($sort, Sort.allCases.map { ($0, $0.label) })
                Spacer(minLength: 0)
                formatMenu
            }
        } list: {
            list(visible, order: order)
        } detail: {
            detail(visible)
        }
        .onChange(of: model.plugins.map(\.id)) { _, ids in
            checks.keep(Set(ids))
            if selectedID == nil, let name = AppsLaunchView.select { selectedID = model.plugins.first { $0.name == name }?.id }
        }
        .onExitCommand { if selectedID != nil { close() } else { checks.clear() } }
        .confirmation($confirm)
    }

    private func close() { withAnimation(Motion.base) { selectedID = nil } }

    private var formatMenu: some View {
        HStack(spacing: 4) {
            if format != "all" { Clean.Chip(format, symbol: "xmark", on: true) { format = "all" } }
            IconMenu("line.3.horizontal.decrease", help: "Formats") {
                Picker("Format", selection: $format) {
                    Text("Every Format").tag("all")
                    ForEach(PluginProduct.formatOrder, id: \.self) { name in
                        let count = model.plugins.count { $0.formats.contains { $0.format == name } }
                        if count > 0 { Text("\(name) (\(count))").tag(name) }
                    }
                }
                .pickerStyle(.inline)
            }
        }
    }

    private func list(_ visible: [PluginProduct], order: [String]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(visible) { plugin in row(plugin, order: order) }
            }
            .padding(.vertical, Space.xs)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !checks.isEmpty {
                SelectionBar(count: checks.count, noun: "plug-in", status: model.bulk?.text ?? LowtideFormat.bytes(bytes(model.plugins.filter { checks.has($0.id) })),
                             progress: model.bulk?.fraction, working: model.bulk != nil, clear: { checks.clear() }) {
                    Button("Remove") { ask(Array(checks.ids)) }.buttonStyle(.lowtide(.destructive, size: .small)).disabled(model.bulk != nil)
                }
                .padding(Space.sm)
            }
        }
        .overlay {
            if !model.pluginsScanned {
                SkeletonRows(count: 8, rowHeight: 48).frame(maxHeight: .infinity, alignment: .top)
            } else if visible.isEmpty {
                EmptyState(model.plugins.isEmpty ? "No audio plug-ins" : "Nothing matches", symbol: "waveform")
            }
        }
        .animation(Motion.spring, value: checks.isEmpty)
        .onDeleteCommand { if let id = selectedID { ask(checks.targets(id)) } }
    }

    @ViewBuilder private func detail(_ visible: [PluginProduct]) -> some View {
        if let plugin = model.plugins.first(where: { $0.id == selectedID }) {
            FootprintMap(model: footprint(of: plugin), name: plugin.name, verb: "Remove", onRemoved: { result, bytes in
                AppsReport.finish(result, bytes: bytes) { model.scanPlugins() }
                guard plugin.formats.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) else { return }
                model.forgetPlugins([plugin.id])
                if selectedID == plugin.id { close() }
            }, onClose: close) {
                PluginHeader(plugin: plugin)
            }
            .id(plugin.id)
            .transition(.opacity)
        } else if !model.pluginsScanned || (bytes(visible) == 0 && model.pluginsScanning) {
            SpaceMapSkeleton().padding(Space.lg)
        } else if !visible.isEmpty {
            overview(visible).padding(Space.lg).transition(.opacity)
        } else {
            Color.clear
        }
    }

    private func footprint(of plugin: PluginProduct) -> FootprintModel {
        let all = model.plugins
        return FootprintModel(
            locate: { await Footprint.locate(AudioPlugins.subject(plugin, all: all)) },
            remove: { paths, progress in await AppRemover.remove(AppRemover.Request(name: plugin.name, paths: paths), progress: progress) })
    }

    private func tile(_ plugin: PluginProduct, biggest: Double) -> MapTile {
        let size = Double(plugin.bytes ?? 0)
        return MapTile(id: plugin.id, name: plugin.name, bytes: plugin.bytes, weight: size,
                       look: checks.has(plugin.id) ? .chosen : .lit((size / biggest).squareRoot()),
                       path: plugin.formats.first?.path, note: plugin.formatNames.joined(separator: ", "))
    }

    /// Every plug-in by its maker.
    private func overview(_ visible: [PluginProduct]) -> some View {
        let biggest = Double(max(visible.compactMap(\.bytes).max() ?? 1, 1))
        var groups: [MapGroup] = []
        for (vendor, list) in Dictionary(grouping: visible, by: { $0.vendor ?? "Other" }) {
            let sized = list.filter { ($0.bytes ?? 0) > 0 }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
            guard !sized.isEmpty else { continue }
            groups.append(MapGroup(id: vendor, title: vendor, bytes: bytes(list), tiles: sized.prefix(40).map { tile($0, biggest: biggest) }))
        }
        groups.sort { ($0.bytes ?? 0, $1.id) > ($1.bytes ?? 0, $0.id) }
        return SpaceMap(Array(groups.prefix(24)), caption: "Pick a plug-in to see everything it keeps") { tile, _ in
            if NSEvent.modifierFlags.contains(.command) {
                checks.toggle(tile.id, in: visible.map(\.id), shift: false)
            } else {
                withAnimation(Motion.base) { selectedID = tile.id }
            }
        } menu: { tile in
            if let plugin = visible.first(where: { $0.id == tile.id }) {
                PathMenu(plugin.formats.first?.path ?? "")
                Divider()
                Button("Remove…", role: .destructive) { ask([plugin.id]) }
            }
        }
    }

    private func row(_ plugin: PluginProduct, order: [String]) -> some View {
        let targets = checks.targets(plugin.id)
        return SplitRow(checked: checks.has(plugin.id), checkLabel: "Select \(plugin.name)", selected: selectedID == plugin.id,
                            dimmed: model.removing.contains(plugin.id),
                            onCheck: { checks.toggle(plugin.id, in: order) }, onSelect: { withAnimation(Motion.base) { selectedID = plugin.id } }) {
            VStack(alignment: .leading, spacing: 3) {
                Text(plugin.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                // The maker always; the formats where there's room.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        maker(plugin).fixedSize()
                        FormatChips(plugin: plugin).fixedSize()
                    }
                    maker(plugin)
                }
            }
            Spacer(minLength: Space.xs)
            if let bytes = plugin.bytes {
                Text(LowtideFormat.bytes(bytes)).font(.mono(.xs)).monospacedDigit().foregroundStyle(palette.ink2.color)
            } else {
                Clean.SizeLabel(bytes: nil, measuring: model.pluginsScanning)
            }
        }
        .contextMenu {
            ForEach(plugin.formats, id: \.path) { format in
                Button("Show \(format.format) in Finder\(format.user ? " (user)" : "")") {
                    Files.reveal([format.path])
                }
            }
            Button("Copy Name") {
                Files.copy(plugin.name)
            }
            Divider()
            Button(targets.count > 1 ? "Remove \(targets.count) Plug-ins…" : "Remove…", role: .destructive) { ask(targets) }
        }
    }

    private func maker(_ plugin: PluginProduct) -> some View {
        Text(plugin.vendor ?? plugin.formatNames.joined(separator: ", ")).font(.ui(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1)
    }

    private func ask(_ ids: [String]) {
        let plugins = model.plugins.filter { ids.contains($0.id) }
        guard !plugins.isEmpty else { return }
        confirm = ConfirmRequest(
            title: plugins.count == 1 ? "Remove \(plugins[0].name)?" : "Remove \(plugins.count) plug-ins?",
            message: "\(plugins.count == 1 ? "Its" : "Their") formats, presets and support files go to the Trash. Files other products share stay.",
            confirm: "Move to Trash"
        ) {
            model.removePlugins(plugins)
        }
    }
}

/// `AU VST3 AAX`, each in a small outlined chip.
private struct FormatChips: View {
    @Environment(\.palette) private var palette
    let plugin: PluginProduct
    var body: some View {
        HStack(spacing: 3) {
            ForEach(plugin.formatNames, id: \.self) { name in
                Text(name).font(.mono(.xxs)).foregroundStyle(palette.ink3.color)
                    .padding(.horizontal, 4).frame(height: 15)
                    .overlay(RoundedRectangle(cornerRadius: Radius.sm - 2).strokeBorder(palette.line.color))
            }
        }
    }
}

private struct PluginHeader: View {
    @Environment(\.palette) private var palette
    let plugin: PluginProduct
    var body: some View {
        HStack(alignment: .top, spacing: Space.lg) {
            Image(systemName: "waveform").font(.system(size: 22)).foregroundStyle(palette.ink2.color)
                .frame(width: 56, height: 56).background(palette.fill.color, in: .rect(cornerRadius: Radius.lg))
            VStack(alignment: .leading, spacing: 4) {
                Text(plugin.name).font(.title(.lg)).foregroundStyle(palette.ink.color).lineLimit(1).textSelection(.enabled)
                HStack(spacing: 0) {
                    Text(plugin.vendor ?? "Unknown vendor")
                    if let version = plugin.version { Text(" · "); Text(version).font(.mono(.xs)) }
                }
                .font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                FormatChips(plugin: plugin).padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
    }
}
