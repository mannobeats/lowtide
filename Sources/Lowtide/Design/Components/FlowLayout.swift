import SwiftUI

/// Lays views out in lines, wrapping when a line is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    /// Lines end at the right edge instead of starting at the left one.
    var trailing = false

    /// The views' places from the top left, line by line, and the size they take.
    private func lines(_ sizes: [CGSize], width: CGFloat) -> (places: [CGPoint], size: CGSize) {
        var places: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        var first = 0
        func close() {
            widest = max(widest, x - spacing)
            // Centred on the line's height, and against the edge it belongs to.
            let shift = trailing && width.isFinite ? width - (x - spacing) : 0
            for index in first..<places.count {
                places[index].x += shift
                places[index].y += (line - sizes[index].height) / 2
            }
            first = places.count
        }
        for size in sizes {
            if x > 0, x + size.width > width {
                close()
                y += line + spacing
                x = 0
                line = 0
            }
            places.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
        }
        close()
        return (places, CGSize(width: max(widest, 0), height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = lines(subviews.map { $0.sizeThatFits(.unspecified) }, width: proposal.width ?? .infinity).size
        return CGSize(width: proposal.width.map { $0.isFinite ? $0 : size.width } ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        for ((view, size), place) in zip(zip(subviews, sizes), lines(sizes, width: bounds.width).places) {
            view.place(at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: ProposedViewSize(size))
        }
    }
}
