import LowtideKit
import SwiftUI

/// Extensions › Menu bar manager: the menu bar itself, big enough to work
/// on. Its icons as they look, in the bar or in the shelves they hide in;
/// dragging one there moves it in the real menu bar.
struct MenuBarManagerPage: View {
    @Environment(\.palette) private var palette
    @Bindable private var manager = MenuBarManager.shared
    @State private var tick = 0
    @State private var drag = MenuBarDrag()
    @State private var error: String?

    static let about = "Keep the icons you use. The rest wait behind a chevron, one click away."
    static let facts = MenuBarManager.overflowing
        ? ["Accessibility to arrange icons", "Screen Recording for their pictures"]
        : ["Accessibility to arrange icons", "Hiding needs nothing"]

    var body: some View {
        PageScaffold(maxWidth: 860) {
            hero
        } content: {
            if manager.enabled {
                VStack(alignment: .leading, spacing: Space.xl) {
                    stage
                    settings
                }
                .coordinateSpace(.named(MenuBarDrag.space))
                .overlay(alignment: .topLeading) { preview }
            } else {
                PrefsAbout(about: Self.about, facts: Self.facts)
            }
        }
        .task(id: manager.enabled) {
            guard manager.enabled else { return }
            // One whole read as the page opens (hidden icons aren't reported
            // while they're hidden), then cheap ones.
            await manager.readAll()
            await manager.watch()
        }
        .onAppActivate { tick += 1 }
    }

    /// The icon being dragged, under the pointer.
    @ViewBuilder private var preview: some View {
        if let entry = drag.entry {
            MenuBarItemIcon(key: entry.key, appPath: entry.item.appPath, size: 20, onDark: true)
                .padding(.horizontal, Space.sm)
                .frame(height: 36)
                .background(MenuBarStage.bar, in: .rect(cornerRadius: Radius.md, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous).strokeBorder(palette.brand.color, lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 14, y: 8)
                .fixedSize()
                .position(x: drag.location.x, y: drag.location.y)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var hidden: Int { manager.entries.count { $0.section != .shown } }

    private var hero: some View {
        _ = tick
        let (title, detail) = heroState
        return PageHero(title, detail: detail, art: "menubar") {
            if !manager.enabled {
                Button("Turn On") { manager.setEnabled(true) }.buttonStyle(.primary)
            } else if !manager.trusted {
                Button("Allow Accessibility") { Permission.accessibility.request() }.buttonStyle(.primary)
            } else if hidden > 0 {
                Button(manager.reveal == .none ? "Show Hidden" : "Hide") {
                    if manager.reveal == .none { manager.showHidden() } else { manager.setReveal(.none) }
                }
                .buttonStyle(.primary)
            }
            if manager.enabled { Button("Turn Off") { manager.setEnabled(false) }.buttonStyle(.quiet) }
        }
    }

    private var heroState: (String, String) {
        guard manager.enabled else { return ("A tidy menu bar", "The icons you use, and a chevron for the rest.") }
        if let rival = manager.rival { return ("\(rival) is running", "Two menu bar managers move the same icons. Quit one.") }
        if !manager.trusted { return ("Allow Accessibility to arrange icons", "Lowtide uses it to read and move menu bar icons.") }
        if !manager.loaded { return ("Reading the menu bar…", " ") }
        return hidden == 0 ? ("Everything is showing", "Drag icons down into Hidden.")
            : ("\(LowtideFormat.count(hidden, "icon")) tucked away", manager.prefs.always
                ? "Click ‹ in the menu bar for them, ⌥-click for every one." : "Click ‹ in the menu bar for them.")
    }

    @ViewBuilder private var stage: some View {
        if manager.trusted {
            VStack(alignment: .leading, spacing: Space.sm) {
                MenuBarStage(entries: drag.frozen ?? manager.entries, drag: drag, dropped: drop)
                HStack(spacing: Space.sm) {
                    if let error {
                        Text(error).foregroundStyle(palette.bad.color).textSelection(.enabled)
                    } else if let entry = drag.entry ?? drag.hovered {
                        Text(MenuBarStage.caption(entry)).foregroundStyle(palette.ink2.color).lineLimit(1)
                    } else {
                        Text("Drag icons between rows. Click one to open it.").foregroundStyle(palette.ink3.color)
                    }
                    Spacer(minLength: Space.md)
                    if Permission.screenRecording.state != .granted {
                        Button("Show Real Icons…") { Permission.screenRecording.request() }
                            .buttonStyle(.link)
                            .help("Screen Recording lets this page show each icon as it looks in the menu bar")
                    }
                }
                .font(.ui(.xs))
                .frame(height: 20)
                .padding(.horizontal, Space.xs)
            }
        }
    }

    @ViewBuilder private var settings: some View {
        PrefsGroup("Behavior") {
            PrefsRow("Hidden icons open") {
                Segmented($manager.prefs.bar, [(false, "In the menu bar"), (true, "In a bar below")])
            }
            if MenuBarManager.overflowing {
                PrefsRow("New icons") {
                    Segmented($manager.prefs.newIcons, [(.shown, "Shown"), (.hidden, "Hidden")])
                }
            }
            PrefsRow("Hide again") {
                Picker("Hide again", selection: $manager.prefs.autoHide) {
                    Text("After 5 seconds").tag(5)
                    Text("After 10 seconds").tag(10)
                    Text("After 30 seconds").tag(30)
                    Text("After a minute").tag(60)
                    Text("When I click ›").tag(0)
                }
                .labelsHidden()
                .fixedSize()
            }
            PrefsRow("Always-hidden section", hint: "Shown only with ⌥-click") {
                PrefsSwitch("Always-hidden section", isOn: $manager.prefs.always)
            }
        }
        PrefsGroup("Island") {
            PrefsRow("Island", hint: manager.notch || !manager.loaded ? "Point at the notch for icons and live stats"
                     : "Point at the top middle of the screen for icons and live stats") {
                PrefsSwitch("Island", isOn: $manager.prefs.island)
            }
            if manager.prefs.island {
                PrefsRow("Live stats") { PrefsSwitch("Live stats in the Island", isOn: $manager.prefs.stats) }
                MenuBarLane(id: .island, entries: manager.prefs.pins.map(pinned), empty: "Drop icons here", drag: drag, dropped: drop)
                    .padding(Space.sm)
                    .background(MenuBarStage.bar, in: .rect(cornerRadius: Radius.md, style: .continuous))
                    .padding(.vertical, Space.md)
            }
        }
    }

    /// An icon in the Island, live or as it was pinned.
    private func pinned(_ pin: IslandPin) -> MenuBarEntry {
        manager.entry(pin.key) ?? MenuBarEntry(
            item: MenuBarItem(key: pin.key, app: pin.app, appPath: pin.appPath, label: pin.label,
                              system: pin.key.hasPrefix(MenuBarNames.systemOwner + "#"), x: 0, width: 0),
            section: .hidden, fixed: true)
    }

    /// A drop in a section row is a real move in the menu bar, shown here
    /// once it's done; in the Island's row it pins the icon.
    private func drop(_ key: String, _ target: MenuBarDrag.Target, _ entries: [MenuBarEntry]) {
        switch target.lane {
        case .island:
            if let entry = manager.entry(key) { manager.pin(entry, .inside) }
        case .section(let section):
            move(key, to: section, before: target.before, entries: entries)
        }
    }

    /// Dropping an icon where it already is does nothing.
    private func move(_ key: String, to section: MenuBarSection, before: String?, entries: [MenuBarEntry]) {
        guard key != before, let from = entries.firstIndex(where: { $0.key == key }) else { return }
        let lane = entries.filter { $0.section == section }
        if entries[from].section == section {
            let next = lane.firstIndex { $0.key == key }.map { $0 + 1 < lane.count ? lane[$0 + 1].key : nil }
            if next == before { return }
        }
        // The end of the shown row is just left of the clock and Control
        // Center, which macOS keeps last.
        let anchor = before ?? (section == .shown ? lane.first { $0.fixed }?.key : nil)
        error = nil
        manager.move(key, to: section, before: anchor) { error = $0 }
    }
}

/// A drag on the page, made by hand rather than with drag and drop: the
/// preview follows the pointer every frame, the row and the place it would
/// land light up, and the rows hold still while the menu bar is re-read.
@Observable
final class MenuBarDrag {
    struct Target: Equatable {
        var lane: MenuBarLane.ID
        var before: String?
    }

    var entry: MenuBarEntry?
    /// The icon under the pointer: its name reads under the menu bar.
    var hovered: MenuBarEntry?
    /// The pointer, in the page's `space`.
    var location: CGPoint = .zero
    var target: Target?
    /// The rows as they were when the drag began.
    var frozen: [MenuBarEntry]?
    nonisolated static let space = "menubar.icons"

    @ObservationIgnored var lanes: [MenuBarLane.ID: CGRect] = [:]
    @ObservationIgnored var chips: [MenuBarLane.ID: [(key: String, frame: CGRect)]] = [:]

    func begin(_ entry: MenuBarEntry, frozen: [MenuBarEntry]) {
        self.entry = entry
        hovered = nil
        self.frozen = frozen
    }

    func moved(to point: CGPoint) {
        location = point
        let next = hit(point)
        if next != target { target = next }
    }

    func end() -> Target? {
        defer {
            entry = nil
            target = nil
            frozen = nil
        }
        return target
    }

    /// The row under the pointer, and the icon it would go before: the first
    /// one on a lower line, or on the same line with its middle right of the
    /// pointer. Past the last one, the end of the row.
    private func hit(_ point: CGPoint) -> Target? {
        guard let lane = lanes.first(where: { $0.value.insetBy(dx: -4, dy: -4).contains(point) })?.key else { return nil }
        let ordered = (chips[lane] ?? []).sorted { abs($0.frame.minY - $1.frame.minY) > 4 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
        let before = ordered.first { chip in
            point.y < chip.frame.minY - 3 || (abs(point.y - chip.frame.midY) <= chip.frame.height / 2 + 3 && point.x < chip.frame.midX)
        }?.key
        return Target(lane: lane, before: before)
    }
}

/// The menu bar and its shelves: the shown icons in a bar like the real one,
/// the hidden ones in shelves that hang under it.
struct MenuBarStage: View {
    @Environment(\.palette) private var palette
    let entries: [MenuBarEntry]
    let drag: MenuBarDrag
    let dropped: (String, MenuBarDrag.Target, [MenuBarEntry]) -> Void
    private var manager = MenuBarManager.shared

    /// Dark in every theme, like icons are drawn for.
    static let bar = Color.black.opacity(0.62)

    init(entries: [MenuBarEntry], drag: MenuBarDrag, dropped: @escaping (String, MenuBarDrag.Target, [MenuBarEntry]) -> Void) {
        self.entries = entries
        self.drag = drag
        self.dropped = dropped
    }

    static func caption(_ entry: MenuBarEntry) -> String {
        let said = entry.item.label.isEmpty ? entry.item.title : entry.item.label
        return said.isEmpty || said == entry.name ? entry.name : "\(entry.name) · \(said.masked)"
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: Space.md) {
            HStack(alignment: .center, spacing: Space.md) {
                HStack(spacing: Space.md) {
                    Image(systemName: "apple.logo")
                    Text("Finder").font(.ui(.sm, .semibold))
                }
                .foregroundStyle(.white.opacity(0.9))
                .accessibilityHidden(true)
                lane(.shown, empty: "Drop icons here")
                if manager.moving != nil || manager.busy { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Self.bar)
            ForEach(manager.sections.filter { $0 != .shown }, id: \.self) { shelf($0) }
        }
        .padding(.bottom, Space.lg)
        .background { backdrop }
        .clipShape(.rect(cornerRadius: Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous).strokeBorder(palette.edge, lineWidth: 1).allowsHitTesting(false))
        .environment(\.colorScheme, .dark)
    }

    /// A desktop to hang it over, in the page's hue.
    private var backdrop: some View {
        let hue = palette.place(265)
        return LinearGradient(colors: [hue.opacity(0.42).color, hue.opacity(0.14).color], startPoint: .topTrailing, endPoint: .bottomLeading)
            .background(palette.surface.color)
    }

    private func shelf(_ section: MenuBarSection) -> some View {
        let count = entries.count { $0.section == section }
        return HStack(alignment: .center, spacing: Space.md) {
            Label { Text(section.title) } icon: { Image(systemName: section == .hidden ? "chevron.left" : "eye.slash") }
                .labelStyle(TightLabelStyle())
                .font(.ui(.xs, .medium))
                .foregroundStyle(.white.opacity(0.7))
                .help(section.hint)
            lane(section, empty: section == .hidden ? "Drop icons here to hide them" : "Drop icons you never need")
            Text(count.formatted()).font(.ui(.xs)).monospacedDigit().foregroundStyle(.white.opacity(0.45))
                .opacity(count > 0 ? 1 : 0)
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, 6)
        .background(Self.bar, in: .rect(cornerRadius: Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
            .strokeBorder(drag.target?.lane == .section(section) ? palette.brand.color : .white.opacity(0.1)).allowsHitTesting(false))
        .padding(.horizontal, Space.lg)
    }

    private func lane(_ section: MenuBarSection, empty: String) -> some View {
        MenuBarLane(id: .section(section), entries: entries.filter { $0.section == section }, empty: empty, drag: drag, dropped: dropped)
    }
}

/// One row of icons: a section, or the Island.
struct MenuBarLane: View {
    enum ID: Hashable {
        case section(MenuBarSection), island
    }

    let id: ID
    let entries: [MenuBarEntry]
    let empty: String
    let drag: MenuBarDrag
    /// The page's: an icon let go over a row (any row), with the rows as
    /// they were when the drag began.
    let dropped: (String, MenuBarDrag.Target, [MenuBarEntry]) -> Void

    private var targeted: Bool { drag.target?.lane == id && drag.entry != nil }

    var body: some View {
        FlowLayout(spacing: 2, trailing: true) {
            if entries.isEmpty && !targeted {
                Text(empty).font(.ui(.xs)).foregroundStyle(.white.opacity(0.4)).frame(height: 34)
            }
            ForEach(entries) { entry in
                MenuBarChip(entry: entry, lane: id, drag: drag, caret: targeted && drag.target?.before == entry.key) { target, rows in
                    if let target { dropped(entry.key, target, rows) }
                }
            }
            if targeted && drag.target?.before == nil { Caret() }
        }
        .frame(minHeight: 34)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(.rect)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MenuBarDrag.space)) } action: { drag.lanes[id] = $0 }
        .animation(Motion.fast, value: targeted)
        .animation(Motion.spring, value: entries.map(\.key))
    }
}

/// Where a dragged icon would go.
private struct Caret: View {
    @Environment(\.palette) private var palette
    var body: some View {
        Capsule().fill(palette.brand.color).frame(width: 2, height: 26).padding(.horizontal, 2)
    }
}

/// One icon as the menu bar draws it: a click opens it, a drag moves it.
private struct MenuBarChip: View {
    @Environment(\.palette) private var palette
    let entry: MenuBarEntry
    let lane: MenuBarLane.ID
    let drag: MenuBarDrag
    let caret: Bool
    let ended: (MenuBarDrag.Target?, [MenuBarEntry]) -> Void
    @State private var hovering = false
    private var manager = MenuBarManager.shared

    init(entry: MenuBarEntry, lane: MenuBarLane.ID, drag: MenuBarDrag, caret: Bool,
         ended: @escaping (MenuBarDrag.Target?, [MenuBarEntry]) -> Void) {
        self.entry = entry
        self.lane = lane
        self.drag = drag
        self.caret = caret
        self.ended = ended
    }

    private var inFlight: Bool { manager.moving == entry.key }
    private var lifted: Bool { drag.entry?.key == entry.key }
    /// The clock and Control Center stay where macOS keeps them; nothing
    /// else starts while an icon is moving.
    private var draggable: Bool { !entry.fixed && manager.moving == nil }

    var body: some View {
        HStack(spacing: 0) {
            if caret { Caret() }
            MenuBarItemIcon(key: entry.key, appPath: entry.item.appPath, size: 20, onDark: true)
                .opacity(inFlight ? 0 : lifted ? 0.3 : 1)
                .overlay { if inFlight { ProgressView().controlSize(.mini) } }
                .padding(.horizontal, 7)
                .frame(minWidth: 34, minHeight: 34)
                .background(.white.opacity(hovering && drag.entry == nil ? 0.16 : 0), in: .rect(cornerRadius: Radius.md, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if manager.prefs.island, lane != .island, manager.prefs.pins.contains(where: { $0.key == entry.key }) {
                        Circle().fill(palette.brand.color).frame(width: 5, height: 5).padding(4).accessibilityLabel("In the Island")
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MenuBarDrag.space)) } action: { frame in
                    var list = drag.chips[lane]?.filter { $0.key != entry.key } ?? []
                    list.append((entry.key, frame))
                    drag.chips[lane] = list
                }
        }
        .contentShape(.rect)
        .onHover { inside in
            hovering = inside
            if inside { drag.hovered = entry } else if drag.hovered?.key == entry.key { drag.hovered = nil }
        }
        .onDisappear { drag.chips[lane]?.removeAll { $0.key == entry.key } }
        .help(MenuBarStage.caption(entry))
        .contextMenu { MenuBarItemMenu(entry: entry) }
        .onTapGesture { manager.open(entry.key) }
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named(MenuBarDrag.space))
                .onChanged { value in
                    guard draggable else { return }
                    if drag.entry == nil { drag.begin(entry, frozen: manager.entries) }
                    drag.moved(to: value.location)
                }
                .onEnded { _ in
                    guard drag.entry?.key == entry.key else { return }
                    let rows = drag.frozen ?? manager.entries
                    ended(drag.end(), rows)
                },
            including: draggable ? .all : .subviews
        )
        .animation(Motion.fast, value: caret)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { manager.open(entry.key) }
        .accessibilityActions {
            if draggable {
                ForEach(manager.sections.filter { $0 != entry.section }, id: \.self) { section in
                    Button(section.moveTitle) { manager.move(entry.key, to: section, before: nil) }
                }
            }
        }
    }
}
