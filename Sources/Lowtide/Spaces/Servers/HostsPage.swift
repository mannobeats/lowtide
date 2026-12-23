import LowtideKit
import SwiftUI

/// Developer › Hosts: saved servers, their groups, and the Fleet (a view
/// of the same hosts: their health, once a minute).
struct HostsPage: View {
    enum Mode: String { case hosts, groups, fleet }

    @Environment(\.palette) private var palette
    private var remote = RemoteStore.shared
    @AppStorage("hosts.view") private var view: Mode = .hosts
    @State private var filter = ""
    @State private var hostSheet: HostDraft?
    @State private var groupSheet: GroupDraft?
    @State private var watching = false

    var description: String? {
        let s = remote.snapshot
        guard !s.hosts.isEmpty else { return nil }
        if view == .fleet, let summary = FleetView.summary(remote.fleet) { return summary }
        let connected = s.hosts.filter(remote.isConnected).count
        return LowtideKitFormat.count(s.hosts.count, "host") + (connected > 0 ? " · \(connected) connected" : "")
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("Hosts", description: description) {
                Segmented($view, [(.hosts, "All hosts"), (.groups, "Groups"), (.fleet, "Fleet")],
                          counts: [.fleet: remote.fleet.filter(\.troubled).count])
            } action: { actions }
            Group {
                if !remote.loaded {
                    DevList { SkeletonRows(count: 5, rowHeight: 56).card() }
                } else if let error = remote.error {
                    ErrorState(message: error) { Task { await remote.load() } }
                } else {
                    switch view {
                    case .hosts: HostList(filter: $filter, onNew: { hostSheet = HostDraft() }, onEdit: { hostSheet = HostDraft($0) })
                    case .groups: GroupList(onNew: { groupSheet = GroupDraft() }, onEdit: { groupSheet = $0 })
                    case .fleet: FleetView(onWatch: { watching = true }, onNew: { hostSheet = HostDraft() })
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await remote.load() }
        .sheet(item: $hostSheet) { draft in HostEditor(draft: draft) { hostSheet = nil } }
        .sheet(item: $groupSheet) { draft in GroupSheet(draft: draft) { groupSheet = nil } }
        .sheet(isPresented: $watching) { WatchSheet { watching = false } }
    }

    /// Nothing here while the page is empty: its one action is in the middle.
    @ViewBuilder private var actions: some View {
        switch view {
        case .hosts where !remote.snapshot.hosts.isEmpty:
            if remote.snapshot.hosts.count > 6 { FilterField(text: $filter, prompt: "Name, address or tag", width: 200) }
            Button { hostSheet = HostDraft() } label: { Label("New host", systemImage: "plus") }.buttonStyle(.primary)
        case .groups where !remote.snapshot.groups.isEmpty:
            Button { groupSheet = GroupDraft() } label: { Label("New group", systemImage: "plus") }.buttonStyle(.primary)
        case .fleet where !remote.fleet.isEmpty:
            Button("Watch hosts…") { watching = true }.buttonStyle(.secondary)
        default:
            EmptyView()
        }
    }
}

// MARK: - All hosts

private struct HostList: View {
    @Environment(\.palette) private var palette
    private var remote = RemoteStore.shared
    @Binding var filter: String
    let onNew: () -> Void
    let onEdit: (RemoteHost) -> Void
    @State private var selection = RowSelection()
    @State private var confirm: ConfirmRequest?
    @FocusState private var focused: Bool

    init(filter: Binding<String>, onNew: @escaping () -> Void, onEdit: @escaping (RemoteHost) -> Void) {
        _filter = filter
        self.onNew = onNew
        self.onEdit = onEdit
    }

    private struct Section: Identifiable {
        var id: String
        var title: String?
        var hosts: [RemoteHost]
    }

    /// The hosts by group, in the groups' own order; what has none comes last.
    private var sections: [Section] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let names = Dictionary(remote.snapshot.groups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let hosts = q.isEmpty ? remote.snapshot.hosts : remote.snapshot.hosts.filter { host in
            "\(host.name) \(host.hostname) \(host.username) \(host.tags ?? "") \(host.groupID.flatMap { names[$0] } ?? "")".lowercased().contains(q)
        }
        let byGroup = Dictionary(grouping: hosts) { host in host.groupID.flatMap { names[$0] == nil ? nil : $0 } ?? "" }
        var out = remote.groupTree.compactMap { item in
            byGroup[item.group.id].map { Section(id: item.group.id, title: path(of: item.group), hosts: $0) }
        }
        if let rest = byGroup[""] { out.append(Section(id: "", title: out.isEmpty ? nil : "Ungrouped", hosts: rest)) }
        return out
    }

    /// "Production › Europe": a subgroup's name alone doesn't say whose it is.
    private func path(of group: HostGroup) -> String {
        var names = [group.name], seen: Set = [group.id], parent = remote.group(group.parentID)
        while let next = parent, seen.insert(next.id).inserted {
            names.insert(next.name, at: 0)
            parent = remote.group(next.parentID)
        }
        return names.joined(separator: " › ")
    }

    private var selected: [RemoteHost] { remote.snapshot.hosts.filter { selection.ids.contains($0.id) } }

    var body: some View {
        if remote.snapshot.hosts.isEmpty {
            EmptyState("No hosts yet", art: "developer", message: "Save a server once, connect with a click.") {
                Button("Add a host", action: onNew).buttonStyle(.primary)
            }
        } else {
            let sections = sections
            let order = sections.flatMap { $0.hosts.map(\.id) }
            let health = Dictionary(remote.fleet.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            DevList {
                if sections.isEmpty {
                    Text("Nothing matches “\(filter)”").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                        .frame(maxWidth: .infinity).padding(.top, Space.xxl)
                }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        if let title = section.title {
                            GroupHeading(title.masked, trailing: "\(section.hosts.count)").padding(.horizontal, Space.sm)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(section.hosts.enumerated()), id: \.element.id) { index, host in
                                if index > 0 { Hairline(inset: 60) }
                                HostRow(host: host, health: health[host.id], selected: selection.ids.contains(host.id),
                                        selectionCount: selection.ids.contains(host.id) ? selection.ids.count : 1,
                                        onClick: {
                                            selection.click(host.id, in: order)
                                            focused = true
                                        },
                                        onEdit: { onEdit(host) },
                                        onDelete: { ask(delete: selection.ids.contains(host.id) ? selected : [host]) })
                            }
                        }
                        .clipShape(.rect(cornerRadius: Radius.lg, style: .continuous))
                        .card()
                    }
                }
            }
            .rowKeys($selection, order: order, focus: $focused) { ask(delete: selected) }
            .onKeyPress(.return) {
                guard selection.ids.count == 1, let host = selected.first else { return .ignored }
                remote.connect(host)
                return .handled
            }
            .overlay(alignment: .bottom) {
                if selection.ids.count > 1 {
                    SelectionBar(count: selection.ids.count, noun: "host") { selection.clear() } actions: {
                        Button("Connect") { selected.forEach(remote.connect) }.buttonStyle(.lowtide(.secondary, size: .small))
                        Button("Delete", role: .destructive) { ask(delete: selected) }.buttonStyle(.lowtide(.destructive, size: .small))
                    }
                    .padding(.bottom, Space.xl)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Motion.spring, value: selection.ids.count > 1)
            .confirmation($confirm)
        }
    }

    private func ask(delete hosts: [RemoteHost]) {
        guard !hosts.isEmpty else { return }
        confirm = ConfirmRequest(
            title: hosts.count > 1 ? "Delete \(hosts.count) hosts?" : "Delete “\(hosts[0].name)”?",
            message: "Their port forwards go too. Credentials stay.",
            confirm: "Delete") {
            selection.clear()
            Task { await RemoteStore.shared.delete(hosts: hosts) }
        }
    }
}

private struct HostRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let host: RemoteHost
    let health: Fleet.Server?
    let selected: Bool
    let selectionCount: Int
    let onClick: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var remote: RemoteStore { RemoteStore.shared }

    var body: some View {
        HStack(spacing: Space.md) {
            HostTile(host: host)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.sm) {
                    Text(host.name.masked).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1).layoutPriority(1)
                    ForEach(host.tagList.prefix(3), id: \.self) { tag in
                        Text(tag.masked).font(.ui(.xxs)).foregroundStyle(palette.ink4.color).lineLimit(1)
                    }
                }
                Sensitive(text: Self.address(host), font: .mono(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            }
            Spacer(minLength: Space.md)
            if let health { HostHealth(server: health) }
            ZStack(alignment: .trailing) {
                if hovering {
                    HStack(spacing: 2) {
                        Button("Connect") { remote.connect(host) }.buttonStyle(.lowtide(.secondary, size: .small))
                        IconMenu("ellipsis", help: "More") { items }
                    }
                    .transition(.opacity)
                } else if let last = host.lastConnectedAt {
                    Text(LowtideKitFormat.ago(Date(timeIntervalSince1970: Double(last) / 1000)))
                        .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink4.color)
                        .transition(.opacity)
                }
            }
            .frame(width: 116, alignment: .trailing)
        }
        .padding(.horizontal, Space.lg)
        .frame(height: 56)
        .modifier(RowGround(selected: selected, hovering: hovering))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { remote.connect(host) }
        .simultaneousGesture(TapGesture().onEnded(onClick))
        .contextMenu { items }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Connect") { remote.connect(host) }
    }

    @ViewBuilder private var items: some View {
        Button("Connect") { remote.connect(host) }
        Button("Copy Address") { Files.copy(Self.address(host)) }
        Button(remote.watched.contains(host.id) ? "Stop Watching in Fleet" : "Watch in Fleet") { remote.toggleWatch(host) }
        Divider()
        Button("Edit…", action: onEdit)
        Button(selectionCount > 1 ? "Delete \(selectionCount) Hosts…" : "Delete…", role: .destructive, action: onDelete)
    }

    static func address(_ host: RemoteHost) -> String {
        "\(host.username)@\(host.hostname)" + (host.port == 22 ? "" : ":\(host.port)")
    }
}

/// A watched host's pulse in its row: load over the last hour and how far
/// away it is, or what's wrong.
private struct HostHealth: View {
    @Environment(\.palette) private var palette
    let server: Fleet.Server

    var body: some View {
        HStack(spacing: Space.sm) {
            if server.troubled {
                Badge(server.state.label, tone: server.state.tone).help((server.error ?? "").masked)
            } else if server.state == .ok {
                if server.history.count > 1 {
                    Sparkline(values: server.history.map(\.load), tone: server.pressure, maxValue: server.loadCeiling)
                        .frame(width: 72, height: 20)
                }
                Text(server.rtt.map { "\($0) ms" } ?? "").font(.ui(.xs)).monospacedDigit()
                    .foregroundStyle(palette.ink3.color).frame(width: 56, alignment: .trailing)
            }
        }
        .contentShape(.rect)
    }
}

// MARK: - Host sheet

struct HostDraft: Identifiable {
    var id = UUID()
    var host: RemoteHost?
    var name = ""
    var hostname = ""
    var port = "22"
    var username = ""
    var color: String?
    var identityID: String?
    var groupID: String?
    var jumpHostID: String?
    var tags = ""
    var notes = ""
    var newPassword = false
    var passwordName = ""
    var password = ""

    init(_ host: RemoteHost? = nil) {
        self.host = host
        name = host?.name ?? ""
        hostname = host?.hostname ?? ""
        port = String(host?.port ?? 22)
        username = host?.username ?? ""
        color = host?.color
        identityID = host?.identityID
        groupID = host?.groupID
        jumpHostID = host?.jumpHostID
        tags = host?.tags ?? ""
        notes = host?.notes ?? ""
    }
}

struct HostEditor: View {
    @Environment(\.palette) private var palette
    @State var draft: HostDraft
    @State private var problem: String?
    @State private var saving = false
    let close: () -> Void
    private var remote: RemoteStore { RemoteStore.shared }
    static let newPassword = "__new_password__"

    init(draft: HostDraft, close: @escaping () -> Void) {
        _draft = State(initialValue: draft)
        self.close = close
    }

    var credentialBinding: Binding<String> {
        Binding(get: { draft.newPassword ? Self.newPassword : (draft.identityID ?? "") }, set: { value in
            if value == Self.newPassword {
                draft.identityID = nil
                draft.newPassword = true
                if draft.passwordName.isEmpty { draft.passwordName = "\(draft.name.isEmpty ? (draft.hostname.isEmpty ? "Host" : draft.hostname) : draft.name) password" }
            } else {
                draft.newPassword = false
                draft.identityID = value.isEmpty ? nil : value
            }
        })
    }

    /// What "Default" means for this host: the group's credential, or ssh's own.
    var inherited: String? {
        let probe = RemoteHost(name: "", hostname: "", username: "", groupID: draft.groupID)
        guard let group = remote.resolution.identitySource(for: probe),
              let identity = remote.identity(group.identityID) else { return nil }
        return "\(identity.name), from \(group.name)".masked
    }

    var body: some View {
        DevSheet(draft.host == nil ? "New host" : "Edit host") {
            HStack(alignment: .top, spacing: Space.lg) {
                DevField("Name") { TextField("Media server", text: $draft.name).devField() }
                DevField("Color") { HueField(color: $draft.color).frame(height: 28) }.fixedSize(horizontal: true, vertical: false)
            }
            HStack(alignment: .top, spacing: Space.sm) {
                DevField("User") { TextField("root", text: $draft.username).devField() }.frame(width: 110)
                DevField("Address") { TextField("server.example.com", text: $draft.hostname).devField() }
                DevField("Port") { TextField("22", text: $draft.port).devField() }.frame(width: 72)
            }
            HStack(alignment: .top, spacing: Space.sm) {
                DevField("Credential") {
                    Picker("Credential", selection: credentialBinding) {
                        Text(inherited ?? "ssh default").tag("")
                        if !remote.snapshot.identities.isEmpty { Divider() }
                        ForEach(remote.snapshot.identities) { identity in
                            Text("\(identity.name.masked) (\(identity.kind == .password ? "password" : "SSH key"))").tag(identity.id)
                        }
                        Divider()
                        Text("New password…").tag(Self.newPassword)
                    }
                    .devPicker()
                }
                DevField("Group") {
                    Picker("Group", selection: $draft.groupID) {
                        Text("None").tag(String?.none)
                        ForEach(remote.groupTree, id: \.group.id) { item in
                            Text(String(repeating: "   ", count: item.depth) + item.group.name.masked).tag(Optional(item.group.id))
                        }
                    }
                    .devPicker()
                }
            }
            if draft.newPassword {
                HStack(alignment: .top, spacing: Space.sm) {
                    DevField("Password name") { TextField("Host password", text: $draft.passwordName).devField() }
                    DevField("Password", hint: "Kept in the Keychain") { SecureField("", text: $draft.password).devField() }
                }
                .padding(Space.md)
                .background(palette.fill.color, in: .rect(cornerRadius: Radius.lg, style: .continuous))
                .transition(.opacity)
            }
            HStack(alignment: .top, spacing: Space.sm) {
                DevField("Jump host") {
                    Picker("Jump host", selection: $draft.jumpHostID) {
                        Text("None").tag(String?.none)
                        ForEach(remote.snapshot.hosts.filter { $0.id != draft.host?.id }) { host in
                            Text(host.name.masked).tag(Optional(host.id))
                        }
                    }
                    .devPicker()
                }
                DevField("Tags") { TextField("production, api", text: $draft.tags).devField() }
            }
            DevField("Notes") { TextEditor(text: $draft.notes).font(.ui(.sm)).devEditor(height: 64) }
            if let problem { DevProblem(problem) }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            Button("Save", action: save).buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(saving)
        }
        .animation(Motion.fast, value: draft.newPassword)
        .onChange(of: draft.groupID) { problem = nil }
    }

    private func save() {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        let hostname = draft.hostname.trimmingCharacters(in: .whitespaces)
        let user = draft.username.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !hostname.isEmpty, !user.isEmpty else {
            problem = "Name, user and address are needed"
            return
        }
        guard let port = Int(draft.port.trimmingCharacters(in: .whitespaces)), SSHCommand.validPort(port) else {
            problem = "Ports go from 1 to 65535"
            return
        }
        do { try SSHCommand.validate(user: user, host: hostname) } catch {
            problem = "User and address can't have spaces or start with a dash"
            return
        }
        if draft.newPassword, draft.password.isEmpty {
            problem = "Enter the password"
            return
        }
        saving = true
        Task {
            var identityID = draft.identityID
            var created: Identity?
            if draft.newPassword {
                let identity = Identity(name: draft.passwordName.trimmingCharacters(in: .whitespaces).isEmpty ? "\(name) password" : draft.passwordName,
                                        kind: .password, username: user)
                guard await remote.create(identity, secret: draft.password) else {
                    saving = false
                    return
                }
                created = identity
                identityID = identity.id
            }
            var host = draft.host ?? RemoteHost(name: name, hostname: hostname, username: user)
            host.name = name
            host.hostname = hostname
            host.port = port
            host.username = user
            host.color = draft.color
            host.identityID = identityID
            host.groupID = draft.groupID
            host.jumpHostID = draft.jumpHostID
            let tags = draft.tags.trimmingCharacters(in: .whitespaces)
            host.tags = tags.isEmpty ? nil : tags
            host.notes = draft.notes.isEmpty ? nil : draft.notes
            if await remote.save(host) {
                close()
            } else if let created {
                // Keep the original error; the new password goes with the failed save.
                await remote.delete(created, files: false)
            }
            saving = false
        }
    }
}

/// A host's color: none, or one of the theme's hues.
private struct HueField: View {
    @Environment(\.palette) private var palette
    @Binding var color: String?

    var body: some View {
        HStack(spacing: 6) {
            swatch(nil, name: "None")
            ForEach(HostColor.hues, id: \.hue) { swatch("hue:\(Int($0.hue))", name: $0.name) }
        }
    }

    private func swatch(_ value: String?, name: String) -> some View {
        let on = color == value
        return Button { color = value } label: {
            Circle()
                .fill((HostColor.color(value, palette) ?? palette.fill).color)
                .overlay {
                    if value == nil { Image(systemName: "line.diagonal").font(.system(size: 9)).foregroundStyle(palette.ink4.color) }
                }
                .frame(width: 16, height: 16)
                .padding(3)
                .overlay(Circle().strokeBorder(on ? palette.ink2.color : .clear, lineWidth: 1.5))
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(Motion.fast, value: on)
    }
}

// MARK: - Groups

struct GroupDraft: Identifiable {
    var id = UUID()
    var group: HostGroup?
    var name = ""
    var parentID: String?
    var identityID: String?
    var jumpHostID: String?

    init(_ group: HostGroup? = nil, parent: String? = nil) {
        self.group = group
        name = group?.name ?? ""
        parentID = group?.parentID ?? parent
        identityID = group?.identityID
        jumpHostID = group?.jumpHostID
    }
}

private struct GroupList: View {
    @Environment(\.palette) private var palette
    private var remote = RemoteStore.shared
    @State private var confirm: ConfirmRequest?
    @State private var selection = RowSelection()
    @FocusState private var focused: Bool
    let onNew: () -> Void
    let onEdit: (GroupDraft) -> Void

    init(onNew: @escaping () -> Void, onEdit: @escaping (GroupDraft) -> Void) {
        self.onNew = onNew
        self.onEdit = onEdit
    }

    private var selected: HostGroup? { remote.snapshot.groups.first { selection.ids.contains($0.id) } }

    var body: some View {
        if remote.snapshot.groups.isEmpty {
            EmptyState("No groups yet", art: "developer", message: "One credential and jump host for many servers.") {
                Button("New group", action: onNew).buttonStyle(.primary)
            }
        } else {
            let tree = remote.groupTree
            let resolution = remote.resolution
            let order = tree.map(\.group.id)
            DevList {
                VStack(spacing: 0) {
                    ForEach(Array(tree.enumerated()), id: \.element.group.id) { index, item in
                        if index > 0 { Hairline(inset: 60 + CGFloat(item.depth) * 28) }
                        GroupRow(group: item.group, depth: item.depth, hosts: resolution.hosts(inGroups: [item.group.id]),
                                 selected: selection.ids.contains(item.group.id),
                                 onClick: {
                                     selection.click(item.group.id, in: order, [])
                                     focused = true
                                 },
                                 onEdit: { onEdit(GroupDraft(item.group)) },
                                 onAddChild: { onEdit(GroupDraft(parent: item.group.id)) },
                                 onDelete: { ask(delete: item.group) })
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.lg, style: .continuous))
                .card()
            }
            .rowKeys($selection, order: order, focus: $focused) { if let selected { ask(delete: selected) } }
            .onKeyPress(.return) {
                guard let selected else { return .ignored }
                onEdit(GroupDraft(selected))
                return .handled
            }
            .confirmation($confirm)
        }
    }

    private func ask(delete group: HostGroup) {
        confirm = ConfirmRequest(title: "Delete “\(group.name)”?", message: "Its hosts and subgroups move to the top level.",
                                 confirm: "Delete") {
            Task { await RemoteStore.shared.delete(group) }
        }
    }
}

private struct GroupRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let group: HostGroup
    let depth: Int
    let hosts: [RemoteHost]
    let selected: Bool
    let onClick: () -> Void
    let onEdit: () -> Void
    let onAddChild: () -> Void
    let onDelete: () -> Void

    private var remote: RemoteStore { RemoteStore.shared }

    /// What its hosts get from it.
    var detail: String {
        var parts = [LowtideKitFormat.count(hosts.count, "host")]
        if let identity = remote.identity(group.identityID) { parts.append(identity.name) }
        if let jump = remote.host(group.jumpHostID) { parts.append("through \(jump.name)") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: hosts.isEmpty ? "folder" : "folder.fill").font(.system(size: 14)).foregroundStyle(palette.ink2.color)
                .frame(width: 32, height: 32)
                .background(palette.fill.color, in: .rect(cornerRadius: Radius.md, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name.masked).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                Text(detail.masked).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            }
            Spacer(minLength: Space.md)
            if hovering {
                IconButton("folder.badge.plus", help: "New subgroup", action: onAddChild)
                IconMenu("ellipsis", help: "More") { items }
            } else {
                HostStack(hosts: hosts)
            }
        }
        .padding(.leading, Space.lg + CGFloat(depth) * 28)
        .padding(.trailing, Space.lg)
        .frame(height: 56)
        .modifier(RowGround(selected: selected, hovering: hovering))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onEdit)
        .simultaneousGesture(TapGesture().onEnded(onClick))
        .contextMenu { items }
    }

    @ViewBuilder private var items: some View {
        Button("Edit…", action: onEdit)
        Button("New Subgroup…", action: onAddChild)
        Divider()
        Button("Delete…", role: .destructive, action: onDelete)
    }
}

private struct GroupSheet: View {
    @Environment(\.palette) private var palette
    @State var draft: GroupDraft
    @State private var problem: String?
    let close: () -> Void
    private var remote: RemoteStore { RemoteStore.shared }

    init(draft: GroupDraft, close: @escaping () -> Void) {
        _draft = State(initialValue: draft)
        self.close = close
    }

    var body: some View {
        let excluded = draft.group.map { remote.descendants(of: $0.id) } ?? []
        DevSheet(draft.group == nil ? "New group" : "Edit group") {
            DevField("Name") { TextField("Production", text: $draft.name).devField() }
            DevField("Inside") {
                Picker("Inside", selection: $draft.parentID) {
                    Text("Top level").tag(String?.none)
                    ForEach(remote.groupTree.filter { !excluded.contains($0.group.id) }, id: \.group.id) { item in
                        Text(String(repeating: "   ", count: item.depth) + item.group.name.masked).tag(Optional(item.group.id))
                    }
                }
                .devPicker()
            }
            HStack(alignment: .top, spacing: Space.sm) {
                DevField("Credential") {
                    Picker("Credential", selection: $draft.identityID) {
                        Text("None").tag(String?.none)
                        ForEach(remote.snapshot.identities) { identity in Text(identity.name.masked).tag(Optional(identity.id)) }
                    }
                    .devPicker()
                }
                DevField("Jump host") {
                    Picker("Jump host", selection: $draft.jumpHostID) {
                        Text("None").tag(String?.none)
                        ForEach(remote.snapshot.hosts) { host in Text(host.name.masked).tag(Optional(host.id)) }
                    }
                    .devPicker()
                }
            }
            Text("For every host in it without its own").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
            if let problem { DevProblem(problem) }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            Button("Save", action: save).buttonStyle(.primary).keyboardShortcut(.defaultAction)
        }
    }

    private func save() {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            problem = "Give it a name"
            return
        }
        var group = draft.group ?? HostGroup(name: name)
        group.name = name
        group.parentID = draft.parentID
        group.identityID = draft.identityID
        group.jumpHostID = draft.jumpHostID
        Task { if await remote.save(group) { close() } }
    }
}
