import LowtideKit
import SwiftUI

/// The water at the foot of Home. Its level is how busy this Mac is, so a
/// quiet Mac shows a thin still line and a working one a swell: the whole
/// state of the machine from across the room. It's still when the window
/// can't be seen and under Reduce Motion.
struct TideWater: View, Animatable {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var level: Double

    init(level: Double) { self.level = level }

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    /// Back to front: length in points, speed in points a second, height as a
    /// part of the swell, how far under the surface, and strength.
    private static let waves: [(length: Double, speed: Double, height: Double, below: Double, strength: Double)] = [
        (620, -14, 1.0, 0, 0.10), (430, 20, 0.75, 7, 0.12), (300, -30, 0.5, 15, 0.16),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion || !WindowVisibility.shared.mainVisible)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                let tint = palette.place(hue)
                let rise = 26 + (size.height - 70) * level
                let swell = 2.5 + 7 * level
                for wave in Self.waves {
                    let surface = size.height - rise + wave.below
                    var line = Path()
                    for x in stride(from: 0, through: size.width + 8, by: 8) {
                        let turn = (x + time * wave.speed) / wave.length * 2 * .pi
                        let y = surface + (sin(turn) + 0.35 * sin(turn * 2.3 + 1)) * swell * wave.height
                        if x == 0 { line.move(to: CGPoint(x: x, y: y)) } else { line.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    var body = line
                    body.addLine(to: CGPoint(x: size.width + 8, y: size.height))
                    body.addLine(to: CGPoint(x: 0, y: size.height))
                    body.closeSubpath()
                    canvas.fill(body, with: .linearGradient(
                        Gradient(colors: [tint.opacity(wave.strength).color, tint.opacity(wave.strength * 0.25).color]),
                        startPoint: CGPoint(x: 0, y: surface), endPoint: CGPoint(x: 0, y: size.height)))
                    canvas.stroke(line, with: .color(tint.opacity(wave.strength * 2.2).color), lineWidth: 1)
                }
            }
        }
        .frame(height: 260)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 1.8), value: level)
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
