import LowtideKit
import SwiftUI

/// Network → Localhost: every TCP service listening on this Mac, the
/// project and branch it runs from, who calls it, and whether it's open
/// to the network. Open one in the browser; stop one with a confirmation.
struct LocalhostPage: View {
    @Environment(\.palette) private var palette
    private var services: [LocalService]? { NetworkModel.shared.services }
    @State private var selected: String?
    @State private var showSystem = false
    /// Kept by id so Stop acts on the live row, not the one the dialog opened on.
    @State private var stoppingID: String?
    @State private var now = Millis.now

    var body: some View {
        let all = services ?? []
        let yours = all.filter { !$0.system }
        let system = all.filter(\.system)
        let exposed = yours.filter(\.exposed).count
        let projects = Set(yours.compactMap(\.project)).count
        let linked = LocalhostTopology.linked(yours)
        VStack(spacing: 0) {
            PageHeader("Localhost", description: services == nil ? nil
                       : [LowtideFormat.count(yours.count, "service"), projects > 0 ? LowtideFormat.count(projects, "project") : nil,
                          exposed > 0 ? "\(exposed) open to the network" : nil].compactMap { $0 }.joined(separator: " · "),
                       compact: true)
            if services == nil {
                SkeletonRows(count: 8).card().padding(.horizontal, Space.page + 4).frame(maxHeight: .infinity, alignment: .top)
            } else if all.isEmpty {
                EmptyState("Nothing listening", art: "network", message: "Start a dev server and it shows up here.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        if !yours.isEmpty {
                            if !linked.isEmpty {
                                MissionPane("Who calls what", expandable: true) {
                                    EmptyView()
                                } content: { _ in
                                    LocalhostTopology(services: yours, selected: $selected)
                                }
                            }
                            MissionPane("Your services", flush: true) {
                                Text("\(yours.count)")
                            } content: { _ in
                                list(yours)
                            }
                        }
                        if !system.isEmpty {
                            MissionPane("System services", flush: true) {
                                Button(showSystem ? "Hide" : "Show \(system.count)") { withAnimation(Motion.base) { showSystem.toggle() } }
                                    .buttonStyle(.plain).foregroundStyle(palette.ink3.color)
                            } content: { _ in
                                if showSystem {
                                    list(system)
                                } else {
                                    Text(Array(Set(system.map { ProgramNames.title($0.name) })).sorted().joined(separator: ", "))
                                        .font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                                        .padding(.horizontal, Space.lg).padding(.bottom, Space.sm)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Space.page + 4)
                    .padding(.bottom, Space.page * 2)
                    .frame(maxWidth: 1180)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .watchesNetwork()
        .task {
            await LivePoll.run(every: .seconds(2)) {
                let read = await Task.detached { Localhost.services() }.value
                if read != services { NetworkModel.shared.services = read }
                now = .now
                if let id = stoppingID, services?.contains(where: { $0.id == id }) == false {
                    stoppingID = nil
                    Toasts.shared.show("That service already stopped", tone: .neutral)
                }
            }
        }
        .confirmationDialog("Stop this service?", isPresented: Binding(get: { stoppingID != nil }, set: { if !$0 { stoppingID = nil } }),
                            presenting: all.first { $0.id == stoppingID }) { service in
            Button("Stop", role: .destructive) { stop(service, force: false) }
            Button("Force Quit") { stop(service, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { service in
            Text("\(service.kind ?? service.name) on :\(String(service.port)), PID \(String(service.pid)). Force Quit can lose unsaved work.")
        }
    }

    private func stop(_ service: LocalService, force: Bool) {
        do {
            try Localhost.stop(pid: service.pid, force: force)
            Toasts.shared.show("Stopped :\(service.port)")
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                NetworkModel.shared.services = await Task.detached { Localhost.services() }.value
            }
        } catch {
            Toasts.shared.failure("Couldn't stop :\(service.port)", error)
        }
        stoppingID = nil
    }

    /// Services grouped by project, groups in order of their lowest port.
    private func list(_ services: [LocalService]) -> some View {
        var groups: [(String, [LocalService])] = []
        for service in services {
            if let i = groups.firstIndex(where: { $0.0 == service.group }) { groups[i].1.append(service) } else { groups.append((service.group, [service])) }
        }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.0) { group, items in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        if items.first?.project != nil {
                            Text(group).font(.ui(.xs, .semibold)).foregroundStyle(palette.ink2.color).privacyBlur()
                        } else {
                            Text(ProgramNames.title(group)).font(.ui(.xs, .semibold)).foregroundStyle(palette.ink2.color)
                        }
                        if let branch = items.first?.branch { Text(branch).font(.mono(.xxs)).foregroundStyle(palette.ink4.color).privacyBlur() }
                    }
                    .padding(.horizontal, Space.lg)
                    .padding(.top, Space.md)
                    .padding(.bottom, 6)
                    ForEach(items) { service in
                        ServiceRow(service: service, now: now, open: selected == service.id,
                                   onSelect: { withAnimation(Motion.base) { selected = selected == service.id ? nil : service.id } },
                                   onStop: { stoppingID = service.id })
                    }
                }
                .hairline(.top)
            }
        }
    }
}

private struct ServiceRow: View {
    @Environment(\.palette) private var palette
    let service: LocalService
    let now: Millis
    let open: Bool
    let onSelect: () -> Void
    let onStop: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: Space.lg) {
                    Text(verbatim: ":\(service.port)").font(.mono(.base, .medium)).monospacedDigit()
                        .foregroundStyle((open ? palette.brand : palette.ink).color).frame(width: 72, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 0) {
                            Text(service.kind ?? ProgramNames.title(service.name)).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                            if let kind = service.kind, kind.lowercased() != service.name.lowercased() {
                                Text(" · \(ProgramNames.title(service.name))").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                            }
                        }
                        .lineLimit(1)
                        Text("PID \(String(service.pid))\(service.started.map { " · up \(Localhost.uptime($0, now: now))" } ?? "")")
                            .font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                    }
                    Spacer(minLength: Space.sm)
                    if !service.exposedBinds.isEmpty {
                        Badge("Open to the network", tone: .warn).help("Listening on \(service.exposedBinds.joined(separator: ", "))".masked)
                    }
                    Text(LowtideFormat.count(service.clients.count, "client")).font(.ui(.xs)).monospacedDigit()
                        .foregroundStyle(palette.ink3.color).frame(width: 72, alignment: .trailing)
                }
                .padding(.horizontal, Space.lg)
                .frame(minHeight: 48)
                .background((open ? palette.selected : hovering ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .contextMenu { menu }
            if open { detail.transition(.opacity) }
        }
        .hairline(.top)
    }

    @ViewBuilder
    private var menu: some View {
        if service.httpish { Button("Open in Browser") { openBrowser() } }
        Button("Copy Port") { copy(String(service.port)) }
        Button("Copy URL") { copy("http://localhost:\(service.port)") }
        if let folder = service.projectRoot ?? service.cwd {
            Button("Reveal Folder") { Files.reveal([folder]) }
        }
        if !(service.system || service.own) {
            Divider()
            Button("Stop…", role: .destructive, action: onStop)
        }
    }

    private func openBrowser() {
        if let url = URL(string: "http://localhost:\(service.port)") { NSWorkspace.shared.open(url) }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let command = service.command { field("Command", command, personal: true) }
            if let path = service.path { field("Program", Paths.tilde(path), personal: true) }
            if let folder = service.projectRoot ?? service.cwd { field("Folder", Paths.tilde(folder), personal: true) }
            field("Listens on", service.binds.joined(separator: "  "))
            field("Traffic", "\(LowtideFormat.bytes(service.bytesIn)) in · \(LowtideFormat.bytes(service.bytesOut)) out · \(service.conns) open", mono: false)
            ForEach(service.clients) { client in
                HStack(alignment: .firstTextBaseline, spacing: Space.md) {
                    Text("Client").foregroundStyle(palette.ink3.color).frame(width: 80, alignment: .leading)
                    Text("\(Text(ProgramNames.title(client.name)).foregroundStyle(palette.ink2.color))  \(Text("PID \(Text(String(client.pid)).font(.mono(.xxs)))").foregroundStyle(palette.ink4.color))")
                        .lineLimit(1)
                    Spacer()
                    Text("\(client.conns) open · \(LowtideFormat.bytes(client.bytes))").foregroundStyle(palette.ink3.color).monospacedDigit()
                }
                .font(.ui(.xs))
            }
            HStack(spacing: 6) {
                if service.httpish { Button("Open in Browser", action: openBrowser).buttonStyle(.lowtide(.secondary, size: .small)) }
                if let folder = service.projectRoot ?? service.cwd {
                    Button("Reveal Folder") { Files.reveal([folder]) }
                        .buttonStyle(.lowtide(.secondary, size: .small))
                }
                Button("Copy Port") { copy(String(service.port)) }.buttonStyle(.lowtide(.secondary, size: .small))
                Spacer()
                if !(service.system || service.own) {
                    Button("Stop…", action: onStop).buttonStyle(.lowtide(.destructive, size: .small))
                }
            }
            .padding(.top, Space.sm)
        }
        .padding(.leading, 72 + Space.lg * 2)
        .padding(.trailing, Space.lg)
        .padding(.vertical, Space.md)
        .hairline(.top)
    }

    @ViewBuilder
    private func field(_ label: String, _ value: String, mono: Bool = true, personal: Bool = false) -> some View {
        let text = Text(value.masked).font(mono ? .mono(.xxs) : .ui(.xs)).foregroundStyle(palette.ink2.color)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        HStack(alignment: .firstTextBaseline, spacing: Space.md) {
            Text(label).font(.ui(.xs)).foregroundStyle(palette.ink3.color).frame(width: 80, alignment: .leading)
            if personal { text.privacyBlur() } else { text }
            Spacer(minLength: 0)
        }
    }
}

/// Who calls whom on this Mac, left to right: apps, then the services they
/// call, then what those call. It always fits its width: columns share it,
/// lines run between pills and never over a name. Services nobody calls
/// stay in the list below.
struct LocalhostTopology: View {
    @Environment(\.palette) private var palette
    let services: [LocalService]
    @Binding var selected: String?
    @State private var hovered: String?

    struct Node: Identifiable, Equatable {
        var id: String
        var column: Int
        var exposed = false
        var label: String
        /// The kind of service, or how many processes a caller is.
        var sub: String
        /// The project it runs from: hidden in Privacy Mode.
        var project: String?
        var service: Bool
    }

    struct Edge: Hashable {
        var from: String
        var to: String
        var live: Bool
    }

    private static let row = 52.0
    private static let pill = 42.0

    /// Services something on this Mac calls, and those that call another.
    static func linked(_ services: [LocalService]) -> [LocalService] {
        let callers = Set(services.flatMap { service in service.clients.filter { $0.pid != service.pid }.map(\.pid) })
        return services.filter { service in service.clients.contains { $0.pid != service.pid } || callers.contains(service.pid) }
    }

    static func build(_ all: [LocalService]) -> (columns: [[Node]], edges: [Edge]) {
        let services = linked(all)
        var byPid: [Int32: LocalService] = [:]
        for service in services where byPid[service.pid] == nil { byPid[service.pid] = service }
        // Column per service: one right of the furthest service that calls it.
        var column = Dictionary(services.map { ($0.id, 1) }, uniquingKeysWith: { a, _ in a })
        for _ in 0..<3 {
            for service in services {
                for client in service.clients {
                    if let caller = byPid[client.pid], caller.id != service.id {
                        column[service.id] = max(column[service.id] ?? 1, min(3, (column[caller.id] ?? 1) + 1))
                    }
                }
            }
        }
        var nodes: [Node] = [], edges: [String: Edge] = [:]
        // An app's helpers are one caller.
        var callers: [String: Set<Int32>] = [:]
        for service in services {
            nodes.append(Node(id: service.id, column: column[service.id] ?? 1, exposed: service.exposed, label: ":\(service.port)",
                              sub: service.kind ?? ProgramNames.title(service.name), project: service.project, service: true))
            for client in service.clients where client.pid != service.pid {
                let from = byPid[client.pid]?.id ?? "p:\(client.name)"
                if byPid[client.pid] == nil { callers[client.name, default: []].insert(client.pid) }
                guard from != service.id else { continue }
                let id = "\(from)|\(service.id)"
                edges[id] = Edge(from: from, to: service.id, live: client.conns > 0 || edges[id]?.live == true)
            }
        }
        for (name, pids) in callers {
            nodes.append(Node(id: "p:\(name)", column: 0, label: ProgramNames.title(name), sub: pids.count > 1 ? "\(pids.count) processes" : "PID \(pids.first ?? 0)",
                              service: false))
        }
        // Each node near the middle of what calls it, so lines cross less.
        var columns: [[Node]] = []
        var row: [String: Double] = [:]
        for depth in Set(nodes.map(\.column)).sorted() {
            let list = nodes.filter { $0.column == depth }.map { node -> (Node, Double) in
                let from = edges.values.filter { $0.to == node.id }.compactMap { row[$0.from] }
                return (node, from.isEmpty ? .infinity : from.reduce(0, +) / Double(from.count))
            }.sorted { ($0.1, $0.0.label) < ($1.1, $1.0.label) }.map(\.0)
            for (i, node) in list.enumerated() { row[node.id] = Double(i) - Double(list.count) / 2 }
            columns.append(list)
        }
        return (columns, edges.values.sorted { ($0.from, $0.to) < ($1.from, $1.to) })
    }

    var body: some View {
        let (columns, edges) = Self.build(services)
        let rows = columns.map(\.count).max() ?? 0
        let height = Double(rows) * Self.row
        GeometryReader { geo in
            let gap = max(36, geo.size.width * 0.09), count = Double(max(columns.count, 1))
            let width = min(240, (geo.size.width - gap * (count - 1)) / count)
            // Columns spread over the whole width, however wide it is.
            let step = columns.count > 1 ? (geo.size.width - width) / (count - 1) : 0
            let frames = frames(columns, width: width, step: step, height: height)
            let focus = hovered ?? selected
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for edge in edges {
                        guard let a = frames[edge.from], let b = frames[edge.to] else { continue }
                        let from = CGPoint(x: a.maxX, y: a.midY), to = CGPoint(x: b.minX, y: b.midY)
                        var path = Path()
                        path.move(to: from)
                        let bend = max(24, (to.x - from.x) / 2)
                        path.addCurve(to: to, control1: CGPoint(x: from.x + bend, y: from.y), control2: CGPoint(x: to.x - bend, y: to.y))
                        let hot = focus == edge.to || focus == edge.from
                        let tone = hot ? palette.brand : edge.live ? palette.brand.opacity(focus == nil ? 0.55 : 0.2) : palette.lineStrong
                        context.stroke(path, with: .color(tone.color), style: StrokeStyle(lineWidth: hot ? 1.8 : 1.2, dash: edge.live ? [] : [3, 4]))
                        context.fill(Path(ellipseIn: CGRect(x: to.x - 2.5, y: to.y - 2.5, width: 5, height: 5)), with: .color(tone.color))
                    }
                }
                ForEach(columns.flatMap(\.self)) { node in
                    if let frame = frames[node.id] {
                        NodePill(node: node, active: node.id == selected, hovered: node.id == hovered)
                            .frame(width: frame.width, height: frame.height)
                            .onHover { hovered = $0 ? node.id : hovered == node.id ? nil : hovered }
                            .onTapGesture { if node.service { withAnimation(Motion.base) { selected = selected == node.id ? nil : node.id } } }
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
        }
        .frame(height: height)
        .animation(Motion.fast, value: hovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Who calls what")
    }

    private func frames(_ columns: [[Node]], width: Double, step: Double, height: Double) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        for (i, nodes) in columns.enumerated() {
            let top = (height - Double(nodes.count) * Self.row) / 2 + (Self.row - Self.pill) / 2
            for (j, node) in nodes.enumerated() {
                out[node.id] = CGRect(x: Double(i) * step, y: top + Double(j) * Self.row, width: width, height: Self.pill)
            }
        }
        return out
    }
}

private struct NodePill: View {
    @Environment(\.palette) private var palette
    let node: LocalhostTopology.Node
    let active: Bool
    let hovered: Bool

    var body: some View {
        HStack(spacing: Space.sm) {
            VStack(alignment: .leading, spacing: 1) {
                Text(node.label).font(node.service ? .mono(.xs, .medium) : .ui(.xs, .medium)).foregroundStyle((active ? palette.brand : palette.ink).color)
                HStack(spacing: 4) {
                    Text(node.sub)
                    if let project = node.project { Text(project).privacyBlur() }
                }
                .font(.ui(.xxs)).foregroundStyle(palette.ink3.color)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if node.exposed {
                Image(systemName: "wifi").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.warn.color)
                    .help("Open to the network").accessibilityLabel("Open to the network")
            }
        }
        .padding(.horizontal, Space.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // Solid, so a line passing behind never shows through a name.
        .background(palette.surface.color, in: .rect(cornerRadius: Radius.md, style: .continuous))
        .background((active || hovered ? palette.hover : palette.fill).color, in: .rect(cornerRadius: Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            .strokeBorder((active ? palette.brand : node.exposed ? palette.warn.opacity(0.5) : palette.lineStrong).color, lineWidth: active ? 1.5 : 1))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(node.service ? .isButton : [])
    }
}
