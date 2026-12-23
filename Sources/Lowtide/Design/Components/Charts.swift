import SwiftUI

/// A line of recent values, filled underneath. Drawn with Canvas: cheap
/// enough to redraw every second for dozens of rows.
struct Sparkline: View {
    @Environment(\.palette) private var palette
    let values: [Double]
    var tone: Tone = .brand
    var maxValue: Double?

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            let top = max(maxValue ?? (values.max() ?? 1), 0.000_001)
            let step = size.width / CGFloat(values.count - 1)
            // Room for the line's own width and its live end.
            let floor = size.height - 1, rise = max(size.height - 4, 1)
            func point(_ i: Int) -> CGPoint {
                CGPoint(x: CGFloat(i) * step, y: floor - CGFloat(min(max(values[i], 0) / top, 1)) * rise)
            }
            var line = Path()
            line.move(to: point(0))
            // Level control points: the curve is smooth and never overshoots a value.
            for i in 1..<values.count {
                let a = point(i - 1), b = point(i), mid = (a.x + b.x) / 2
                line.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            let color = tone.color(palette)
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.30).color, color.opacity(0).color]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(color.color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// A horizontal fill: usage, progress, share.
struct Meter: View {
    @Environment(\.palette) private var palette
    let value: Double
    var tone: Tone = .brand
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.fill.color)
                Capsule().fill(LinearGradient(colors: [tone.color(palette).opacity(0.65).color, tone.color(palette).color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, geo.size.width * min(max(value, 0), 1)))
                    .opacity(value <= 0 ? 0 : 1)
            }
        }
        .frame(height: height)
        .animation(Motion.base, value: value)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
    }
}

/// A ring gauge for a single share (CPU, memory, disk).
struct Gauge: View {
    @Environment(\.palette) private var palette
    let value: Double
    var tone: Tone = .brand
    var lineWidth: CGFloat = 6

    var body: some View {
        ZStack {
            Circle().stroke(palette.fill.color, lineWidth: lineWidth)
            Circle().trim(from: 0, to: min(max(value, 0), 1))
                .stroke(AngularGradient(colors: [tone.color(palette).opacity(0.55).color, tone.color(palette).color], center: .center,
                                        startAngle: .zero, endAngle: .degrees(360 * min(max(value, 0.01), 1))),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(Motion.base, value: value)
    }
}
