import AppKit
import LowtideKit
import SwiftUI

/// An app's icon from Finder, in its rounded tile.
struct AppsIcon: View {
    let path: String
    var size: CGFloat = 32
    var body: some View { FileIcon(path: path, size: size) }
}

/// `1.2 → 1.3`, in mono.
struct AppsVersionStep: View {
    @Environment(\.palette) private var palette
    let from: String
    let to: String

    var body: some View {
        HStack(spacing: 4) {
            Text(from).foregroundStyle(palette.ink3.color).lineLimit(1)
            Image(systemName: "arrow.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(palette.ink4.color)
                .accessibilityLabel("to")
            Text(to).foregroundStyle(palette.ink.color).lineLimit(1)
        }
        .font(.mono(.xxs))
        .monospacedDigit()
    }
}

/// `Firefox, Slack and Zoom`, `Firefox, Slack, Zoom and 2 more`.
func appsNames(_ names: [String]) -> String {
    let shown = Array(names.prefix(3))
    let more = names.count - shown.count
    if more > 0 { return "\(shown.joined(separator: ", ")) and \(more) more" }
    guard shown.count > 1 else { return shown.first ?? "" }
    return shown.dropLast().joined(separator: ", ") + " and " + shown.last!
}

/// `Opened 3 days ago`; for an app that left no trace of running, when it
/// came to the Mac.
func appsLastOpened(_ app: InstalledApp) -> String? {
    if let used = app.lastUsed { return "Opened \(LowtideFormat.ago(used))" }
    return app.added.map { "Added \(LowtideFormat.ago($0))" }
}

/// Add-ons' own icon files, read once.
enum AddonIcons {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(_ path: String) -> NSImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit.isValid ? hit : nil }
        // An unreadable one is remembered too: rows ask on every redraw.
        let image = NSImage(contentsOfFile: path) ?? NSImage()
        cache.setObject(image, forKey: path as NSString)
        return image.isValid ? image : nil
    }
}
