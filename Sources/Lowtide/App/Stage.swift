import AppKit
import LowtideKit

/// The remote control `scripts/tour.sh` uses to walk one running test copy
/// through its pages without relaunching it or taking the keyboard away from
/// whoever is using the Mac. It only listens in a copy opened with `--page`.
///
/// Messages are the object of a distributed notification named
/// `dev.lowtide.stage.<pid>`: `page network/live`, `size 1280 820`,
/// `theme paper`, `privacy on`, `action <action id>`, `icon hidden <key>`
/// (moves a menu bar icon), `icons <file>` (writes where each one is).
enum Stage {
    static let testing = ProcessInfo.processInfo.arguments.contains("--page")

    static func listenIfTesting() {
        guard testing else { return }
        let name = Notification.Name("dev.lowtide.stage.\(ProcessInfo.processInfo.processIdentifier)")
        DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { note in
            guard let message = note.object as? String else { return }
            MainActor.assumeIsolated { perform(message.split(separator: " ").map(String.init)) }
        }
    }

    private static func perform(_ words: [String]) {
        guard let verb = words.first else { return }
        let argument = words.dropFirst().joined(separator: " ")
        switch verb {
        case "page": Page(rawValue: argument).map { AppModel.shared.page = $0 }
        case "theme": ThemeStore.shared.choice = argument
        case "privacy": AppModel.shared.privacy = argument == "on"
        case "palette": AppModel.shared.paletteOpen = argument == "on"
        case "sidebar": AppModel.shared.sidebarHidden = argument == "off"
        case "action": ActionRegistry.all.first { $0.id == argument }?.run()
        case "icon":
            guard words.count > 2 else { return }
            let key = words[2...].joined(separator: " ")
            if words[1] == "open" { MenuBarManager.shared.open(key) }
            if let section = MenuBarSection(rawValue: words[1]) { MenuBarManager.shared.move(key, to: section, before: nil) }
        case "always": MenuBarManager.shared.prefs.always = argument == "on"
        case "icons":
            let lines = MenuBarManager.shared.entries.map { "\($0.section.rawValue)\t\(Int($0.item.x))\t\($0.key)" }
            let state = "reveal \(MenuBarManager.shared.reveal.rawValue) busy \(MenuBarManager.shared.busy) moving \(MenuBarManager.shared.moving ?? "-")"
            try? (lines + [state]).joined(separator: "\n").write(toFile: argument, atomically: true, encoding: .utf8)
        case "size":
            guard words.count == 3, let width = Double(words[1]), let height = Double(words[2]),
                  let window = NSApp.windows.first(where: WindowRouter.isMain) else { return }
            var frame = window.frame
            frame.origin.y += frame.height - height
            frame.size = CGSize(width: width, height: height)
            window.setFrame(frame, display: true)
        default: break
        }
    }
}
