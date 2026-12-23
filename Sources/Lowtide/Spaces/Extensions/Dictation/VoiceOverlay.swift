import AppKit
import LowtideKit
import SwiftUI

/// The dictation overlay: a small capsule at the bottom of the screen you're
/// on, the words heard so far above it. A non-activating panel that never
/// takes focus (the text has to land in the app you were in) and lets
/// clicks through, except while an error offers a way out.
///
/// The panel is a transparent frame with room for what's about to show; the
/// view draws and animates the capsule inside it, standing on its bottom
/// edge, so a bigger frame never moves anything. It comes in when a take
/// starts and goes once the view's exit has played.
final class VoiceOverlay {
    static let shared = VoiceOverlay()

    let model: HUDModel
    private var panel: HUDPanel?
    private var watchdog: DispatchWorkItem?
    /// The screen the take started on, by its visible frame.
    private var screen = CGRect.zero
    private var screens: NSObjectProtocol?

    private init() {
        model = HUDModel(present: { VoiceOverlay.shared.present(clickable: $0) }, gone: { VoiceOverlay.shared.finished() })
    }

    /// Made on first show, not at launch: SwiftUI doesn't present the main
    /// window at launch when the app already has one, even a hidden panel.
    private func makePanel() -> HUDPanel {
        if let panel { return panel }
        let panel = HUDPanel(contentRect: .zero)
        let host = HUDHostingView(rootView: HUDView(model: model))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        self.panel = panel
        // A display came or went, or the Dock moved: back to a place in view.
        screens = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                self.screen = Self.current
                self.fit(self.model.room(on: self.screen.width))
            }
        }
        return panel
    }

    func remove() {
        panel?.orderOut(nil)
        panel = nil
        screens.map(NotificationCenter.default.removeObserver)
        screens = nil
        model.reset()
    }

    /// The helper's state changed: the overlay holds each for its minimum,
    /// then shows it.
    func update() {
        let state = Dictation.shared.state
        model.receive(state)
        watchdog?.cancel()
        // A finished take always comes down, whatever its exit animation
        // does (a paused frame loop left "Pasted into …" up for good): a
        // moment after idle, or a while after a done, empty or error that
        // idle never followed. Never while a take is live.
        guard let after = state.phase == .idle ? Duration.seconds(1.5) : state.shownFor.map({ $0 + .seconds(2) }) else { return }
        // A main-queue timer, not Task.sleep: it fires even if Swift's
        // thread pool is stuck.
        let check = DispatchWorkItem { [weak self] in
            switch Dictation.shared.state.phase {
            case .idle, .done, .empty, .error: self?.dismiss()
            default: break
            }
        }
        watchdog = check
        let (seconds, atto) = after.components
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(seconds) + Double(atto) / 1e18, execute: check)
    }

    /// Down now, and the next take starts from a fresh pill.
    private func dismiss() {
        hide()
        model.reset()
    }

    /// A state is on screen: bring the panel in (or keep it), clickable
    /// only while an error offers an action.
    func present(clickable: Bool) {
        guard Dictation.shared.enabled else { return }
        let panel = makePanel()
        let here = panel.isOnActiveSpace
        // Still up on another Space (a full-screen app came forward): out
        // first, so it comes back on this one.
        if panel.isVisible && !here { panel.orderOut(nil) }
        // Set afresh on every show: AppKit can keep a panel tied to one Space
        // after the Dock icon comes or goes while still reporting the old
        // behaviour, and setting an unchanged one does nothing (Hex #1084).
        panel.collectionBehavior = []
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary,
                                    .ignoresCycle]
        if !panel.isVisible || !here { screen = Self.current }
        fit(model.room(on: screen.width))
        panel.appearance = NSAppearance(named: ThemeStore.shared.systemDark ? .darkAqua : .aqua)
        panel.ignoresMouseEvents = !clickable
        panel.orderFrontRegardless()
    }

    /// The view's exit has played.
    func finished() {
        guard model.shown.phase == .idle, Dictation.shared.state.phase == .idle else { return }
        hide()
    }

    private func hide() {
        panel?.ignoresMouseEvents = true
        panel?.orderOut(nil)
        model.animating = false
    }

    /// Around what's about to show. Not smaller while it's up: the state
    /// before may still be on its way out.
    private func fit(_ room: (plate: CGSize, words: CGSize)) {
        guard let panel else { return }
        var frame = HUDPlate.panel(plate: room.plate, words: room.words, on: screen)
        if panel.isVisible, screen.contains(panel.frame), frame.width < panel.frame.width || frame.height < panel.frame.height {
            frame = HUDPlate.panel(plate: room.plate, words: room.words, on: screen).union(
                CGRect(x: screen.midX - panel.frame.width / 2, y: frame.minY, width: panel.frame.width, height: panel.frame.height))
        }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// The visible frame of the screen you're typing on, not the one the
    /// pointer was left on.
    private static var current: CGRect {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.main ?? NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.screens.first
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 720)
    }
}

/// A borderless panel that can never become key: a click on an error's
/// action must not take the keyboard from the app you were typing in.
final class HUDPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        // The view draws the capsule's shadow; a window shadow would outline
        // the whole transparent frame.
        hasShadow = false
        ignoresMouseEvents = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// An error's action is one click, without a first click to focus.
final class HUDHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// What the overlay shows and how far each value has come. `shown` lags the
/// helper's state so no phase is a flicker; the springs and the filament
/// step once per frame and aren't observed.
@Observable
final class HUDModel {
    private(set) var shown = VoiceState.idle
    /// The frame loop runs while the panel is up.
    var animating = false
    /// Something is about to show (clickable, when an error offers a way
    /// out), and its exit has played.
    @ObservationIgnored private let present: (Bool) -> Void
    @ObservationIgnored private let gone: () -> Void

    init(present: @escaping (Bool) -> Void = { _ in }, gone: @escaping () -> Void = {}) {
        self.present = present
        self.gone = gone
    }

    @ObservationIgnored private var shownSince = Date()
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored var motion = HUDMotion()
    @ObservationIgnored var filament = Filament()
    @ObservationIgnored private var lastFrame: Date?
    /// The overlay is (or is coming) on screen; false once its exit played.
    @ObservationIgnored private var onScreen = false
    /// A label fading out keeps its words until it's gone.
    @ObservationIgnored private(set) var lastLabel: HUDLabel?
    @ObservationIgnored private var labelSize = CGSize.zero
    @ObservationIgnored private var words = HUDWords()
    /// Something to know about this take, until there are words.
    @ObservationIgnored private var note: String?
    @ObservationIgnored private var noteWidth = 0.0

    func reset() {
        pending?.cancel()
        shown = .idle
        animating = false
        onScreen = false
        motion = HUDMotion()
        filament = Filament()
        words = HUDWords()
        note = nil
    }

    /// The words heard so far; "" for a new take.
    func hear(_ text: String) {
        if text.isEmpty { words = HUDWords() } else {
            words.hear(text, room: HUDText.wordsRoom, space: HUDText.space, measure: HUDText.wordWidth)
        }
    }

    func say(_ note: String?) {
        self.note = note
        noteWidth = note.map(HUDText.wordWidth) ?? 0
    }

    /// The space the shown state needs on a screen this wide.
    func room(on width: Double) -> (plate: CGSize, words: CGSize) {
        if let label = HUDLabel.of(shown) { labelSize = HUDText.size(label, room: HUDPlate.labelRoom(screen: width)) }
        let plate = HUDPlate.size(shown.phase, label: HUDLabel.of(shown), labelSize: labelSize, right: HUDPlate.queue)
        return (plate ?? .zero, CGSize(width: HUDText.wordsRoom + 2 * HUDText.wordsInset.width,
                                       height: Double(HUDWords.rows) * HUDWords.lineHeight + 2 * HUDText.wordsInset.height))
    }

    /// Holds each phase for its minimum; a new take cuts in at once.
    func receive(_ incoming: VoiceState) {
        pending?.cancel()
        let wait = HUDPlate.delay(showing: incoming.phase, over: shown.phase,
                                      elapsed: Date().timeIntervalSince(shownSince))
        guard wait > 0 else { apply(incoming); return }
        pending = Task {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self.apply(incoming)
        }
    }

    /// Shows it now, whatever is up.
    func apply(_ next: VoiceState) {
        if next.phase != shown.phase { shownSince = Date() }
        shown = next
        if let label = HUDLabel.of(next) { lastLabel = label }
        if next.phase != .idle {
            if !onScreen {
                // Coming in from hidden: a point of light, small and soft,
                // and a thread at rest.
                onScreen = true
                motion = HUDMotion()
                filament = Filament()
                lastFrame = nil
            }
            animating = true
            present(next.phase == .error && next.action != nil)
        }
    }

    /// One frame at `date`: aims the springs at the shown state and steps
    /// them and the filament. Each date is stepped once, however often the
    /// view asks.
    func frame(at date: Date, level: Double, reduced: Bool) -> HUDFrame {
        let label = HUDLabel.of(shown)
        let live = shown.phase.isLive
        let queued = live ? shown.queued : 0
        let right = queued > 0 ? HUDPlate.queue : 0
        if lastFrame != date {
            let dt = min(lastFrame.map { date.timeIntervalSince($0) } ?? 0, 1.0 / 30)
            lastFrame = date
            filament.reduced = reduced
            filament.live = shown.phase == .recording
            filament.input = level
            filament.advance(dt)
            words.step(dt, reduced: reduced)
            motion.aim(shown.phase, labelled: label != nil,
                       size: HUDPlate.size(shown.phase, label: label, labelSize: labelSize, right: right),
                       words: live && (!words.isEmpty || (note != nil && shown.phase == .recording)))
            motion.step(dt, reduced: reduced, labelled: label != nil,
                        previewSize: ((words.isEmpty ? noteWidth : words.width) + 2 * HUDText.wordsInset.width,
                                      words.height + 2 * HUDText.wordsInset.height))
            if shown.phase == .idle && onScreen && motion.gone {
                onScreen = false
                DispatchQueue.main.async { self.gone() }
            }
        }
        return HUDFrame(phase: shown.phase, motion: motion, filament: filament, label: label ?? lastLabel,
                        labelSize: labelSize, action: shown.phase == .error ? shown.action : nil, queued: queued, right: right,
                        words: words, note: note, time: date.timeIntervalSinceReferenceDate)
    }
}

/// A frame's values, handed to the view.
struct HUDFrame {
    let phase: VoicePhase
    let motion: HUDMotion
    let filament: Filament
    let label: HUDLabel?
    let labelSize: CGSize
    /// Offered by an error: the plate is a button.
    let action: VoiceAction?
    let queued: Int
    let right: Double
    let words: HUDWords
    let note: String?
    let time: Double
}

/// Sizes of the overlay's words, measured with the fonts it draws them in.
enum HUDText {
    static let wordsRoom = 320.0
    static let wordsInset = CGSize(width: 14, height: 9)
    static let wordsRadius: CGFloat = 14
    private static let wordsFont = NSFont.systemFont(ofSize: TextSize.sm.rawValue)
    static let space = wordWidth(" ")
    private static var widths: [String: Double] = [:]

    /// Every preview re-reads the whole take: each word is measured once.
    static func wordWidth(_ word: String) -> Double {
        if let width = widths[word] { return width }
        if widths.count > 2000 { widths = [:] }
        let width = Double((word as NSString).size(withAttributes: [.font: wordsFont]).width)
        widths[word] = width
        return width
    }

    /// A label's size when it can be `room` wide at most, taken from the
    /// view that draws it.
    static func size(_ label: HUDLabel, room: Double) -> CGSize {
        let size = NSHostingController(rootView: HUDLabelView(label: label, palette: .dark))
            .sizeThatFits(in: CGSize(width: room, height: .greatestFiniteMagnitude))
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }
}
