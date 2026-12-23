import AppKit
import LowtideKit
import SwiftUI

/// The command bar's shortcut as settings rows: a recorder, and ⌘Space taken
/// from Spotlight or given back. On the Command bar page and in setup.
struct ShortcutRows: View {
    @Environment(\.palette) private var palette
    /// With a switch to do without the shortcut (not in setup).
    var switchable = false
    @Bindable private var settings = BarSettings.shared
    private var panel = CommandBarPanel.shared
    @State private var problem: String?

    init(switchable: Bool = false) { self.switchable = switchable }

    private var hotkey: Hotkey { settings.prefs.hotkey }
    private var taken: Bool { hotkey == .commandSpace }

    var body: some View {
        PrefsRow("Keyboard shortcut", hint: problem ?? panel.hotkeyProblem) {
            if hotkey != .defaultBar {
                IconButton("arrow.counterclockwise", help: "Back to \(Hotkey.defaultBar.label)") { choose(.defaultBar) }
                    .disabled(panel.changingSpotlight)
            }
            ShortcutRecorder(hotkey: hotkey, disabled: panel.changingSpotlight) { choose($0) } onProblem: { problem = $0 }
            if switchable { PrefsSwitch("Use the keyboard shortcut", isOn: $settings.prefs.hotkeyEnabled) }
        }
        .task { await panel.readSpotlight() }
        if let spotlight = panel.spotlight {
            PrefsRow(taken && !spotlight.enabled ? "⌘Space opens Lowtide" : "Use ⌘Space", hint: panel.spotlightNote ?? line(spotlight.enabled)) {
                if taken, !spotlight.enabled {
                    action("Give Back to Spotlight") { giveBack(.defaultBar) }
                } else {
                    action(spotlight.enabled ? "Replace Spotlight" : "Use It", take)
                }
            }
        }
    }

    private func line(_ spotlight: Bool) -> String? {
        if taken { return spotlight ? "Spotlight still answers it too" : "Spotlight gets it back whenever Lowtide quits" }
        return spotlight ? "Instead of Spotlight, until you give it back" : "Nothing else uses it"
    }

    private func action(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run)
            .buttonStyle(.lowtide(.secondary, size: .small))
            .disabled(panel.changingSpotlight)
    }

    private func choose(_ next: Hotkey) {
        problem = nil
        guard next != hotkey else { return }
        if next == .commandSpace {
            take()
        } else if taken, panel.spotlight?.enabled == false {
            giveBack(next)
        } else {
            settings.prefs.hotkey = next
        }
    }

    private func take() {
        problem = nil
        Task {
            do { try await panel.takeSpotlight() } catch { problem = error.localizedDescription }
        }
    }

    private func giveBack(_ next: Hotkey) {
        problem = nil
        Task {
            do { try await panel.giveBackSpotlight(next: next) } catch { problem = error.localizedDescription }
        }
    }
}

/// Click, press the keys, done. Esc keeps what it was. Records before the
/// app sees the keys, so they don't also run what they're bound to.
struct ShortcutRecorder: View {
    @Environment(\.palette) private var palette
    let hotkey: Hotkey
    var disabled = false
    let onChange: (Hotkey) -> Void
    var onProblem: (String?) -> Void = { _ in }
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            HStack(spacing: 3) {
                if recording {
                    Text("Press keys…").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                } else {
                    ForEach(Array(hotkey.glyphs.enumerated()), id: \.offset) { KeyCap(keys: $0.element) }
                }
            }
            .padding(.horizontal, Space.sm)
            .frame(minWidth: 96, minHeight: 28)
            .background(palette.fill.color, in: .rect(cornerRadius: Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Radius.md)
                .strokeBorder((recording ? palette.brand : palette.line).color, lineWidth: recording ? 1.5 : 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help("Click, then press the shortcut you want · Esc cancels")
        .accessibilityLabel("Shortcut \(hotkey.label)")
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        onProblem(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = event.keyCode, flags = event.modifierFlags
            // Local monitors run on the main thread.
            MainActor.assumeIsolated { record(code, flags) }
            return nil
        }
    }

    private func record(_ code: UInt16, _ flags: NSEvent.ModifierFlags) {
        if Int(code) == 53 { // Escape
            stop()
            return
        }
        guard let next = Hotkey(keyCode: code, flags: flags) else { return }
        if let problem = next.problem {
            onProblem(problem)
            return
        }
        stop()
        onChange(next)
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
