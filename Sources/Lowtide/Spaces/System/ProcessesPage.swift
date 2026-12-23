import LowtideKit
import SwiftUI

/// System → Processes: who is using the Mac. Apps with their helpers as
/// one row (or every process on its own), the biggest shown as a strip of
/// shares on top. Select one for its detail; quit or force quit (yours
/// only) after a confirmation.
struct ProcessesPage: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var model = SystemModel.shared
    @State private var board = ProcessBoard()
    @State private var selection = Set<ProcessNode.ID>()
    @State private var expanded = Set<ProcessNode.ID>()
    @State private var columns = [ProcessColumn(.cpu)]
    @State private var confirm: ConfirmRequest?

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("Processes", description: description, compact: true) {
                EmptyView()
            } action: {
                HStack(spacing: Space.md) {
                    Segmented($board.grouped, [(true, "Apps"), (false, "All processes")])
                    FilterField(text: $board.search, prompt: "Search").frame(width: 200)
                }
            }
            content
        }
        .systemFeed("page.processes", [.chip, .power, .processes])
        .confirmation($confirm)
        .onChange(of: model.processes, initial: true) { _, list in
            guard let list else { return }
            board.take(list)
            // What ended drops out of the selection.
            let gone = selection.filter { board.node($0) == nil }
            if !gone.isEmpty { selection.subtract(gone) }
        }
        .onChange(of: columns) { _, columns in
            guard let column = columns.first else { return }
            board.order(by: column.sort, reversed: column.order != ProcessColumn(column.sort).order)
        }
    }

    private var description: String? {
        guard model.processes != nil else { return nil }
        return LowtideFormat.count(board.count, "process", "processes")
    }

    private var selected: ProcessNode? {
        selection.count == 1 ? selection.first.flatMap(board.node) : nil
    }

    @ViewBuilder private var content: some View {
        if model.processes == nil {
            ghost
        } else {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ShareStrip(shares: shares, sort: board.sort) { id in
                        selection = [id]
                    }
                    .padding(.horizontal, Space.xxl).padding(.bottom, Space.md)
                    if board.nodes.isEmpty {
                        EmptyState("No process matches “\(board.search)”", symbol: "magnifyingglass") {
                            Button("Clear Search") { board.search = "" }.buttonStyle(.secondary)
                        }
                    } else {
                        table
                    }
                }
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    if selection.count > 1 { selectionBar.padding(Space.lg) }
                }
                if let selected {
                    ProcessDetailPanel(node: selected, history: history(of: selected),
                                       onClose: { selection = [] }, onSelect: select, onEnd: ask)
                        .frame(width: 340)
                        .hairline(.leading)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(Motion.base, value: selected == nil)
        }
    }

    /// The last minutes of the process, or of everything in the group.
    private func history(of node: ProcessNode) -> [Double] {
        let all = node.members.compactMap { model.processHistory[$0.pid] }
        let length = all.map(\.count).max() ?? 0
        return (0..<length).map { i in
            all.reduce(0) { sum, one in
                let at = one.count - length + i
                return sum + (at >= 0 ? one[at] : 0)
            }
        }
    }

    /// The page's shape for the second before the first list. It holds still:
    /// under other windows nothing is read, and a shimmer would run on there.
    private var ghost: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous).frame(height: 34)
            ForEach(0..<12, id: \.self) { row in
                HStack(spacing: Space.md) {
                    RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).frame(width: 18, height: 18)
                    Capsule().frame(width: [150, 110, 180, 130][row % 4], height: 9)
                    Spacer()
                    Capsule().frame(width: 48, height: 9)
                }
                .opacity(1 - Double(row) / 13)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.fill.color)
        .padding(.horizontal, Space.xxl)
        .accessibilityElement()
        .accessibilityLabel("Reading the processes")
    }

    // MARK: Shares

    /// The biggest users of the measure the table is sorted by, against all
    /// there is of it.
    private var shares: ShareStrip.Shares {
        let sample = model.latest
        let cores = Double(sample?.cores.count ?? 0)
        let (value, whole, format): ((ProcessNode) -> Double, Double, (Double) -> String) = switch board.sort {
        case .cpu, .name: (\.cpu, max(cores, 1) * 100, { "\(Int(($0 / max(cores, 1)).rounded()))%" })
        case .gpu: (\.gpu, 100, { "\(Int($0.rounded()))%" })
        case .memory: ({ Double($0.memory) }, Double(sample?.memory.total ?? 1), { SystemFormat.memory(UInt64($0)) })
        case .watts: (\.watts, max(sample?.power.total ?? 0, 0.1), SystemFormat.watts)
        case .disk: (\.diskRate, 0, SystemFormat.rate)
        }
        let top = board.nodes.map { ($0, value($0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        // What's really in use, some of it by processes that can't be read.
        let used: Double = switch board.sort {
        case .cpu, .name: (sample?.cpu ?? 0) * cores
        case .gpu: sample?.gpu ?? 0
        case .memory: Double(sample?.memory.used ?? 0)
        case .watts, .disk: 0
        }
        let sum = max(top.reduce(0) { $0 + $1.1 }, board.search.isEmpty ? used : 0)
        return ShareStrip.Shares(parts: top.prefix(6).map { .init(node: $0.0, value: $0.1) }, sum: sum,
                                 whole: max(whole, sum), format: format)
    }

    // MARK: Table

    private var table: some View {
        let loud = Loudness(board.nodes)
        let compact = selected != nil
        return Table(of: ProcessNode.self, selection: $selection, sortOrder: $columns) {
            TableColumn("Name", sortUsing: ProcessColumn(.name)) { node in NameCell(node: node, compact: compact) }
                // Ideal widths that fit the smallest window; the rest is shared out.
                .width(min: 130, ideal: 140)
            TableColumn("CPU", sortUsing: ProcessColumn(.cpu)) { node in
                Cell(text: node.cpu >= 0.05 ? String(format: "%.1f%%", node.cpu) : "–", loud: loud.cpu(node))
            }
            .width(min: 60, ideal: 66).alignment(.trailing)
            TableColumn("GPU", sortUsing: ProcessColumn(.gpu)) { node in
                Cell(text: node.gpu >= 0.05 ? String(format: "%.1f%%", node.gpu) : "–", loud: loud.gpu(node))
            }
            .width(min: 52, ideal: 58).alignment(.trailing)
            TableColumn("Memory", sortUsing: ProcessColumn(.memory)) { node in
                Cell(text: SystemFormat.memory(node.memory), loud: loud.memory(node))
            }
            .width(min: 64, ideal: 72).alignment(.trailing)
            TableColumn("Power", sortUsing: ProcessColumn(.watts)) { node in
                Cell(text: node.watts >= 0.005 ? SystemFormat.watts(node.watts) : "–", loud: loud.watts(node))
            }
            .width(min: 60, ideal: 72).alignment(.trailing)
            // Disk steps aside while the detail panel is open.
            if !compact {
                TableColumn("Disk", sortUsing: ProcessColumn(.disk)) { node in
                    Cell(text: node.diskRate >= 1024 ? SystemFormat.rate(node.diskRate) : "–", loud: loud.disk(node))
                }
                .width(min: 64, ideal: 72).alignment(.trailing)
            }
        } rows: {
            ForEach(board.nodes) { node in
                if let children = node.children {
                    DisclosureTableRow(node, isExpanded: expansion(node.id)) {
                        ForEach(children) { TableRow($0) }
                    }
                } else {
                    TableRow(node)
                }
            }
        }
        .tableStyle(.inset)
        .scrollContentBackground(.hidden)
        .onHover { board.pointing = $0 }
        .contextMenu(forSelectionType: ProcessNode.ID.self) { ids in
            menu(for: ids.compactMap(board.node))
        } primaryAction: { ids in
            // Double-click or Return opens an app onto its processes.
            for id in ids where board.node(id)?.children != nil { expanded.formSymmetricDifference([id]) }
        }
        .onDeleteCommand { ask(.quit, selection.compactMap(board.node)) }
        .onKeyPress(.escape) {
            guard !selection.isEmpty else { return .ignored }
            selection = []
            return .handled
        }
    }

    private func expansion(_ id: ProcessNode.ID) -> Binding<Bool> {
        Binding { expanded.contains(id) } set: { open in
            if open { expanded.insert(id) } else { expanded.remove(id) }
        }
    }

    @ViewBuilder private func menu(for nodes: [ProcessNode]) -> some View {
        if nodes.count == 1, let node = nodes.first {
            if let path = node.icon ?? node.process.path, !node.system {
                Button("Show in Finder") { Files.reveal([path]) }
            }
            if node.members.count == 1 {
                Button("Copy PID") { Files.copy(String(node.process.pid)) }
                if let path = node.process.path { Button("Copy Path") { Files.copy(path) } }
            }
        }
        let own = nodes.filter { $0.owned && !$0.system }
        if !own.isEmpty {
            Divider()
            let what = own.count > 1 ? " \(own.count) Items" : " “\(own[0].name)”"
            Button("Quit\(what)") { ask(.quit, own) }
            Button("Force Quit\(what)", role: .destructive) { ask(.forceQuit, own) }
        }
    }

    private var selectionBar: some View {
        let nodes = selection.compactMap(board.node)
        let own = nodes.filter { $0.owned && !$0.system }
        return SelectionBar(count: selection.count, noun: "item",
                            status: own.count < selection.count ? "\(own.count) of them yours" : nil,
                            clear: { selection = [] }) {
            Button("Quit") { ask(.quit, own) }.buttonStyle(.lowtide(.secondary, size: .small)).disabled(own.isEmpty)
            Button("Force Quit") { ask(.forceQuit, own) }.buttonStyle(.lowtide(.destructive, size: .small)).disabled(own.isEmpty)
        }
    }

    private func select(_ pid: Int32) {
        let id = ProcessNode.ID.process(pid)
        if board.node(id) == nil { board.search = "" }
        if board.node(id) != nil {
            // Open the app it's in, so the selection can be seen.
            if let parent = board.nodes.first(where: { $0.children?.contains { $0.id == id } ?? false }) { expanded.insert(parent.id) }
            selection = [id]
        } else if let parent = board.nodes.first(where: { $0.members.contains { $0.pid == pid } }) {
            selection = [parent.id]
        }
    }

    // MARK: Quitting

    private func ask(_ mode: ProcessControl.Mode, _ nodes: [ProcessNode]) {
        let nodes = nodes.filter { $0.owned && !$0.system }
        guard let first = nodes.first else { return }
        let name = nodes.count == 1 ? first.name : "\(nodes.count) items"
        // Quitting an app takes its helpers along; a forced quit has to
        // stop each.
        let targets = nodes.flatMap { node -> [ProcessRow] in
            guard node.children != nil else { return [node.process] }
            return mode == .quit && ProcessControl.isRunningApp(node.process.pid)
                ? [node.process] : node.members.filter(\.userOwned)
        }
        let copies = nodes.count == 1 && targets.count > 1 ? " and its \(targets.count) processes" : ""
        let savable = targets.contains { ProcessControl.isRunningApp($0.pid) }
        let (verb, title, message): (String, String, String) = switch mode {
        case .quit: ("Quit", "Quit \(name)?", savable ? "It can still ask you to save your work." : "It's asked to stop. Unsaved work may be lost.")
        case .forceQuit: ("Force Quit", "Force quit \(name)\(copies)?", "It stops at once, and anything unsaved is lost.")
        case .quitTree: ("Quit All", "Quit \(name) and what it started?", "Each process is asked to stop. Unsaved work may be lost.")
        }
        confirm = ConfirmRequest(title: title, message: message, confirm: verb, destructive: mode != .quit) {
            Task { await end(targets, mode: mode, name: name) }
        }
    }

    private func end(_ targets: [ProcessRow], mode: ProcessControl.Mode, name: String) async {
        var failures: [(String, Error)] = []
        for p in targets {
            // A helper often leaves with its app before its turn comes.
            do { try await ProcessControl.end(p.pid, started: p.started, mode: mode) } catch LowtideError.notFound where targets.count > 1 {
            } catch { failures.append((p.name, error)) }
        }
        model.refreshProcesses()
        if let (who, error) = failures.first {
            Toasts.shared.failure(failures.count == 1 ? "Couldn't quit \(who)" : "Couldn't quit \(failures.count) processes", error)
        } else {
            Toasts.shared.show(mode == .forceQuit ? "Stopped \(name)" : "Asked \(name) to quit")
        }
    }
}

private struct NameCell: View {
    @Environment(\.palette) private var palette
    /// On the selection's accent color, the table's own white.
    @Environment(\.backgroundProminence) private var prominence
    let node: ProcessNode
    let compact: Bool

    var body: some View {
        HStack(spacing: 10) {
            if node.system {
                Image(systemName: "apple.logo").font(.ui(.sm)).foregroundStyle(palette.ink2.color).frame(width: 18, height: 18)
            } else {
                ProcessIcon(app: node.icon, size: 18)
            }
            Text(node.name.masked).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(ink(node.owned || node.system ? palette.ink : palette.ink3, 1))
            if let children = node.children {
                Text("\(children.count)").font(.ui(.xxs)).monospacedDigit().foregroundStyle(ink(palette.ink3, 0.8))
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(palette.fill.color, in: .capsule)
                    .accessibilityLabel("\(children.count) processes")
            } else if !compact {
                Text(String(node.process.pid)).font(.mono(.xxs)).monospacedDigit().foregroundStyle(ink(palette.ink4, 0.7))
            }
        }
        .help(node.children == nil ? (node.process.path ?? node.name).masked : "")
    }

    private func ink(_ color: ColorValue, _ share: Double) -> AnyShapeStyle {
        prominence == .increased ? AnyShapeStyle(.primary.opacity(share)) : AnyShapeStyle(color.color)
    }
}

/// A number in a column: the busiest few stand out.
private struct Cell: View {
    @Environment(\.palette) private var palette
    @Environment(\.backgroundProminence) private var prominence
    let text: String
    let loud: Bool
    var body: some View {
        Text(text).font(.ui(.sm)).monospacedDigit()
            .foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary.opacity(loud ? 1 : 0.8)) : AnyShapeStyle((loud ? palette.ink : palette.ink3).color))
    }
}

/// The value of the third busiest per column: anything at or above is loud.
private struct Loudness {
    private var thresholds = [Double](repeating: .infinity, count: 5)

    init(_ nodes: [ProcessNode]) {
        for (i, value) in Self.values.enumerated() {
            var top = [0.0, 0.0, 0.0]
            for node in nodes {
                let v = value(node)
                guard v > top[2] else { continue }
                top[2] = v
                top.sort(by: >)
            }
            if top[2] > 0 { thresholds[i] = top[2] }
        }
    }

    private static let values: [(ProcessNode) -> Double] = [\.cpu, \.gpu, { Double($0.memory) }, \.watts, \.diskRate]
    private func loud(_ node: ProcessNode, _ i: Int) -> Bool { Self.values[i](node) >= thresholds[i] }
    func cpu(_ n: ProcessNode) -> Bool { loud(n, 0) }
    func gpu(_ n: ProcessNode) -> Bool { loud(n, 1) }
    func memory(_ n: ProcessNode) -> Bool { loud(n, 2) }
    func watts(_ n: ProcessNode) -> Bool { loud(n, 3) }
    func disk(_ n: ProcessNode) -> Bool { loud(n, 4) }
}

/// All there is of a measure as one bar, its biggest users in it by icon.
private struct ShareStrip: View {
    @Environment(\.palette) private var palette

    struct Shares {
        struct Part: Identifiable {
            let node: ProcessNode
            let value: Double
            var id: ProcessNode.ID { node.id }
        }
        var parts: [Part]
        var sum: Double
        var whole: Double
        var format: (Double) -> String
    }

    let shares: Shares
    let sort: ProcessSort
    let onSelect: (ProcessNode.ID) -> Void
    @State private var hovered: ProcessNode.ID?

    private var measure: String {
        switch sort {
        case .cpu, .name: "CPU"
        case .gpu: "GPU"
        case .memory: "Memory"
        case .watts: "Power"
        case .disk: "Disk"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let part = shares.parts.first(where: { $0.id == hovered }) {
                    Text(part.node.name.masked).foregroundStyle(palette.ink.color)
                    Text("\(shares.format(part.value)) of the \(shares.format(shares.sum)) in use").foregroundStyle(palette.ink3.color)
                } else {
                    Text(measure).foregroundStyle(palette.ink.color)
                    Text("\(shares.format(shares.sum)) in use").foregroundStyle(palette.ink3.color)
                }
            }
            .font(.ui(.xs)).monospacedDigit().lineLimit(1)
            GeometryReader { geo in
                let gap: CGFloat = 2
                HStack(spacing: gap) {
                    ForEach(Array(shares.parts.enumerated()), id: \.element.id) { i, part in
                        segment(part, width: width(part.value, geo.size.width) - gap, step: i)
                    }
                    let rest = shares.sum - shares.parts.reduce(0) { $0 + $1.value }
                    if width(rest, geo.size.width) > 4 {
                        Rectangle().fill(palette.ink4.opacity(0.45).color).frame(width: width(rest, geo.size.width) - gap)
                            .help("Everything else: \(shares.format(rest))")
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 34)
            .background(palette.fill.color)
            .clipShape(.rect(cornerRadius: Radius.md, style: .continuous))
        }
    }

    private func width(_ value: Double, _ room: CGFloat) -> CGFloat {
        shares.whole > 0 ? max(room * value / shares.whole, 0) : 0
    }

    private func segment(_ part: Shares.Part, width: CGFloat, step: Int) -> some View {
        Button { onSelect(part.id) } label: {
            Rectangle()
                .fill(palette.brand.opacity(hovered == part.id ? 0.62 : 0.46 - 0.055 * Double(step)).color)
                .overlay {
                    HStack(spacing: 6) {
                        if width > 24 {
                            if part.node.system {
                                Image(systemName: "apple.logo").font(.ui(.sm)).foregroundStyle(palette.ink.color)
                            } else {
                                ProcessIcon(app: part.node.icon, size: 18)
                            }
                        }
                        if width > 84 {
                            Text(shares.format(part.value)).font(.ui(.xs, .medium)).monospacedDigit().foregroundStyle(palette.ink.color)
                        }
                    }
                }
        }
        .buttonStyle(.plain)
        .frame(width: max(width, 1))
        .onHover { inside in
            if inside { hovered = part.id } else if hovered == part.id { hovered = nil }
        }
        .accessibilityLabel("\(part.node.name), \(shares.format(part.value))")
    }
}
