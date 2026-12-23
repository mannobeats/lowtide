import AppKit
import LowtideKit

/// The remote control `scripts/tour.sh` uses to walk one running test copy
/// through its pages without relaunching it or taking the keyboard away from
/// whoever is using the Mac. It only listens in a copy opened with `--page`.
///
/// Messages are the object of a distributed notification named
/// `dev.lowtide.stage.<pid>`: `page network/live`, `size 1280 820`,
/// `theme paper`, `privacy on`, `action <action id>`.
enum Stage {
    static func listenIfTesting() {
        guard ProcessInfo.processInfo.arguments.contains("--page") else { return }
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
