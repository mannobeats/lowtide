import AppKit
import LowtideKit
import SwiftUI
import UniformTypeIdentifiers

/// A pane being dragged onto another to swap them. Its own type, so a
/// file dropped on a terminal is never taken for one.
nonisolated struct TerminalPaneDrag: Codable, Transferable, Sendable {
    let id: String
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .terminalPane)
    }
}

nonisolated extension UTType {
    static let terminalPane = UTType(exportedAs: "dev.lowtide.terminal-pane", conformingTo: .data)
}

/// The active tab's panes, laid out by its split tree, with draggable
/// dividers. Moves glide; dragging a divider is immediate.
struct TerminalSplitArea: View {
    private var store = SessionStore.shared
    var body: some View {
        GeometryReader { geo in
            let workspace = store.workspace
            if let root = workspace.activeID {
                let tree = workspace.layout(of: root)
                let zoom = workspace.zoomedPane(in: root)
                let placed = zoom.map { [(id: $0, rect: PaneLayout.Rect.full)] } ?? tree.rects()
                let framed = placed.count > 1 || zoom != nil || tree.leaves.count > 1
                ZStack(alignment: .topLeading) {
                    ForEach(placed, id: \.id) { item in
                        if let session = store.session(item.id) {
                            let frame = Self.frame(item.rect, in: geo.size)
                            TerminalPaneView(session: session, framed: framed, focused: item.id == workspace.focusedPane,
                                     zoomed: zoom != nil)
                                .frame(width: frame.width, height: frame.height)
                                .offset(x: frame.minX, y: frame.minY)
                                .transition(.identity)
                        }
                    }
                    if zoom == nil {
                        ForEach(tree.dividers(), id: \.path) { divider in
                            DividerHandle(divider: divider, root: root, size: geo.size)
                        }
                    }
                }
                .coordinateSpace(.named("split"))
                .animation(store.dragging ? nil : Motion.base, value: placed.map(\.rect.x) + placed.map(\.rect.y) + placed.map(\.rect.w))
            }
        }
    }

    static func frame(_ rect: PaneLayout.Rect, in size: CGSize) -> CGRect {
        CGRect(x: rect.x * size.width, y: rect.y * size.height, width: rect.w * size.width, height: rect.h * size.height)
    }
}

/// A divider between two panes: drag to resize, double-click to even them.
private struct DividerHandle: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let divider: PaneLayout.Divider
    let root: String
    let size: CGSize

    var body: some View {
        let row = divider.axis == .row
        let r = divider.rect
        let thickness: CGFloat = 8
        let frame = row
            ? CGRect(x: (r.x + r.w * divider.ratio) * size.width - thickness / 2, y: r.y * size.height,
                     width: thickness, height: r.h * size.height)
            : CGRect(x: r.x * size.width, y: (r.y + r.h * divider.ratio) * size.height - thickness / 2,
                     width: r.w * size.width, height: thickness)
        ZStack {
            Rectangle().fill((hovering ? palette.brand : palette.line).color)
                .frame(width: row ? (hovering ? 2 : 1) : nil, height: row ? nil : (hovering ? 2 : 1))
        }
        .animation(Motion.fast, value: hovering)
        .frame(width: frame.width, height: frame.height)
        .contentShape(.rect)
        .offset(x: frame.minX, y: frame.minY)
        .onHover { hovering = $0 }
        .pointerStyle(row ? .columnResize : .rowResize)
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("split"))
                .onChanged { value in
                    SessionStore.shared.dragging = true
                    let ratio = row
                        ? (value.location.x - r.x * size.width) / (r.w * size.width)
                        : (value.location.y - r.y * size.height) / (r.h * size.height)
                    SessionStore.shared.setRatio(root, path: divider.path, ratio: ratio)
                }
                .onEnded { _ in SessionStore.shared.dragging = false }
        )
        .onTapGesture(count: 2) { SessionStore.shared.setRatio(root, path: divider.path, ratio: 0.5) }
        .help("Double-click to even out")
        .accessibilityLabel("Resize panes")
    }
}

/// One session: its header when the tab is split, and the terminal. Among
/// panes the one with the keyboard is simply the bright one.
struct TerminalPaneView: View {
    @Environment(\.palette) private var palette
    @State private var dropTarget = false
    @State private var hovering = false
    let session: TerminalSession
    let framed: Bool
    let focused: Bool
    let zoomed: Bool

    private var store: SessionStore { SessionStore.shared }

    var body: some View {
        let ground = SwiftUI.Color(nsColor: TerminalColors.current.background)
        VStack(spacing: 0) {
            if framed { header }
            ZStack(alignment: .topLeading) {
                TerminalSlot(session: session)
                Overlays(session: session, focused: focused)
                    .padding(TerminalSlot.insets)
                if framed && !focused {
                    ground.opacity(0.42).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) { if session.overhead != nil { OverheadCommand(session: session) } }
            .overlay(alignment: .bottom) { bottom }
        }
        .background(ground)
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous).fill(palette.brandSoft.color)
                    .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous).strokeBorder(palette.ring.color))
                    .padding(Space.xs)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .animation(Motion.fast, value: focused)
        .animation(Motion.fast, value: dropTarget)
        .dropDestination(for: TerminalPaneDrag.self) { items, _ in
            guard let from = items.first?.id, from != session.id, store.workspace.tab(from) != nil else { return false }
            store.swap(from, session.id)
            return true
        } isTargeted: { dropTarget = $0 }
        .onHover { hovering = $0 }
        .onTapGesture { store.focusPane(session.id) }
    }

    /// One pill at a time: the ended session's way back, or the way down.
    private var bottom: some View {
        ZStack {
            if session.exited {
                EndedPill(session: session)
                    .transition(.opacity.combined(with: .offset(y: 8)))
            } else if session.scrolledUp {
                BottomPill(session: session)
                    .transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .padding(.bottom, Space.md)
        .animation(Motion.base, value: session.scrolledUp)
        .animation(Motion.base, value: session.exited)
    }

    private var header: some View {
        HStack(spacing: 6) {
            ProgramIcon(session: session, active: focused)
            Text(CommandName.fit(session.displayTitle.masked, limit: 44)).font(.ui(.xs)).lineLimit(1)
                .privacyBlur()
                .foregroundStyle((focused ? palette.ink : palette.ink3).color)
            Spacer(minLength: Space.sm)
            HStack(spacing: 0) {
                SmallTool("rectangle.split.2x1", help: "Split right (⌘D)") { store.split(session.id, axis: .row) }
                SmallTool("rectangle.split.1x2", help: "Split down (⇧⌘D)") { store.split(session.id, axis: .column) }
                SmallTool(zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                          help: zoomed ? "Restore (⇧⌘↩)" : "Zoom (⇧⌘↩)") {
                    store.focusPane(session.id)
                    store.toggleZoom()
                }
                SmallTool("xmark", help: "Close (⌘W)") { store.closePane(session.id) }
            }
            // With the pointer in the pane, so split panes read as names,
            // not as twelve buttons.
            .opacity(hovering ? 1 : 0)
            .animation(Motion.fast, value: hovering)
        }
        .padding(.leading, Space.md)
        .padding(.trailing, Space.xs)
        .frame(height: 30)
        .contentShape(.rect)
        .draggable(TerminalPaneDrag(id: session.id)) {
            Text(session.displayTitle.masked).font(.ui(.xs)).padding(Space.sm).background(palette.overlay.color, in: .capsule)
        }
        .contextMenu {
            Button("Split Right") { store.split(session.id, axis: .row) }
            Button("Split Down") { store.split(session.id, axis: .column) }
            Button(zoomed ? "Restore Panes" : "Zoom Pane") {
                store.focusPane(session.id)
                store.toggleZoom()
            }
            Divider()
            Button("Close Pane") { store.closePane(session.id) }
        }
    }
}

/// Scrolled up: back to the newest line.
private struct BottomPill: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let session: TerminalSession

    var body: some View {
        Button { session.scrollToBottom() } label: {
            HStack(spacing: 6) {
                if session.newBelow { Circle().fill(palette.brand.color).frame(width: 6, height: 6) }
                Text(session.newBelow ? "New output" : "Latest").font(.ui(.xs))
                Image(systemName: "arrow.down").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle((hovering ? palette.ink : palette.ink2).color)
            .padding(.horizontal, Space.md)
            .frame(height: 28)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .overlaySurface(radius: 14)
        .onHover { hovering = $0 }
        .help("Scroll to the end")
    }
}

/// The shell or connection ended.
private struct EndedPill: View {
    @Environment(\.palette) private var palette
    let session: TerminalSession

    var body: some View {
        let bad = session.exitCode.map { $0 != 0 } ?? true
        HStack(spacing: Space.sm) {
            Circle().fill((bad ? palette.bad : palette.ink4).color).frame(width: 7, height: 7)
            Text(session.isLocal ? "Ended" : bad ? "Disconnected" : "Closed").font(.ui(.sm)).foregroundStyle(palette.ink.color)
            if let code = session.exitCode, code != 0 {
                Text("exit \(code)").font(.mono(.xxs)).foregroundStyle(palette.ink3.color)
            }
            Spacer().frame(width: Space.xs)
            if session.canRestart {
                Button(session.isLocal ? "Restart" : "Reconnect") { session.restart() }.buttonStyle(.secondary)
            }
            Button { SessionStore.shared.closePane(session.id) } label: {
                HStack(spacing: 6) { Text("Close"); KeyCap(keys: "↩") }
            }
            .buttonStyle(.quiet)
        }
        .padding(.leading, Space.md)
        .padding(.trailing, 6)
        .frame(height: 42)
        .overlaySurface(radius: 21)
    }
}

/// Up in a long output: which command it belongs to. A click goes to it.
private struct OverheadCommand: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let session: TerminalSession

    var body: some View {
        if let block = session.overhead {
            Button { session.scroll(to: block) } label: {
                HStack(spacing: Space.sm) {
                    Circle().fill((block.failed ? palette.bad : block.running ? palette.brand : palette.ink4).color)
                        .frame(width: 6, height: 6)
                        .frame(width: TerminalDecor.gutter)
                    Text((block.command ?? "Command").masked).font(.mono(.xs)).lineLimit(1).truncationMode(.tail)
                        .privacyBlur()
                        .foregroundStyle((hovering ? palette.ink : palette.ink2).color)
                    Spacer(minLength: Space.md)
                    if !block.running {
                        Text(TerminalTime.short(block.duration())).font(.ui(.xxs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                    }
                    Image(systemName: "arrow.up").font(.system(size: 10, weight: .medium)).foregroundStyle(palette.ink3.color)
                }
                .padding(.trailing, Space.lg)
                .frame(height: 28)
                .background(SwiftUI.Color(nsColor: TerminalColors.current.background))
                .hairline(.bottom)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Go to the command (⌘↑)")
        }
    }
}

private struct SmallTool: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let symbol: String
    let help: String
    let action: () -> Void

    init(_ symbol: String, help: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .medium))
                .foregroundStyle((hovering ? palette.ink : palette.ink4).color)
                .frame(width: 20, height: 20)
                .background(hovering ? palette.hover.color : .clear, in: .rect(cornerRadius: Radius.sm))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - The terminal's NSView

/// Hosts a session's long-lived NSView with its margins and marks. The view
/// moves between slots (and out of the window when its tab is hidden) but is
/// never recreated, so a shell never restarts because the page or the layout
/// changed.
struct TerminalSlot: NSViewRepresentable {
    let session: TerminalSession

    /// Room around the text; the margin on the left holds the marks.
    static let insets = EdgeInsets(top: 8, leading: TerminalDecor.gutter, bottom: 6, trailing: 4)

    func makeNSView(context: Context) -> SlotView {
        let slot = SlotView()
        slot.adopt(session)
        return slot
    }

    func updateNSView(_ slot: SlotView, context: Context) { slot.adopt(session) }

    static func dismantleNSView(_ slot: SlotView, coordinator: ()) {
        guard let session = slot.session else { return }
        for view in [session.view, session.decor] where view.superview === slot { view.removeFromSuperview() }
    }

    final class SlotView: NSView {
        weak var session: TerminalSession?
        override var isFlipped: Bool { true }

        private var room: CGRect {
            let i = TerminalSlot.insets
            return CGRect(x: i.leading, y: i.top, width: max(0, bounds.width - i.leading - i.trailing),
                          height: max(0, bounds.height - i.top - i.bottom))
        }

        func adopt(_ session: TerminalSession) {
            if let old = self.session, old !== session {
                for view in [old.view, old.decor] where view.superview === self { view.removeFromSuperview() }
            }
            self.session = session
            let view = session.view
            if view.superview !== self {
                view.removeFromSuperview()
                session.decor.removeFromSuperview()
                view.autoresizingMask = []
                place()
                addSubview(view)
                addSubview(session.decor)
                focusIfInFront()
            }
            startIfReady()
        }

        private func place() {
            guard let session, bounds.width > 0 else { return }
            if session.view.frame != room { session.view.frame = room }
            if session.decor.frame != bounds { session.decor.frame = bounds }
            session.decor.refresh()
        }

        override func layout() {
            super.layout()
            place()
            startIfReady()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            startIfReady()
            focusIfInFront()
            session?.decor.refresh()
        }

        /// A new tab or pane takes the keyboard (and its cursor blinks) as
        /// soon as its view is in the window: asking earlier finds no window.
        private func focusIfInFront() {
            guard let session, let store = session.store, window != nil, store.page == .sessions,
                  store.workspace.focusedPane == session.id, window?.attachedSheet == nil,
                  !AppModel.shared.paletteOpen else { return }
            session.focus()
        }

        private func startIfReady() {
            guard let session, window != nil, bounds.width > 40, bounds.height > 30 else { return }
            place()
            session.start()
        }
    }
}

// MARK: - Over the terminal

/// Ghost text, suggestions, the find bar and the saved-credential picker.
private struct Overlays: View {
    @Environment(\.palette) private var palette
    let session: TerminalSession
    let focused: Bool

    private var store: SessionStore { SessionStore.shared }

    var body: some View {
        GeometryReader { geo in
            let caret = caretRect(in: geo.size)
            ZStack(alignment: .topLeading) {
                if let ghost = session.ghost, focused {
                    Text(ghost.text)
                        .font(Font(TerminalSettings.shared.font))
                        .foregroundStyle(palette.ink4.color)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(maxWidth: max(0, geo.size.width - caret.minX), maxHeight: caret.height, alignment: .leading)
                        .frame(height: caret.height)
                        .clipped()
                        .offset(x: caret.minX, y: caret.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if focused, !session.suggestions.isEmpty {
                    let height = CGFloat(session.suggestions.count) * 28 + 8
                    let below = caret.maxY + 4
                    let top = below + height <= geo.size.height - 8 ? below : max(8, caret.minY - height - 4)
                    SuggestionList(session: session)
                        .frame(maxWidth: min(520, geo.size.width - 16), alignment: .leading)
                        .fixedSize(horizontal: true, vertical: true)
                        .offset(x: min(max(8, caret.minX), max(8, geo.size.width - 520)), y: top)
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .topLeading)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .overlay(alignment: .topTrailing) {
                if focused, store.findOpen {
                    FindBar().padding(Space.sm)
                        .transition(.opacity.combined(with: .offset(y: -8)))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if session.suggestions.isEmpty { CredentialPicker(session: session).padding(Space.lg) }
            }
            .animation(Motion.fast, value: session.suggestions.isEmpty)
            .animation(Motion.fast, value: store.findOpen)
        }
    }

    /// The caret in the slot's top-left coordinates.
    private func caretRect(in size: CGSize) -> CGRect {
        let view = session.view
        let frame = view.caretFrame
        guard frame != .zero else { return CGRect(x: 8, y: 8, width: 8, height: 16) }
        let y = view.isFlipped ? frame.minY : view.bounds.height - frame.maxY
        return CGRect(x: frame.minX, y: y, width: frame.width, height: frame.height)
    }
}

private struct SuggestionList: View {
    @Environment(\.palette) private var palette
    let session: TerminalSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(session.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                SuggestionRow(suggestion: suggestion, selected: index == session.selectedSuggestion) {
                    session.accept(suggestion)
                }
            }
        }
        .padding(Space.xs)
        .frame(minWidth: 280, alignment: .leading)
        .overlaySurface(radius: Radius.md)
        .accessibilityLabel("Command suggestions")
    }
}

private struct SuggestionRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let suggestion: TerminalSuggestion
    let selected: Bool
    let accept: () -> Void

    var symbol: String {
        switch suggestion.kind {
        case .argument: "tag"
        case .command: "terminal"
        case .executable: "chevron.left.forwardslash.chevron.right"
        case .history: "clock.arrow.circlepath"
        case .option: "flag"
        case .path: "folder"
        case .project: "folder.badge.gearshape"
        case .snippet: "doc.text"
        case .subcommand: "chevron.right"
        }
    }

    var body: some View {
        HStack(spacing: Space.sm) {
            Image(systemName: symbol).font(.system(size: 11))
                .foregroundStyle((selected ? palette.ink2 : palette.ink4).color)
                .frame(width: 14)
                .accessibilityLabel(suggestion.kind.rawValue)
            highlighted.font(.mono(.xs)).lineLimit(1).truncationMode(.tail).privacyBlur()
            if suggestion.risky {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(palette.warn.color)
                    .accessibilityLabel("Changes or deletes data")
            }
            Spacer(minLength: Space.md)
            Text(suggestion.description.masked).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            KeyCap(keys: "Tab").opacity(selected ? 1 : 0)
        }
        .padding(.horizontal, Space.sm)
        .frame(height: 28)
        .background((selected ? palette.selected : hovering ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color,
                    in: .rect(cornerRadius: Radius.sm))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture(perform: accept)
        .help(suggestion.risky ? "Changes or deletes data" : suggestion.insertText.masked)
    }

    /// The matched part in the brand colour.
    private var highlighted: Text {
        let label = suggestion.label
        let query = suggestion.highlight.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty, let range = label.lowercased().range(of: query),
              let start = label.index(label.startIndex, offsetBy: label.lowercased().distance(from: label.lowercased().startIndex, to: range.lowerBound), limitedBy: label.endIndex),
              let end = label.index(start, offsetBy: query.count, limitedBy: label.endIndex) else {
            return Text(label).foregroundStyle(palette.ink.color)
        }
        let match = Text(label[start..<end]).foregroundStyle(palette.brand.color)
        return Text("\(Text(label[..<start]))\(match)\(Text(label[end...]))").foregroundStyle(palette.ink.color)
    }
}

/// ⌘F: search the scrollback of the focused pane.
private struct FindBar: View {
    @Environment(\.palette) private var palette
    @Bindable private var store = SessionStore.shared
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(palette.ink3.color)
            TextField("Find", text: $store.findText)
                .textFieldStyle(.plain)
                .font(.ui(.sm))
                .frame(width: 170)
                .focused($focused)
                .onSubmit { store.find(next: !NSEvent.modifierFlags.contains(.shift)) }
                .onChange(of: store.findText) { _, _ in store.find(fresh: true) }
            Text(store.findSummary.map { $0.total == 0 ? "None" : "\($0.index) of \($0.total)\($0.total >= 1000 ? "+" : "")" } ?? "")
                .font(.ui(.xxs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                .frame(minWidth: 52, alignment: .trailing)
            IconButton("textformat", help: "Match case", active: store.findCaseSensitive) {
                store.findCaseSensitive.toggle()
                store.find(fresh: true)
            }
            IconButton("chevron.up", help: "Previous (⇧⌘G)") { store.find(next: false) }
            IconButton("chevron.down", help: "Next (⌘G)") { store.find(next: true) }
            IconButton("xmark", help: "Done (Esc)") { store.closeFind() }
        }
        .padding(.leading, Space.md)
        .padding(.trailing, Space.xs)
        .frame(height: 38)
        .overlaySurface(radius: 19)
        .onAppear { focused = true }
        .onChange(of: store.findFocus) { _, _ in focused = true }
        .onExitCommand { store.closeFind() }
    }
}

/// Offers saved credentials only while the shell asks for a secret; ⇧⌘P
/// opens the list at any time.
private struct CredentialPicker: View {
    @Environment(\.palette) private var palette
    let session: TerminalSession

    struct Option: Identifiable {
        let id: String
        let label: String
        let meta: String
        let preferred: Bool
    }

    var options: [Option] {
        let preferred = session.preferredCredential(for: session.secretPrompt)
        return RemoteStore.shared.snapshot.identities.compactMap { identity -> Option? in
            switch identity.kind {
            case .password:
                let account = Identity.passwordAccount(identity.id)
                return Option(id: account, label: identity.name,
                              meta: identity.username.map { AppModel.shared.privacy ? "Password" : "Password · \($0)" } ?? "Password", preferred: account == preferred)
            case .sshKey where identity.hasPassphrase:
                let account = Identity.passphraseAccount(identity.id)
                return Option(id: account, label: identity.name, meta: "SSH key passphrase", preferred: account == preferred)
            default:
                return nil
            }
        }
        .sorted { $0.preferred && !$1.preferred }
    }

    var body: some View {
        let options = options
        if !options.isEmpty {
            if session.credentialPickerOpen {
                list(options)
            } else if session.secretPrompt != nil {
                Button { session.credentialPickerOpen = true } label: {
                    HStack(spacing: Space.sm) {
                        NavIcon("credentials", size: 14).foregroundStyle(palette.brand.color)
                        Text("Fill password").font(.ui(.sm))
                        KeyCap(keys: "⇧⌘P")
                    }
                    .padding(.horizontal, Space.md)
                    .frame(height: 34)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .overlaySurface(radius: 17)
                .help("Saved credentials (⇧⌘P)")
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
            }
        }
    }

    private func list(_ options: [Option]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Saved credentials").font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                Spacer()
                IconButton("xmark", help: "Close (Esc)") { session.credentialPickerOpen = false }
            }
            .padding(.leading, Space.md)
            .padding(.trailing, Space.xs)
            .frame(height: 40)
            Hairline()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(options) { option in
                        CredentialRow(option: option) {
                            if !session.sendSecret(option.id) {
                                Toasts.shared.show("The terminal isn't asking for a password", tone: .warn)
                            }
                        }
                    }
                }
                .padding(Space.xs)
            }
            .frame(maxHeight: 256)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 320)
        .overlaySurface(radius: Radius.lg)
        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
    }
}

private struct CredentialRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let option: CredentialPicker.Option
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.sm) {
                NavIcon("credentials", size: 16).foregroundStyle((option.preferred ? palette.brand : palette.ink3).color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label.masked).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1).privacyBlur()
                    Text(option.preferred ? "Suggested · \(option.meta)" : option.meta)
                        .font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, 6)
            .background(hovering ? palette.hover.color : .clear, in: .rect(cornerRadius: Radius.sm))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
