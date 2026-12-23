import Darwin
import Foundation

/// What the shell says about itself in its output: where a prompt starts,
/// which command it runs and how that ended (OSC 133), and when the screen
/// is wiped. Reads the raw bytes a chunk at a time and keeps its place
/// between chunks, so a sequence cut in two is still found.
public struct ShellMarkScanner: Sendable {
    public enum Mark: Equatable, Sendable {
        /// `A`: a prompt starts at the cursor.
        case prompt
        /// `C`: a command starts printing; its text when the shell tells it.
        case command(String?)
        /// `D`: it ended, with its exit code when known.
        case finished(Int32?)
        /// The screen was wiped; `history` when the scrollback was too.
        case erased(history: Bool)
        /// OSC 9 or 777: a program asks for a notification.
        case notice(title: String?, body: String)
    }

    private enum State { case text, escape, csi, osc, oscEscape, skip, skipEscape }
    private var state = State.text
    private var payload: [UInt8] = []
    /// Longer than any command worth showing; past it the payload is dropped.
    static let limit = 16_384

    public init() {}

    /// The marks in `bytes`, each with the index just after its last byte.
    public mutating func scan(_ bytes: ArraySlice<UInt8>) -> [(end: Int, mark: Mark)] {
        var found: [(end: Int, mark: Mark)] = []
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            let count = buffer.count
            var i = 0
            while i < count {
                let byte = buffer[i]
                switch state {
                case .text:
                    // Plain output is most of it: jump to the next escape.
                    guard let next = memchr(base + i, 0x1b, count - i) else { return }
                    i = UnsafeRawPointer(base).distance(to: next)
                    state = .escape
                case .escape:
                    switch byte {
                    case UInt8(ascii: "["): state = .csi; payload.removeAll(keepingCapacity: true)
                    case UInt8(ascii: "]"): state = .osc; payload.removeAll(keepingCapacity: true)
                    case UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"): state = .skip
                    case 0x1b: break
                    default: state = .text
                    }
                case .csi:
                    if (0x40...0x7e).contains(byte) {
                        state = .text
                        if byte == UInt8(ascii: "J") {
                            if payload == [UInt8(ascii: "2")] { found.append((bytes.startIndex + i + 1, .erased(history: false))) }
                            if payload == [UInt8(ascii: "3")] { found.append((bytes.startIndex + i + 1, .erased(history: true))) }
                        }
                    } else if byte == 0x1b {
                        state = .escape
                    } else if payload.count < 32 {
                        payload.append(byte)
                    }
                case .osc:
                    if byte == 0x07 {
                        state = .text
                        if let mark = Self.parse(payload) { found.append((bytes.startIndex + i + 1, mark)) }
                    } else if byte == 0x1b {
                        state = .oscEscape
                    } else if payload.count < Self.limit {
                        payload.append(byte)
                        // Titles, links and images: nothing to read in them.
                        if payload.count == 4, !Self.wanted(payload) { state = .skip }
                    } else {
                        state = .skip
                    }
                case .oscEscape:
                    state = .text
                    if byte == UInt8(ascii: "\\") {
                        if let mark = Self.parse(payload) { found.append((bytes.startIndex + i + 1, mark)) }
                    } else {
                        // A new sequence cut the old one off: read this byte as its second.
                        state = .escape
                        continue
                    }
                case .skip:
                    if byte == 0x07 { state = .text } else if byte == 0x1b { state = .skipEscape }
                case .skipEscape:
                    if byte == UInt8(ascii: "\\") { state = .text } else {
                        state = .escape
                        continue
                    }
                }
                i += 1
            }
        }
        return found
    }

    private static func wanted(_ head: [UInt8]) -> Bool {
        head.starts(with: Array("133;".utf8)) || head.starts(with: Array("777;".utf8)) || head.starts(with: Array("9;".utf8))
    }

    static func parse(_ payload: [UInt8]) -> Mark? {
        let text = String(decoding: payload, as: UTF8.self)
        if text.hasPrefix("133;") {
            let fields = text.dropFirst(4).split(separator: ";", omittingEmptySubsequences: false)
            switch fields.first {
            case "A", "N":
                // Right and continuation prompts belong to the one before.
                return fields.contains("k=r") || fields.contains("k=c") || fields.contains("k=s") ? nil : .prompt
            case "C":
                let encoded = fields.dropFirst().first { $0.hasPrefix("cmdline_url=") }?.dropFirst("cmdline_url=".count)
                let command = encoded.flatMap { String($0).removingPercentEncoding }
                return .command(command.flatMap { $0.isEmpty ? nil : $0 })
            case "D":
                return .finished(fields.dropFirst().first.flatMap { Int32($0) })
            default:
                return nil
            }
        }
        if text.hasPrefix("9;") {
            let body = String(text.dropFirst(2))
            // `9;4;…` is a progress bar, `9;9;…` a folder (ConEmu's numbering).
            if let first = body.split(separator: ";", omittingEmptySubsequences: false).first, body.contains(";"),
               first.allSatisfy(\.isNumber) { return nil }
            return body.isEmpty ? nil : .notice(title: nil, body: body)
        }
        if text.hasPrefix("777;notify;") {
            let parts = text.dropFirst("777;notify;".count).split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            let body = parts.count > 1 ? String(parts[1]) : ""
            let title = parts.first.map(String.init) ?? ""
            return title.isEmpty && body.isEmpty ? nil : .notice(title: body.isEmpty ? nil : title, body: body.isEmpty ? title : body)
        }
        return nil
    }
}

/// The few lines that make zsh say what it runs, so a pane can mark each
/// command, time it and show how it ended. Nothing of the person's is
/// changed: zsh reads this folder's `.zshenv` first, which hands straight
/// back to their own files. Other shells are left alone.
public enum ShellIntegration {
    static let script = #"""
    # Written by Lowtide before each terminal starts. Your own files are used
    # right after; turn this off in Terminal settings (Mark commands).
    if [[ -n "${LOWTIDE_ZDOTDIR+x}" ]]; then
      'builtin' 'export' ZDOTDIR="$LOWTIDE_ZDOTDIR"
      'builtin' 'unset' 'LOWTIDE_ZDOTDIR'
    else
      'builtin' 'unset' 'ZDOTDIR'
    fi

    if [[ -o interactive && -n "${TTY-}" && -w "${TTY-}" ]]; then
      _lowtide_encode() {
        'builtin' 'emulate' '-L' 'zsh' '-o' 'no_multibyte' '-o' 'extended_glob'
        'builtin' 'typeset' '-g' _lowtide_encoded="${1//(#m)[^a-zA-Z0-9\/._~-]/%${(l:2::0:)$(([##16]#MATCH))}}"
      }
      _lowtide_preexec() {
        'builtin' 'emulate' '-L' 'zsh'
        'builtin' 'typeset' '-g' _lowtide_ran=1
        _lowtide_encode "${1[1,2000]}"
        'builtin' 'print' '-rn' '--' $'\e]133;C;cmdline_url='"$_lowtide_encoded"$'\a' >"$TTY"
      } 2>/dev/null
      _lowtide_precmd() {
        'builtin' 'local' '-i' code=$?
        'builtin' 'emulate' '-L' 'zsh'
        if [[ -n "${_lowtide_ran-}" ]]; then
          'builtin' 'print' '-rn' '--' $'\e]133;D;'"$code"$'\a' >"$TTY"
          'builtin' 'unset' '_lowtide_ran'
        fi
        _lowtide_encode "$PWD"
        'builtin' 'print' '-rn' '--' $'\e]7;file://'"$HOST$_lowtide_encoded"$'\a\e]133;A\a' >"$TTY"
        # Last, so what other hooks print stays above the prompt's mark.
        if [[ "${precmd_functions[-1]-}" != _lowtide_precmd ]]; then
          precmd_functions=(${precmd_functions:#_lowtide_precmd} _lowtide_precmd)
        fi
      } 2>/dev/null
      'builtin' 'typeset' '-ga' precmd_functions preexec_functions
      precmd_functions+=(_lowtide_precmd)
      preexec_functions+=(_lowtide_preexec)
    fi

    if [[ -r "${ZDOTDIR-$HOME}/.zshenv" ]]; then
      'builtin' 'source' '--' "${ZDOTDIR-$HOME}/.zshenv"
    fi
    """#

    /// The variables that switch it on for `shell`, writing the file when it
    /// is missing or old. Empty (the shell then starts as always) for other
    /// shells and when the file can't be written.
    public static func environment(shell: String, current: [String: String],
                                   folder: URL = Paths.data.appending(path: "shell/zsh")) -> [String: String] {
        guard (shell as NSString).lastPathComponent == "zsh" else { return [:] }
        let file = folder.appending(path: ".zshenv")
        if (try? String(contentsOf: file, encoding: .utf8)) != script {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? script.write(to: file, atomically: true, encoding: .utf8)) != nil else { return [:] }
        }
        var env = ["ZDOTDIR": folder.path]
        if let own = current["ZDOTDIR"], own != folder.path { env["LOWTIDE_ZDOTDIR"] = own }
        return env
    }
}

/// The folder in an OSC 7 report (`file://host/path`), when it is on this Mac.
/// A shell on another machine reports its own folders through the same
/// terminal; those are not ours to open.
public enum ShellFolder {
    public static func local(_ report: String, names: Set<String> = ownNames) -> String? {
        guard report.contains("://") else { return report.hasPrefix("/") ? report : nil }
        guard report.hasPrefix("file://") || report.hasPrefix("kitty-shell-cwd://") else { return nil }
        let rest = report[report.range(of: "://")!.upperBound...]
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let host = rest[..<slash].lowercased()
        let path = String(rest[slash...])
        guard host.isEmpty || host == "localhost" || names.contains(host) || names.contains(short(host)) else { return nil }
        return path.removingPercentEncoding ?? path
    }

    static func short(_ host: String) -> String { host.split(separator: ".").first.map(String.init) ?? host }

    /// The names this Mac goes by. macOS changes them with the network
    /// (`name.local`, `name.lan`), so the first label is enough.
    public static var ownNames: Set<String> {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return [] }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).lowercased()
        return [name, short(name)]
    }
}
