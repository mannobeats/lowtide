import Darwin
import Foundation
import LowtideKit
import SwiftTerm

/// A mark in a session's output and where the terminal stood once it was drawn.
nonisolated struct ShellReport: Sendable {
    var mark: ShellMarkScanner.Mark
    var place: CommandTracker.Place
    /// The prompt's lines, when a command starts.
    var anchor: [String] = []
    var date = Date()
}

/// Moves process output from SwiftTerm's IO queue into the parser, and
/// watches it on the way for the shell's marks and for secret prompts.
/// Every mutable field is behind the lock; the session is only touched on
/// the main actor.
nonisolated final class ProcessBridge: LocalProcessDelegate, @unchecked Sendable {
    let feed: TerminalFeedSender
    private let lock = NSLock()
    private var watcher = PromptWatcher()
    private var scanner = ShellMarkScanner()
    private var promptRow: Int?
    private var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    private var outputPending = false
    weak var session: TerminalSession?
    /// Only its thread-safe snapshots are read here.
    private weak var view: TerminalView?

    init(feed: TerminalFeedSender, view: TerminalView) {
        self.feed = feed
        self.view = view
    }

    func setSize(cols: Int, rows: Int) {
        lock.withLock { size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0) }
    }

    func getWindowSize() -> winsize { lock.withLock { size } }

    func resetPrompt() { lock.withLock { watcher.clear() } }

    func inputEndsPrompt(_ text: String) -> Bool { lock.withLock { watcher.inputEnds(text) } }

    func dataReceived(slice: ArraySlice<UInt8>) {
        let marks = lock.withLock { scanner.scan(slice) }
        var reports: [ShellReport] = []
        var from = slice.startIndex
        // Each mark is read where it is drawn: feed up to it, then look.
        for (end, mark) in marks {
            feed.feed(byteArray: slice[from..<end])
            from = end
            if let report = report(mark) { reports.append(report) }
        }
        if from < slice.endIndex { feed.feed(byteArray: slice[from...]) }
        // Prompts are short and last: the end of the chunk is enough.
        let text = String(decoding: slice.suffix(300), as: UTF8.self)
        let (change, notify) = lock.withLock { () -> (PromptWatcher.Prompt??, Bool) in
            let change = watcher.feed(text)
            let notify = !outputPending
            outputPending = true
            return (change, notify)
        }
        if !reports.isEmpty {
            let found = reports
            Task { @MainActor [weak self] in self?.session?.shellReported(found) }
        }
        if let change {
            Task { @MainActor [weak self] in self?.session?.promptChanged(change) }
        }
        if notify {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lock.withLock { self.outputPending = false }
                self.session?.outputArrived()
            }
        }
    }

    private func report(_ mark: ShellMarkScanner.Mark) -> ShellReport? {
        guard let now = view?.terminalContentSnapshot(region: .rows(0..<0)) else { return nil }
        let place = CommandTracker.Place(row: now.cursorRow, oldest: now.capturedRange.lowerBound, top: now.liveTopRow,
                                         columns: now.dimensions.cols, alternate: now.inputState.isAlternateBuffer)
        var report = ShellReport(mark: mark, place: place)
        switch mark {
        case .prompt:
            lock.withLock { promptRow = now.cursorRow }
        case .command:
            let start = lock.withLock { promptRow } ?? now.cursorRow - 1
            let range = max(0, min(start, now.cursorRow), now.cursorRow - 12)..<now.cursorRow
            if let rows = view?.terminalContentSnapshot(region: .rows(range))?.rows {
                report.anchor = TerminalText.lines(rows).map(\.text)
            }
            lock.withLock { promptRow = nil }
        default: break
        }
        return report
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        let ended = ObjectIdentifier(source)
        Task { @MainActor [weak self] in self?.session?.exited(exitCode, from: ended) }
    }

    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        feed.feed(text: "\r\n\u{1b}[31mThe session couldn't start: \(error)\u{1b}[0m\r\n")
        let ended = ObjectIdentifier(source)
        Task { @MainActor [weak self] in self?.session?.exited(nil, from: ended) }
    }
}

/// Text out of a terminal's rows.
nonisolated enum TerminalText {
    /// Whole lines, their wraps joined, with the row each starts on.
    static func lines(_ rows: [TerminalContentRowSnapshot]) -> [(row: Int, text: String)] {
        var lines: [(row: Int, text: String)] = []
        for row in rows {
            if row.isWrapped, !lines.isEmpty {
                // The trimmed end of a wrapped row was still part of the line.
                lines[lines.count - 1].text += row.text
            } else {
                lines.append((row.absoluteRow, row.text))
            }
        }
        return lines
    }

    /// What a command printed, without zsh's mark for a missing last newline.
    static func output(_ rows: [TerminalContentRowSnapshot]) -> String {
        var rows = rows
        if let last = rows.last, let index = last.cells.lastIndex(where: { !$0.isBlank && $0.text != " " }),
           last.cells[index].text == "%", last.cells[index].attribute.style.contains(.inverse) {
            let cells = Array(last.cells[..<index])
            rows[rows.count - 1] = TerminalContentRowSnapshot(absoluteRow: last.absoluteRow, cells: cells, isWrapped: last.isWrapped)
        }
        var text = lines(rows).map(\.text)
        while text.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { text.removeLast() }
        return text.joined(separator: "\n")
    }
}
