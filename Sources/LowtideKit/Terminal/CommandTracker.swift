import Foundation

/// A command run in a terminal: what, where it stands in the scrollback,
/// how long it took and how it ended.
public struct CommandBlock: Identifiable, Equatable, Sendable {
    /// Rows by their number since the terminal opened, so they stay put
    /// while the output scrolls.
    public struct Rows: Equatable, Sendable {
        public var prompt: Int
        public var output: Int
        /// The row after the last one printed; nil while it runs.
        public var end: Int?
    }

    public let id: Int
    public var command: String?
    /// Nil once its lines were wiped from the screen.
    public var rows: Rows?
    public var started: Date
    public var ended: Date?
    public var exitCode: Int32?
    /// The prompt's text, to find the block again after a resize.
    var anchor: [String] = []

    public init(id: Int = 0, command: String?, rows: Rows? = nil, started: Date, ended: Date? = nil, exitCode: Int32? = nil) {
        self.id = id
        self.command = command
        self.rows = rows
        self.started = started
        self.ended = ended
        self.exitCode = exitCode
    }

    public var running: Bool { ended == nil }
    /// Ended badly. A command stopped by hand (⌃C, ⌃Z, a closed pipe) didn't fail.
    public var failed: Bool { exitCode.map { $0 != 0 && ![130, 141, 146, 147, 148].contains($0) } ?? false }
    public func duration(now: Date = .now) -> TimeInterval { max(0, (ended ?? now).timeIntervalSince(started)) }
}

/// The commands of one terminal, from the marks in its output.
public struct CommandTracker: Equatable, Sendable {
    /// Where the terminal stood right after a mark was drawn.
    public struct Place: Equatable, Sendable {
        /// The cursor's row.
        public var row: Int
        /// The oldest row still kept, and the first row of the live screen.
        public var oldest: Int
        public var top: Int
        public var columns: Int
        /// A full-screen program is drawing: marks and wipes there aren't ours.
        public var alternate: Bool

        public init(row: Int, oldest: Int = 0, top: Int = 0, columns: Int = 80, alternate: Bool = false) {
            self.row = row
            self.oldest = oldest
            self.top = top
            self.columns = columns
            self.alternate = alternate
        }
    }

    public enum Change: Equatable, Sendable { case started(CommandBlock), finished(CommandBlock) }

    public private(set) var blocks: [CommandBlock] = []
    /// The row of the prompt now waiting for input.
    public private(set) var prompt: Int?
    /// The shell marks its commands, so nothing has to be guessed.
    public private(set) var active = false
    private var nextID = 1
    private var last: Place?
    static let limit = 500

    public init() {}

    public var running: CommandBlock? { blocks.last.flatMap { $0.running ? $0 : nil } }
    public var latest: CommandBlock? { blocks.last { !$0.running } }

    @discardableResult
    public mutating func apply(_ mark: ShellMarkScanner.Mark, at place: Place, anchor: [String] = [], date: Date = .now) -> Change? {
        if place.alternate, !isEnd(mark) { return nil }
        // The live screen only moves down; higher up again means the
        // scrollback was cleared under the blocks.
        if let last, last.columns == place.columns, place.top < last.top || place.oldest < last.oldest { forgetRows(from: 0) }
        last = place
        if let first = blocks.first?.rows?.prompt, first < place.oldest {
            blocks.removeAll { !$0.running && ($0.rows?.prompt ?? .max) < place.oldest }
        }
        switch mark {
        case .prompt:
            active = true
            // A shell that marks prompts but not endings: the next prompt is the end.
            let change = finish(nil, at: place, date: date)
            forgetRows(from: place.row)
            prompt = place.row
            return change
        case .command(let text):
            active = true
            _ = finish(nil, at: place, date: date)
            let start = prompt ?? max(place.oldest, place.row - 1)
            var block = CommandBlock(id: nextID, command: text, rows: .init(prompt: min(start, place.row), output: place.row), started: date)
            block.anchor = anchor.map(Self.compact)
            nextID += 1
            blocks.append(block)
            if blocks.count > Self.limit { blocks.removeFirst(blocks.count - Self.limit) }
            prompt = nil
            return .started(block)
        case .finished(let code):
            active = true
            return finish(code, at: place, date: date)
        case .erased(let history):
            if history {
                forgetRows(from: 0)
            } else {
                forgetRows(from: place.top)
                if running == nil, prompt != nil { prompt = place.row }
            }
            return nil
        case .notice:
            return nil
        }
    }

    /// The command's text, learned from the keys when the shell didn't say.
    public mutating func name(_ id: Int, _ command: String) {
        guard let index = blocks.firstIndex(where: { $0.id == id }), blocks[index].command == nil else { return }
        blocks[index].command = command
    }

    /// The shell is gone, and with it the command that ended it (`exit 3`).
    public mutating func shellEnded(_ code: Int32?, row: Int, date: Date = .now) {
        _ = finish(code, at: .init(row: row), date: date)
        prompt = nil
    }

    private func isEnd(_ mark: ShellMarkScanner.Mark) -> Bool {
        if case .finished = mark { return true }
        return false
    }

    private mutating func finish(_ code: Int32?, at place: Place, date: Date) -> Change? {
        guard var block = running else { return nil }
        block.ended = date
        block.exitCode = code
        if place.alternate {
            block.rows = nil
        } else if let output = block.rows?.output {
            block.rows?.end = max(place.row, output)
        }
        blocks[blocks.count - 1] = block
        if block.rows == nil { blocks.removeLast() }
        return .finished(block)
    }

    /// The lines from `row` on were wiped: blocks standing there are gone,
    /// except the one running, which only loses its place.
    private mutating func forgetRows(from row: Int) {
        blocks.removeAll { !$0.running && ($0.rows?.prompt ?? .max) >= row }
        if let index = blocks.indices.last, blocks[index].running, let rows = blocks[index].rows, rows.prompt >= row {
            blocks[index].rows = nil
        }
    }

    // MARK: Resize

    static func compact(_ text: String) -> String { String(text.filter { !$0.isWhitespace }.prefix(200)) }

    /// Finds the blocks again after the lines were re-wrapped to another
    /// width. `lines` are whole lines (wraps joined) with the row each
    /// starts on, oldest first. Blocks that can't be found are dropped.
    public mutating func reanchor(_ lines: [(row: Int, text: String)], columns: Int, bottom: Int) {
        last?.columns = columns
        last?.top = 0
        last?.oldest = 0
        let texts = lines.map { Self.compact($0.text) }
        var below = lines.count
        var next: Int? = nil
        var kept: [CommandBlock] = []
        for var block in blocks.reversed() {
            guard block.rows != nil, !block.anchor.isEmpty, block.anchor != [""] else {
                if block.running { block.rows = nil; kept.append(block) }
                continue
            }
            let height = block.anchor.count
            var at = below - height
            while at >= 0, Array(texts[at..<(at + height)]) != block.anchor { at -= 1 }
            guard at >= 0 else {
                if block.running { block.rows = nil; kept.append(block) }
                continue
            }
            let output = at + height < lines.count ? lines[at + height].row : bottom
            block.rows = .init(prompt: lines[at].row, output: output, end: block.running ? nil : max(output, next ?? bottom))
            next = lines[at].row
            below = at
            kept.append(block)
        }
        blocks = kept.reversed()
        if prompt != nil { prompt = lines.last { $0.row <= bottom }?.row }
    }
}
