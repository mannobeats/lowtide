import Darwin
import Foundation
import Testing
@testable import LowtideKit

@Suite struct TerminalMarksTests {
    typealias Mark = ShellMarkScanner.Mark
    typealias Place = CommandTracker.Place

    func scan(_ chunks: String...) -> [Mark] {
        var scanner = ShellMarkScanner()
        return chunks.flatMap { scanner.scan(Array($0.utf8)[...]).map(\.mark) }
    }

    // MARK: Scanner

    @Test func findsMarksAndWhereTheyEnd() {
        var scanner = ShellMarkScanner()
        let text = "ls\r\n\u{1b}]133;C;cmdline_url=ls%20-la\u{07}file\r\n\u{1b}]133;D;2\u{1b}\\\u{1b}]133;A\u{07}% "
        let bytes = Array(text.utf8)
        let found = scanner.scan(bytes[...])
        #expect(found.map(\.mark) == [.command("ls -la"), .finished(2), .prompt])
        #expect(String(decoding: bytes[found[0].end...], as: UTF8.self).hasPrefix("file"))
        #expect(String(decoding: bytes[found[2].end...], as: UTF8.self) == "% ")
        // Slices keep their own indices.
        var second = ShellMarkScanner()
        #expect(second.scan(bytes[4...]).map(\.end) == found.map(\.end))
    }

    @Test func aMarkCutAnywhereIsStillFound() {
        let text = "x\u{1b}]133;D;1\u{1b}\\y\u{1b}[2Jz"
        let bytes = Array(text.utf8)
        for cut in 1..<bytes.count {
            var scanner = ShellMarkScanner()
            let marks = (scanner.scan(bytes[..<cut]) + scanner.scan(bytes[cut...])).map(\.mark)
            #expect(marks == [.finished(1), .erased(history: false)], "cut at \(cut)")
        }
    }

    @Test func otherSequencesAreLeftAlone() {
        #expect(scan("\u{1b}]0;a title\u{07}\u{1b}[31mred\u{1b}[0m\u{1b}]8;;https://a.b\u{1b}\\x\u{1b}]8;;\u{1b}\\") == [])
        #expect(scan("\u{1b}P133;A\u{1b}\\") == [])
        #expect(scan("\u{1b}]133;A;k=r\u{07}\u{1b}]133;A;k=i\u{07}") == [.prompt])
        #expect(scan("\u{1b}[J\u{1b}[0J\u{1b}[K\u{1b}[3J") == [.erased(history: true)])
        // A sequence that never ends gives way to the next one.
        #expect(scan("\u{1b}]133;A\u{1b}[2J") == [.erased(history: false)])
    }

    @Test func readsNotifications() {
        #expect(scan("\u{1b}]9;Build done\u{07}") == [.notice(title: nil, body: "Build done")])
        #expect(scan("\u{1b}]9;4;1;50\u{07}") == [])
        #expect(scan("\u{1b}]777;notify;Tests;All passed\u{07}") == [.notice(title: "Tests", body: "All passed")])
    }

    // MARK: Tracker

    func at(_ row: Int, top: Int = 0, oldest: Int = 0, alternate: Bool = false) -> Place {
        Place(row: row, oldest: oldest, top: top, alternate: alternate)
    }

    @Test func aCommandHasItsRowsTimeAndCode() {
        var tracker = CommandTracker()
        let start = Date(timeIntervalSince1970: 100)
        tracker.apply(.prompt, at: at(3))
        tracker.apply(.command("make"), at: at(4), date: start)
        #expect(tracker.running?.command == "make")
        let change = tracker.apply(.finished(2), at: at(9), date: start + 5)
        let block = tracker.blocks[0]
        #expect(change == .finished(block))
        #expect(block.rows == .init(prompt: 3, output: 4, end: 9))
        #expect(block.failed && block.duration() == 5)
        #expect(tracker.running == nil && tracker.latest == block)
    }

    @Test func stoppingByHandIsNotAFailure() {
        var tracker = CommandTracker()
        tracker.apply(.command("sleep 9"), at: at(1))
        tracker.apply(.finished(130), at: at(2))
        #expect(!tracker.blocks[0].failed)
    }

    @Test func clearForgetsTheBlocksItWiped() {
        var tracker = CommandTracker()
        for row in stride(from: 0, to: 20, by: 2) {
            tracker.apply(.prompt, at: at(row))
            tracker.apply(.command("a"), at: at(row + 1))
            tracker.apply(.finished(0), at: at(row + 2))
        }
        // ⌃L with the live screen starting at row 10: what is above stays.
        tracker.apply(.prompt, at: at(20, top: 10))
        tracker.apply(.erased(history: false), at: at(10, top: 10))
        #expect(tracker.blocks.allSatisfy { $0.rows!.prompt < 10 } && tracker.blocks.count == 5)
        #expect(tracker.prompt == 10)
        // `clear`: a command that wipes the history while it runs.
        tracker.apply(.command("clear"), at: at(11, top: 10))
        tracker.apply(.erased(history: true), at: at(0))
        #expect(tracker.blocks.map(\.command) == ["clear"])
        guard case .finished(let done) = tracker.apply(.finished(0), at: at(0)) else { Issue.record("clear never ended"); return }
        #expect(done.rows == nil && tracker.blocks.isEmpty)
    }

    @Test func fullScreenProgramsDontMoveBlocks() {
        var tracker = CommandTracker()
        tracker.apply(.prompt, at: at(0))
        tracker.apply(.command("ls"), at: at(1))
        tracker.apply(.finished(0), at: at(2))
        tracker.apply(.command("vim"), at: at(3))
        tracker.apply(.erased(history: false), at: at(0, alternate: true))
        #expect(tracker.blocks.count == 2)
    }

    @Test func rowsThatLeftTheScrollbackAreDropped() {
        var tracker = CommandTracker()
        tracker.apply(.command("old"), at: at(1))
        tracker.apply(.finished(0), at: at(2))
        tracker.apply(.command("new"), at: at(900, top: 890, oldest: 500))
        #expect(tracker.blocks.map(\.command) == ["new"])
    }

    @Test func blocksAreFoundAgainAfterAResize() {
        var tracker = CommandTracker()
        tracker.apply(.prompt, at: at(0))
        tracker.apply(.command("ls"), at: at(1), anchor: ["~ % ls"])
        tracker.apply(.finished(0), at: at(3))
        tracker.apply(.prompt, at: at(3))
        tracker.apply(.command("ls"), at: at(4), anchor: ["~ % ls"])
        tracker.apply(.finished(1), at: at(6))
        tracker.apply(.prompt, at: at(6))
        // Narrower: the first listing now takes four rows.
        tracker.reanchor([(0, "~ %   ls"), (1, "a long line that wraps"), (5, "~ % ls"), (6, "b"), (7, "c"), (8, "~ %")], columns: 20, bottom: 8)
        #expect(tracker.blocks.map(\.rows) == [.init(prompt: 0, output: 1, end: 5), .init(prompt: 5, output: 6, end: 8)])
        // The waiting prompt is known again: a command long enough to wrap
        // is marked where it starts, not on its second row.
        #expect(tracker.prompt == 8)
        tracker.apply(.command("echo a long one"), at: .init(row: 10, columns: 20), anchor: ["~ % echo a long one"])
        #expect(tracker.blocks.last?.rows?.prompt == 8)
        tracker.apply(.finished(0), at: .init(row: 11, columns: 20))
        tracker.reanchor([(0, "nothing like it")], columns: 10, bottom: 1)
        #expect(tracker.blocks.isEmpty)
    }

    @Test func exitEndsItsOwnCommand() {
        var tracker = CommandTracker()
        tracker.apply(.prompt, at: at(0))
        tracker.apply(.command("exit 3"), at: at(1))
        tracker.shellEnded(3, row: 1)
        #expect(tracker.running == nil)
        #expect(tracker.latest?.exitCode == 3)
    }

    // MARK: The shell itself

    /// Runs zsh on a real pseudo-terminal with the integration on.
    func zsh(home: URL, extra: [String: String] = [:], _ input: String) throws -> (output: String, marks: [Mark]) {
        var env = ["HOME": home.path, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "LANG": "en_US.UTF-8"]
        env.merge(extra) { _, new in new }
        let on = ShellIntegration.environment(shell: "/bin/zsh", current: env, folder: home.appending(path: "app/zsh"))
        #expect(on["ZDOTDIR"] == home.appending(path: "app/zsh").path)
        env.merge(on) { _, new in new }
        var primary: Int32 = 0, secondary: Int32 = 0
        var size = winsize(ws_row: 40, ws_col: 200, ws_xpixel: 0, ws_ypixel: 0)
        #expect(openpty(&primary, &secondary, nil, nil, &size) == 0)
        let tty = FileHandle(fileDescriptor: secondary, closeOnDealloc: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-il"]
        process.environment = env
        process.currentDirectoryURL = home
        process.standardInput = tty
        process.standardOutput = tty
        process.standardError = tty
        try process.run()
        var bytes: [UInt8] = []
        _ = fcntl(primary, F_SETFL, O_NONBLOCK)
        let data = Array(input.utf8)
        var sent = false
        let deadline = Date.now + 40
        while Date.now < deadline {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let n = read(primary, &buffer, buffer.count)
            if n > 0 { bytes += buffer[..<n] } else {
                if !process.isRunning { break }
                usleep(20_000)
            }
            if !sent, String(decoding: bytes, as: UTF8.self).contains("133;A") {
                sent = true
                _ = data.withUnsafeBytes { write(primary, $0.baseAddress, $0.count) }
            }
        }
        if process.isRunning { process.terminate() }
        close(primary)
        var scanner = ShellMarkScanner()
        return (String(decoding: bytes, as: UTF8.self), scanner.scan(bytes[...]).map(\.mark).filter { if case .erased = $0 { false } else { true } })
    }

    func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appending(path: "lowtide-zsh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home.resolvingSymlinksInPath()
    }

    @Test func zshMarksWhatItRuns() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try "export FROM_ZSHENV=1\n".write(to: home.appending(path: ".zshenv"), atomically: true, encoding: .utf8)
        // A setup that prints, sets its own hooks and an alias over a builtin.
        try """
        alias print='echo no'
        setopt nounset
        precmd() { : }
        my_hook() { true }
        precmd_functions+=(my_hook)
        PROMPT='$ '
        """.write(to: home.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        let run = try zsh(home: home, "echo $FROM_ZSHENV-${ZDOTDIR-none}-é\n(exit 3)\n\nexit\n")
        #expect(run.output.contains("1-none-é"), "\(run.output)")
        let commands = run.marks.filter { $0 != .prompt }
        #expect(commands == [.command("echo $FROM_ZSHENV-${ZDOTDIR-none}-é"), .finished(0), .command("(exit 3)"), .finished(3),
                             .command("exit")], "\(run.output.debugDescription)")
        #expect(run.output.contains("\u{1b}]7;file://"))
    }

    @Test func zshKeepsItsOwnFolder() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let own = home.appending(path: "dots dir")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try "PROMPT='$ '\nMINE=yes\n".write(to: own.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        let run = try zsh(home: home, extra: ["ZDOTDIR": own.path], "echo \"$MINE $ZDOTDIR ${LOWTIDE_ZDOTDIR-gone}\"\nexit\n")
        #expect(run.output.contains("yes \(own.path) gone"), "\(run.output)")
    }

    @Test func otherShellsAreLeftAlone() {
        #expect(ShellIntegration.environment(shell: "/bin/bash", current: [:]).isEmpty)
        #expect(ShellIntegration.environment(shell: "/opt/homebrew/bin/fish", current: [:]).isEmpty)
    }

    // MARK: Folders

    @Test func aRemoteShellsFolderIsNotOurs() {
        let names: Set<String> = ["studio.local", "studio"]
        #expect(ShellFolder.local("file://studio.local/Users/me/a%20b", names: names) == "/Users/me/a b")
        #expect(ShellFolder.local("file://studio.lan/tmp", names: names) == "/tmp")
        #expect(ShellFolder.local("file:///tmp", names: names) == "/tmp")
        #expect(ShellFolder.local("file://web-1/var/www", names: names) == nil)
        #expect(ShellFolder.local("https://studio/x", names: names) == nil)
        #expect(ShellFolder.local("/tmp", names: names) == "/tmp")
    }

    // MARK: Replies

    @Test func theTerminalsOwnAnswersAreNotTyping() {
        for reply in ["\u{1b}[12;40R", "\u{1b}[?65;1;9c", "\u{1b}[>65;20;1c", "\u{1b}[0n", "\u{1b}[?2026;2$y", "\u{1b}[I", "\u{1b}[O",
                      "\u{1b}[<0;12;3M", "\u{1b}[<0;12;3m", "\u{1b}]11;rgb:1010/1111/1212\u{1b}\\", "\u{1b}P>|Lowtide\u{1b}\\",
                      "\u{1b}[?1u", "\u{1b}]10;rgb:ff/ff/ff\u{07}\u{1b}[1;1R"] {
            #expect(InputLine.isReply(reply), "\(reply.debugDescription)")
        }
        for key in ["a", "\r", "\u{1b}", "\u{1b}[A", "\u{1b}OA", "\u{1b}[1;5D", "\u{1b}[3~", "\u{1b}b", "\t", "\u{1b}[H", "\u{1b}[200~x\u{1b}[201~"] {
            #expect(!InputLine.isReply(key), "\(key.debugDescription)")
        }
    }

    /// The bug this guards: one answer to a prompt theme's question and the
    /// line stopped being followed until Return.
    @Test func anAnswerLeavesTheLineBeingTyped() {
        var line = InputLine()
        _ = line.feed("g")
        #expect(line.feed("\u{1b}[12;40R") == .ignored)
        _ = line.feed("it")
        #expect(line.text == "git" && !line.unknown)
    }

    // MARK: Git

    @Test func readsAStatus() {
        let glance = GitGlance.parse("# branch.oid 0123456789\n# branch.head next\n# branch.upstream origin/next\n# branch.ab +2 -1\n1 .M N... 100644 100644 100644 a b file\n? new\n")
        #expect(glance == GitGlance(branch: "next", changed: 2, ahead: 2, behind: 1))
        #expect(GitGlance.parse("# branch.oid 0123456789\n# branch.head (detached)\n")?.branch == "0123456")
        #expect(GitGlance.parse("") == nil)
    }

    // MARK: Privacy

    func covered(_ rows: [CellMask.Row], terms: [String] = []) -> [String] {
        var mask = CellMask(terms: terms)
        return mask.spans(rows).map { span in rows[span.row].cells[span.columns].joined() }
    }

    @Test func coversWhatNamesTheOwner() {
        #expect(covered([.init("ada@studio ~ % ssh 10.0.0.7")]) == ["ada@studio", "10.0.0.7"])
        #expect(covered([.init("/Users/ada/code/app")]) == ["ada"])
        #expect(covered([.init("deploying to Web-One now")], terms: ["web-one"]) == ["Web-One"])
        #expect(covered([.init("total 48  12:30:01  v1.2.3")]) == [])
    }

    @Test func coversAnAddressCutByTheEdgeAndWideCells() {
        #expect(covered([.init("host 192.168."), .init("1.20 up", wrapped: true)]) == ["192.168.", "1.20"])
        // 日 takes two cells: the address after it starts at column 3.
        var mask = CellMask(terms: [])
        #expect(mask.spans([.init(cells: ["日", "", " "] + "10.1.2.3".map(String.init))]) == [.init(row: 0, columns: 3..<11)])
    }

    // MARK: Names and links

    @Test func aTabSaysWhatRuns() {
        #expect(CommandName.program("sudo FOO=1 /usr/bin/vim x") == "vim")
        #expect(CommandName.program("NODE_ENV=dev pnpm run dev | tee log") == "pnpm")
        #expect(CommandName.program("") == nil)
        #expect(CommandName.short("pnpm run dev --host 0.0.0.0") == "pnpm run dev")
        #expect(CommandName.short("vim ~/code/app/notes.md") == "vim notes.md")
        #expect(CommandName.short("ssh -p 2222 web") == "ssh web")
        #expect(CommandName.short("echo 'a | b' && ls") == "echo a | b")
        #expect(CommandName.short(String(repeating: "x", count: 60)).count == 28)
    }

    @Test func findsTheLinkUnderThePointer() {
        let row = "see (https://example.com/a_(b)). or ./src/main.swift:12 日 README.md".map(String.init)
        func at(_ needle: String) -> String? {
            let text = row.joined()
            let index = text.distance(from: text.startIndex, to: text.range(of: needle)!.lowerBound)
            return LinkFinder.link(in: row, at: index)
        }
        #expect(at("example") == "https://example.com/a_(b)")
        #expect(at("main.swift") == "./src/main.swift")
        #expect(at("README") == "README.md")
        #expect(at("see") == nil)
        #expect(LinkFinder.link(in: row, at: 900) == nil)
    }
}
