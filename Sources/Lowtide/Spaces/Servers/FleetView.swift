import LowtideKit
import SwiftUI

/// Hosts › Fleet: every watched server as a card, read over SSH once a
/// minute; one of them opens to its load, ports, peers and sign-ins, with
/// what broke its usual pattern first.
struct FleetView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var remote = RemoteStore.shared
    @State private var openID: String?
    @State private var selection = RowSelection()
    @State private var columns = 1
    @FocusState private var focused: Bool
    let onWatch: () -> Void
    let onNew: () -> Void

    init(onWatch: @escaping () -> Void, onNew: @escaping () -> Void) {
        self.onWatch = onWatch
        self.onNew = onNew
    }

    static func summary(_ servers: [Fleet.Server]) -> String? {
        guard !servers.isEmpty else { return nil }
        func count(_ state: Fleet.State) -> Int { servers.filter { $0.state == state }.count }
        var parts = ["\(count(.ok)) of \(LowtideKitFormat.count(servers.count, "server")) online"]
        if count(.unreachable) > 0 { parts.append("\(count(.unreachable)) unreachable") }
        if count(.needsKey) > 0 { parts.append("\(count(.needsKey)) can't sign in") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let servers = remote.fleet
        Group {
            if servers.isEmpty {
                EmptyState("No servers watched", art: "developer", message: "Load, disk, ports and sign-ins, once a minute.") {
                    if remote.snapshot.hosts.isEmpty {
                        Button("Add a host", action: onNew).buttonStyle(.primary)
                    } else {
                        Button("Watch hosts…", action: onWatch).buttonStyle(.primary)
                    }
                }
            } else if let server = servers.first(where: { $0.id == openID }) {
                DevList {
                    ServerDetail(server: server) { open(nil) }
                }
                .onExitCommand { open(nil) }
                .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 10)))
            } else {
                wall(servers)
            }
        }
    }

    private func wall(_ servers: [Fleet.Server]) -> some View {
        // What needs a look comes first.
        let servers = servers.filter(\.troubled) + servers.filter { !$0.troubled }
        let order = servers.map(\.id)
        return DevList {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.md), count: columns), spacing: Space.md) {
                ForEach(servers) { server in
                    FleetCard(server: server, selected: selection.ids.contains(server.id)) { open(server.id) }
                }
            }
            .onGeometryChange(for: Int.self) { max(1, Int($0.size.width / 272)) } action: { columns = $0 }
        }
        .rowKeys($selection, order: order, step: columns, focus: $focused) {}
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            selection.move(press.key == .leftArrow ? -1 : 1, in: order, extending: false)
            return .handled
        }
        .onKeyPress(.return) {
            guard let id = selection.ids.first else { return .ignored }
            open(id)
            return .handled
        }
        .transition(.opacity)
    }

    private func open(_ id: String?) {
        withAnimation(Motion.base) { openID = id }
    }
}

// MARK: - The wall

private struct FleetCard: View {
    @Environment(\.palette) private var palette
    let server: Fleet.Server
    let selected: Bool
    let open: () -> Void

    private var remote: RemoteStore { RemoteStore.shared }

    var body: some View {
        let snapshot = server.snapshot
        Button(action: open) {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(spacing: Space.sm) {
                    StatusDot(tone: server.state.tone)
                    Text(server.name.masked).font(.ui(.md, .semibold)).foregroundStyle(palette.ink.color).lineLimit(1)
                    Spacer(minLength: Space.sm)
                    if let country = server.place?.country {
                        Text(country).font(.ui(.xxs, .medium)).foregroundStyle(palette.ink4.color)
                    }
                    if server.state == .ok, let rtt = server.rtt {
                        Text("\(rtt) ms").font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                    }
                }
                Group {
                    if server.troubled {
                        Text((server.error ?? server.state.label).masked).font(.ui(.xs)).foregroundStyle(server.state.tone.color(palette).color)
                            .lineLimit(3).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    } else if server.history.count > 1 {
                        Sparkline(values: server.history.map(\.load), tone: server.pressure, maxValue: server.loadCeiling)
                    } else {
                        Text(server.state == .probing ? "First check…" : "").font(.ui(.xs)).foregroundStyle(palette.ink4.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(height: 44, alignment: .topLeading)
                // Nothing read yet: three empty bars would say nothing.
                HStack(spacing: Space.md) {
                    ShareMeter("Load", share: snapshot?.loadShare, text: snapshot?.load.map { String(format: "%.2f", $0[0]) })
                    ShareMeter("Memory", share: snapshot?.memShare)
                    ShareMeter("Disk", share: snapshot?.diskShare)
                }
                .opacity(snapshot == nil ? 0 : server.state == .ok ? 1 : 0.4)
                .accessibilityHidden(snapshot == nil)
                footnote
            }
            .padding(Space.lg)
        }
        .buttonStyle(.card)
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(palette.ring.color, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .contextMenu {
            if let host = remote.host(server.id) {
                Button("Connect") { remote.connect(host) }
                Button("Check Now") { Task { await remote.probe(host) } }.disabled(server.busy)
                Divider()
                Button("Stop Watching") { remote.toggleWatch(host) }
            }
        }
        .accessibilityLabel("\(server.name.masked), \(server.state.label)")
    }

    /// The newest odd thing, else what it is.
    private var footnote: some View {
        HStack(spacing: 5) {
            if let event = server.events.last, event.t > Date().addingTimeInterval(-3600), server.state == .ok {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
                Text(event.text.masked)
            } else if server.troubled {
                Text(server.lastOK.map { "Last seen \($0.formatted(.relative(presentation: .named)))" } ?? "Never reached")
            } else {
                Text(Fleet.facts(server) ?? " ")
            }
        }
        .font(.ui(.xxs))
        .foregroundStyle((server.state == .ok && server.events.last.map { $0.t > Date().addingTimeInterval(-3600) } == true
                          ? palette.warn : palette.ink4).color)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A share with its name over a thin bar.
private struct ShareMeter: View {
    @Environment(\.palette) private var palette
    let label: String
    let share: Double?
    var text: String?

    init(_ label: String, share: Double?, text: String? = nil) {
        self.label = label
        self.share = share
        self.text = text
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Text(label).foregroundStyle(palette.ink3.color)
                Spacer(minLength: 0)
                Text(text ?? share.map(LowtideKitFormat.percent) ?? "–").monospacedDigit().foregroundStyle(palette.ink2.color)
                    .contentTransition(.numericText())
            }
            .font(.ui(.xxs))
            .lineLimit(1)
            Meter(value: share ?? 0, tone: Fleet.pressure(share), height: 3)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - One server

private struct ServerDetail: View {
    @Environment(\.palette) private var palette
    let server: Fleet.Server
    let back: () -> Void
    private var remote: RemoteStore { RemoteStore.shared }

    init(server: Fleet.Server, back: @escaping () -> Void) {
        self.server = server
        self.back = back
    }

    var body: some View {
        let host = remote.host(server.id)
        let busy = server.busy || remote.probing.contains(server.id)
        VStack(alignment: .leading, spacing: Space.lg) {
            HStack(spacing: Space.md) {
                IconButton("chevron.left", help: "All servers (esc)", action: back)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Space.sm) {
                        Text(server.name.masked).font(.title(.lg)).foregroundStyle(palette.ink.color).lineLimit(1)
                        Badge(server.state.label, tone: server.state.tone)
                    }
                    HStack(spacing: 0) {
                        Sensitive(text: "\(server.user)@\(server.host)", font: .mono(.xxs))
                        if let facts = Fleet.facts(server) { Text(" · " + facts) }
                        if let last = server.lastProbe { Text(" · checked " + last.formatted(date: .omitted, time: .shortened)) }
                    }
                    .font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                }
                Spacer(minLength: Space.md)
                if let host {
                    Button(busy ? "Checking…" : "Check now") { Task { await remote.probe(host) } }
                        .buttonStyle(.quiet).disabled(busy)
                    Button("Connect") { remote.connect(host) }.buttonStyle(.primary)
                }
            }
            if server.troubled, let error = server.error {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(server.state.tone.color(palette).color)
                    Text(error.masked).font(.ui(.sm)).foregroundStyle(palette.ink.color).textSelection(.enabled)
                    Spacer(minLength: Space.md)
                    if server.snapshot != nil, let last = server.lastOK {
                        Text("Below: " + last.formatted(date: .omitted, time: .shortened)).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                    }
                }
                .card(padding: Space.lg)
            }
            if let snapshot = server.snapshot {
                vitals(snapshot).opacity(server.state == .ok ? 1 : 0.55)
                if !server.events.isEmpty { Pane("Out of the ordinary", subtitle: "\(server.events.count)") { events } }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Space.lg) {
                        VStack(spacing: Space.lg) {
                            listening(snapshot)
                            signedIn(snapshot)
                        }
                        .frame(minWidth: 340)
                        talking(snapshot).frame(minWidth: 340)
                    }
                    VStack(spacing: Space.lg) {
                        listening(snapshot)
                        talking(snapshot)
                        signedIn(snapshot)
                    }
                }
            } else if !server.troubled {
                SkeletonRows(count: 4, rowHeight: 44).card()
            }
        }
    }

    private func listening(_ snapshot: Fleet.Snapshot) -> some View {
        Pane("Listening", subtitle: "\(snapshot.listeners.count)") { listeners(snapshot) }
    }

    private func talking(_ snapshot: Fleet.Snapshot) -> some View {
        Pane("Talking to", subtitle: "\(snapshot.peers.count)" + (snapshot.countries.isEmpty ? "" : " · " + Fleet.countriesLabel(snapshot.countries))) {
            peers(snapshot)
        }
    }

    private func signedIn(_ snapshot: Fleet.Snapshot) -> some View {
        Pane("Signed in", subtitle: snapshot.failedLogins.map { $0 == 0 ? "" : "\(LowtideKitFormat.count($0, "failed login")) this hour" }) {
            users(snapshot)
        }
    }

    // MARK: Vitals

    private func vitals(_ s: Fleet.Snapshot) -> some View {
        HStack(spacing: Space.md) {
            Vital("Load", value: s.load.map { String(format: "%.2f", $0[0]) } ?? "–",
                  detail: s.cpus.map { LowtideKitFormat.count($0, "core") }, share: s.loadShare,
                  history: server.history.map(\.load), ceiling: server.loadCeiling)
            Vital("Memory", value: s.memShare.map(LowtideKitFormat.percent) ?? "–",
                  detail: s.memTotal.map { "of " + LowtideKitFormat.bytes($0) }, share: s.memShare,
                  history: server.history.map(\.mem), ceiling: 1)
            Vital("Disk", value: s.diskShare.map(LowtideKitFormat.percent) ?? "–",
                  detail: s.diskTotal.map { "of " + LowtideKitFormat.bytes($0) }, share: s.diskShare, history: nil, ceiling: 1)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Lists

    private func rows<Row: View, Item: Hashable>(_ items: [Item], empty: String, @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                Text(empty).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.lg).padding(.bottom, Space.md)
            }
            // Two sign-ins can look exactly alike; their place tells them apart.
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Hairline()
                HStack(spacing: Space.md) { row(item) }
                    .font(.ui(.xs)).lineLimit(1).padding(.horizontal, Space.lg).frame(minHeight: 30)
            }
        }
    }

    private func listeners(_ s: Fleet.Snapshot) -> some View {
        rows(s.listeners, empty: "Nothing") { l in
            Text(verbatim: "\(l.port)").font(.mono(.xs)).monospacedDigit().foregroundStyle(palette.ink.color).frame(width: 48, alignment: .leading)
            Text(l.process ?? l.proto).foregroundStyle(palette.ink2.color)
            Spacer(minLength: Space.sm)
            if Fleet.isLocal(l.address) {
                Text("This server only").foregroundStyle(palette.ink4.color)
            } else {
                Sensitive(text: l.address, font: .mono(.xxs)).foregroundStyle(palette.ink3.color)
            }
        }
    }

    private func peers(_ s: Fleet.Snapshot) -> some View {
        rows(Array(s.peers.prefix(60)), empty: "Nobody") { p in
            Sensitive(text: p.ip, font: .mono(.xxs)).foregroundStyle(palette.ink2.color)
            if p.count > 1 { Text("×\(p.count)").monospacedDigit().foregroundStyle(palette.ink4.color) }
            Spacer(minLength: Space.sm)
            Text(p.country.map { [$0, p.org].compactMap(\.self).joined(separator: " ") } ?? (Fleet.isPrivate(p.ip) ? "Local network" : ""))
                .foregroundStyle(palette.ink3.color)
            Text(p.process ?? ":\(p.localPort)").foregroundStyle(palette.ink2.color)
        }
    }

    private func users(_ s: Fleet.Snapshot) -> some View {
        rows(s.users, empty: "Nobody") { u in
            Sensitive(text: u.user, font: .ui(.xs, .medium)).foregroundStyle(palette.ink.color)
            Sensitive(text: u.from ?? "console", font: .mono(.xxs)).foregroundStyle(palette.ink3.color)
            Spacer(minLength: Space.sm)
            Text(u.since).monospacedDigit().foregroundStyle(palette.ink4.color)
        }
    }

    private var events: some View {
        rows(server.events.reversed(), empty: "") { event in
            Circle().fill((event.severity == .alert ? palette.bad : palette.warn).color).frame(width: 6, height: 6)
            Text(event.text.masked).foregroundStyle(palette.ink.color).help(event.text.masked)
            Spacer(minLength: Space.sm)
            Text(event.t.formatted(date: .omitted, time: .shortened)).monospacedDigit().foregroundStyle(palette.ink4.color)
        }
    }
}

/// One reading, large, over its last hour.
private struct Vital: View {
    @Environment(\.palette) private var palette
    let label: String
    let value: String
    let detail: String?
    let share: Double?
    let history: [Double]?
    let ceiling: Double

    init(_ label: String, value: String, detail: String?, share: Double?, history: [Double]?, ceiling: Double) {
        self.label = label
        self.value = value
        self.detail = detail
        self.share = share
        self.history = history
        self.ceiling = ceiling
    }

    var body: some View {
        let tone = Fleet.pressure(share)
        VStack(alignment: .leading, spacing: Space.sm) {
            Text(label).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.title(.xl)).monospacedDigit().foregroundStyle((tone == .brand ? palette.ink : tone.color(palette)).color)
                    .contentTransition(.numericText())
                if let detail { Text(detail).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if let history, history.count > 1 {
                Sparkline(values: history, tone: tone, maxValue: ceiling).frame(height: 40)
            } else {
                Meter(value: share ?? 0, tone: tone, height: 6).frame(height: 40, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: Space.lg)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Watching

/// Pick the hosts the Fleet watches, and see what it runs on them.
struct WatchSheet: View {
    @Environment(\.palette) private var palette
    @State private var showingScript = false
    private var remote = RemoteStore.shared
    let close: () -> Void

    init(close: @escaping () -> Void) { self.close = close }

    var body: some View {
        DevSheet("Watch hosts", description: "Read over SSH once a minute. Nothing is installed.") {
            VStack(spacing: 0) {
                ForEach(Array(remote.snapshot.hosts.enumerated()), id: \.element.id) { index, host in
                    if index > 0 { Hairline(inset: 52) }
                    Toggle(isOn: Binding(get: { remote.watched.contains(host.id) }, set: { _ in remote.toggleWatch(host) })) {
                        HStack(spacing: Space.md) {
                            HostTile(host: host, size: 24)
                            Text(host.name.masked).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1)
                            Spacer(minLength: Space.sm)
                            Sensitive(text: host.hostname, font: .mono(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .padding(.horizontal, Space.md)
                    .frame(height: 44)
                }
            }
            .card()
            DisclosureGroup(isExpanded: $showingScript) {
                Text(Fleet.script)
                    .font(.mono(.xxs)).foregroundStyle(palette.ink2.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.md)
                    .background(palette.fill.color, in: .rect(cornerRadius: Radius.md, style: .continuous))
                    .padding(.top, Space.sm)
            } label: {
                Text("What runs on each server").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
            }
        } footer: {
            Button("Done", action: close).buttonStyle(.primary).keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Words and tones

extension Fleet.State {
    var label: String {
        switch self {
        case .ok: "Online"
        case .unreachable: "Unreachable"
        case .needsKey: "Can't sign in"
        case .probing: "Checking"
        }
    }

    var tone: Tone {
        switch self {
        case .ok: .ok
        case .unreachable: .bad
        case .needsKey: .warn
        case .probing: .neutral
        }
    }
}

extension Fleet.Server {
    var troubled: Bool { state == .unreachable || state == .needsKey }
    var pressure: Tone { Fleet.pressure(snapshot?.loadShare) }

    /// The top of the load chart: half the cores, or the hour's peak with
    /// some air, so an idle server draws a low line and not noise.
    var loadCeiling: Double { max((history.map(\.load).max() ?? 0) * 1.3, Double(snapshot?.cpus ?? 1) / 2) }
}

extension Fleet {
    static func pressure(_ share: Double?) -> Tone {
        guard let share else { return .neutral }
        return share > 0.9 ? .bad : share > 0.75 ? .warn : .brand
    }

    static func uptime(_ seconds: Int?) -> String {
        guard let seconds else { return "–" }
        let days = seconds / 86_400, hours = seconds % 86_400 / 3600
        return days > 0 ? "\(days)d \(hours)h" : "\(hours)h \(seconds % 3600 / 60)m"
    }

    static func countriesLabel(_ countries: [String], limit: Int = 4) -> String {
        let shown = countries.prefix(limit).joined(separator: " ")
        return countries.count > limit ? "\(shown) +\(countries.count - limit)" : shown
    }

    /// What the server is and how long it has been up.
    static func facts(_ server: Server) -> String? {
        guard let s = server.snapshot else { return nil }
        // "Linux 6.8.0-45-generic" says enough as "Linux 6.8".
        let words = s.os.split(separator: " ")
        let version = words.count > 1 ? words[1].split(separator: ".").prefix(2).joined(separator: ".") : nil
        let os = [words.first.map(String.init), version].compactMap(\.self).joined(separator: " ")
        let up = s.uptime.map { "up \(uptime($0))" }
        return [os.isEmpty ? nil : os, up].compactMap(\.self).joined(separator: " · ")
    }
}
