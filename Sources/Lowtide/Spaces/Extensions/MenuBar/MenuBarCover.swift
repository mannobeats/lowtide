import AppKit
import LowtideKit

/// macOS 27 lights up the whole of a menu bar item you press, and the
/// divider's blank is half a screen wide while it hides icons. This clear
/// strip lies over it and takes the press instead. It is there only while
/// the pointer is in the menu bar, at the blank's place as read that moment,
/// so it never lies over an icon or an app's menu.
final class MenuBarCover {
    /// Whether there's anything to cover, and where it is.
    var wanted: () -> Bool = { false }
    var place: () async -> MenuBarItem? = { nil }

    private var monitor: Any?
    private var panel: NSPanel?
    private var reading: Task<Void, Never>?
    private var read = ContinuousClock.now - .seconds(1)

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in self?.moved() }
    }

    func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        lift()
        panel = nil
    }

    func lift() {
        reading?.cancel()
        reading = nil
        panel?.orderOut(nil)
    }

    /// The pointer moved, over the cover or anywhere else.
    fileprivate func moved() {
        guard let screen = Self.screenUnderBar() else {
            if panel?.isVisible == true || reading != nil { lift() }
            return
        }
        // Icons come and go: look again now and then while the pointer stays.
        guard reading == nil, panel?.isVisible != true || ContinuousClock.now - read > .milliseconds(400) else { return }
        look(screen)
    }

    /// The blank just got wide with the pointer still in the menu bar.
    func look() {
        if let screen = Self.screenUnderBar() { look(screen) }
    }

    private func look(_ screen: NSScreen) {
        // With ⌘ down, an icon may be on its way across.
        guard wanted(), MenuBarPointer.free, !NSEvent.modifierFlags.contains(.command) else { return lift() }
        reading?.cancel()
        reading = Task {
            let blank = await place()
            guard !Task.isCancelled else { return }
            reading = nil
            read = .now
            // Not there: macOS shows its own « instead.
            guard wanted(), let blank, blank.width > 60, blank.x >= screen.frame.minX, blank.right <= screen.frame.maxX else {
                panel?.orderOut(nil)
                return
            }
            let bar = screen.frame.maxY - screen.visibleFrame.maxY
            let frame = NSRect(x: blank.x, y: screen.frame.maxY - bar, width: blank.width, height: bar)
            let panel = panel ?? make()
            if panel.frame != frame { panel.setFrame(frame, display: false) }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    /// The screen whose menu bar the pointer is in. None when that menu bar
    /// hides itself: then the strip belongs to the windows below.
    private static func screenUnderBar() -> NSScreen? {
        let at = NSEvent.mouseLocation
        return NSScreen.screens.first {
            at.x >= $0.frame.minX && at.x < $0.frame.maxX && at.y <= $0.frame.maxY
                && $0.visibleFrame.maxY < $0.frame.maxY && at.y >= $0.visibleFrame.maxY
        }
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        // A window that is clear lets clicks through unless told otherwise.
        panel.ignoresMouseEvents = false
        // Not over full-screen apps: they have no menu bar.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.setAccessibilityElement(false)
        let view = CoverView()
        view.cover = self
        panel.contentView = view
        self.panel = panel
        return panel
    }
}

private final class CoverView: NSView {
    weak var cover: MenuBarCover?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved], owner: self))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { false }
    override func mouseMoved(with event: NSEvent) { cover?.moved() }
    override func mouseExited(with event: NSEvent) { cover?.moved() }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
}
