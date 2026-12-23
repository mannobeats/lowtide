import LowtideKit
import SwiftUI

/// The last run of each snippet: one result per target, kept while the app
/// runs so the page can show how it went after the sheet closes.
@Observable
final class SnippetRunStore {
    static let shared = SnippetRunStore()

    typealias Run = SnippetRuns.Run

    /// By snippet.
    private(set) var runs: [String: Run] = [:]

    /// The snippet whose results are on screen: they need no toast.
    @ObservationIgnored var watched: String?

    func run(_ id: String) -> Run? { runs[id] }

    /// Runs a snippet everywhere picked at once, without terminals; the
    /// active terminal (when picked) gets it typed in.
    func start(_ snippet: Snippet, targets: Set<SnippetTarget>) {
        let remote = RemoteStore.shared
        let resolution = remote.resolution
        let hosts = SnippetRuns.hosts(for: targets, in: resolution)
        var results: [SnippetRuns.Result] = []
        if targets.contains(.active), SessionStore.shared.typeIntoActive(snippet.content, run: true) {
            let title = SessionStore.shared.focusedSession?.tab.title ?? "Terminal"
            results.append(SnippetRuns.Result(id: "active", title: "Open terminal", subtitle: title, state: .succeeded,
                                              output: "Typed into \(title).", started: Date(), ended: Date()))
        }
        if targets.contains(.local) {
            results.append(SnippetRuns.Result(id: "local", title: "This Mac", subtitle: "Login shell", state: .running,
                                              output: "", started: Date()))
        }
        for host in hosts {
            results.append(SnippetRuns.Result(id: host.id, title: host.name, subtitle: "\(host.username)@\(host.hostname)",
                                              state: .running, output: "", started: Date()))
        }
        let run = Run(results: results)
        runs[snippet.id] = run
        let running = results.filter { $0.state == .running }
        guard !running.isEmpty else { return }
        let content = snippet.content
        Jobs.shared.start("Running \(snippet.name)", page: .snippets) { job in
            job.detail = "0 of \(running.count) done"
            // Each target lands on the main actor itself rather than passing
            // a tuple through the group (in optimized builds such tuples came
            // out uninitialized; see ToolchainModel).
            let ids = Set(running.map(\.id))
            let land = { @MainActor (id: String, state: SnippetRuns.Result.State, output: String) in
                self.runs[snippet.id]?.land(id, of: run.id, state: state, output: output)
                guard let now = self.runs[snippet.id], now.id == run.id else { return }
                let done = now.results.filter { ids.contains($0.id) && $0.state != .running }.count
                job.detail = "\(done) of \(running.count) done"
                job.progress = Double(done) / Double(running.count)
            }
            await withTaskGroup(of: Void.self) { group in
                for item in running {
                    if item.id == "local" {
                        group.addTask {
                            let out = await SnippetRuns.runLocally(content)
                            await land(item.id, out.state, out.output)
                        }
                    } else if let host = hosts.first(where: { $0.id == item.id }) {
                        let endpoint = resolution.endpoint(for: host)
                        let secrets = resolution.secrets(for: host)
                        let label = host.name
                        group.addTask {
                            let out = await SnippetRuns.runRemotely(content, endpoint: endpoint, secrets: secrets, label: label)
                            await land(item.id, out.state, out.output)
                        }
                    }
                }
            }
            if let last = self.runs[snippet.id], last.id == run.id, self.watched != snippet.id {
                let failed = last.failed
                Toasts.shared.show(failed == 0 ? "\(snippet.name) ran on \(LowtideKitFormat.count(last.results.count, "target"))"
                                               : "\(snippet.name) failed on \(LowtideKitFormat.count(failed, "target"))",
                                   tone: failed == 0 ? .ok : .warn, action: "Show") {
                    AppModel.shared.show(.snippets)
                    SnippetRun.present(snippet, showResults: true)
                }
            }
        }
    }
}

enum SnippetRun {
    static func present(_ snippet: Snippet, showResults: Bool = false) {
        DevSheetHost.present { close in SnippetRunSheet(snippet: snippet, showResults: showResults, close: close) }
    }
}

/// Pick where a snippet runs, then watch each target's result come in.
private struct SnippetRunSheet: View {
    @Environment(\.palette) private var palette
    private var runs = SnippetRunStore.shared
    private var remote = RemoteStore.shared
    let snippet: Snippet
    let close: () -> Void
    @State private var targets: Set<SnippetTarget> = []
    @State private var showingResults: Bool

    init(snippet: Snippet, showResults: Bool, close: @escaping () -> Void) {
        self.snippet = snippet
        self.close = close
        _showingResults = State(initialValue: showResults && SnippetRunStore.shared.run(snippet.id) != nil)
    }

    var resolution: HostResolution { remote.resolution }

    var count: Int {
        SnippetRuns.hosts(for: targets, in: resolution).count + (targets.contains(.local) ? 1 : 0)
            + (targets.contains(.active) && SessionStore.shared.activeAvailable ? 1 : 0)
    }

    var body: some View {
        DevSheet("Run “\(snippet.name)”", width: 560) {
            CodePreview(code: snippet.content, lines: 6)
            if showingResults, let run = runs.run(snippet.id) {
                SnippetResults(run: run, snippet: snippet)
            } else {
                SnippetTargetPicker(selected: $targets, includeActive: true)
            }
        } footer: {
            if showingResults {
                Button("Run again…") { showingResults = false }.buttonStyle(.quiet)
                Button("Done", action: close).buttonStyle(.primary).keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                Button("Open in tabs") { openInTabs() }
                    .buttonStyle(.secondary)
                    .disabled(count == 0)
                    .help("Run it in a terminal per target, to watch or answer prompts")
                Button {
                    SnippetRunStore.shared.start(snippet, targets: targets)
                    showingResults = true
                } label: {
                    Label("Run on \(LowtideKitFormat.count(count, "target"))", systemImage: "play.fill")
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(count == 0)
            }
        }
        .onAppear {
            var defaults = snippet.targets
            if defaults.isEmpty { defaults.insert(SessionStore.shared.activeAvailable ? .active : .local) }
            targets = defaults
        }
    }

    /// A terminal per target, so prompts can be answered.
    private func openInTabs() {
        let store = SessionStore.shared
        if targets.contains(.active) { store.typeIntoActive(snippet.content, run: true) }
        if targets.contains(.local) { store.openLocal(title: "\(snippet.name) · This Mac", initialInput: snippet.content) }
        for host in SnippetRuns.hosts(for: targets, in: resolution) {
            do {
                let args = try SSHCommand.interactive(resolution.endpoint(for: host), remoteCommand: snippet.content)
                store.openSSH(host, title: "\(snippet.name) · \(host.name)", args: args, oneShot: true)
            } catch {
                Toasts.shared.failure("Couldn't run on \(host.name)", error)
            }
        }
        close()
        AppModel.shared.open(.sessions)
    }
}

/// Results, one row per target, with its output a click away.
private struct SnippetResults: View {
    @Environment(\.palette) private var palette
    let run: SnippetRunStore.Run
    let snippet: Snippet

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(run.results.enumerated()), id: \.element.id) { index, result in
                if index > 0 { Hairline() }
                ResultRow(result: result, alone: run.results.count == 1)
            }
        }
        .card()
        .onAppear { SnippetRunStore.shared.watched = snippet.id }
        .onDisappear { SnippetRunStore.shared.watched = nil }
    }
}

private struct ResultRow: View {
    @Environment(\.palette) private var palette
    @State private var opened: Bool?
    let result: SnippetRuns.Result
    /// The only result shows its output without a click.
    let alone: Bool

    var expanded: Bool { !result.output.isEmpty && (opened ?? alone) }
    /// Only an account is private and set in mono; "Login shell" is words.
    var isAccount: Bool { result.subtitle.contains("@") }

    var tone: Tone {
        switch result.state {
        case .running: .neutral
        case .succeeded: .ok
        case .failed, .couldNotStart: .bad
        }
    }

    var status: String {
        switch result.state {
        case .running: "Running…"
        case .succeeded: "Done"
        case .failed(let code): code.map { "Exit \($0)" } ?? "Stopped"
        case .couldNotStart(let reason): reason
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.md) {
                Group {
                    if result.state == .running {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: tone == .ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(tone.color(palette).color)
                    }
                }
                .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(result.title.masked).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                    Group {
                        if isAccount { Sensitive(text: result.subtitle, font: .mono(.xxs)) }
                        else { Text(result.subtitle.masked).font(.ui(.xxs)) }
                    }
                    .foregroundStyle(palette.ink3.color).lineLimit(1)
                }
                Spacer(minLength: Space.sm)
                Text(status.masked).font(.ui(.xs)).foregroundStyle((tone == .neutral ? palette.ink3 : tone.color(palette)).color)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 200, alignment: .trailing)
                if let duration = result.duration {
                    Text(LowtideKitFormat.duration(duration)).font(.ui(.xxs)).monospacedDigit().foregroundStyle(palette.ink4.color)
                }
                if !result.output.isEmpty {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.ink3.color)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .onTapGesture { if !result.output.isEmpty { withAnimation(Motion.fast) { opened = !expanded } } }
            .contextMenu {
                Button("Copy Output") {
                    Files.copy(result.output)
                }
                .disabled(result.output.isEmpty)
                if let host = RemoteStore.shared.host(result.id) {
                    Button("Connect to \(host.name.masked)") { RemoteStore.shared.connect(host) }
                }
            }
            if expanded {
                ScrollView {
                    Text(result.output.masked)
                        .font(.mono(.xxs))
                        .foregroundStyle(Color(nsColor: TerminalColors.current.foreground))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.md)
                }
                .frame(maxHeight: 220)
                .background(Color(nsColor: TerminalColors.current.background))
                .clipShape(.rect(cornerRadius: Radius.md, style: .continuous))
                .padding(.horizontal, Space.md)
                .padding(.bottom, Space.md)
            }
        }
    }
}

/// Where a snippet runs: the active terminal, this Mac, all hosts, groups
/// (with their subgroups) and single hosts.
struct SnippetTargetPicker: View {
    @Environment(\.palette) private var palette
    @Binding var selected: Set<SnippetTarget>
    var includeActive = false
    private var remote = RemoteStore.shared

    init(selected: Binding<Set<SnippetTarget>>, includeActive: Bool = false) {
        _selected = selected
        self.includeActive = includeActive
    }

    private func toggle(_ target: SnippetTarget) {
        withAnimation(Motion.fast) { selected = SnippetRuns.toggle(target, in: selected) }
    }

    var body: some View {
        let hosts = remote.snapshot.hosts
        let resolution = remote.resolution
        VStack(alignment: .leading, spacing: Space.md) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)], spacing: Space.sm) {
                if includeActive, SessionStore.shared.activeAvailable {
                    TargetTile("Open terminal", subtitle: "Typed in for you", symbol: "terminal",
                               selected: selected.contains(.active)) { toggle(.active) }
                }
                TargetTile("This Mac", subtitle: "Login shell", symbol: "laptopcomputer",
                           selected: selected.contains(.local)) { toggle(.local) }
                TargetTile("All hosts", subtitle: LowtideKitFormat.count(hosts.count, "host"), symbol: "server.rack",
                           selected: selected.contains(.allHosts), disabled: hosts.isEmpty) { toggle(.allHosts) }
            }
            if !remote.snapshot.groups.isEmpty {
                section("Groups") {
                    ForEach(remote.groupTree, id: \.group.id) { item in
                        let count = SnippetRuns.hosts(for: [.group(item.group.id)], in: resolution).count
                        TargetRow(item.group.name.masked, meta: LowtideKitFormat.count(count, "host"), depth: item.depth,
                                  selected: selected.contains(.group(item.group.id))) {
                            toggle(.group(item.group.id))
                        }
                    }
                }
            }
            if !hosts.isEmpty {
                section("Hosts") {
                    ForEach(hosts) { host in
                        TargetRow(host.name.masked, meta: "\(host.username)@\(host.hostname)", host: host,
                                  selected: selected.contains(.host(host.id))) { toggle(.host(host.id)) }
                    }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            GroupHeading(title)
            VStack(spacing: 0) { content() }.card()
        }
    }
}

private struct TargetTile: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let title: String
    let subtitle: String
    let symbol: String
    let selected: Bool
    var disabled = false
    let action: () -> Void

    init(_ title: String, subtitle: String, symbol: String, selected: Bool, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.selected = selected
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Space.sm) {
                    Image(systemName: symbol).font(.system(size: 13)).foregroundStyle((selected ? palette.brand : palette.ink2).color)
                    Text(title).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(palette.brand.color) }
                }
                Text(subtitle).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((selected ? palette.brandSoft : hovering ? palette.hover : palette.fill).color, in: .rect(cornerRadius: Radius.lg))
            .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder((selected ? palette.brand.opacity(0.5) : palette.line).color))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TargetRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let title: String
    let meta: String
    /// The host the row stands for; nil for a group.
    let host: RemoteHost?
    let depth: Int
    let selected: Bool
    let action: () -> Void

    init(_ title: String, meta: String, host: RemoteHost? = nil, depth: Int = 0, selected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.meta = meta
        self.host = host
        self.depth = depth
        self.selected = selected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.sm) {
                if let host {
                    HostTile(host: host, size: 24)
                } else {
                    Image(systemName: "folder").font(.system(size: 12))
                        .foregroundStyle((selected ? palette.brand : palette.ink2).color).frame(width: 24)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1)
                    Group {
                        if host == nil { Text(meta).font(.ui(.xxs)) } else { Sensitive(text: meta, font: .mono(.xxs)) }
                    }
                    .foregroundStyle(palette.ink3.color).lineLimit(1)
                }
                Spacer(minLength: Space.sm)
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle((selected ? palette.brand : palette.ink4).color)
            }
            .padding(.leading, Space.md + CGFloat(depth) * Space.lg)
            .padding(.trailing, Space.md)
            .frame(height: 44)
            .background((selected ? palette.brandSoft.opacity(0.5) : hovering ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
