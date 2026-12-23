import AppKit
import SwiftUI

/// One reading in a chart: how long ago, and what.
struct ChartPoint: Equatable {
    var age: Double
    var value: Double
}

/// A live chart that glides left as time passes. Core Animation moves it,
/// not the app: a new reading costs one path, and nothing between two.
/// Readings sit where their time puts them; a pause leaves a gap.
struct FlowChart: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let points: [ChartPoint]
    /// Seconds from edge to edge.
    var span: Double = 60
    let maxValue: Double
    let color: ColorValue
    var fill: Double = 0.22
    var line: CGFloat = 1.5
    /// Off for long spans, where a second is less than a pixel.
    var glides = true

    func makeNSView(context: Context) -> FlowView { FlowView() }

    func updateNSView(_ view: FlowView, context: Context) {
        view.show(FlowView.Content(points: points, span: span, maxValue: maxValue, color: color, fill: fill,
                                   line: line, glides: glides && !reduceMotion))
    }

    final class FlowView: NSView {
        struct Content: Equatable {
            var points: [ChartPoint]
            var span: Double
            var maxValue: Double
            var color: ColorValue
            var fill: Double
            var line: CGFloat
            var glides: Bool
        }

        private var content: Content?
        private var drawnSize = CGSize.zero
        private let track = CALayer()
        private let area = CAShapeLayer()
        private let stroke = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            for shape in [area, stroke] {
                shape.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "position": NSNull(), "bounds": NSNull()]
                track.addSublayer(shape)
            }
            track.actions = ["position": NSNull(), "bounds": NSNull(), "transform": NSNull()]
            area.lineWidth = 0
            stroke.fillColor = nil
            stroke.lineCap = .round
            stroke.lineJoin = .round
            layer?.addSublayer(track)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            if bounds.size != drawnSize { draw(moved: false) }
        }

        func show(_ next: Content) {
            guard next != content else { return }
            let moved = next.points != content?.points
            content = next
            draw(moved: moved)
        }

        private func draw(moved: Bool) {
            drawnSize = bounds.size
            guard let content, bounds.width > 1, bounds.height > 1 else { return }
            let size = bounds.size
            let second = size.width / content.span
            // Gliding, the newest reading starts one second off the edge.
            let edge = size.width + (content.glides ? second : 0)
            let rise = max(size.height - content.line - 2, 1), floor = content.line / 2
            let line = CGMutablePath(), area = CGMutablePath()
            var run: [CGPoint] = []
            func close() {
                guard run.count > 1, let first = run.first, let last = run.last else { run = []; return }
                for path in [line, area] {
                    path.move(to: first)
                    for (a, b) in zip(run, run.dropFirst()) {
                        // Level at each reading, so the curve never overshoots one.
                        let mid = (a.x + b.x) / 2
                        path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
                    }
                }
                area.addLine(to: CGPoint(x: last.x, y: 0))
                area.addLine(to: CGPoint(x: first.x, y: 0))
                area.closeSubpath()
                run = []
            }
            var previous: Double?
            for point in content.points where point.age <= content.span + 3 {
                if let previous, previous - point.age > 4 { close() }
                previous = point.age
                run.append(CGPoint(x: edge - point.age * second,
                                   y: floor + rise * min(max(point.value / max(content.maxValue, 0.000_001), 0), 1)))
            }
            close()
            self.area.path = area
            self.area.fillColor = content.color.opacity(content.fill).nsColor.cgColor
            stroke.path = line
            stroke.lineWidth = content.line
            stroke.strokeColor = content.line > 0 ? content.color.nsColor.cgColor : nil
            guard content.glides else { return track.removeAnimation(forKey: "glide") }
            guard moved || track.animation(forKey: "glide") == nil else { return }
            let glide = CABasicAnimation(keyPath: "transform.translation.x")
            glide.fromValue = 0
            glide.toValue = -second
            glide.duration = 1
            glide.isRemovedOnCompletion = false
            glide.fillMode = .forwards
            // A pixel or two a second: more frames wouldn't be seen.
            glide.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 20, preferred: 15)
            track.add(glide, forKey: "glide")
        }
    }
}

/// The heat map's scale: one hue, from the page's own ground to glowing.
enum HeatScale {
    static let range = 30.0...105.0

    static func share(_ celsius: Double) -> Double {
        min(max((celsius - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }

    static func color(_ celsius: Double, _ palette: Palette) -> ColorValue {
        let t = share(celsius)
        // Most chips live between 45 and 95: the scale opens up there.
        let s = t * t * (3 - 2 * t)
        return palette.dark
            ? .oklch(0.27 + 0.53 * s, 0.025 + 0.15 * s, 52 - 14 * s)
            : .oklch(0.955 - 0.40 * s, 0.012 + 0.165 * s, 62 - 24 * s)
    }

    /// Text on a cell of this heat.
    static func ink(_ celsius: Double, _ palette: Palette) -> ColorValue {
        color(celsius, palette).luminance > 0.24 ? ColorValue(r: 0.09, g: 0.06, b: 0.04) : ColorValue(r: 0.97, g: 0.95, b: 0.93)
    }
}
