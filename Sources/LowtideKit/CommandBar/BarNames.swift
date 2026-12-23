import Foundation

/// A saved row's name and where it's from, read off its key alone: for a
/// pin, a name or a hidden row whose own row isn't there right now (an app
/// that was removed, a control this Mac doesn't have).
public enum BarNames {
    public static func describe(_ key: String) -> (name: String, from: String) {
        func rest(_ prefix: String) -> String? { key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil }
        if let page = rest("lowtide.page:") {
            let parts = page.split(separator: "/").map { words(String($0)) }
            return (parts.last ?? "Page", parts.count > 1 ? "Lowtide · \(parts[0])" : "Lowtide")
        }
        if let action = rest("lowtide.action:") { return (words(action), "Lowtide") }
        if rest("lowtide.ssh:") != nil { return ("A removed host", "Hosts") }
        if rest("lowtide.ask") != nil { return ("Ask about this Mac", "Lowtide") }
        if let source = rest("ext.") {
            return (BarSource(rawValue: source).flatMap(BarExtension.of)?.name ?? words(source), "Extensions")
        }
        if let bundle = rest("app.bundle.") { return (words(bundle.split(separator: ".").last.map(String.init) ?? bundle), "App") }
        if let path = rest("app.") { return ((path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""), "App") }
        if let char = rest("emoji.") { return (char, "Emoji") }
        if let path = rest("folder.") { return ((path as NSString).lastPathComponent, "Folders") }
        if rest("link.") != nil { return ("A removed shortcut", "Your shortcuts") }
        if let output = rest("tools.output.") { return ("Play sound through \(output)", "Tools") }
        if let tool = rest("tools.") { return (words(tool), "Tools") }
        if let action = rest("action.") { return (words(action), "System") }
        if let answer = rest("answer.") { return (words(answer), "Answers") }
        if let pane = rest("macsettings.") {
            return (words(pane.split(separator: ".").last.map(String.init) ?? pane), "System Settings")
        }
        return (words(key.split(separator: ".").last.map(String.init) ?? key), "")
    }

    /// "emptyTrash" → "Empty trash", "command-bar" → "Command bar".
    static func words(_ raw: String) -> String {
        var out = ""
        for ch in raw {
            if "-_.:/".contains(ch) { out += " "; continue }
            if ch.isUppercase, let last = out.last, last.isLowercase { out += " " + ch.lowercased(); continue }
            out.append(ch)
        }
        return out.prefix(1).uppercased() + out.dropFirst()
    }
}
