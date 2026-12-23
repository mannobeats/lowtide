import LowtideKit
import SwiftUI

/// Developer › Sessions: terminal tabs with split panes, and one line under
/// them about the pane in front. With no sessions, the places a person was
/// last are one click away.
struct SessionsPage: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    private var store = SessionStore.shared

    var body: some View {
        Group {
            if store.workspace.roots.isEmpty {
                Launchpad().overlay { TopEdge() }
            } else {
                VStack(spacing: 0) {
                    TabStrip()
                        .background(alignment: .top) {
                            // The space's light falls on the strip; the terminal stays plain.
                            LinearGradient(colors: [palette.place(hue).opacity(palette.dark ? 0.10 : 0.07).color, .clear],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .hairline(.bottom)
                    TerminalSplitArea()
                    if let session = store.focusedSession { ContextLine(session: session) }
                }
                .background(SwiftUI.Color(nsColor: TerminalColors.current.background))
            }
        }
        .onAppear { store.pageShown() }
        .task { if !store.remote.loaded { await store.remote.load() } }
    }
}

/// No sessions yet.
private struct Launchpad: View {
    @Environment(\.palette) private var palette
    @State private var folders: [CommandHistory.Place] = []
    private var remote = RemoteStore.shared

    private var hosts: [RemoteHost] {
        Array(remote.snapshot.hosts.sorted { ($0.lastConnectedAt ?? 0) > ($1.lastConnectedAt ?? 0) }.prefix(5))
    }

    var body: some View {
        let hosts = hosts
        ScrollView {
            VStack(spacing: Space.xl) {
                HeroArt("developer", size: 112)
                Text("Where to?").font(.title(.xxl)).foregroundStyle(palette.ink.color)
                HStack(spacing: Space.sm) {
                    Button { SessionStore.shared.openLocal() } label: {
                        HStack(spacing: 6) {
                            Text("New terminal")
                            Text("⌘T").opacity(0.7)
                        }
                    }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    Button { QuickConnect.present() } label: {
                        HStack(spacing: 6) {
                            Text("Quick connect")
                            Text("⇧⌘K").foregroundStyle(palette.ink3.color)
                        }
                    }
                    .buttonStyle(.secondary)
                }
                if !folders.isEmpty || !hosts.isEmpty {
                    HStack(alignment: .top, spacing: Space.lg) {
                        if !folders.isEmpty {
                            PlaceList("Recent folders", items: folders) { FolderRow(place: $0) }
                        }
                        if !hosts.isEmpty {
                            PlaceList("Hosts", items: hosts) { HostRowButton(host: $0) }
                        }
                    }
                    .frame(maxWidth: folders.isEmpty || hosts.isEmpty ? 380 : 720)
                    .padding(.top, Space.md)
                    .transition(.opacity)
                }
            }
            .padding(Space.xxl)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center) { length, _ in length }
        }
        .scrollContentBackground(.hidden)
        .task {
            let found = await CommandHistory.recentPlaces(limit: 5)
            withAnimation(Motion.base) { folders = found }
        }
    }
}

private struct PlaceList<Item: Identifiable, Row: View>: View {
    let title: String
    let items: [Item]
    let row: (Item) -> Row

    init(_ title: String, items: [Item], @ViewBuilder row: @escaping (Item) -> Row) {
        self.title = title
        self.items = items
        self.row = row
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GroupHeading(title).padding(.horizontal, Space.sm)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Hairline(inset: 44) }
                    row(item)
                }
            }
            .clipShape(.rect(cornerRadius: Radius.lg, style: .continuous))
            .card()
        }
        .frame(maxWidth: .infinity)
    }
}

private struct PlaceRow<Icon: View, Detail: View>: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let title: String
    let action: () -> Void
    @ViewBuilder var icon: Icon
    @ViewBuilder var detail: Detail

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.md) {
                icon.frame(width: 20)
                Text(title.masked).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1).layoutPriority(1).privacyBlur()
                Spacer(minLength: Space.sm)
                detail.foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.head)
            }
            .padding(.horizontal, Space.md)
            .frame(height: 40)
            .background(hovering ? palette.hover.color : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct FolderRow: View {
    @Environment(\.palette) private var palette
    let place: CommandHistory.Place

    var body: some View {
        PlaceRow(title: (place.path as NSString).lastPathComponent) {
            SessionStore.shared.openLocal(cwd: place.path)
        } icon: {
            Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(palette.ink3.color)
        } detail: {
            Text(Paths.tilde((place.path as NSString).deletingLastPathComponent).masked).font(.mono(.xxs)).privacyBlur()
        }
        .help("Open a terminal here")
        .contextMenu {
            Button("Open Terminal") { SessionStore.shared.openLocal(cwd: place.path) }
            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: place.path)) }
            Button("Copy Path") { Files.copy(place.path) }
        }
    }
}

private struct HostRowButton: View {
    let host: RemoteHost

    var body: some View {
        PlaceRow(title: host.name) {
            RemoteStore.shared.connect(host)
        } icon: {
            HostDot(host: host)
        } detail: {
            Sensitive(text: host.hostname, font: .mono(.xxs))
        }
        .help("Connect")
        .contextMenu {
            Button("Connect") { RemoteStore.shared.connect(host) }
            Button("Copy Address") { Files.copy("\(host.username)@\(host.hostname)") }
        }
    }
}
