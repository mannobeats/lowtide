import AppKit
import LowtideKit
import SwiftUI

/// Developer › Port forwards: tunnels through saved hosts, each drawn as
/// the way it goes and switched on or off like a light.
struct ForwardsPage: View {
    private var remote = RemoteStore.shared
    @State private var editing: ForwardDraft?
    @State private var selection = RowSelection()
    @State private var confirm: ConfirmRequest?
    @FocusState private var focused: Bool

    private var forwards: [PortForward] { remote.snapshot.forwards }
    private var selected: [PortForward] { forwards.filter { selection.ids.contains($0.id) } }

    private var description: String? {
        guard !forwards.isEmpty else { return nil }
        let running = forwards.filter(remote.isRunning).count
        return LowtideKitFormat.count(forwards.count, "forward") + (running > 0 ? " · \(running) running" : "")
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("Port forwards", description: description, action: {
                if !forwards.isEmpty {
                    Button { editing = ForwardDraft() } label: { Label("New forward", systemImage: "plus") }.buttonStyle(.primary)
                }
            })
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await remote.load() }
        .sheet(item: $editing) { draft in ForwardSheet(draft: draft) { editing = nil } }
        .confirmation($confirm)
    }

    @ViewBuilder private var content: some View {
        if !remote.loaded {
            DevList { SkeletonRows(count: 3, rowHeight: 60).card() }
        } else if let error = remote.error {
            ErrorState(message: error) { Task { await remote.load() } }
        } else if forwards.isEmpty {
            EmptyState("No port forwards yet", art: "developer", message: "A server's database or dashboard, as if it ran on this Mac.") {
                if remote.snapshot.hosts.isEmpty {
                    Button("Add a host first") { ServersActions.newHost() }.buttonStyle(.primary)
                } else {
                    Button("New forward") { editing = ForwardDraft() }.buttonStyle(.primary)
                }
            }
        } else {
            list
        }
    }

    private var list: some View {
        let order = forwards.map(\.id)
        return DevList {
            VStack(spacing: 0) {
                ForEach(Array(forwards.enumerated()), id: \.element.id) { index, forward in
                    if index > 0 { Hairline(inset: 60) }
                    ForwardRow(forward: forward, selected: selection.ids.contains(forward.id),
                               selectionCount: selection.ids.contains(forward.id) ? selection.ids.count : 1,
                               onClick: {
                                   selection.click(forward.id, in: order)
                                   focused = true
                               },
                               onEdit: { editing = ForwardDraft(forward) },
                               onDelete: { ask(delete: selection.ids.contains(forward.id) ? selected : [forward]) })
                }
            }
            .clipShape(.rect(cornerRadius: Radius.lg, style: .continuous))
            .card()
        }
        .rowKeys($selection, order: order, focus: $focused) { ask(delete: selected) }
        .onKeyPress(.space) {
            guard !selected.isEmpty else { return .ignored }
            for forward in selected { remote.toggle(forward) }
            return .handled
        }
        .onKeyPress(.return) {
            guard selected.count == 1 else { return .ignored }
            editing = ForwardDraft(selected[0])
            return .handled
        }
        .overlay(alignment: .bottom) {
            if selection.ids.count > 1 {
                let running = selected.filter(remote.isRunning)
                SelectionBar(count: selection.ids.count, noun: "forward") { selection.clear() } actions: {
                    if running.count < selected.count {
                        Button("Start") { for forward in selected { remote.start(forward) } }.buttonStyle(.lowtide(.secondary, size: .small))
                    }
                    if !running.isEmpty {
                        Button("Stop") { remote.stop(forwards: running) }.buttonStyle(.lowtide(.secondary, size: .small))
                    }
                    Button("Delete", role: .destructive) { ask(delete: selected) }.buttonStyle(.lowtide(.destructive, size: .small))
                }
                .padding(.bottom, Space.xl)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.spring, value: selection.ids.count > 1)
    }

    private func ask(delete forwards: [PortForward]) {
        guard !forwards.isEmpty else { return }
        let running = forwards.filter(remote.isRunning).count
        confirm = ConfirmRequest(
            title: forwards.count > 1 ? "Delete \(forwards.count) forwards?" : "Delete “\(forwards[0].name)”?",
            message: running == 0 ? "" : running == 1 && forwards.count == 1 ? "It is running and stops first." : "\(running) running stop first.",
            confirm: "Delete") {
            selection.clear()
            Task { await RemoteStore.shared.delete(forwards: forwards) }
        }
    }
}

private struct ForwardRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let forward: PortForward
    let selected: Bool
    let selectionCount: Int
    let onClick: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var remote: RemoteStore { RemoteStore.shared }

    private var localAddress: String {
        "\(forward.bindHost?.isEmpty == false ? forward.bindHost! : "127.0.0.1"):\(forward.bindPort)"
    }

    var body: some View {
        let status = remote.forwardStatus[forward.id]
        let on = remote.isRunning(forward)
        HStack(spacing: Space.md) {
            DevGlyphTile("forwards", live: on)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: Space.sm) {
                    Text(forward.name.masked).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    if forward.kind == .dynamic { Text("SOCKS proxy").font(.ui(.xxs)).foregroundStyle(palette.ink4.color) }
                    if forward.autoStart {
                        Image(systemName: "sunrise").font(.system(size: 10)).foregroundStyle(palette.ink4.color).help("Starts with Lowtide")
                    }
                }
                ForwardRoute(forward: forward, host: remote.host(forward.hostID), live: on)
                if case .failed(let reason)? = status {
                    Text(reason.masked).font(.ui(.xs)).foregroundStyle(palette.bad.color).lineLimit(2).textSelection(.enabled)
                }
            }
            Spacer(minLength: Space.md)
            if hovering {
                if on, forward.kind == .local {
                    IconButton("safari", help: "Open in the browser", action: browse)
                }
                IconMenu("ellipsis", help: "More") { items(on: on) }
            }
            switch status {
            case .running(let since)?:
                Text("since " + since.formatted(date: .omitted, time: .shortened))
                    .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink4.color)
            case .starting?: ProgressView().controlSize(.mini)
            default: EmptyView()
            }
            Toggle("Running", isOn: Binding(get: { on }, set: { $0 ? remote.start(forward) : remote.stop(forward) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden().help(on ? "Stop" : "Start")
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .modifier(RowGround(selected: selected, hovering: hovering))
        .animation(Motion.base, value: on)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onEdit)
        .simultaneousGesture(TapGesture().onEnded(onClick))
        .contextMenu { items(on: on) }
    }

    private func browse() {
        // Whatever it binds to, this Mac reaches it on the loopback address.
        guard let url = URL(string: "http://localhost:\(forward.bindPort)") else { return }
        NSWorkspace.shared.open(url)
    }

    @ViewBuilder private func items(on: Bool) -> some View {
        Button(on ? "Stop" : "Start") { remote.toggle(forward) }
        if on, forward.kind == .local { Button("Open in Browser", action: browse) }
        if forward.kind != .remote { Button("Copy Local Address") { Files.copy(localAddress) } }
        Button(forward.autoStart ? "Don't Start with Lowtide" : "Start with Lowtide") {
            var next = forward
            next.autoStart.toggle()
            Task { await remote.save(next) }
        }
        Divider()
        Button("Edit…", action: onEdit)
        Button(selectionCount > 1 ? "Delete \(selectionCount) Forwards…" : "Delete…", role: .destructive, action: onDelete)
    }
}

/// The way a forward goes: where it is reached, the host it passes, where
/// it ends. Lit while it runs.
struct ForwardRoute: View {
    @Environment(\.palette) private var palette
    let forward: PortForward
    let host: RemoteHost?
    var live = false

    var body: some View {
        let target = "\(forward.targetHost?.isEmpty == false ? forward.targetHost! : "127.0.0.1"):\(forward.targetPort ?? forward.bindPort)"
        HStack(spacing: 6) {
            switch forward.kind {
            case .local:
                stop("This Mac", ":\(forward.bindPort)")
                line
                hostStop(nil)
                line
                stop(nil, target)
            case .remote:
                hostStop(":\(forward.bindPort)")
                line
                stop("This Mac", target)
            case .dynamic:
                stop("This Mac", ":\(forward.bindPort)")
                line
                hostStop(nil)
                line
                Text("anywhere").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func stop(_ name: String?, _ address: String) -> some View {
        HStack(spacing: 4) {
            if let name { Text(name).font(.ui(.xs)).foregroundStyle(palette.ink3.color) }
            Text(address.masked).font(.mono(.xxs)).foregroundStyle(palette.ink2.color).truncationMode(.middle)
        }
    }

    private func hostStop(_ port: String?) -> some View {
        HStack(spacing: 4) {
            if let host {
                HostDot(host: host).scaleEffect(0.8)
                Text(host.name.masked).font(.ui(.xs)).foregroundStyle(palette.ink2.color)
            } else {
                Text("no host").font(.ui(.xs)).foregroundStyle(palette.warn.color)
            }
            if let port { Text(port).font(.mono(.xxs)).foregroundStyle(palette.ink2.color) }
        }
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(palette.fill.color, in: .capsule)
    }

    private var line: some View {
        Rectangle().fill((live ? palette.ok : palette.lineStrong).color).frame(width: 18, height: live ? 1.5 : 1)
    }
}

struct ForwardDraft: Identifiable {
    var id = UUID()
    var forward: PortForward?
    var name = ""
    var hostID = ""
    var kind: PortForward.Kind = .local
    var bindHost = "127.0.0.1"
    var bindPort = "8080"
    var targetHost = "127.0.0.1"
    var targetPort = "80"
    var autoStart = false

    init(_ forward: PortForward? = nil) {
        self.forward = forward
        guard let forward else {
            // The only host there is needs no picking.
            let hosts = RemoteStore.shared.snapshot.hosts
            if hosts.count == 1 { hostID = hosts[0].id }
            return
        }
        name = forward.name
        hostID = forward.hostID
        kind = forward.kind
        bindHost = forward.bindHost ?? ""
        bindPort = String(forward.bindPort)
        targetHost = forward.targetHost ?? "127.0.0.1"
        targetPort = forward.targetPort.map(String.init) ?? ""
        autoStart = forward.autoStart
    }
}

private struct ForwardSheet: View {
    @Environment(\.palette) private var palette
    @State var draft: ForwardDraft
    @State private var problem: String?
    let close: () -> Void
    private var remote: RemoteStore { RemoteStore.shared }

    init(draft: ForwardDraft, close: @escaping () -> Void) {
        _draft = State(initialValue: draft)
        self.close = close
    }

    /// The forward as the form has it, for the drawing of its route.
    private var preview: PortForward {
        PortForward(name: draft.name, hostID: draft.hostID, kind: draft.kind, bindPort: Int(draft.bindPort) ?? 0,
                    targetHost: draft.targetHost, targetPort: Int(draft.targetPort))
    }

    var body: some View {
        DevSheet(draft.forward == nil ? "New forward" : "Edit forward") {
            ForwardRoute(forward: preview, host: remote.host(draft.hostID), live: true)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(palette.fill.color, in: .rect(cornerRadius: Radius.lg, style: .continuous))
            Segmented($draft.kind, [(.local, "To this Mac"), (.remote, "To the host"), (.dynamic, "SOCKS proxy")])
            HStack(alignment: .top, spacing: Space.sm) {
                DevField("Name") { TextField("Production database", text: $draft.name).devField() }
                DevField("Host") {
                    Picker("Host", selection: $draft.hostID) {
                        Text("Choose…").tag("")
                        ForEach(remote.snapshot.hosts) { host in Text(host.name.masked).tag(host.id) }
                    }
                    .labelsHidden()
                }
            }
            HStack(alignment: .top, spacing: Space.sm) {
                DevField(draft.kind == .remote ? "On the host" : "On this Mac") { TextField("127.0.0.1", text: $draft.bindHost).devField() }
                DevField("Port") { TextField("8080", text: $draft.bindPort).devField() }.frame(width: 90)
            }
            if draft.kind != .dynamic {
                HStack(alignment: .top, spacing: Space.sm) {
                    DevField(draft.kind == .remote ? "To, on this Mac" : "To, seen from the host") {
                        TextField("127.0.0.1", text: $draft.targetHost).devField()
                    }
                    DevField("Port") { TextField("80", text: $draft.targetPort).devField() }.frame(width: 90)
                }
            }
            Toggle("Start with Lowtide", isOn: $draft.autoStart).toggleStyle(.checkbox).font(.ui(.sm))
            if let problem { DevProblem(problem) }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            Button("Save", action: save).buttonStyle(.primary).keyboardShortcut(.defaultAction)
        }
    }

    private func save() {
        func port(_ text: String) -> Int? {
            Int(text.trimmingCharacters(in: .whitespaces)).flatMap { SSHCommand.validPort($0) ? $0 : nil }
        }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { problem = "Give it a name"; return }
        guard !draft.hostID.isEmpty else { problem = "Choose a host"; return }
        guard let bind = port(draft.bindPort) else { problem = "Ports go from 1 to 65535"; return }
        let target = draft.kind == .dynamic ? nil : port(draft.targetPort)
        if draft.kind != .dynamic, target == nil { problem = "Ports go from 1 to 65535"; return }
        for value in [draft.bindHost, draft.targetHost] where value.contains(where: { $0.isWhitespace || $0 == "@" }) || value.hasPrefix("-") {
            problem = "Addresses can't have spaces or start with a dash"
            return
        }
        var forward = draft.forward ?? PortForward(name: name, hostID: draft.hostID, kind: draft.kind, bindPort: bind)
        let wasRunning = draft.forward.map(remote.isRunning) ?? false
        forward.name = name
        forward.hostID = draft.hostID
        forward.kind = draft.kind
        forward.bindHost = draft.bindHost.trimmingCharacters(in: .whitespaces)
        forward.bindPort = bind
        forward.targetHost = draft.kind == .dynamic ? nil : draft.targetHost.trimmingCharacters(in: .whitespaces)
        forward.targetPort = target
        forward.autoStart = draft.autoStart
        Task {
            guard await remote.save(forward) else { return }
            // A running tunnel picks up the change by restarting.
            if wasRunning { remote.restart(forward) }
            close()
        }
    }
}
