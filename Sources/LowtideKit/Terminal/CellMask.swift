import Foundation

/// Which cells of a terminal's visible rows to cover in Privacy Mode: the
/// same things `PrivacyText` masks (addresses, `user@host`, home folders,
/// names), found in what is on screen. The terminal's contents never change;
/// the app draws over the cells.
public struct CellMask: Sendable {
    /// One row: the text of each cell (empty for the second half of a wide
    /// character) and whether it continues the row above.
    public struct Row: Equatable, Sendable {
        public var cells: [String]
        public var wrapped: Bool
        public init(cells: [String], wrapped: Bool = false) {
            self.cells = cells
            self.wrapped = wrapped
        }
        public init(_ text: String, wrapped: Bool = false) {
            self.init(cells: text.map(String.init), wrapped: wrapped)
        }
    }

    public struct Span: Equatable, Hashable, Sendable {
        public var row: Int
        public var columns: Range<Int>
        public init(row: Int, columns: Range<Int>) {
            self.row = row
            self.columns = columns
        }
    }

    private let names: NSRegularExpression?
    /// Lines already looked at: scrolling shows mostly the same ones.
    private var seen: [String: [Range<Int>]] = [:]

    public init(terms: [String]) {
        let words = terms.filter { $0.count >= 3 }.sorted { $0.count > $1.count }
        let alternation = words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        names = words.isEmpty ? nil
            : try? NSRegularExpression(pattern: "(?<![\\w])(?:\(alternation))(?![\\w])", options: .caseInsensitive)
    }

    public mutating func spans(_ rows: [Row]) -> [Span] {
        var spans: [Span] = []
        var start = 0
        while start < rows.count {
            var end = start + 1
            // A wrapped line is read whole, so an address cut by the edge is found.
            while end < rows.count, rows[end].wrapped { end += 1 }
            var text = ""
            var cells: [(row: Int, column: Int, offset: Int)] = []
            var offset = 0
            for row in start..<end {
                for (column, cell) in rows[row].cells.enumerated() {
                    cells.append((row, column, offset))
                    let piece = cell == "\u{0}" ? " " : cell
                    text += piece
                    offset += piece.utf16.count
                }
            }
            for range in ranges(text) {
                var current: Span?
                for cell in cells where range.contains(cell.offset) {
                    if let open = current, open.row == cell.row {
                        current?.columns = open.columns.lowerBound..<(cell.column + 1)
                    } else {
                        if let current { spans.append(current) }
                        current = Span(row: cell.row, columns: cell.column..<(cell.column + 1))
                    }
                }
                if let current { spans.append(current) }
            }
            start = end
        }
        return spans
    }

    /// UTF-16 ranges to cover in a line, merged and in order.
    private mutating func ranges(_ text: String) -> [Range<Int>] {
        if text.allSatisfy({ $0 == " " }) { return [] }
        if let hit = seen[text] { return hit }
        let whole = NSRange(text.startIndex..., in: text)
        var found: [Range<Int>] = []
        for (pattern, mask) in PrivacyText.rules {
            // `/Users/•••` keeps its first part readable; only the name is covered.
            let kept = mask.hasPrefix("/Users/") ? "/Users/".utf16.count : 0
            pattern.enumerateMatches(in: text, range: whole) { match, _, _ in
                if let r = match?.range, r.length > kept { found.append((r.location + kept)..<(r.location + r.length)) }
            }
        }
        names?.enumerateMatches(in: text, range: whole) { match, _, _ in
            if let r = match?.range { found.append(r.location..<(r.location + r.length)) }
        }
        found.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int>] = []
        for range in found {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        if seen.count > 600 { seen = [:] }
        seen[text] = merged
        return merged
    }
}
