import AppKit
import LowtideKit

/// Lowtide's markers in the menu bar. They hide what's left of them by
/// taking its room; nothing is captured, moved or redrawn, so hiding needs
/// no permission.
///
/// macOS 27, from left to right:
///
/// always-hidden icons | `vault` chain | hidden icons | `divider` chain ‹ | shown icons
///
/// Each chain is a few blank items side by side (`MenuBarChain`): wide, it
/// leaves no room for anything left of it; thin, it takes almost none. The
/// divider ends in the ‹ that opens the hidden icons, an item of its own, so
/// it stays put and lights up like any other icon when pressed.
///
/// macOS 26, three single markers:
///
/// `always` | always-hidden icons | `hidden` | hidden icons | `chevron` | shown icons
///
/// where one marker may be as wide as it likes.
final class MenuBarMarkers: NSObject {
    /// macOS 26: wider than any menu bar.
    static let push: CGFloat = 10_000
    /// A shown marker: a hairline with room to grab it.
    static let line: CGFloat = 9
    /// The chevron's room at the end of the divider.
    static let handle: CGFloat = 18
    private static let seededKey = "menubar.seeded"

    private var always: NSStatusItem?
    private var hidden: NSStatusItem?
    private var chevron: NSStatusItem?
    /// macOS 27's chains, from the right.
    private var divider: [NSStatusItem] = []
    private var vault: [NSStatusItem] = []
    private var plan = MenuBarChain.Plan(pieces: 0, width: 0)
    private var reveal: MenuBarReveal = .none
    /// The chevron was clicked, or pressed by VoiceOver (no event then).
    var onClick: ((NSEvent?) -> Void)?
    /// A new icon is waiting behind the chevron.
    var badge = false { didSet { if badge != oldValue { lay(reveal) } } }

    var installed: Bool { chevron != nil || !divider.isEmpty }

    private static func positionKey(_ name: String) -> String {
        "NSStatusItem Preferred Position \(MenuBarLayout.markerPrefix)\(name)"
    }

    private func marker(_ name: String, label: String) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: Self.line)
        item.autosaveName = "\(MenuBarLayout.markerPrefix)\(name)"
        item.button?.setAccessibilityIdentifier("\(MenuBarLayout.markerPrefix)\(name)")
        item.button?.setAccessibilityLabel(label)
        return item
    }

    func remove() {
        for item in [always, hidden, chevron].compactMap({ $0 }) + divider + vault { NSStatusBar.system.removeStatusItem(item) }
        (always, hidden, chevron) = (nil, nil, nil)
        divider = []
        vault = []
        reveal = .none
    }

    // MARK: macOS 27

    /// Makes the divider's chain, or adds the pieces a new display needs.
    /// True when pieces were added to a chain that was there: they landed at
    /// the far left and have to join it.
    @discardableResult
    func installChain(_ plan: MenuBarChain.Plan) -> Bool {
        let had = max(divider.count - 1, 0)
        self.plan = MenuBarChain.Plan(pieces: max(plan.pieces, had), width: plan.width)
        extend(&divider, "divider", count: self.plan.pieces + 1)
        if had == 0, let button = divider.first?.button {
            divider[0].length = Self.handle
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(click(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        if !vault.isEmpty { extend(&vault, "vault", count: self.plan.pieces) }
        lay(reveal)
        return had > 0 && plan.pieces > had
    }

    private func extend(_ chain: inout [NSStatusItem], _ name: String, count: Int) {
        for piece in MenuBarChain.names(name, count: count).dropFirst(chain.count) {
            let item = marker(piece, label: name == "vault" ? "Always-hidden icons" : "Hidden icons")
            item.length = 0
            chain.append(item)
        }
    }

    /// The always-hidden chain: added where a new item lands, left of every
    /// icon, so turning it on hides nothing yet.
    func setVault(_ on: Bool) {
        if on, vault.isEmpty, !divider.isEmpty {
            extend(&vault, "vault", count: plan.pieces)
            lay(reveal)
        } else if !on, !vault.isEmpty {
            for item in vault { NSStatusBar.system.removeStatusItem(item) }
            vault = []
        }
    }

    var hasVault: Bool { !vault.isEmpty }
    var dividerNames: [String] { MenuBarChain.names("divider", count: divider.count) }
    var vaultNames: [String] { vault.isEmpty ? [] : MenuBarChain.names("vault", count: vault.count) }

    /// Shows or hides the sections, at once.
    func lay(_ reveal: MenuBarReveal) {
        guard !divider.isEmpty else { return }
        self.reveal = reveal
        // The order keeps an icon from showing for a frame: grow from the
        // left, shrink from the right.
        let open = reveal != .none
        let thin = { (item: NSStatusItem) in if item.length != 0 { item.length = 0 } }
        let wide = { (item: NSStatusItem) in if item.length != CGFloat(self.plan.width) { item.length = CGFloat(self.plan.width) } }
        vault.forEach(reveal == .all ? thin : wide)
        divider.dropFirst().forEach(open ? thin : wide)
        divider[0].button?.image = Self.chevron(open ? "chevron.right" : "chevron.left", badge: badge && !open)
        divider[0].button?.setAccessibilityLabel(open ? "Hide menu bar icons" : "Show hidden menu bar icons")
    }

    /// The chevron, tinted by macOS like any icon, with a dot when a new icon
    /// waits behind it.
    private static func chevron(_ symbol: String, badge: Bool) -> NSImage? {
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) else { return nil }
        let image = NSImage(size: NSSize(width: handle, height: 22), flipped: false) { rect in
            let size = glyph.size
            glyph.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            if badge {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 6, y: rect.midY + 3, width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static var mouse: NSEvent? {
        NSApp.currentEvent.flatMap { [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp].contains($0.type) ? $0 : nil }
    }

    /// Opens a menu under the chevron, as if it were its own.
    func open(_ menu: NSMenu) {
        guard let item = divider.first ?? chevron else { return }
        // Once this click is over: a menu opened inside it closes with it.
        DispatchQueue.main.async {
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        }
    }

    // MARK: macOS 26

    /// Where the markers first appear. A new status item lands left of every
    /// other icon, which on a full menu bar is under the notch, out of sight.
    /// So the chevron and the hidden marker start at the right end
    /// (positions count from the right), and every other icon starts hidden,
    /// as in Ice, one click from the chevron. After that, macOS remembers
    /// wherever they're dragged.
    private func seed() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.seededKey) else { return }
        defaults.set(0.0, forKey: Self.positionKey("chevron"))
        defaults.set(1.0, forKey: Self.positionKey("hidden"))
        defaults.set(true, forKey: Self.seededKey)
    }

    func install() {
        guard chevron == nil else { return }
        seed()
        let chevron = marker("chevron", label: "Show hidden menu bar icons")
        chevron.length = NSStatusItem.variableLength
        chevron.button?.target = self
        chevron.button?.action = #selector(click(_:))
        // Left and right mouse down, like any menu bar item.
        chevron.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        self.chevron = chevron
        hidden = marker("hidden", label: "Hidden icons start here")
    }

    /// Adds or takes away the always-hidden marker. A new one lands at the
    /// far left, past every icon, so turning the section on hides nothing yet.
    func setAlways(_ on: Bool, reveal: MenuBarReveal) {
        guard chevron != nil else { return }
        if on, always == nil {
            UserDefaults.standard.removeObject(forKey: Self.positionKey("always"))
            let item = marker("always", label: "Always-hidden icons start here")
            show(item, reveal == .all)
            always = item
        } else if !on, let item = always {
            NSStatusBar.system.removeStatusItem(item)
            always = nil
        }
    }

    @objc private func click(_ sender: Any?) {
        onClick?(Self.mouse)
    }

    private func show(_ item: NSStatusItem, _ shown: Bool, push: CGFloat = MenuBarMarkers.push) {
        item.length = shown ? Self.line : push
        item.button?.image = shown ? Self.hairline : nil
    }

    /// Shows or hides the sections.
    func set(_ reveal: MenuBarReveal) {
        if let hidden { show(hidden, reveal != .none) }
        if let always { show(always, reveal == .all) }
        let (symbol, label) = reveal == .none
            ? ("chevron.left", "Show hidden menu bar icons") : ("chevron.right", "Hide menu bar icons")
        chevron?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        chevron?.button?.toolTip = reveal == .none ? "Show hidden icons (⌥-click for all)" : "Hide icons"
    }

    /// The thin rule a shown marker draws, tinted by macOS like any icon.
    private static let hairline: NSImage = {
        let image = NSImage(size: NSSize(width: 5, height: 16), flipped: false) { rect in
            NSColor.black.set()
            NSRect(x: (rect.width - 1) / 2, y: 3, width: 1, height: rect.height - 6).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()

    /// The markers' edges as the menu bar has them now.
    func edges() -> MenuBarEdges? {
        func edge(_ item: NSStatusItem?) -> (Double, Double)? {
            guard let frame = item?.button?.window?.frame else { return nil }
            return (frame.minX, frame.maxX)
        }
        guard let chevronEdge = edge(chevron), let hiddenEdge = edge(hidden),
              let bottom = chevron?.button?.window?.frame.minY else { return nil }
        return MenuBarEdges(always: edge(always), hidden: hiddenEdge, chevron: chevronEdge, bottom: bottom)
    }

    /// The chevron's frame on screen (AppKit coordinates).
    var chevronFrame: CGRect? { chevron?.button?.window?.frame }
}
