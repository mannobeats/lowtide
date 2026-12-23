import AppKit
import LowtideKit
import SwiftUI

/// Developer › Credentials: SSH keys and passwords, used by many hosts.
/// Secrets stay in the Keychain.
struct CredentialsPage: View {
    private var remote = RemoteStore.shared
    @State private var adding = false
    @State private var deploying: Identity?
    @State private var confirm: ConfirmRequest?
    @State private var selection = RowSelection()
    @FocusState private var focused: Bool

    private var identities: [Identity] { remote.snapshot.identities }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("Credentials", description: identities.isEmpty ? nil
                       : "\(LowtideKitFormat.count(identities.count, "credential")), secrets in the Keychain", action: {
                if !identities.isEmpty {
                    Button { adding = true } label: { Label("Add credential", systemImage: "plus") }.buttonStyle(.primary)
                }
            })
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await remote.load() }
        .sheet(isPresented: $adding) { IdentitySheet { adding = false } }
        .sheet(item: $deploying) { identity in KeyDeploymentSheet(identity: identity) { deploying = nil } }
        .confirmation($confirm)
    }

    @ViewBuilder private var content: some View {
        if !remote.loaded {
            DevList { SkeletonRows(count: 3, rowHeight: 56).card() }
        } else if let error = remote.error {
            ErrorState(message: error) { Task { await remote.load() } }
        } else if identities.isEmpty {
            EmptyState("No credentials yet", art: "developer", message: "One key or password for many hosts, kept in the Keychain.") {
                Button("Add credential") { adding = true }.buttonStyle(.primary)
            }
        } else {
            let resolution = remote.resolution
            let users = Dictionary(grouping: resolution.hosts) { resolution.identity(for: $0)?.id ?? "" }
            let order = identities.map(\.id)
            DevList {
                VStack(spacing: 0) {
                    ForEach(Array(identities.enumerated()), id: \.element.id) { index, identity in
                        if index > 0 { Hairline(inset: 60) }
                        IdentityRow(identity: identity, users: users[identity.id] ?? [], selected: selection.ids.contains(identity.id),
                                    onClick: {
                                        selection.click(identity.id, in: order, [])
                                        focused = true
                                    },
                                    onDeploy: { deploying = identity },
                                    onRemove: { ask(remove: identity, files: false) },
                                    onRemoveFiles: { ask(remove: identity, files: true) })
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.lg, style: .continuous))
                .card()
            }
            .rowKeys($selection, order: order, focus: $focused) {
                if let identity = identities.first(where: { selection.ids.contains($0.id) }) { ask(remove: identity, files: false) }
            }
        }
    }

    private func ask(remove identity: Identity, files: Bool) {
        let path = identity.keyPath.map { Paths.tilde(SSHCommand.expandHome($0)) } ?? ""
        confirm = files
            ? ConfirmRequest(title: "Move “\(identity.name)” to the Trash?",
                             message: "\(path) and its public key. Hosts that use it need another way in.",
                             confirm: "Move to Trash") { Task { await RemoteStore.shared.delete(identity, files: true) } }
            : ConfirmRequest(title: "Remove “\(identity.name)”?",
                             message: identity.keyPath == nil ? "Its password leaves the Keychain." : "Its passphrase leaves the Keychain. The key file stays.",
                             confirm: "Remove") { Task { await RemoteStore.shared.delete(identity, files: false) } }
    }
}

private struct IdentityRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let identity: Identity
    let users: [RemoteHost]
    let selected: Bool
    let onClick: () -> Void
    let onDeploy: () -> Void
    let onRemove: () -> Void
    let onRemoveFiles: () -> Void

    /// What it is, from the key itself.
    private var kind: String {
        guard identity.kind == .sshKey else { return "Password" }
        return switch identity.publicKey?.split(separator: " ").first {
        case "ssh-ed25519"?: "Ed25519"
        case "ssh-rsa"?: "RSA"
        case let type? where type.hasPrefix("ecdsa"): "ECDSA"
        case let type? where type.hasPrefix("sk-"): "Security key"
        default: "SSH key"
        }
    }

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: identity.kind == .sshKey ? "key.fill" : "ellipsis.rectangle.fill")
                .font(.system(size: 13)).foregroundStyle(palette.ink2.color)
                .frame(width: 32, height: 32)
                .background(palette.fill.color, in: .rect(cornerRadius: Radius.md, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.sm) {
                    Text(identity.name.masked).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    if identity.hasPassphrase {
                        Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(palette.ink4.color).help("Has a passphrase")
                    }
                }
                HStack(spacing: 0) {
                    Text(kind)
                    if let user = identity.username, !user.isEmpty {
                        Text(" · ")
                        Sensitive(text: user, font: .ui(.xs))
                    }
                    if let path = identity.keyPath {
                        Text(" · ")
                        Sensitive(text: Paths.tilde(SSHCommand.expandHome(path)), font: .mono(.xxs))
                    }
                }
                .font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            }
            Spacer(minLength: Space.md)
            if hovering {
                if identity.publicKey != nil {
                    IconButton("doc.on.doc", help: "Copy public key", action: copy)
                    IconButton("server.rack", help: "Install on a host", action: onDeploy)
                }
                IconMenu("ellipsis", help: "More") { items }
            } else if users.isEmpty {
                Text("Not used").font(.ui(.xs)).foregroundStyle(palette.ink4.color)
            } else {
                HostStack(hosts: users)
            }
        }
        .padding(.horizontal, Space.lg)
        .frame(height: 56)
        .modifier(RowGround(selected: selected, hovering: hovering))
        .onHover { hovering = $0 }
        .simultaneousGesture(TapGesture().onEnded(onClick))
        .contextMenu { items }
    }

    private func copy() {
        guard let key = identity.publicKey else { return }
        Files.copy(key)
        Toasts.shared.show("Copied the public key")
    }

    @ViewBuilder private var items: some View {
        if identity.publicKey != nil {
            Button("Copy Public Key", action: copy)
            if identity.keyPath != nil { Button("Install or Remove on a Host…", action: onDeploy) }
        }
        if let path = identity.keyPath { Button("Show in Finder") { Files.reveal([SSHCommand.expandHome(path)]) } }
        Divider()
        Button("Remove…", role: .destructive, action: onRemove)
        if identity.keyPath != nil { Button("Move Key Files to the Trash…", role: .destructive, action: onRemoveFiles) }
    }
}

// MARK: - Add a credential

private struct IdentitySheet: View {
    enum Mode: Hashable { case generate, existing, password }

    @State private var mode: Mode = .generate
    @State private var keyType: SSHKeys.KeyType = .ed25519
    @State private var name = ""
    @State private var username = ""
    @State private var keyPath = ""
    @State private var secret = ""
    @State private var found: [SSHKeys.Found] = []
    @State private var problem: String?
    @State private var working = false
    let close: () -> Void

    var body: some View {
        DevSheet("Add credential") {
            Segmented($mode, [(.generate, "New key"), (.existing, "Existing key"), (.password, "Password")])
            HStack(alignment: .top, spacing: Space.sm) {
                DevField("Name") { TextField("production-api", text: $name).devField() }
                DevField("User (optional)") { TextField("root", text: $username).devField() }
            }
            switch mode {
            case .generate:
                DevField("Type", hint: keyType == .rsa ? "For older servers" : nil) {
                    Segmented($keyType, [(.ed25519, "Ed25519"), (.ecdsa, "ECDSA"), (.rsa, "RSA 4096")])
                }
                DevField("Passphrase (optional)", hint: "The key goes to ~/.ssh, the passphrase to the Keychain") {
                    SecureField("", text: $secret).devField()
                }
            case .existing:
                if !found.isEmpty {
                    DevField("Keys in ~/.ssh") {
                        Picker("Keys in ~/.ssh", selection: Binding(get: { found.contains { $0.path == keyPath } ? keyPath : "" }, set: pick)) {
                            Text("Choose a key…").tag("")
                            ForEach(found) { key in Text(key.name).tag(key.path) }
                        }
                        .labelsHidden()
                    }
                }
                DevField("Private key") {
                    HStack(spacing: Space.sm) {
                        TextField("~/.ssh/id_ed25519", text: $keyPath).devField().font(.mono(.sm))
                        Button("Choose…", action: choose).buttonStyle(.secondary)
                    }
                }
                DevField("Passphrase (optional)", hint: "Kept in the Keychain") {
                    SecureField("", text: $secret).devField()
                }
            case .password:
                DevField("Password", hint: "Kept in the Keychain") {
                    SecureField("", text: $secret).devField()
                }
            }
            if let problem { DevProblem(problem) }
        } footer: {
            if working { ProgressView().controlSize(.small) }
            Button("Cancel", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            Button(mode == .generate ? "Create key" : "Save", action: save)
                .buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(working)
        }
        .onChange(of: mode) { _, _ in problem = nil }
        .task { found = await Task.detached { SSHKeys.found() }.value }
    }

    private func pick(_ path: String) {
        keyPath = path
        if name.isEmpty, let key = found.first(where: { $0.path == path }) { name = key.name }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = SSHKeys.directory
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose a private SSH key"
        if panel.runModal() == .OK, let url = panel.url { pick(url.path) }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { problem = "Give it a name"; return }
        if mode == .password, secret.isEmpty { problem = "Enter the password"; return }
        if mode == .existing, keyPath.trimmingCharacters(in: .whitespaces).isEmpty { problem = "Choose a key"; return }
        working = true
        problem = nil
        let user = username.trimmingCharacters(in: .whitespaces)
        Task {
            defer { working = false }
            var generated: String?
            do {
                var identity: Identity
                var fingerprint = ""
                switch mode {
                case .password:
                    identity = Identity(name: trimmed, kind: .password, username: user.isEmpty ? nil : user)
                case .generate:
                    let key = try await SSHKeys.generate(name: trimmed, type: keyType, passphrase: secret)
                    generated = key.path
                    fingerprint = key.fingerprint
                    identity = Identity(name: trimmed, kind: .sshKey, username: user.isEmpty ? nil : user, keyPath: key.path, publicKey: key.publicKey)
                case .existing:
                    let key = try await SSHKeys.inspect(keyPath)
                    fingerprint = key.fingerprint ?? ""
                    identity = Identity(name: trimmed, kind: .sshKey, username: user.isEmpty ? nil : user, keyPath: key.path, publicKey: key.publicKey)
                }
                if await RemoteStore.shared.create(identity, secret: secret.isEmpty ? nil : secret) {
                    Toasts.shared.show("Saved \(trimmed)", detail: fingerprint.isEmpty ? nil : fingerprint)
                    close()
                } else if let generated {
                    try? await SSHKeys.trash(generated)
                }
            } catch {
                if let generated { try? await SSHKeys.trash(generated) }
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: - Keys on hosts

private struct KeyDeploymentSheet: View {
    @Environment(\.palette) private var palette
    let identity: Identity
    let close: () -> Void
    @State private var install = true
    @State private var hostID: String?
    @State private var confirm: ConfirmRequest?
    private var remote: RemoteStore { RemoteStore.shared }

    init(identity: Identity, close: @escaping () -> Void) {
        self.identity = identity
        self.close = close
    }

    var body: some View {
        DevSheet("Key on a host", description: "Runs in a terminal tab.") {
            VStack(alignment: .leading, spacing: 2) {
                Text(identity.name.masked).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                Text(identity.publicKey ?? "").font(.mono(.xxs)).foregroundStyle(palette.ink3.color)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).privacyBlur()
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.fill.color, in: .rect(cornerRadius: Radius.lg, style: .continuous))
            Segmented($install, [(true, "Install"), (false, "Remove")])
            DevField("Host") {
                Picker("Host", selection: $hostID) {
                    Text("Choose…").tag(String?.none)
                    ForEach(remote.snapshot.hosts) { host in Text("\(host.name) · \(host.username)@\(host.hostname)".masked).tag(Optional(host.id)) }
                }
                .labelsHidden()
            }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            Button(install ? "Install key" : "Remove key") {
                if install { run() } else {
                    confirm = ConfirmRequest(title: "Remove “\(identity.name)” from the host?",
                                             message: "Make sure you have another way in.", confirm: "Remove") { run() }
                }
            }
            .buttonStyle(install ? .primary : .destructive)
            .keyboardShortcut(.defaultAction)
            .disabled(hostID == nil)
        }
        .confirmation($confirm)
    }

    private func run() {
        guard let host = remote.host(hostID), let key = identity.publicKey else { return }
        do {
            // Same sign-in as a normal connect: the host's own key, else its group's.
            let endpoint = remote.resolution.endpoint(for: host)
            let args = install ? try SSHCommand.installKey(endpoint, publicKey: key) : try SSHCommand.removeKey(endpoint, publicKey: key)
            SessionStore.shared.openSSH(host, title: "\(install ? "Install" : "Remove") key · \(host.name)", args: args, oneShot: true)
            AppModel.shared.open(.sessions)
            close()
        } catch {
            Toasts.shared.failure("Couldn't \(install ? "install" : "remove") the key", error)
        }
    }
}
