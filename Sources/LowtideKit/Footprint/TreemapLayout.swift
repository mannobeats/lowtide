import CoreGraphics

/// A squarified treemap (Bruls, Huizing, van Wijk): areas in proportion to
/// their weights, in rows whose tiles stay close to square.
public enum TreemapLayout {
    /// One rect per weight, in the order given; `.null` for a weight of
    /// nothing. Biggest first gives the calmest picture.
    public static func rects(_ weights: [Double], in rect: CGRect) -> [CGRect] {
        var out = [CGRect](repeating: .null, count: weights.count)
        let order = weights.indices.filter { weights[$0] > 0 }.sorted { weights[$0] > weights[$1] }
        let total = order.reduce(0.0) { $0 + weights[$1] }
        guard total > 0, rect.width > 0, rect.height > 0 else { return out }
        let scale = Double(rect.width * rect.height) / total
        var free = rect
        var next = 0
        while next < order.count {
            let side = Double(min(free.width, free.height))
            guard side > 0 else { break }
            // The row grows while its worst tile gets squarer.
            var end = next
            var sum = 0.0, best = Double.infinity
            let largest = weights[order[next]] * scale
            while end < order.count {
                let area = weights[order[end]] * scale
                let grown = sum + area
                let worst = max(side * side * largest / (grown * grown), grown * grown / (side * side * area))
                if worst > best { break }
                best = worst
                sum = grown
                end += 1
            }
            let thickness = sum / side
            let wide = free.width >= free.height
            var offset = 0.0
            for index in order[next..<end] {
                let length = weights[index] * scale / thickness
                out[index] = wide
                    ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
                    : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness)
                offset += length
            }
            free = wide
                ? CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height)
                : CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness))
            next = end
        }
        return out
    }
}
