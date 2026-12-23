import LowtideKit
import SwiftUI

/// The water at the foot of Home. Its level is how busy this Mac is, so a
/// quiet Mac shows a thin still line and a working one a swell: the whole
/// state of the machine from across the room. It's still when the window
/// can't be seen and under Reduce Motion.
struct TideWater: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var level: Double
    /// The most room the water takes when everything is busy.
    var height: CGFloat

    var body: some View {
        Waves(level: level, tint: palette.place(hue), moving: !reduceMotion && WindowVisibility.shared.mainVisible)
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Three waves that Core Animation slides along in the window server: the
/// app does nothing per frame, only when the level changes.
private struct Waves: NSViewRepresentable {
    let level: Double
    let tint: ColorValue
    let moving: Bool

    func makeNSView(context: Context) -> Water { Water() }
    func updateNSView(_ view: Water, context: Context) { view.show(level: level, tint: tint, moving: moving) }

    /// Back to front: length in points, seconds to travel it (left when
    /// negative), height as a part of the swell, how far under the surface,
    /// and strength.
    private static let waves: [(length: Double, seconds: Double, height: Double, below: Double, strength: Double)] = [
        (620, -44, 1.0, 0, 0.10), (430, 21, 0.75, 7, 0.12), (300, -10, 0.5, 15, 0.16),
    ]
    /// Room the crests need above and below the surface.
    private static let crest = 14.0

    final class Water: NSView {
        /// A wave's crest, a shape, over its body, a gradient that starts at
        /// the same strength.
        private struct Layers {
            let fill = CAShapeLayer(), line = CAShapeLayer(), body = CAGradientLayer()
        }

        private let waves = Waves.waves.map { _ in Layers() }
        private var level = 0.0, tint: ColorValue?, moving = false, drawn = CGSize.zero

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            for wave in waves {
                for part in [wave.body, wave.fill, wave.line] {
                    part.anchorPoint = .zero
                    layer?.addSublayer(part)
                }
                wave.line.fillColor = nil
                wave.line.lineWidth = 1
            }
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(level: Double, tint: ColorValue, moving: Bool) {
            if tint != self.tint {
                self.tint = tint
                still {
                    for (wave, spec) in zip(waves, Waves.waves) {
                        wave.fill.fillColor = tint.opacity(spec.strength).nsColor.cgColor
                        wave.line.strokeColor = tint.opacity(spec.strength * 2.2).nsColor.cgColor
                        wave.body.colors = [spec.strength, spec.strength * 0.25].map { tint.opacity($0).nsColor.cgColor }
                    }
                }
            }
            if moving != self.moving {
                self.moving = moving
                slide()
            }
            // Under half a point of water: not worth a frame.
            if abs(level - self.level) * bounds.height > 0.5 {
                self.level = level
                rise(over: drawn == .zero ? 0 : 1.8)
            }
        }

        override func layout() {
            super.layout()
            guard bounds.size != drawn else { return }
            drawn = bounds.size
            rise(over: 0)
            slide()
        }

        private func still(_ body: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            body()
            CATransaction.commit()
        }

        /// Puts the surface where the level says, in `seconds`.
        private func rise(over seconds: Double) {
            guard bounds.width > 0 else { return }
            let height = bounds.height, swell = 2.5 + 7 * level
            let surface = 26 + max(0, height - 26 - Waves.crest * 1.4) * level
            still {
                for (wave, spec) in zip(waves, Waves.waves) {
                    // AppKit's y points up: the body ends a crest below the surface.
                    let at = surface - spec.below, foot = max(0, at - Waves.crest)
                    let crest = Self.crest(length: spec.length, width: bounds.width + spec.length, swell: swell * spec.height, at: at)
                    let filled = CGMutablePath()
                    filled.addPath(crest)
                    filled.addLine(to: CGPoint(x: bounds.width + spec.length, y: foot))
                    filled.addLine(to: CGPoint(x: 0, y: foot))
                    filled.closeSubpath()
                    turn(wave.fill, "path", to: filled, seconds)
                    turn(wave.line, "path", to: crest, seconds)
                    turn(wave.body, "bounds", to: NSValue(rect: CGRect(x: 0, y: 0, width: bounds.width, height: foot)), seconds)
                    wave.body.startPoint = CGPoint(x: 0, y: 1)
                    wave.body.endPoint = .zero
                }
            }
        }

        private func turn(_ layer: CALayer, _ key: String, to value: Any, _ seconds: Double) {
            let before = layer.presentation()?.value(forKeyPath: key) ?? layer.value(forKeyPath: key)
            layer.setValue(value, forKeyPath: key)
            layer.removeAnimation(forKey: key)
            guard seconds > 0, let before else { return }
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = before
            animation.toValue = value
            animation.duration = seconds
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(animation, forKey: key)
        }

        /// Slides each crest by exactly one wave, forever: it repeats, so
        /// nobody sees the seam.
        private func slide() {
            for (wave, spec) in zip(waves, Waves.waves) {
                for part in [wave.fill, wave.line] {
                    part.removeAnimation(forKey: "slide")
                    guard moving else { continue }
                    let animation = CABasicAnimation(keyPath: "position.x")
                    animation.fromValue = spec.seconds < 0 ? 0 : -spec.length
                    animation.toValue = spec.seconds < 0 ? -spec.length : 0
                    animation.duration = abs(spec.seconds)
                    animation.repeatCount = .infinity
                    animation.isRemovedOnCompletion = false
                    part.add(animation, forKey: "slide")
                }
            }
        }

        private static func crest(length: Double, width: Double, swell: Double, at y: Double) -> CGPath {
            let path = CGMutablePath()
            for x in stride(from: 0, through: width + 8, by: 8) {
                let turn = x / length * 2 * .pi
                let point = CGPoint(x: x, y: y + (sin(turn) + 0.35 * sin(turn * 2 + 1)) * swell)
                if x == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path
        }
    }
}

/// What the water says, in words.
struct TideLabel: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    private var model = HomeModel.shared

    var body: some View {
        if let tide = model.tide {
            Button { AppModel.shared.open(.processes) } label: {
                HStack(spacing: Space.sm) {
                    Text(tide.title).foregroundStyle((hovering ? palette.ink : palette.ink2).color)
                    Text("CPU \(LowtideFormat.percent(tide.cpu)) · Memory \(LowtideFormat.percent(tide.memory))")
                        .monospacedDigit().foregroundStyle(palette.ink3.color)
                }
                .font(.ui(.xs))
                .padding(.horizontal, Space.md)
                .frame(height: 28)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("What's using this Mac")
            .padding(Space.md)
        }
    }
}
