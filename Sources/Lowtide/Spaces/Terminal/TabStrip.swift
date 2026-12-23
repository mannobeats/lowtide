import LowtideKit
import SwiftUI

/// The tabs, the new-tab button right after them (as in Safari and
/// Terminal), then what acts on the pane in front. Tabs are as wide as their
/// names and drag to reorder; the empty stretch moves the window and a
/// double-click there opens a tab.
struct TabStrip: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store = SessionStore.shared
    private var model = AppModel.shared
    @Namespace private var highlight
    @State private var settingsOpen = false
    @State private var stripWidth: CGFloat = 0
    /// Each tab's place in the strip, for reordering by drag.
    @State private var frames: [String: CGRect] = [:]
    @State private var dragged: (id: String, grab: CGFloat)?
    @State private var dragX: CGFloat = 0

    var body: some View {
        let roots = store.workspace.roots
        HStack(spacing: Space.xs) {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: Space.xxs) {
                        ForEach(roots) { tab in
                            if let session = store.session(tab.id) {
                                TabItem(tab: tab, session: session, active: tab.id == store.workspace.activeID,
                                        panes: store.workspace.panes(of: tab.id), lifted: dragged?.id == tab.id, highlight: highlight)
                                    .offset(x: offset(of: tab.id))
                                    .zIndex(dragged?.id == tab.id ? 1 : 0)
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("tabs")) } action: { frames[tab.id] = $0 }
                                    .gesture(reorder(tab))
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                                    .id(tab.id)
                            }
                        }
                        IconButton("plus", help: "New terminal (⌘T)") { store.openLocal() }
                        TitlebarArea(doubleClick: .run { SessionStore.shared.openLocal() })
                            .frame(minWidth: Space.xl, maxWidth: .infinity)
                    }
                    .frame(minWidth: stripWidth, minHeight: 44, alignment: .leading)
                    .coordinateSpace(.named("tabs"))
                    .animation(reduceMotion ? nil : Motion.base, value: roots.map(\.id))
                    .animation(reduceMotion ? nil : Motion.base, value: store.workspace.activeID)
                }
                .scrollIndicators(.never)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stripWidth = $0 }
                .onChange(of: store.workspace.activeID) { _, id in
                    if let id { withAnimation(reduceMotion ? nil : Motion.base) { reader.scrollTo(id) } }
                }
            }
            IconButton("rectangle.split.2x1", help: "Split right (⌘D), down (⇧⌘D)") { store.split(axis: .row) }
            IconMenu("ellipsis", help: "More") { menu }
                .popover(isPresented: $settingsOpen, arrowEdge: .bottom) { TerminalSettingsPopover() }
        }
        .padding(.horizontal, Space.sm)
        .frame(height: 44)
    }

    @ViewBuilder private var menu: some View {
        let panes = store.workspace.activeID.map { store.workspace.panes(of: $0).count } ?? 0
        Button("Quick Connect…") { QuickConnect.present() }.keyboardShortcut("k", modifiers: [.command, .shift])
        Divider()
        Button("Split Right") { store.split(axis: .row) }.keyboardShortcut("d")
        Button("Split Down") { store.split(axis: .column) }.keyboardShortcut("d", modifiers: [.command, .shift])
        Button(store.workspace.activeID.flatMap { store.workspace.zoomedPane(in: $0) } == nil ? "Zoom Pane" : "Restore Panes") {
            store.toggleZoom()
        }
        .keyboardShortcut(.return, modifiers: [.command, .shift])
        .disabled(panes < 2)
        Button("Even Out Panes") { store.equalize() }.disabled(panes < 2)
        Divider()
        Button("Find…") { store.openFind() }.keyboardShortcut("f")
        Button("Previous Command") { store.focusedSession?.jump(-1) }.keyboardShortcut(.upArrow)
        Button("Next Command") { store.focusedSession?.jump(1) }.keyboardShortcut(.downArrow)
        Button("Copy Last Output") {
            if let session = store.focusedSession, let block = session.lastWithOutput { session.copyOutput(of: block) }
        }
        .keyboardShortcut("c", modifiers: [.command, .shift])
        Divider()
        Button(model.sidebarHidden ? "Show Sidebar" : "Hide Sidebar") { model.toggleSidebar() }
            .keyboardShortcut("s", modifiers: [.command, .control])
        Button((NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false) ? "Exit Full Screen" : "Enter Full Screen") {
            NSApp.keyWindow?.toggleFullScreen(nil)
        }
        .keyboardShortcut(.return)
        Divider()
        Button("Terminal Settings…") { settingsOpen = true }
    }

    private func offset(of id: String) -> CGFloat {
        guard let dragged, dragged.id == id, let frame = frames[id] else { return 0 }
        return dragX - dragged.grab - frame.minX
    }

    /// Drag a tab along the strip: it follows the pointer and its
    /// neighbours slide out of the way once the pointer passes their middle.
    private func reorder(_ tab: TerminalTab) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("tabs"))
            .onChanged { value in
                if dragged == nil {
                    guard let frame = frames[tab.id] else { return }
                    dragged = (tab.id, value.startLocation.x - frame.minX)
                    store.select(tab.id)
                }
                dragX = value.location.x
                guard let own = frames[tab.id] else { return }
                let x = value.location.x
                let passed = store.workspace.roots.first { other in
                    guard other.id != tab.id, other.pinned == tab.pinned, let frame = frames[other.id] else { return false }
                    return frame.minX > own.minX ? x > frame.midX && x <= frame.maxX + 2
                                                 : x < frame.midX && x >= frame.minX - 2
                }
                if let passed {
                    withAnimation(reduceMotion ? nil : Motion.fast) { store.moveTab(tab.id, to: passed.id) }
                }
            }
            .onEnded { _ in
                withAnimation(reduceMotion ? nil : Motion.spring) { dragged = nil }
                store.focusSoon()
            }
    }
}

/// A tab: what runs in it as an icon, its name, and on the right a dot for
/// news that gives way to the close button under the pointer.
private struct TabItem: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool
    let tab: TerminalTab
    let session: TerminalSession
    let active: Bool
    let panes: [String]
    var lifted = false
    let highlight: Namespace.ID

    private var store: SessionStore { SessionStore.shared }

    /// The pane that speaks for the tab: the one with the keyboard.
    private var lead: TerminalSession {
        store.workspace.focus[tab.id].flatMap { store.session($0) } ?? session
    }

    private var news: TerminalSession.News? {
        active ? nil : panes.compactMap { store.session($0)?.news }.max()
    }

    var body: some View {
        let title = tab.title == SessionStore.localTitle ? lead.displayTitle : tab.title
        HStack(spacing: 7) {
            ProgramIcon(session: lead, active: active, pinned: tab.pinned)
            if editing {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.ui(.sm))
                    .focused($fieldFocused)
                    .onSubmit(commit)
                    .onExitCommand { editing = false; store.focusSoon() }
                    .onChange(of: fieldFocused) { _, focused in if !focused { commit() } }
                    .frame(width: 120)
            } else {
                Text(CommandName.fit(title.masked)).font(.ui(.sm)).lineLimit(1)
                    .privacyBlur()
                    .contentTransition(.opacity)
            }
            if panes.count > 1, !editing {
                Text("\(panes.count)").font(.ui(.xxs, .medium)).monospacedDigit().foregroundStyle(palette.ink3.color)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 17, minHeight: 16)
                    .background(palette.fill.color, in: .capsule)
                    .help("\(panes.count) panes")
            }
            ZStack {
                if let news, !hovering { NewsDot(news: news).transition(.scale.combined(with: .opacity)) }
                CloseButton { store.close(tab.id) }
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
            }
            .frame(width: 18, height: 18)
        }
        .fixedSize()
        .foregroundStyle((active ? palette.ink : tab.closed ? palette.ink4 : hovering ? palette.ink2 : palette.ink3).color)
        .padding(.leading, Space.md)
        .padding(.trailing, 6)
        .frame(height: 30)
        .background {
            let shape = Capsule(style: .continuous)
            if active {
                shape.fill(palette.selected.color)
                    .overlay(shape.strokeBorder(palette.edge))
                    .matchedGeometryEffect(id: "tab", in: highlight, isSource: true)
            } else if hovering {
                shape.fill(palette.hover.color)
            }
        }
        .shadow(color: .black.opacity(lifted ? 0.25 : 0), radius: 8, y: 3)
        .contentShape(.capsule)
        // Both taps are simultaneous so a single click selects at once
        // instead of waiting to see whether a second one follows.
        .simultaneousGesture(TapGesture().onEnded { store.select(tab.id) })
        .simultaneousGesture(TapGesture(count: 2).onEnded { startRename() })
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
        .animation(Motion.base, value: news)
        .animation(Motion.base, value: title)
        .help(help(title))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.select(tab.id) }
        .accessibilityAction(named: "Close") { store.close(tab.id) }
        .contextMenu {
            Button("Rename…") { startRename() }
            Button("Duplicate") { store.duplicate(tab.id) }.disabled(tab.oneShot)
            Button(tab.pinned ? "Unpin" : "Pin") { store.togglePin(tab.id) }.disabled(tab.oneShot)
            if session.canRestart { Button(tab.kind == .ssh ? "Reconnect" : "Restart") { session.restart() } }
            if lead.isLocal {
                Divider()
                Button("Copy Folder Path") { Files.copy(lead.currentDirectory()) }
                Button("Open Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: lead.currentDirectory())) }
            }
            Divider()
            Button("Close Others") { store.closeOthers(tab.id) }
            Button("Close", role: .destructive) { store.close(tab.id) }
        }
    }

    private func help(_ title: String) -> String {
        guard !AppModel.shared.privacy else { return "" }
        if tab.closed { return "\(title) · ended" }
        return lead.isLocal ? "\(title)\n\(Paths.tilde(lead.cwd))" : title
    }

    private func startRename() {
        draft = tab.title == SessionStore.localTitle ? lead.displayTitle : tab.title
        editing = true
        fieldFocused = true
    }

    private func commit() {
        guard editing else { return }
        editing = false
        if draft != lead.displayTitle { store.rename(tab.id, to: draft) }
        store.focusSoon()
    }
}

/// What a tab wants to tell: something was printed, a command ended well or
/// badly, a program rang.
private struct NewsDot: View {
    @Environment(\.palette) private var palette
    let news: TerminalSession.News

    var body: some View {
        Circle()
            .fill((news == .failed ? palette.bad : news == .bell ? palette.warn : news == .done ? palette.ok : palette.ink4).color)
            .frame(width: news == .output ? 5 : 7, height: news == .output ? 5 : 7)
            .accessibilityLabel(news == .failed ? "Failed" : news == .bell ? "Wants attention" : news == .done ? "Done" : "New output")
    }
}

/// What runs in a session: a pin, the host's or the prompt's glyph, or the
/// kind of program.
struct ProgramIcon: View {
    @Environment(\.palette) private var palette
    let session: TerminalSession
    var active = true
    var pinned = false

    var body: some View {
        let tab = session.tab
        Group {
            if pinned {
                Image(systemName: "pin.fill").font(.system(size: 9)).rotationEffect(.degrees(45))
            } else if let symbol = session.running?.program.flatMap(Self.symbol) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
            } else {
                NavIcon(tab.kind == .ssh ? "hosts" : "sessions", filled: active, size: 14)
            }
        }
        .foregroundStyle(tint)
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }

    private var tint: SwiftUI.Color {
        if session.exited { return palette.ink4.color }
        if session.tab.kind == .ssh, let host = RemoteStore.shared.host(session.tab.hostID), let color = HostColor.color(host.color, palette) {
            return color.color
        }
        return (session.running != nil ? palette.brand : active ? palette.ink2 : palette.ink4).color
    }

    static func symbol(_ program: String) -> String? {
        switch program {
        case "vi", "vim", "nvim", "nano", "emacs", "hx", "micro", "helix": "pencil.line"
        case "node", "npm", "npx", "pnpm", "yarn", "bun", "bunx", "deno", "vite", "next": "hexagon"
        case "python", "python3", "pip", "uv", "ipython", "jupyter", "ruby", "irb", "rails", "php", "perl", "lua": "curlybraces"
        case "swift", "cargo", "rustc", "go", "make", "cmake", "ninja", "xcodebuild", "gradle", "mvn", "tsc", "zig": "hammer"
        case "git", "gh", "lazygit", "tig", "jj": "arrow.triangle.branch"
        case "docker", "podman", "kubectl", "k9s", "helm", "orb", "colima", "lazydocker": "shippingbox"
        case "top", "htop", "btop", "btm", "vm_stat", "iostat", "powermetrics": "chart.bar.fill"
        case "brew", "mas", "port", "apt", "apt-get": "arrow.down.circle"
        case "psql", "mysql", "sqlite3", "redis-cli", "mongosh": "cylinder.split.1x2"
        case "less", "more", "man", "tail", "bat", "cat": "text.alignleft"
        case "ssh", "mosh", "scp", "rsync", "sftp": "network"
        case "curl", "wget", "http", "aria2c": "arrow.down.to.line"
        case "claude", "codex", "aider", "gemini", "opencode", "ollama": "sparkle"
        case "test", "jest", "vitest", "pytest": "checkmark.seal"
        default: nil
        }
    }
}

private struct CloseButton: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                .foregroundStyle((hovering ? palette.ink : palette.ink3).color)
                .frame(width: 18, height: 18)
                .background(hovering ? palette.hover.color : .clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Close (⌘W)")
        .accessibilityLabel("Close tab")
    }
}

/// How terminals look and behave, changed live.
private struct TerminalSettingsPopover: View {
    @Bindable private var settings = TerminalSettings.shared
    @State private var fonts: [(name: String, family: String)] = []

    var body: some View {
        Form {
            Section {
                Picker("Font", selection: $settings.fontName) {
                    Text("SF Mono").tag(String?.none)
                    ForEach(fonts, id: \.name) { Text($0.family).tag(String?.some($0.name)) }
                }
                LabeledContent("Size") {
                    HStack(spacing: Space.sm) {
                        Text("\(Int(settings.fontSize)) pt").monospacedDigit()
                        Stepper("Size", value: $settings.fontSize, in: TerminalSettings.fontRange, step: 1).labelsHidden()
                    }
                }
                Picker("Line height", selection: $settings.lineSpacing) {
                    Text("Tight").tag(1.0)
                    Text("Normal").tag(1.2)
                    Text("Airy").tag(1.4)
                }
                Picker("Cursor", selection: $settings.cursor) {
                    Text("Bar").tag(TerminalSettings.Cursor.bar)
                    Text("Block").tag(TerminalSettings.Cursor.block)
                    Text("Underline").tag(TerminalSettings.Cursor.underline)
                }
                Toggle("Blink", isOn: $settings.cursorBlink)
            }
            Section {
                Toggle("Suggest commands", isOn: $settings.autocomplete)
                Toggle("Mark commands", isOn: $settings.marks)
                    .help("Times each zsh command and shows how it ended. New terminals only.")
                Toggle("Notify when long commands end", isOn: $settings.notifies)
                Toggle("Copy on select", isOn: $settings.copyOnSelect)
                Toggle("Option is Meta", isOn: $settings.optionAsMeta)
                Picker("Scrollback", selection: $settings.scrollback) {
                    ForEach(TerminalSettings.scrollbacks, id: \.self) { Text("\($0.formatted()) lines").tag($0) }
                    if !TerminalSettings.scrollbacks.contains(settings.scrollback) {
                        Text("\(settings.scrollback.formatted()) lines").tag(settings.scrollback)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .task { fonts = TerminalSettings.fonts().filter { $0.family != "SF Mono" } }
    }
}
