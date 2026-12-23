import AppKit
import LowtideKit

/// What the manager keeps about macOS 27's menu bar.
final class MenuBar27State {
    /// The menu bar as last seen whole.
    var remembered: [MenuBarEntry] = []
    /// Everyone who ever had an icon here: an app that isn't among them gets
    /// a whole read when it opens, because a hidden icon can't be told from
    /// none.
    var owners: Set<String> = []
    /// Icons already put where they belong once this session.
    var returned: Set<String> = []
    /// Apps that opened since the last whole read: only their icons can be new.
    var arrived: Set<String> = []
    /// The last piece of work on the menu bar: they run one at a time.
    var queue: Task<Void, Never>?
    var observers: [NSObjectProtocol] = []
    var monitors: [Any] = []
    var running: NSKeyValueObservation?
    /// The last press in the menu bar.
    var pressed: (keys: NSEvent.ModifierFlags, at: ContinuousClock.Instant)?
    let cover = MenuBarCover()
    /// The whole read an app that just opened (or quit) asked for.
    var check: Task<Void, Never>?
}

/// macOS 27: MenuBarAgent draws every icon in one window and puts the ones
/// that don't fit into its own overflow. The markers' chains use that
/// (`MenuBarChain`). Moving an icon is a real ⌘-drag, checked against
/// Accessibility, with everything on screen for a moment. Nothing polls: the
/// manager acts on clicks in the menu bar, apps opening and quitting, and
/// screens changing.
extension MenuBarManager {
    /// The menu bar as last seen whole, for icons Accessibility can't see.
    private static let rememberedKey = "menubar.remembered.v2"
    private static let ownersKey = "menubar.owners"
    nonisolated private static let agent = "com.apple.MenuBarAgent"

    var dividerKeys: [String] { markers.dividerNames.map { MenuBarLayout.markerKey($0, owner: owner) } }
    var vaultKeys: [String] { markers.vaultNames.map { MenuBarLayout.markerKey($0, owner: owner) } }
    private var plan: MenuBarChain.Plan { MenuBarChain.plan(screens: NSScreen.screens.map { Double($0.frame.width) }) }

    func start27() {
        guard bar27.monitors.isEmpty else { return }
        let defaults = UserDefaults.standard
        bar27.remembered = defaults.data(forKey: Self.rememberedKey).flatMap { try? JSONDecoder().decode([MenuBarEntry].self, from: $0) } ?? []
        bar27.owners = Set(defaults.stringArray(forKey: Self.ownersKey) ?? []).union(bar27.remembered.map { MenuBarLayout.owner($0.item) })
        markers.installChain(plan)
        markers.setVault(prefs.always)
        markers.lay(reveal)
        listen()
        coverBlank()
        serial {
            // The items appear a moment after they're made.
            try? await Task.sleep(for: .milliseconds(500))
            await self.readWhole(mend: true)
        }
    }

    func stop27() {
        bar27.observers.forEach(NotificationCenter.default.removeObserver)
        bar27.running = nil
        bar27.monitors.forEach(NSEvent.removeMonitor)
        bar27.observers = []
        bar27.monitors = []
        bar27.cover.stop()
        bar27.check?.cancel()
        bar27.returned = []
    }

    /// One piece of work at a time: a click while icons are being read or
    /// moved waits its turn instead of getting lost.
    private func serial(_ body: @escaping () async -> Void) {
        let before = bar27.queue
        bar27.queue = Task {
            await before?.value
            guard enabled else { return }
            await body()
        }
    }

    // MARK: What it listens to

    private func listen() {
        bar27.observers = [
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MenuBarManager.shared.screensChanged() }
            },
        ]
        // Not the launch and quit notifications: macOS doesn't send them for
        // apps that only live in the menu bar.
        bar27.running = NSWorkspace.shared.observe(\.runningApplications, options: [.new, .old]) { _, change in
            let owners = { (apps: [NSRunningApplication]?) in (apps ?? []).map { $0.bundleIdentifier ?? $0.localizedName ?? "" } }
            let opened = change.kind == .insertion ? owners(change.newValue) : [], quit = change.kind == .removal ? owners(change.oldValue) : []
            Task { @MainActor in
                opened.forEach(MenuBarManager.shared.opened)
                quit.forEach(MenuBarManager.shared.quit)
            }
        }
        // Clicks in the menu bar go to MenuBarAgent, so a global monitor
        // sees them. Watching the mouse needs no permission.
        let down = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { MenuBarManager.shared.pressed($0) }
        let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { event in
            if event.modifierFlags.contains(.command) { MenuBarManager.shared.dropped(at: Self.place(of: event)) }
        }
        bar27.monitors = [down, up].compactMap { $0 }
    }

    private func screensChanged() {
        bar27.cover.lift()
        let grew = markers.installChain(plan)
        guard grew else { return }
        serial {
            try? await Task.sleep(for: .milliseconds(600))
            await self.readWhole(mend: true)
        }
    }

    /// An app opened. A new one may have added an icon nobody can see, and
    /// one whose icon was shown may have put it at the far left again.
    private func opened(_ owner: String) {
        guard !owner.isEmpty, MenuBarAX.trusted else { return }
        let shown = bar27.remembered.contains { $0.section == .shown && MenuBarLayout.owner($0.item) == owner }
        guard shown || !bar27.owners.contains(owner) else { return }
        bar27.owners.insert(owner)
        bar27.arrived.insert(owner)
        UserDefaults.standard.set(bar27.owners.sorted(), forKey: Self.ownersKey)
        check(after: .seconds(3))
    }

    private func quit(_ owner: String) {
        guard entries.contains(where: { MenuBarLayout.owner($0.item) == owner }) else { return }
        entries.removeAll { MenuBarLayout.owner($0.item) == owner }
    }

    /// A whole read when the person's hands are off the Mac for a moment.
    private func check(after delay: Duration) {
        bar27.check?.cancel()
        bar27.check = Task {
            try? await Task.sleep(for: delay)
            await MenuBarPointer.rest(atMost: .seconds(60))
            guard !Task.isCancelled else { return }
            serial { await self.readWhole(mend: true) }
        }
    }

    /// Where a monitored click was: by now the pointer may be elsewhere.
    private static func place(of event: NSEvent) -> CGPoint { event.cgEvent?.location ?? MenuBarPointer.cursor() }

    /// The keys held for the click on the ‹. macOS 27 passes clicks on
    /// without them, but the monitor saw the same click a moment before.
    var heldKeys: NSEvent.ModifierFlags {
        if let pressed = bar27.pressed, ContinuousClock.now - pressed.at < .seconds(1) { return pressed.keys }
        return NSEvent.modifierFlags
    }

    /// The mouse went down somewhere outside Lowtide: on « it opens the
    /// hidden icons, away from the menu bar it puts them back.
    private func pressed(_ event: NSEvent) {
        let at = Self.place(of: event)
        if MenuBarPointer.inMenuBar(at) {
            bar27.pressed = (event.modifierFlags, .now)
            guard event.type == .leftMouseDown, MenuBarAX.trusted, !busy else { return }
            Task {
                let onOverflow = await Task.detached(priority: .userInitiated) { MenuBarAX.isOverflow(at: at) }.value
                guard onOverflow, !busy else { return }
                // macOS opens or closes « itself first.
                try? await Task.sleep(for: .milliseconds(200))
                let open = await overflowOpen()
                if open != (reveal != .none) { setReveal(open ? .hidden : .none) }
            }
        } else if reveal != .none, prefs.autoHide > 0, !MenuBarPointer.onPopup(at) {
            hide(after: .milliseconds(120), turn: turn)
        }
    }

    /// A ⌘-drag in the menu bar ended: that's where the icon belongs now.
    private func dropped(at: CGPoint) {
        guard MenuBarPointer.inMenuBar(at), !busy, moving == nil else { return }
        serial {
            try? await Task.sleep(for: .milliseconds(350))
            await self.readWhole(mend: false)
        }
    }

    /// The first blank piece, the one in sight while icons are hidden.
    private var blankKey: String { MenuBarLayout.markerKey(MenuBarChain.names("divider", count: 2)[1], owner: owner) }

    private func coverBlank() {
        let key = blankKey, mine: Set<String> = [owner]
        bar27.cover.wanted = { MenuBarManager.shared.reveal == .none && !MenuBarManager.shared.busy && MenuBarAX.trusted }
        bar27.cover.place = {
            await Task.detached(priority: .userInitiated) { MenuBarAX.items(of: mine).first { $0.key == key } }.value
        }
        bar27.cover.start()
    }

    // MARK: Showing and hiding

    func reveal27(_ to: MenuBarReveal) {
        if to != .none {
            markers.badge = false
            bar27.cover.lift()
        }
        // At once: the work that waits its turn only finishes the picture.
        if !busy { markers.lay(to) }
        serial {
            // A newer click decides.
            guard self.reveal == to else { return }
            self.markers.lay(to)
            await self.settle(to)
            if to == .none { self.bar27.cover.look() }
            await self.refresh()
        }
    }

    /// Waits for the menu bar to follow the markers, and opens « when the
    /// icons being shown don't all fit beside it.
    @discardableResult
    private func settle(_ to: MenuBarReveal) async -> Bool {
        guard MenuBarAX.trusted else { return false }
        let key = blankKey
        let open = to != .none
        return await Task.detached(priority: .userInitiated) {
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(30))
                let items = MenuBarAX.items(of: [key.components(separatedBy: "#")[0], Self.agent])
                let blank = items.first { $0.key == key }
                if ((blank?.width ?? 1_000) < 60) == open { break }
            }
            return await MenuBarArranger.setOverflow(open)
        }.value
    }

    private func overflowOpen() async -> Bool {
        await Task.detached(priority: .userInitiated) { MenuBarAX.overflowOpen(in: MenuBarAX.items(of: [Self.agent])) }.value
    }

    func setVault27(_ on: Bool) {
        serial {
            if !on, MenuBarAX.trusted {
                // Its icons join the hidden ones: they're left of the divider.
                self.entries = self.entries.map { var entry = $0; if entry.section == .always { entry.section = .hidden }; return entry }
            }
            self.markers.setVault(on)
            try? await Task.sleep(for: .milliseconds(400))
            await self.readWhole(mend: true)
        }
    }

    // MARK: Reading

    /// Shows everything, runs `body`, reads what's there, and puts the
    /// markers back as they were.
    private func whole(_ body: () async throws -> Void = {}) async throws -> [MenuBarItem] {
        busy = true
        bar27.cover.lift()
        markers.lay(.all)
        await settle(.all)
        defer {
            markers.lay(reveal)
            busy = false
        }
        do {
            try await body()
        } catch {
            await close()
            throw error
        }
        await Task.detached(priority: .userInitiated) { _ = await MenuBarArranger.setOverflow(true) }.value
        let known = bar27.remembered
        let items = await Task.detached(priority: .userInitiated) {
            // The first read asks everyone; then only those with an icon.
            _ = MenuBarAX.items(.learn)
            let items = await MenuBarArranger.steady { MenuBarAX.items(.quick) }
            // Apps that had one and said nothing get asked again, patiently.
            let here = Set(items.map(\.key))
            let quiet = Set(known.filter { !here.contains($0.key) && !$0.item.system }.map { MenuBarLayout.owner($0.item) })
            guard !quiet.isEmpty else { return items }
            let late = MenuBarAX.items(of: quiet, patient: true).filter { !here.contains($0.key) }
            return (items + late).sorted { $0.center < $1.center }
        }.value
        await MenuBarPictures.shared.capture(items)
        await close()
        return items
    }

    /// « as it was, before the markers go back.
    private func close() async {
        guard reveal == .none else { return }
        await Task.detached(priority: .userInitiated) { _ = await MenuBarArranger.setOverflow(false) }.value
    }

    /// One whole read. With `mend`, the markers go back between the icons
    /// they were between, and icons an app put at the far left again go back
    /// where they were shown; without, what's there now is what the person
    /// wants.
    func readWhole(mend: Bool) async {
        guard enabled, MenuBarAX.trusted, moving == nil else { return await refresh() }
        guard var items = try? await whole() else { return }
        let was = bar27.remembered
        let divider = dividerKeys, vault = vaultKeys
        let icons = items.filter(MenuBarLayout.listed)
        var before: String?
        var vaultBefore: String?
        if mend, !was.isEmpty {
            let shown = Set(was.filter { $0.section == .shown }.map(\.key)), hidden = Set(was.filter { $0.section != .shown }.map(\.key))
            before = MenuBarChain.boundary(icons, shown: shown, hidden: hidden)
            if !vault.isEmpty {
                let always = Set(was.filter { $0.section == .always }.map(\.key))
                let others = Set(was.filter { $0.section != .always }.map(\.key))
                vaultBefore = MenuBarChain.boundary(icons, shown: others, hidden: always)
            }
        }
        if let now = before, MenuBarLayout.firstShown(items, after: divider[0]) == now { before = nil }
        if let now = vaultBefore, let first = vault.first, MenuBarLayout.firstShown(items, after: first) == now { vaultBefore = nil }
        let apart = !MenuBarChain.together(items, divider) || !(vault.isEmpty || MenuBarChain.together(items, vault))
        if before != nil || vaultBefore != nil || apart {
            let target = before, vaultTarget = vaultBefore
            await patience()
            do {
                items = try await whole {
                    try await Task.detached(priority: .userInitiated) {
                        try await Self.join(divider, before: target)
                        if !vault.isEmpty { try await Self.join(vault, before: vaultTarget) }
                    }.value
                }
            } catch {
                Log.menubar.error("markers not put back: \(error.localizedDescription, privacy: .public)")
            }
        }
        take27(items, seen: .all)
        loaded = true
        guard mend else { return }
        await tidy(was: was)
    }

    /// Puts a chain's pieces side by side, just left of `before` when given.
    nonisolated private static func join(_ keys: [String], before: String?) async throws {
        if let before { try await MenuBarArranger.place(keys[0], before: before, io: .screen) }
        for (piece, right) in zip(keys.dropFirst(), keys) { try await MenuBarArranger.place(piece, before: right, io: .screen) }
    }

    /// Icons nobody put where they are: ones that were shown before their
    /// app opened again, and new ones, which macOS puts anywhere. Each is
    /// moved at most once a session.
    private func tidy(was: [MenuBarEntry]) async {
        var moves: [(key: String, section: MenuBarSection, before: String?)] = MenuBarChain.strays(entries, was: was)
            .map { ($0.key, .shown, $0.before) }
        let known = Set(was.map(\.key)), arrived = bar27.arrived
        bar27.arrived = []
        let new = entries.filter { !known.contains($0.key) && !$0.fixed && arrived.contains(MenuBarLayout.owner($0.item)) }
        switch prefs.newIcons {
        case .shown: moves += new.filter { $0.section != .shown }.map { ($0.key, .shown, nil) }
        case .hidden:
            moves += new.filter { $0.section != .hidden }.map { ($0.key, .hidden, nil) }
            if !new.isEmpty, reveal == .none { markers.badge = true }
        }
        for move in moves where !bar27.returned.contains(move.key) {
            bar27.returned.insert(move.key)
            await patience()
            do { try await place(move.key, to: move.section, before: move.before) } catch {
                Log.menubar.error("icon not put back: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The person's hands leave the mouse first: this move is Lowtide's idea,
    /// not theirs.
    private func patience() async { await MenuBarPointer.rest(atMost: .seconds(30)) }

    /// The menu bar as Accessibility reports it now, with what's out of
    /// sight kept from before.
    func take27(_ items: [MenuBarItem], seen: MenuBarReveal?) {
        let divider = MenuBarLayout.markerKey("divider", owner: owner)
        if let end = items.first(where: { $0.key == divider }) {
            chevronSpan = (end.x, end.width)
        } else if let button = MenuBarAX.overflow(in: items) {
            chevronSpan = (button.x, button.width)
        }
        let running = Set(NSWorkspace.shared.runningApplications.map { $0.bundleIdentifier ?? $0.localizedName ?? "" })
        let fresh = MenuBarLayout.reconcile(items, divider: divider, always: vaultKeys.first,
                                            remembered: seen == .all ? bar27.remembered : (entries.isEmpty ? bar27.remembered : entries),
                                            running: running, seen: seen)
        if fresh != entries { entries = fresh }
        guard seen == .all else { return }
        // Icons whose app isn't open right now keep their section for when
        // it is.
        let here = Set(fresh.map(\.key))
        let away = bar27.remembered.filter { !here.contains($0.key) && !running.contains(MenuBarLayout.owner($0.item)) }
        let all = MenuBarChain.keeping(away, in: fresh, order: bar27.remembered)
        bar27.owners.formUnion(fresh.map { MenuBarLayout.owner($0.item) })
        guard all != bar27.remembered else { return }
        bar27.remembered = all
        if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: Self.rememberedKey) }
        UserDefaults.standard.set(bar27.owners.sorted(), forKey: Self.ownersKey)
    }

    /// The page opened: everything as it is now, with pictures.
    func readAll() async {
        guard Self.overflowing, enabled, MenuBarAX.trusted else { return await refresh() }
        markers.badge = false
        serial { await self.readWhole(mend: false) }
        await bar27.queue?.value
    }

    // MARK: Moving and opening

    func move27(_ key: String, to section: MenuBarSection, before: String?, failed: ((String) -> Void)?) {
        serial {
            do { try await self.place(key, to: section, before: before) } catch { self.report("The icon didn't move", error, failed) }
            self.moving = nil
        }
        // Turned off meanwhile: the queue drops its work.
        let queue = bar27.queue
        Task {
            await queue?.value
            if !enabled { moving = nil }
        }
    }

    private func place(_ key: String, to section: MenuBarSection, before: String?) async throws {
        let divider = dividerKeys, vault = vaultKeys
        let items = try await whole {
            try await Task.detached(priority: .userInitiated) {
                let anchor: String
                switch section {
                case _ where before != nil: anchor = before ?? ""
                case .shown:
                    guard let first = MenuBarLayout.firstShown(MenuBarAX.items(.learn), after: divider[0]) else {
                        throw LowtideError.notFound("The end of the hidden icons")
                    }
                    anchor = first
                case .hidden: anchor = divider[divider.count - 1]
                case .always:
                    guard let end = vault.last else { throw LowtideError.invalid("The always-hidden section is off.") }
                    anchor = end
                }
                try await MenuBarArranger.place(key, before: anchor, io: .screen)
            }.value
        }
        take27(items, seen: .all)
    }

    /// Opens an icon's menu where it is; a hidden one is shown first, and
    /// hides again once its menu closes.
    func open27(_ key: String, failed: ((String) -> Void)?) {
        let section = entry(key)?.section ?? .shown
        let hiddenNow = section == .always ? reveal != .all : section == .hidden && reveal == .none
        if hiddenNow { setReveal(section == .always ? .all : .hidden, autoHide: false) }
        let mine = turn
        serial {
            do {
                let pid = try await Task.detached(priority: .userInitiated) {
                    if !hiddenNow, MenuBarAX.find(key) == nil { _ = await MenuBarArranger.setOverflow(true) }
                    try await MenuBarArranger.open(key, relocateAfter: nil)
                    return MenuBarAX.find(key)?.pid
                }.value
                guard hiddenNow else { return }
                // Not in the queue: a menu may stay open for minutes.
                Task {
                    if let pid { await Task.detached { await MenuBarArranger.waitUntilClosed(pid) }.value }
                    if self.turn == mine { self.setReveal(.none) }
                }
            } catch {
                if hiddenNow, self.turn == mine { self.setReveal(.none) }
                self.report("The icon didn't open", error, failed)
            }
        }
    }
}
