import AppKit
import LowtideKit
import SwiftUI

/// Extensions › Command bar: the bar as it opens, arranged in place, then
/// its shortcut and look, its extensions, and what it learned.
struct CommandBarPage: View {
    private var settings = BarSettings.shared

    var body: some View {
        ExtensionHeader(.commandbar, title: settings.prefs.hotkeyEnabled ? "\(settings.prefs.hotkey.label) opens it anywhere" : nil,
                        action: ("Open the Bar", { CommandBarPanel.shared.show() })) {
            CommandBarSettings()
        }
    }
}

private struct CommandBarSettings: View {
    @Environment(\.palette) private var palette
    @Bindable private var settings = BarSettings.shared
    @State private var sheet: BarExtension?
    @State private var reviewing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            BarStage()
            PrefsGroup("Opens with") {
                ShortcutRows(switchable: true)
                PrefsRow("Glass") {
                    Slider(value: Binding(get: { Double(settings.prefs.glass) }, set: { settings.prefs.glass = Int($0) }), in: 0...100)
                        .controlSize(.small)
                        .frame(width: 180)
                        .accessibilityLabel("Glass")
                        .accessibilityValue("\(settings.prefs.glass)%")
                        .help("From frosted to clear")
                }
                PrefsRow("Compact", hint: "Only the field until you type") {
                    PrefsSwitch("Compact", isOn: $settings.prefs.compact)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                GroupHeading("Finds")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.sm), count: 4), spacing: Space.sm) {
                    ForEach(BarExtension.catalog) { ext in
                        ExtensionTile(ext: ext, on: settings.prefs.isOn(ext.id)) { settings.prefs.toggle(ext.id) } open: { sheet = ext }
                    }
                }
            }
            PrefsGroup("Learned") {
                PrefsRow("Your names and hidden rows") {
                    let count = settings.prefs.aliases.count + settings.prefs.hidden.count
                    if count == 0 {
                        Text("None").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                    } else {
                        Button("Review \(count)…") { reviewing = true }.buttonStyle(.lowtide(.secondary, size: .small))
                    }
                }
                PrefsRow("What you use most", hint: "It puts what you pick first") {
                    Button("Forget") {
                        settings.prefs.forget()
                        settings.habits.forget()
                        Toasts.shared.show("The bar forgot what you use most")
                    }
                    .buttonStyle(.lowtide(.secondary, size: .small))
                    .disabled(settings.prefs.usage.isEmpty)
                }
            }
        }
        .sheet(item: $sheet) { BarExtensionSheet(ext: $0) }
        .sheet(isPresented: $reviewing) { RememberedSheet() }
        .onAppear { BarData.shared.refresh() }
    }
}

/// The bar as it opens: Quick access, in the order ⌘1–9 run it, dragged into
/// place right here. The field opens the real one.
private struct BarStage: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var settings = BarSettings.shared
    private var data = BarData.shared
    @State private var dragging: String?
    @State private var offset: CGFloat = 0
    @State private var moved = 0
    @State private var hovering: String?

    static let rowHeight: CGFloat = 40
    static let tries = ["18% of 240", "100 km to mi", "time in tokyo", "volume 40", ":fire"]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CommandBarPanel.radius, style: .continuous)
        VStack(spacing: Space.md) {
            VStack(spacing: 0) {
                field
                Hairline()
                rows.padding(Space.sm)
            }
            .background(palette.overlay.color, in: shape)
            .overlay { shape.strokeBorder(palette.edge) }
            .frame(maxWidth: 560)
            FlowLayout(spacing: 6) {
                ForEach(Self.tries, id: \.self) { example in
                    Button { open(typing: example) } label: { Text(example).monospacedDigit() }
                        .buttonStyle(.lowtide(.secondary, size: .small))
                }
            }
            .fixedSize()
        }
        .padding(.vertical, Space.xl)
        .padding(.horizontal, Space.lg)
        .frame(maxWidth: .infinity)
        .background { StageLight(hue: hue) }
        .clipShape(.rect(cornerRadius: Radius.lg, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(palette.edge) }
    }

    private var field: some View {
        Button { open(typing: nil) } label: {
            HStack(spacing: Space.sm) {
                Text(CommandBarPanel.shared.model.placeholder).font(.ui(.base)).foregroundStyle(palette.ink3.color).lineLimit(1)
                Spacer(minLength: Space.sm)
                if settings.prefs.hotkeyEnabled { KeyCap(keys: settings.prefs.hotkey.label) }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Open the command bar")
        .accessibilityLabel("Open the command bar")
    }

    private var rows: some View {
        let _ = data.version
        let model = CommandBarPanel.shared.model
        let pins = settings.prefs.pins
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Quick access").font(.ui(.xxs, .medium)).foregroundStyle(palette.ink3.color)
                Spacer()
                IconMenu("plus", help: "Add to Quick access") { addMenu(model) }
            }
            .padding(.leading, Space.md)
            .padding(.trailing, Space.xs)
            if pins.isEmpty {
                Text("Add what you open most, or press ⌘P on any row in the bar.").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                    .padding(.horizontal, Space.md).frame(height: Self.rowHeight)
            }
            ForEach(Array(pins.enumerated()), id: \.element) { index, key in
                pinned(key, model.row(for: key), index: index, count: pins.count)
            }
        }
        .animation(Motion.spring(reduceMotion), value: pins)
    }

    private func pinned(_ key: String, _ row: BarRow?, index: Int, count: Int) -> some View {
        let name = BarNames.describe(key)
        let title = row?.title ?? name.name
        let up = { settings.prefs.movePin(key, by: -1) }, down = { settings.prefs.movePin(key, by: 1) }
        let remove = { settings.prefs.togglePin(key) }
        return HStack(spacing: 10) {
            BarIconView(icon: row?.icon ?? .symbol("questionmark")).opacity(row == nil ? 0.5 : 1)
            Text(title.masked).font(.ui(.md)).foregroundStyle((row == nil ? palette.ink3 : palette.ink).color).lineLimit(1)
            Text((row?.group ?? name.from).masked).font(.ui(.sm)).foregroundStyle(palette.ink3.color).lineLimit(1)
            Spacer(minLength: Space.sm)
            if hovering == key, dragging == nil {
                IconButton("xmark", help: "Remove from Quick access", action: remove)
            } else if index < 9 {
                KeyCap(keys: "⌘\(index + 1)").opacity(0.6).padding(.trailing, Space.xs)
            }
        }
        .padding(.leading, Space.md)
        .padding(.trailing, Space.xs)
        .frame(height: Self.rowHeight)
        .background((dragging == key ? palette.selected : hovering == key ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color,
                    in: .rect(cornerRadius: Radius.md, style: .continuous))
        .contentShape(.rect)
        .offset(y: dragging == key ? offset : 0)
        .zIndex(dragging == key ? 1 : 0)
        .onHover { inside in
            if inside { hovering = key } else if hovering == key { hovering = nil }
        }
        .gesture(reorder(key, count: count))
        .contextMenu {
            Button("Move Up", action: up).disabled(index == 0)
            Button("Move Down", action: down).disabled(index == count - 1)
            Divider()
            Button("Remove from Quick Access", action: remove)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityAction(named: "Move up", up)
        .accessibilityAction(named: "Move down", down)
        .accessibilityAction(named: "Remove", remove)
    }

    /// A row follows the pointer; passing half a row swaps places with it.
    private func reorder(_ key: String, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if dragging != key {
                    dragging = key
                    moved = 0
                }
                while value.translation.height - CGFloat(moved) * Self.rowHeight > Self.rowHeight / 2, step(key, 1) {}
                while value.translation.height - CGFloat(moved) * Self.rowHeight < -Self.rowHeight / 2, step(key, -1) {}
                offset = value.translation.height - CGFloat(moved) * Self.rowHeight
            }
            .onEnded { _ in
                withAnimation(Motion.spring(reduceMotion)) {
                    offset = 0
                    dragging = nil
                }
            }
    }

    /// False at either end of the list.
    private func step(_ key: String, _ delta: Int) -> Bool {
        let before = settings.prefs.pins
        settings.prefs.movePin(key, by: delta)
        guard settings.prefs.pins != before else { return false }
        moved += delta
        return true
    }

    @ViewBuilder private func addMenu(_ model: CommandBarModel) -> some View {
        let choices = model.pinChoices
        Section("Open now") { ForEach(choices.apps) { add($0) } }
        Section("Tools") { ForEach(choices.tools) { add($0) } }
        Section("Lowtide") { ForEach(choices.pages) { add($0) } }
        Divider()
        Button("Reset to Suggested") { settings.prefs.pins = BarPrefs.defaultPins }
            .disabled(settings.prefs.pins == BarPrefs.defaultPins)
    }

    private func add(_ row: BarRow) -> some View {
        Button(row.title) { settings.prefs.togglePin(row.stableKey) }
    }

    private func open(typing query: String?) {
        CommandBarPanel.shared.show()
        if let query { CommandBarPanel.shared.model.setQuery(query) }
    }
}

private struct ExtensionTile: View {
    @Environment(\.palette) private var palette
    let ext: BarExtension
    let on: Bool
    let toggle: () -> Void
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Space.sm) {
            Image(systemName: ext.symbol).font(.system(size: 13)).frame(width: 18)
                .foregroundStyle((on ? palette.ink2 : palette.ink4).color)
            Text(ext.name).font(.ui(.xs)).foregroundStyle((on ? palette.ink : palette.ink3).color).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            if !ext.alwaysOn {
                Toggle(ext.name, isOn: Binding(get: { on }, set: { _ in toggle() })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background((hovering ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color, in: .rect(cornerRadius: Radius.md, style: .continuous))
        .card(radius: Radius.md)
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .help(ext.description)
        .contextMenu {
            Button("Settings…", action: open)
            if !ext.alwaysOn { Button(on ? "Turn Off" : "Turn On", action: toggle) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(ext.name), \(on ? "on" : "off")")
        .accessibilityAction(named: "Settings", open)
    }
}

/// One bar extension: on or off, what it does, and its own settings.
private struct BarExtensionSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable private var settings = BarSettings.shared
    let ext: BarExtension

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            HStack(spacing: Space.md) {
                Image(systemName: ext.symbol).font(.system(size: 18)).foregroundStyle(palette.ink2.color)
                    .frame(width: 40, height: 40).background(palette.fill.color, in: .rect(cornerRadius: Radius.md))
                VStack(alignment: .leading, spacing: 2) {
                    Text(ext.name).font(.title(.lg)).foregroundStyle(palette.ink.color)
                    Text(ext.description).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                }
            }
            if !ext.alwaysOn {
                PrefsGroup {
                    PrefsRow("In the bar") {
                        PrefsSwitch("\(ext.name) in the bar",
                                    isOn: Binding(get: { settings.prefs.isOn(ext.id) }, set: { _ in settings.prefs.toggle(ext.id) }))
                    }
                }
            }
            switch ext.id {
            case .files: FilesSettings()
            case .links: LinksSettings()
            case .emoji: EmojiSettings()
            case .colors: ColorSettings()
            default: EmptyView()
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.xl)
        .frame(width: 560)
        .background(palette.overlay.color)
    }
}

/// Strings, each with a remove button, and a field to add one.
private struct ListEditor: View {
    @Environment(\.palette) private var palette
    let items: [String]
    let placeholder: String
    var choose: (() -> Void)?
    let add: (String) -> Void
    let remove: (String) -> Void
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            ForEach(items, id: \.self) { item in
                HStack {
                    Text(item.masked).font(.mono(.xs)).foregroundStyle(palette.ink2.color).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    IconButton("xmark", help: "Remove \(item.masked)") { remove(item) }
                }
                .frame(height: 28)
            }
            HStack(spacing: Space.sm) {
                TextField(placeholder, text: $draft).textFieldStyle(.roundedBorder).onSubmit(submit)
                if let choose { Button("Choose…", action: choose).buttonStyle(.secondary) }
                Button("Add", action: submit).buttonStyle(.secondary).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func submit() {
        let value = draft.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        add(value)
        draft = ""
    }
}

private struct FilesSettings: View {
    @Environment(\.palette) private var palette
    @Bindable private var settings = BarSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Search in").font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                if settings.prefs.fileScopes.isEmpty {
                    Text("Add a folder to find its files").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                }
                ListEditor(items: settings.prefs.fileScopes.map(Paths.tilde), placeholder: "~/Documents", choose: chooseFolder) { folder in
                    if !settings.prefs.fileScopes.contains(folder) { settings.prefs.fileScopes.append(folder) }
                } remove: { shown in
                    settings.prefs.fileScopes.removeAll { Paths.tilde($0) == shown }
                }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Skip").font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                Text("Build folders, node_modules and .git are always skipped").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                ListEditor(items: settings.prefs.fileIgnores, placeholder: "*.log") { pattern in
                    if !settings.prefs.fileIgnores.contains(pattern) { settings.prefs.fileIgnores.append(pattern) }
                } remove: { pattern in settings.prefs.fileIgnores.removeAll { $0 == pattern } }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Search In"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !settings.prefs.fileScopes.contains(url.path) { settings.prefs.fileScopes.append(url.path) }
    }
}

private struct LinksSettings: View {
    @Environment(\.palette) private var palette
    @Bindable private var settings = BarSettings.shared
    @State private var kind = BarLink.Kind.link
    @State private var name = ""
    @State private var destination = ""
    @State private var alone = false

    static let maxLinks = 60

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            ForEach(settings.prefs.links) { link in
                HStack(spacing: Space.md) {
                    Text(link.name.masked).font(.ui(.sm)).foregroundStyle(palette.ink.color).frame(width: 96, alignment: .leading).lineLimit(1)
                    Text(link.destination).font(.mono(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.middle)
                        .privacyBlur()
                    Spacer()
                    IconButton("xmark", help: "Remove \(link.name)") { settings.prefs.links.removeAll { $0.id == link.id } }
                }
                .frame(height: 30)
            }
            Hairline()
            HStack(spacing: Space.sm) {
                Picker("Kind", selection: $kind) {
                    Text("Link").tag(BarLink.Kind.link)
                    Text("Folder or file").tag(BarLink.Kind.place)
                    Text("Script").tag(BarLink.Kind.script)
                }
                .labelsHidden()
                .frame(width: 140)
                TextField("Name, like gh", text: $name).textFieldStyle(.roundedBorder)
            }
            TextField(kind == .script ? "/path/to/executable" : kind == .place ? "~/Documents/Notes" : "github.com/search?q={query}",
                      text: $destination)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                if kind == .script { Toggle("Runs with nothing typed after it", isOn: $alone).toggleStyle(.checkbox).font(.ui(.xs)) }
                Spacer()
                Button("Add Shortcut", action: save).buttonStyle(.secondary)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || destination.trimmingCharacters(in: .whitespaces).isEmpty
                        || settings.prefs.links.count >= Self.maxLinks)
            }
            Text("{query} is what you type after the name; {date} is today.").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
        }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces), d = destination.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !d.isEmpty, settings.prefs.links.count < Self.maxLinks else { return }
        settings.prefs.links.append(BarLink(kind: kind, name: n, destination: d, runsWithoutArgument: kind == .script && alone))
        name = ""
        destination = ""
    }
}

private struct EmojiSettings: View {
    @Bindable private var settings = BarSettings.shared

    var body: some View {
        PrefsGroup {
            PrefsRow("Skin tone") {
                Segmented($settings.prefs.skinTone, SkinTone.allCases.map { ($0, "👋" + ($0.modifier ?? "")) })
            }
        }
    }
}

private struct ColorSettings: View {
    @Environment(\.palette) private var palette
    @Bindable private var settings = BarSettings.shared

    var body: some View {
        PrefsGroup {
            PrefsRow("Recent colors", hint: "\(settings.prefs.colors.count) picked") {
                Button("Clear") { settings.prefs.colors = [] }.buttonStyle(.lowtide(.secondary, size: .small))
                    .disabled(settings.prefs.colors.isEmpty)
            }
        }
    }
}

/// The names you gave rows, and the rows you hid, each to take back.
private struct RememberedSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable private var settings = BarSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            Text("Your names and hidden rows").font(.title(.lg)).foregroundStyle(palette.ink.color)
            group("Names you gave", settings.prefs.aliases.sorted { $0.value < $1.value }.map { key, alias in
                (key, "“\(alias)” → \(name(key))")
            }) { settings.prefs.setAlias($0, "") }
            group("Never shown", settings.prefs.hidden.map { ($0, name($0)) }) { settings.prefs.toggleHidden($0) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.xl)
        .frame(width: 520)
        .background(palette.overlay.color)
    }

    private func name(_ key: String) -> String {
        CommandBarPanel.shared.model.row(for: key)?.title ?? BarNames.describe(key).name
    }

    private func group(_ title: String, _ items: [(String, String)], remove: @escaping (String) -> Void) -> some View {
        Pane(title) {
            if items.isEmpty {
                Text("None").font(.ui(.xs)).foregroundStyle(palette.ink3.color).padding([.horizontal, .bottom], Space.lg)
            } else {
                VStack(spacing: 0) {
                    ForEach(items, id: \.0) { key, label in
                        HStack {
                            Text(label.masked).font(.ui(.sm)).foregroundStyle(palette.ink2.color).lineLimit(1)
                            Spacer()
                            IconButton("xmark", help: "Take back") { remove(key) }
                        }
                        .padding(.horizontal, Space.lg)
                        .frame(height: 32)
                    }
                }
                .padding(.bottom, Space.xs)
            }
        }
    }
}
