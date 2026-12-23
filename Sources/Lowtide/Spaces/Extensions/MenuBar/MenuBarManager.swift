import AppKit
import LowtideKit
import SwiftUI

/// The menu bar manager, like Bartender: hides menu bar icons you rarely
/// need behind a chevron, arranges them, and optionally keeps chosen ones and
/// live stats in the Island under the notch (`IslandPanel`).
///
/// The markers (`MenuBarMarkers`) do the hiding. The menu bar's own order is
/// the truth about what's where; Lowtide remembers the sections only to put
/// its markers back between the same icons when macOS forgets their place.
/// What's particular to macOS 27, where every icon is drawn in one window and
/// out-of-sight ones aren't reported, is in `MenuBarManager27.swift`.
///
/// Hiding needs no permission. Naming, opening and arranging icons use
/// Accessibility; Screen Recording adds each icon's real picture.
@Observable
final class MenuBarManager {
    static let shared = MenuBarManager()
    static let enabledKey = "extension.menubar"
    private static let prefsKey = "menubar.prefs"
    private static let askedKey = "menubar.askedAccessibility"
    private static let inPlaceKey = "menubar.inPlace"
    /// macOS 27 draws every icon in one window and moves the ones that don't
    /// fit into its own overflow, where Accessibility can't see them.
    nonisolated static let overflowing = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27

    /// Where an icon Lowtide has never seen goes.
    enum NewIcons: String, Codable { case shown, hidden }

    struct Prefs: Codable, Equatable {
        /// The always-hidden section exists.
        var always = false
        /// Seconds before icons shown in place hide again; 0 never.
        var autoHide = 10
        /// The chevron drops a bar of the hidden icons under it, like
        /// Bartender's; off, it shows them in the menu bar itself.
        var bar = !MenuBarManager.overflowing
        var newIcons = NewIcons.shown
        /// The Island: pointing at the notch opens it.
        var island = false
        /// Live CPU, memory, network and battery in the Island.
        var stats = true
        var pins: [IslandPin] = []

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Prefs()
            always = try c.decodeIfPresent(Bool.self, forKey: .always) ?? d.always
            autoHide = try c.decodeIfPresent(Int.self, forKey: .autoHide) ?? d.autoHide
            bar = try c.decodeIfPresent(Bool.self, forKey: .bar) ?? d.bar
            newIcons = try c.decodeIfPresent(NewIcons.self, forKey: .newIcons) ?? d.newIcons
            island = try c.decodeIfPresent(Bool.self, forKey: .island) ?? d.island
            stats = try c.decodeIfPresent(Bool.self, forKey: .stats) ?? d.stats
            pins = try c.decodeIfPresent([IslandPin].self, forKey: .pins) ?? d.pins
        }
    }

    private(set) var enabled = ExtensionState.isOn(.menubar)
    var prefs: Prefs {
        didSet {
            guard prefs != oldValue else { return }
            save()
            apply(oldValue)
        }
    }
    var reveal: MenuBarReveal = .none
    var entries: [MenuBarEntry] = []
    var trusted = MenuBarAX.trusted
    /// Another menu bar manager that's running.
    private(set) var rival: String?
    /// This Mac's screen has a notch (else the Island hangs from the top middle).
    private(set) var notch = false
    /// The icon being moved: reads wait, and the page shows it working.
    var moving: String?
    /// The menu bar is held for a whole read or a move: other work waits.
    var busy = false
    var loaded = false
    /// The last cheap read, to tell icons at rest from ones still moving.
    @ObservationIgnored private var lastRead: [MenuBarItem] = []
    /// The chevron, or macOS 27's «, where Accessibility last saw it: the
    /// bar of hidden icons hangs under it.
    var chevronSpan: (x: Double, width: Double)?

    let markers = MenuBarMarkers()
    /// Bumped by every show and hide: a pending auto-hide that sees a newer
    /// one lets it be.
    @ObservationIgnored var turn = 0
    /// Views and panels that want the icons kept current.
    @ObservationIgnored private var watchers = 0
    @ObservationIgnored let bar27 = MenuBar27State()

    /// The key the markers have in the item list.
    var owner: String { Bundle.main.bundleIdentifier ?? Paths.bundleID }
    var chevronKey: String { MenuBarLayout.markerKey("chevron", owner: owner) }
    /// Sections people can put icons in here.
    var sections: [MenuBarSection] { MenuBarSection.allCases.filter { $0 != .always || prefs.always } }

    private init() {
        var saved = UserDefaults.standard.data(forKey: Self.prefsKey).flatMap { try? JSONDecoder().decode(Prefs.self, from: $0) } ?? Prefs()
        // On macOS 27 hidden icons used to open in a bar because showing them
        // in place wasn't dependable. It is now, so everyone starts there.
        if Self.overflowing, !UserDefaults.standard.bool(forKey: Self.inPlaceKey) {
            UserDefaults.standard.set(true, forKey: Self.inPlaceKey)
            saved.bar = false
        }
        prefs = saved
        markers.onClick = { [weak self] event in self?.clicked(event) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data, forKey: Self.prefsKey) }
    }

    // MARK: On and off

    /// Follows `extension.menubar`.
    func sync() {
        enabled = ExtensionState.isOn(.menubar)
        if enabled {
            if Self.overflowing {
                start27()
            } else {
                markers.install()
                markers.setAlways(prefs.always, reveal: reveal)
                markers.set(reveal)
                Task { await refresh() }
            }
            askForAccessibilityOnce()
        } else {
            turn += 1
            reveal = .none
            stop27()
            markers.remove()
            entries = []
            loaded = false
        }
        ShelfPanel.shared.configure(enabled && prefs.bar)
        IslandPanel.shared.configure(enabled && prefs.island)
    }

    func setEnabled(_ on: Bool) {
        ExtensionState.set(.menubar, on)
        NotificationCenter.default.post(name: Dictation.extensionsChanged, object: nil)
    }

    func stop() {
        turn += 1
        stop27()
        markers.remove()
        ShelfPanel.shared.configure(false)
        IslandPanel.shared.configure(false)
    }

    /// Accessibility is asked for once, the first time the manager is on:
    /// naming, arranging and the Island need it.
    private func askForAccessibilityOnce() {
        guard !MenuBarAX.trusted, !UserDefaults.standard.bool(forKey: Self.askedKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        Permission.accessibility.request()
    }

    private func apply(_ before: Prefs) {
        guard enabled else { return }
        if prefs.always != before.always {
            if Self.overflowing { setVault27(prefs.always) } else { markers.setAlways(prefs.always, reveal: reveal) }
        }
        if prefs.bar != before.bar { ShelfPanel.shared.configure(prefs.bar) }
        if prefs.island != before.island { IslandPanel.shared.configure(prefs.island) }
        if prefs.pins != before.pins || prefs.stats != before.stats { IslandPanel.shared.layoutChanged() }
        if prefs.always != before.always { Task { await refresh() } }
    }

    // MARK: Showing and hiding

    func setReveal(_ to: MenuBarReveal, autoHide: Bool = true) {
        guard markers.installed else { return }
        turn += 1
        let mine = turn
        reveal = to
        if Self.overflowing {
            reveal27(to)
        } else {
            markers.set(to)
            Task { await refresh() }
        }
        guard to != .none, prefs.autoHide > 0, autoHide else { return }
        hide(after: .seconds(prefs.autoHide), turn: mine)
    }

    /// Hides again after the delay, but not under the pointer or an open
    /// menu: then it waits until both have gone.
    func hide(after delay: Duration, turn mine: Int) {
        Task {
            try? await Task.sleep(for: delay)
            while self.turn == mine {
                if !MenuBarPointer.inMenuBar() && !MenuBarPointer.menuOpen() {
                    self.setReveal(.none)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// The chevron was clicked: hidden icons on or off, ⌥ for the
    /// always-hidden ones too, a right click for the rest.
    private func clicked(_ event: NSEvent?) {
        let flags = event.map { Self.overflowing ? heldKeys : $0.modifierFlags } ?? []
        if event?.type == .rightMouseDown || flags.contains(.control) {
            markers.open(MenuBarHandleMenu.shared.menu())
        } else if reveal != .none {
            setReveal(.none)
        } else if flags.contains(.option) {
            setReveal(.all)
        } else if prefs.bar && MenuBarAX.trusted {
            ShelfPanel.shared.toggle()
        } else {
            setReveal(.hidden)
        }
    }

    /// "Show hidden menu bar icons": in the bar or in place.
    func showHidden() {
        guard enabled else {
            Toasts.shared.show("Turn on the menu bar manager first", tone: .warn)
            AppModel.shared.show(.menuBarManager)
            return
        }
        if prefs.bar && MenuBarAX.trusted { ShelfPanel.shared.show() } else { setReveal(.hidden) }
    }

    // MARK: The icons

    /// Re-reads the menu bar off the main thread. On macOS 27 icons out of
    /// sight come from the last whole read.
    func refresh() async {
        trusted = MenuBarAX.trusted
        rival = MenuBarLayout.rival(among: NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        notch = IslandGeometry.current()?.real ?? false
        guard enabled, moving == nil, !busy else { loaded = loaded || !trusted; return }
        let items = await Task.detached(priority: .userInitiated) { MenuBarAX.items() }.value
        guard moving == nil, !busy else { return }
        if Self.overflowing {
            take27(items, seen: nil)
        } else {
            let edges = markers.edges()
            if let chevron = items.first(where: { $0.key == chevronKey }) { chevronSpan = (chevron.x, chevron.width) }
            let fresh = MenuBarLayout.entries(items, edges: edges)
            if fresh != entries { entries = fresh }
        }
        loaded = true
        // Only icons that held still since the last read: one sliding in
        // would be cut out of the wrong place.
        let still = items.filter { item in lastRead.contains { $0.key == item.key && abs($0.x - item.x) < 0.5 } }
        lastRead = items
        if watchers > 0 { await MenuBarPictures.shared.capture(still) }
    }

    /// Keeps the icons current while the caller waits (a page in view, the
    /// bar down, the Island open).
    func watch(every: Duration = .seconds(3)) async {
        watchers += 1
        defer { watchers -= 1 }
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: every)
        }
    }

    func entry(_ key: String) -> MenuBarEntry? { entries.first { $0.key == key } }

    /// Moves an icon between sections or within one, just left of `before`
    /// when given. The page shows it moving, and its new place only once
    /// the menu bar reports it there.
    func move(_ key: String, to section: MenuBarSection, before: String?, failed: ((String) -> Void)? = nil) {
        guard moving == nil else { return }
        moving = key
        if Self.overflowing {
            move27(key, to: section, before: before, failed: failed)
            return
        }
        let owner = owner, always = prefs.always
        Task {
            do {
                _ = try await MenuBarArranger.move(key, to: section, before: before, owner: owner, alwaysOn: always)
            } catch {
                report("The icon didn't move", error, failed)
            }
            moving = nil
            await refresh()
        }
    }

    /// An icon from the bar let go over the menu bar at `x`: it goes there,
    /// among the shown icons.
    func drop(_ key: String, at x: Double, failed: ((String) -> Void)? = nil) {
        guard moving == nil else { return }
        if Self.overflowing {
            // AppKit's x is Quartz's on the main screen, where the menu bar is.
            let shown = entries.filter { $0.section == .shown && $0.key != key }
            let before = (shown.first { $0.item.center > x && !$0.fixed } ?? shown.first { $0.fixed })?.key
            move(key, to: .shown, before: before, failed: failed)
            return
        }
        moving = key
        let owner = owner
        Task {
            do {
                try await MenuBarArranger.drop(key, at: x, owner: owner)
            } catch {
                report("The icon didn't move", error, failed)
            }
            moving = nil
            await refresh()
        }
    }

    /// Opens an icon's menu, from the page, the bar or the Island.
    func open(_ key: String, failed: ((String) -> Void)? = nil) {
        IslandPanel.shared.close()
        ShelfPanel.shared.hide()
        if Self.overflowing {
            open27(key, failed: failed)
            return
        }
        let chevron = chevronKey
        Task {
            do {
                try await MenuBarArranger.open(key, relocateAfter: chevron) {
                    Task { @MainActor in await MenuBarManager.shared.refresh() }
                }
            } catch {
                report("The icon didn't open", error, failed)
            }
        }
    }

    func report(_ title: String, _ error: Error, _ failed: ((String) -> Void)?) {
        if let failed { failed(error.localizedDescription) } else { Toasts.shared.failure(title, error) }
    }

    // MARK: The Island

    func pin(_ entry: MenuBarEntry, _ side: IslandPin.Side) {
        var pins = prefs.pins.filter { $0.key != entry.key }
        pins.append(IslandPin(key: entry.key, app: entry.item.app, appPath: entry.item.appPath,
                              label: entry.item.label, side: side))
        prefs.pins = pins
    }

    func unpin(_ key: String) { prefs.pins.removeAll { $0.key == key } }

    func showSettings() {
        IslandPanel.shared.close()
        ShelfPanel.shared.hide()
        AppModel.shared.show(.menuBarManager)
    }
}

/// What can be done to an icon, in groups: open it, move it between
/// sections, put it in the Island. Used by context menus everywhere.
struct MenuBarItemMenu: View {
    let entry: MenuBarEntry
    var failed: ((String) -> Void)?
    private var manager = MenuBarManager.shared

    init(entry: MenuBarEntry, failed: ((String) -> Void)? = nil) {
        self.entry = entry
        self.failed = failed
    }

    var body: some View {
        Button("Open") { manager.open(entry.key, failed: failed) }
        if !entry.fixed {
            Divider()
            ForEach(manager.sections.filter { $0 != entry.section }, id: \.self) { section in
                Button(section.moveTitle) { manager.move(entry.key, to: section, before: nil, failed: failed) }
                    .disabled(manager.moving != nil)
            }
        }
        if manager.prefs.island {
            Divider()
            if manager.prefs.pins.contains(where: { $0.key == entry.key }) {
                Button("Remove from the Island") { manager.unpin(entry.key) }
            } else {
                Button("Add to the Island") { manager.pin(entry, .inside) }
                Button("Pin Left of the Notch") { manager.pin(entry, .left) }
                Button("Pin Right of the Notch") { manager.pin(entry, .right) }
            }
        }
    }
}

/// The chevron's own menu, under it like any menu bar icon's.
final class MenuBarHandleMenu: NSObject {
    static let shared = MenuBarHandleMenu()

    func menu() -> NSMenu {
        let manager = MenuBarManager.shared
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, on: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = on
        }
        if manager.reveal == .none {
            add("Show Hidden Icons", #selector(show))
            if manager.prefs.always { add("Show Every Icon", #selector(showAll)) }
        } else {
            add("Hide Icons", #selector(hide))
        }
        menu.addItem(.separator())
        add("Arrange Icons…", #selector(arrange))
        menu.addItem(.separator())
        add("Turn Off Menu Bar Manager", #selector(turnOff))
        return menu
    }

    @objc private func show() { MenuBarManager.shared.setReveal(.hidden) }
    @objc private func showAll() { MenuBarManager.shared.setReveal(.all) }
    @objc private func hide() { MenuBarManager.shared.setReveal(.none) }
    @objc private func arrange() { MenuBarManager.shared.showSettings() }
    @objc private func turnOff() { MenuBarManager.shared.setEnabled(false) }
}
