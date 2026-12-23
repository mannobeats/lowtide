import Foundation

/// A command line in a word or two, for a tab.
public enum CommandName {
    /// The program a line starts: `sudo FOO=1 /usr/bin/vim x` → `vim`.
    public static func program(_ command: String) -> String? {
        words(command).first.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The program and what it does: `pnpm run dev --host` → `pnpm run dev`,
    /// `vim notes.md` → `vim notes.md`, `ssh -p 22 web` → `ssh web`.
    public static func short(_ command: String, limit: Int = 28) -> String {
        let words = words(command)
        guard let first = program(command) else { return clip(command.trimmingCharacters(in: .whitespacesAndNewlines), limit) }
        var name = first
        var skip = false
        for word in words.dropFirst() {
            if skip { skip = false; continue }
            if word.hasPrefix("-") {
                // `-p 22`: a short option alone usually takes the next word.
                skip = word.count == 2 && first == "ssh"
                continue
            }
            let part = word.contains("/") ? (word as NSString).lastPathComponent : word
            guard name.count + part.count + 1 <= limit else { break }
            name += " " + part
            if name.split(separator: " ").count == 3 { break }
        }
        return clip(name, limit)
    }

    /// The whole line on one row, cut at a length that fits beside other things.
    public static func clipped(_ command: String, limit: Int = 48) -> String {
        clip(command.split(whereSeparator: \.isNewline).joined(separator: " ⏎ "), limit)
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : text.prefix(limit - 1) + "…"
    }

    /// The first simple command's words, without `sudo`, `env` and settings.
    static func words(_ command: String) -> [String] {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
        var words = TerminalIntelligence.parseLine(firstCommand(line) + " ").words
        while let first = words.first, words.count > 1, ["sudo", "env", "time", "nohup", "exec", "command", "caffeinate"].contains(first) {
            words.removeFirst()
            while let next = words.first, words.count > 1, next.hasPrefix("-") || next.contains("=") { words.removeFirst() }
        }
        return words
    }

    /// Up to the first pipe, `&&`, `;` or newline outside quotes.
    private static func firstCommand(_ line: String) -> String {
        var quote: Character?
        var escaped = false
        for index in line.indices {
            let c = line[index]
            if escaped { escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if let open = quote { if c == open { quote = nil }; continue }
            if c == "'" || c == "\"" { quote = c; continue }
            if "|;&\n".contains(c), index > line.startIndex { return String(line[..<index]) }
        }
        return line
    }
}

/// The web address or file path under a cell of a terminal row.
public enum LinkFinder {
    static let url = try! NSRegularExpression(pattern: #"(?:https?|file|ftp)://[^\s<>"'`|]+|mailto:[^\s<>"'`|]+"#)
    static let path = try! NSRegularExpression(pattern: #"(?:~|\.{1,2})?/[^\s<>"'`|:()]+|[\w.@+-]+/[^\s<>"'`|:()]+|[\w@+-][\w.@+-]*\.\w{1,8}"#)

    public static func link(in cells: [String], at column: Int) -> String? {
        guard cells.indices.contains(column) else { return nil }
        let text = cells.joined()
        let offset = cells[..<column].reduce(0) { $0 + $1.utf16.count }
        for pattern in [url, path] {
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) where NSLocationInRange(offset, match.range) {
                return trim((text as NSString).substring(with: match.range))
            }
        }
        return nil
    }

    /// The sentence's own full stop, or a bracket opened before the link, isn't part of it.
    static func trim(_ link: String) -> String {
        var link = link
        while let last = link.last {
            if ".,;:!?".contains(last) { link.removeLast(); continue }
            if last == ")", link.filter({ $0 == "(" }).count < link.filter({ $0 == ")" }).count { link.removeLast(); continue }
            if last == "]", link.filter({ $0 == "[" }).count < link.filter({ $0 == "]" }).count { link.removeLast(); continue }
            break
        }
        return link
    }
}

extension CommandName {
    /// A tab's title at a length that fits: the ends say most, so the middle goes.
    public static func fit(_ title: String, limit: Int = 30) -> String {
        guard title.count > limit else { return title }
        let tail = limit / 3
        return title.prefix(limit - tail - 1).trimmingCharacters(in: .whitespaces) + "…" + title.suffix(tail).trimmingCharacters(in: .whitespaces)
    }
}
