import AppKit
import LowtideKit
import SwiftUI
import UniformTypeIdentifiers

/// This Mac's recipe, collected once per launch (again on request), one
/// section at a time; and another Mac's, to compare with.
@Observable
final class RecipeModel {
    static let shared = RecipeModel()
    /// Types a command into a new terminal tab of Lowtide (the Terminal
    /// space wires it); without it the setup script opens in Terminal.app.
    static var runInTerminal: ((String) -> Void)?

    struct Row: Identifiable {
        var id: String
        var label: String
        /// Nil until the section is first read.
        var items: [RecipeItem]?
        var error: String?
        var reading = false
    }

    private(set) var rows: [Row]?
    private(set) var recipe: MacRecipe?
    private(set) var collecting = false
    var other: MacRecipe?

    /// Reads everything again. What was known stays on screen until its
    /// section's new answer lands; nothing fades between two states.
    func collect() {
        guard !collecting else { return }
        collecting = true
        Task {
            for await event in RecipeCollector.collect() {
                switch event {
                case .planned(let sections):
                    let known = Dictionary((rows ?? []).map { ($0.id, $0.items) }, uniquingKeysWith: { a, _ in a })
                    rows = sections.map { Row(id: $0.id, label: $0.label, items: known[$0.id] ?? nil, reading: true) }
                case .done(let section):
                    update(section.id) { $0.items = section.items; $0.error = nil; $0.reading = false }
                case .failed(let id, let error):
                    update(id) { $0.error = error; $0.reading = false }
                case .finished(var recipe):
                    recipe.settings = Self.settings()
                    self.recipe = recipe
                    // Servers and settings, after what was collected.
                    let extra = recipe.allSections.dropFirst(recipe.sections.count).map { Row(id: $0.id, label: $0.label, items: $0.items) }
                    rows = (rows ?? []) + extra
                }
            }
            collecting = false
        }
    }

    private func update(_ id: String, _ change: (inout Row) -> Void) {
        guard let index = rows?.firstIndex(where: { $0.id == id }) else { return }
        change(&rows![index])
    }

    /// Lowtide's own look: the theme, and themes the person imported.
    static func settings() -> RecipeSettings {
        let bundled: Set<String> = ["situation", "paper", "graphite", "arctic", "amber", "crimson", "phosphor"]
        let store = ThemeStore.shared
        return RecipeSettings(themeId: store.choice,
                              customThemes: store.themes.filter { !bundled.contains($0.id) }.map { .init(id: $0.id, name: $0.name) })
    }

    var itemCount: Int { (rows ?? []).reduce(0) { $0 + ($1.items?.count ?? 0) } }

    // MARK: Actions

    func copyScript() {
        guard let recipe else { return }
        ToolClipboard.copy(recipe.script(), what: "Setup script")
    }

    func export() {
        guard let recipe else { return }
        let panel = NSSavePanel()
        panel.title = "Save the Mac recipe"
        panel.nameFieldStringValue = MacRecipe.fileName(recipe.machine.name)
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if !url.lastPathComponent.hasSuffix(MacRecipe.fileExtension) {
            url = url.deletingPathExtension().appendingPathExtension("lowtide-recipe.json")
        }
        do {
            try recipe.encoded().write(to: url, options: .atomic)
            Toasts.shared.show("Recipe saved", detail: Paths.tilde(url.path), action: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        } catch {
            Toasts.shared.failure("Couldn't save the recipe", error)
        }
    }

    func compare() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Mac recipe"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let opened = try MacRecipe.decode(try Data(contentsOf: url))
            // The other Mac's name is as private as this one's.
            PrivacyMask.add([opened.machine.name])
            withAnimation(Motion.base) { other = opened }
        } catch {
            Toasts.shared.failure("Couldn't open \(url.lastPathComponent)", error)
        }
    }

    /// Writes a setup script for what the other Mac has and this one lacks,
    /// and runs it in a terminal, where its output and prompts belong.
    func installMissing(_ ids: Set<String>) {
        guard let other else { return }
        let script = other.script(only: ids)
        let url = Paths.cache.appending(path: "recipe-setup.command")
        do {
            try Data(script.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            if let run = Self.runInTerminal { return run(Admin.quote(url.path)) }
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                throw LowtideError.notFound("Terminal")
            }
            NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            Toasts.shared.failure("Couldn't start the setup", error)
        }
    }
}

/// Developer › Toolchain › Mac recipe: everything this Mac runs, a tile a
/// kind, as a file to keep or a script that sets up another Mac; and how
/// another Mac's recipe differs.
struct RecipePage: View {
    @Environment(\.palette) private var palette
    private var model = RecipeModel.shared
    @State private var confirm: ConfirmRequest?
    @State private var chosen: String?

    var body: some View {
        let ready = model.recipe != nil && !model.collecting
        VStack(spacing: 0) {
            PageHeader("Mac recipe", description: description) {
                EmptyView()
            } action: {
                IconButton("arrow.clockwise", help: "Collect again") { model.collect() }.disabled(model.collecting)
                Button("Compare…") { model.compare() }
                    .buttonStyle(.quiet).disabled(!ready).fixedSize()
                    .help("See how another Mac's recipe differs")
                Button("Copy setup script") { model.copyScript() }
                    .buttonStyle(.secondary).disabled(!ready).fixedSize()
                    .help("A script that installs all of this on another Mac")
                Button("Export…") { model.export() }
                    .buttonStyle(.primary).disabled(!ready).fixedSize()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    if let other = model.other, let recipe = model.recipe {
                        DiffView(here: recipe, other: other) { ids in
                            confirm = ConfirmRequest(
                                title: "Install \(LowtideFormat.count(ids.count, "missing item"))?",
                                message: "A terminal opens and installs what \(other.machine.name.masked) has and this Mac doesn't.",
                                confirm: "Install", destructive: false) { model.installMissing(ids) }
                        }
                    } else if let rows = model.rows {
                        shelf(rows)
                    } else {
                        SkeletonRows(count: 5, rowHeight: 64).card()
                    }
                }
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.page + 4)
                .padding(.top, Space.xs)
                .padding(.bottom, Space.xxl)
            }
        }
        .onAppear { if model.rows == nil, !model.collecting { model.collect() } }
        .confirmation($confirm)
    }

    /// Kinds with something in them, and the chosen one's items below.
    @ViewBuilder
    private func shelf(_ rows: [RecipeModel.Row]) -> some View {
        let filled = rows.filter { $0.items?.isEmpty != true || $0.error != nil }
        let current = filled.first { $0.id == chosen } ?? filled.max { ($0.items?.count ?? 0) < ($1.items?.count ?? 0) }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: Space.md)], spacing: Space.md) {
            ForEach(filled) { row in
                KindTile(row: row, selected: row.id == current?.id) { chosen = row.id }
            }
        }
        if let current, let items = current.items { ItemsPane(row: current, items: items).id(current.id) }
    }

    private var description: String? {
        guard let recipe = model.recipe else { return model.collecting ? "Reading what this Mac runs" : nil }
        return "\(recipe.machine.name) · \(recipe.machine.os) · \(LowtideFormat.count(model.itemCount, "item"))"
    }
}

/// One kind of thing this Mac runs: how many, and the first few.
private struct KindTile: View {
    @Environment(\.palette) private var palette
    let row: RecipeModel.Row
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack {
                    SourceTile(mark: Self.mark(row.id), size: 28)
                    Spacer()
                    if row.reading {
                        ProgressView().controlSize(.mini)
                    } else if row.error != nil {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(palette.warn.color)
                            .accessibilityLabel("Couldn't be read")
                    }
                }
                Spacer(minLength: 0)
                Text(row.items.map { $0.count.formatted() } ?? "–").font(.title(.xl)).monospacedDigit()
                    .foregroundStyle((row.items == nil ? palette.ink4 : palette.ink).color)
                    .contentTransition(.identity)
                Text(row.label).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 112)
            .overlay {
                if selected { RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(palette.brand.color, lineWidth: 1.5) }
            }
        }
        .buttonStyle(.card)
        .disabled(row.items == nil)
        .help(row.error?.masked ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func mark(_ id: String) -> String {
        switch id {
        case "brew", "brew-taps", "casks": "homebrew"
        case "mas": "appstore"
        case "npm", "pnpm", "bun", "go": id
        case "pipx", "uv": "python"
        case "cargo": "rust"
        case "gem": "ruby"
        case "code", "cursor", "settings": "app-window"
        case "ssh-hosts", "runtimes": "terminal"
        default: "package"
        }
    }
}

/// What's in the chosen kind, in columns that fit, with a filter once
/// there's enough to look through.
private struct ItemsPane: View {
    @Environment(\.palette) private var palette
    let row: RecipeModel.Row
    let items: [RecipeItem]
    @State private var query = ""

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(q) }
        Pane(row.label, subtitle: row.error == nil ? items.count.formatted() : "Last known") {
            if items.count > 24 { FilterField(text: $query, prompt: "Filter", width: 180) }
        } content: {
            if shown.isEmpty {
                Text("Nothing matches “\(q)”").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                    .frame(maxWidth: .infinity).frame(height: 80)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: Space.xl)], spacing: 0) {
                ForEach(shown) { item in cell(item) }
            }
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.md)
        }
    }

    private var personal: Bool { row.id == "ssh-hosts" }

    private func cell(_ item: RecipeItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            let name = Text(item.name).font(.ui(.xs)).foregroundStyle(palette.ink.color).lineLimit(1).truncationMode(.middle)
            // Servers are named after people and places; their address is a login.
            if personal { name.privacyBlur() } else { name }
            Spacer(minLength: Space.xs)
            if let version = item.version {
                let text = Text(version).font(.mono(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 130, alignment: .trailing)
                if personal { text.privacyBlur() } else { text }
            }
        }
        .frame(height: 28)
        .hairline(.bottom)
        .help(personal && AppModel.shared.privacy ? "" : [item.name, item.version].compactMap { $0 }.joined(separator: " ").masked)
        .contextMenu { Button("Copy Name") { ToolClipboard.copy(item.name, what: "Name") } }
    }
}

/// How another Mac's recipe differs: what's missing here, different
/// versions, and what only this Mac has.
private struct DiffView: View {
    @Environment(\.palette) private var palette
    let here: MacRecipe
    let other: MacRecipe
    let install: (Set<String>) -> Void

    var body: some View {
        let diffs = here.diff(other)
        let missing = diffs.reduce(0) { $0 + $1.missing.count }
        let installable = Set(diffs.flatMap(\.missing).filter(MacRecipe.installs).map(\.id))
        let onlyHere = diffs.reduce(0) { $0 + $1.onlyHere.count }
        let changed = diffs.reduce(0) { $0 + $1.changed.count }
        VStack(alignment: .leading, spacing: Space.xl) {
            HStack(spacing: Space.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compared with \(other.machine.name)".masked).font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color).lineLimit(1)
                    Text("\(missing) missing here · \(onlyHere) only here · \(LowtideFormat.count(changed, "different version")) · Collected \(LowtideFormat.ago(other.created))")
                        .font(.ui(.xs)).foregroundStyle(palette.ink3.color).monospacedDigit().lineLimit(1)
                }
                Spacer()
                Button("Done") { withAnimation(Motion.base) { RecipeModel.shared.other = nil } }
                    .buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                if !installable.isEmpty {
                    Button("Install \(installable.count) missing") { install(installable) }.buttonStyle(.primary)
                }
            }
            .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
            .card()
            if diffs.isEmpty {
                EmptyState("Both Macs match", symbol: "checkmark.circle", message: "The same things, at the same versions.").frame(height: 260)
            }
            if let unread = here.unread, !unread.isEmpty {
                Text("Left out, because this Mac couldn't read them: \(unread.joined(separator: ", "))")
                    .font(.ui(.xs)).foregroundStyle(palette.warn.color)
            }
            ForEach(diffs) { diff in
                Pane(diff.label, subtitle: [diff.missing.isEmpty ? nil : "\(diff.missing.count) missing",
                                            diff.onlyHere.isEmpty ? nil : "\(diff.onlyHere.count) only here",
                                            diff.changed.isEmpty ? nil : "\(diff.changed.count) different"]
                    .compactMap { $0 }.joined(separator: " · ")) {
                    VStack(spacing: 0) {
                        ForEach(diff.missing) { item in line(diff.id, "Missing here", .warn, item.name, item.version) }
                        ForEach(diff.changed, id: \.item.id) { change in
                            line(diff.id, "Different", .neutral, change.item.name, "\(change.here) here, \(change.item.version ?? "") there")
                        }
                        ForEach(diff.onlyHere) { item in line(diff.id, "Only here", nil, item.name, item.version) }
                    }
                }
            }
        }
    }

    private func line(_ section: String, _ what: String, _ tone: Tone?, _ name: String, _ versions: String?) -> some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: Space.md) {
                Text(what).font(.ui(.xs))
                    .foregroundStyle((tone == .warn ? palette.warn : tone == .neutral ? palette.ink2 : palette.ink4).color)
                    .frame(width: 112, alignment: .leading)
                let personal = section == "ssh-hosts"
                let title = Text(name).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1)
                if personal { title.privacyBlur() } else { title }
                Spacer()
                if let versions {
                    let text = Text(versions).font(.mono(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                    if personal { text.privacyBlur() } else { text }
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 36)
            .textSelection(.enabled)
        }
    }
}
