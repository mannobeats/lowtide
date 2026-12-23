import AppKit
import LowtideKit
import SwiftTerm
import SwiftUI

/// What Lowtide draws over a terminal without touching its contents: a mark
/// in the margin beside each command, and in Privacy Mode a cover over every
/// cell that names the owner, the Mac or its network. Redrawn with each
/// frame of the terminal, so nothing lags behind the text.
final class TerminalDecor: NSView {
    weak var session: TerminalSession?

    private let cover = CAShapeLayer()
    private let coverTint = CAShapeLayer()
    private let bracket = CALayer()
    private var dots: [CALayer] = []
    private var shown: [(block: CommandBlock, rect: CGRect)] = []
    private var hovered: Int?
    private var mask = CellMask(terms: [])
    private var maskTerms: [String]?
    private var tracking: NSTrackingArea?

    static let gutter: CGFloat = 20

    init(session: TerminalSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(cover)
        layer?.addSublayer(coverTint)
        layer?.addSublayer(bracket)
        bracket.cornerRadius = 1
        bracket.isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    /// Only the margin's marks take the mouse; everything else is the terminal's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        return block(at: local) == nil ? nil : self
    }

    private func block(at point: CGPoint) -> CommandBlock? {
        guard point.x < Self.gutter else { return nil }
        return shown.first { $0.rect.contains(point) }?.block
    }

    // MARK: Drawing

    func refresh() {
        guard let session, window != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let view = session.view
        let cell = view.caretFrame.size
        guard cell.width > 0, cell.height > 0 else { return }
        drawMarks(session, view: view, cell: cell)
        drawCovers(session, view: view, cell: cell)
    }

    private func drawMarks(_ session: TerminalSession, view: LowtideTerminalView, cell: CGSize) {
        shown = []
        let scroll = session.viewport
        if !scroll.alternate {
            let palette = ThemeStore.shared.palette
            for block in session.tracker.blocks {
                guard let rows = block.rows, rows.prompt >= scroll.top, rows.prompt < scroll.top + scroll.rows else { continue }
                let y = view.frame.minY + CGFloat(rows.prompt - scroll.top) * cell.height
                let index = shown.count
                shown.append((block, CGRect(x: 0, y: y, width: Self.gutter, height: cell.height)))
                if index == dots.count {
                    let dot = CALayer()
                    layer?.addSublayer(dot)
                    dots.append(dot)
                }
                let dot = dots[index]
                let strong = block.failed || block.running || block.id == hovered
                let size: CGFloat = strong ? 6 : 4
                dot.isHidden = false
                dot.frame = CGRect(x: (Self.gutter - size) / 2, y: y + (cell.height - size) / 2, width: size, height: size)
                dot.cornerRadius = size / 2
                dot.backgroundColor = (block.failed ? palette.bad : block.running ? palette.brand
                    : block.id == hovered ? palette.ink2 : palette.ink4.opacity(0.7)).nsColor.cgColor
            }
        }
        for index in shown.count..<max(shown.count, dots.count) { dots[index].isHidden = true }
        // Under the pointer: how far the command's output reaches.
        if let hovered, let item = shown.first(where: { $0.block.id == hovered }), let rows = item.block.rows {
            let last = min(rows.end ?? .max, scroll.top + scroll.rows)
            let bottom = view.frame.minY + CGFloat(last - scroll.top) * cell.height
            bracket.isHidden = bottom - item.rect.maxY < 4
            bracket.frame = CGRect(x: Self.gutter / 2 - 1, y: item.rect.maxY, width: 2, height: max(0, bottom - item.rect.maxY - 2))
            bracket.backgroundColor = ThemeStore.shared.palette.lineStrong.nsColor.cgColor
        } else {
            bracket.isHidden = true
        }
    }

    private func drawCovers(_ session: TerminalSession, view: LowtideTerminalView, cell: CGSize) {
        guard AppModel.shared.privacy, let content = view.terminalContentSnapshot(region: .viewport) else {
            if cover.path != nil {
                cover.path = nil
                coverTint.path = nil
            }
            return
        }
        if maskTerms != PrivacyMask.terms {
            maskTerms = PrivacyMask.terms
            mask = CellMask(terms: PrivacyMask.terms)
        }
        let rows = content.rows.map { row in
            CellMask.Row(cells: row.cells.map { $0.width == 0 ? "" : $0.isBlank ? " " : $0.text }, wrapped: row.isWrapped)
        }
        let whole = CGMutablePath(), tint = CGMutablePath()
        for span in mask.spans(rows) {
            let rect = CGRect(x: view.frame.minX + CGFloat(span.columns.lowerBound) * cell.width,
                              y: view.frame.minY + CGFloat(span.row) * cell.height,
                              width: CGFloat(span.columns.count) * cell.width, height: cell.height)
            whole.addRect(rect)
            let inner = rect.insetBy(dx: 1, dy: min(3, cell.height / 6))
            let radius = min(4, inner.height / 2, inner.width / 2)
            tint.addRoundedRect(in: inner, cornerWidth: radius, cornerHeight: radius)
        }
        let colors = TerminalColors.current
        cover.fillColor = colors.background.cgColor
        cover.path = whole
        coverTint.fillColor = colors.foreground.withAlphaComponent(0.16).cgColor
        coverTint.path = tint
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: CGRect(x: 0, y: 0, width: Self.gutter, height: bounds.height),
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let block = block(at: convert(event.locationInWindow, from: nil))
        guard block?.id != hovered else { return }
        hovered = block?.id
        toolTip = block.map(Self.summary)
        (block == nil ? NSCursor.arrow : .pointingHand).set()
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        guard hovered != nil else { return }
        hovered = nil
        toolTip = nil
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        guard let session, let block = block(at: convert(event.locationInWindow, from: nil)) else { return }
        session.clicked()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: Self.summary(block)))
        session.addItems(for: block, to: menu)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }

    static func summary(_ block: CommandBlock) -> String {
        let time = TerminalTime.short(block.duration())
        if block.running { return "Running for \(time)" }
        if block.failed, let code = block.exitCode { return "Exit code \(code) after \(time)" }
        return time
    }
}

/// Times a person reads at a glance: `0.4 s`, `12 s`, `3:07`, `1:02:45`.
enum TerminalTime {
    static func short(_ seconds: TimeInterval) -> String {
        if seconds < 0.1 { return "\(max(1, Int((seconds * 1000).rounded()))) ms" }
        if seconds < 10 { return String(format: "%.1f s", seconds) }
        if seconds < 60 { return "\(Int(seconds)) s" }
        return clock(seconds)
    }

    /// While it counts: whole seconds.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
