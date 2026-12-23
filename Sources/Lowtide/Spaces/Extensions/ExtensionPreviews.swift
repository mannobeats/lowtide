import LowtideKit
import SwiftUI

/// What an extension does, shown instead of told: its real parts at work on
/// a small stage. Still until `playing`, so a shelf of them costs nothing.
struct ExtensionPreview: View {
    let id: ExtensionState.ID
    var playing: Bool
    var height: CGFloat = 156

    var body: some View {
        Group {
            switch id {
            case .dictation:
                // The overlay is drawn at its real size: a narrow card shows it smaller.
                GeometryReader { geo in
                    let scale = min(1, geo.size.width / 400)
                    DictationDemo(playing: playing, height: height / scale, framed: false)
                        .frame(width: geo.size.width / scale)
                        .scaleEffect(scale, anchor: .topLeading)
                }
            case .commandbar: CommandBarPreview(playing: playing)
            case .menubar: MenuBarPreview(playing: playing)
            case .widgets: WidgetsPreview(playing: playing)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background { StageLight(hue: Self.hue(id)) }
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// Neighbors of the Extensions hue, so four stages don't look like one.
    static func hue(_ id: ExtensionState.ID) -> Double {
        switch id {
        case .dictation: 320
        case .commandbar: 275
        case .widgets: 200
        case .menubar: 350
        }
    }
}

/// Runs `step` over and over while `playing` and the window can be seen.
private struct Playing: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let playing: Bool
    let every: Double
    let step: () -> Void

    func body(content: Content) -> some View {
        let on = playing && !reduceMotion && WindowVisibility.shared.mainVisible
        content.task(id: on) {
            guard on else { return }
            while !Task.isCancelled {
                step()
                guard (try? await Task.sleep(for: .seconds(every))) != nil else { return }
            }
        }
    }
}

/// The bar answering: real questions, worked out by the bar's own calculator.
private struct CommandBarPreview: View {
    @Environment(\.palette) private var palette
    let playing: Bool
    @State private var typed = CommandBarPreview.queries[0]
    @State private var index = 0
    @State private var hold = 8

    static let queries = ["18% of 240", "100 km to mi", "time in tokyo", "3 weeks from today"]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        let row = Answers.answer(typed).map(BarRows.answer)
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                Text(typed).font(.ui(.base)).foregroundStyle(palette.ink.color)
                RoundedRectangle(cornerRadius: 1).fill(palette.brand.color).frame(width: 2, height: 17)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 44)
            Hairline()
            Group {
                if let row { BarRowView(row: row, selected: true, badge: nil, query: typed) } else { Color.clear.frame(height: 64) }
            }
            .padding(Space.sm)
        }
        .background(palette.overlay.color, in: shape)
        .overlay { shape.strokeBorder(palette.edge) }
        .frame(maxWidth: 340)
        .padding(.horizontal, Space.xl)
        .frame(maxHeight: .infinity)
        .modifier(Playing(playing: playing, every: 0.09, step: type))
    }

    /// One key: the question is typed, its answer read, then the next.
    private func type() {
        let query = Self.queries[index]
        if typed.count < query.count {
            typed = String(query.prefix(typed.count + 1))
        } else if hold > 0 {
            hold -= 1
        } else {
            index = (index + 1) % Self.queries.count
            typed = ""
            hold = 18
        }
    }
}

/// The top right of a menu bar, over the stage.
private struct MenuBarStrip<Content: View>: View {
    @Environment(\.palette) private var palette
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: Space.md) {
            Spacer(minLength: 0)
            content
            Text("9:41").font(.ui(.sm, .medium)).monospacedDigit()
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(palette.ink.color)
        .padding(.horizontal, Space.lg)
        .frame(height: 32)
        .background(palette.overlay.opacity(0.75).color)
        .hairline(.bottom)
        .clipped()
    }
}

/// Icons folding away behind the chevron, and back.
private struct MenuBarPreview: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let playing: Bool
    @State private var open = false

    private static let hidden = ["cloud.fill", "paperplane.fill", "bolt.fill", "headphones", "lock.fill", "tray.full.fill"]

    var body: some View {
        VStack(alignment: .trailing, spacing: Space.sm) {
            MenuBarStrip {
                Image(systemName: "chevron.left").rotationEffect(.degrees(open ? 180 : 0)).foregroundStyle(palette.brand.color)
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
            }
            HStack(spacing: Space.lg) {
                ForEach(Array(Self.hidden.enumerated()), id: \.element) { index, symbol in
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(palette.ink.color)
                        .opacity(open ? 1 : 0)
                        .offset(y: open || reduceMotion ? 0 : -10)
                        .animation(Motion.spring(reduceMotion).delay(open ? Double(index) * 0.03 : 0), value: open)
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 36)
            .background(palette.overlay.color, in: .capsule)
            .overlay { Capsule().strokeBorder(palette.edge) }
            .opacity(open ? 1 : 0)
            .scaleEffect(open || reduceMotion ? 1 : 0.92, anchor: .topTrailing)
            .padding(.trailing, Space.lg)
            Spacer(minLength: 0)
        }
        .animation(Motion.spring(reduceMotion), value: open)
        .modifier(Playing(playing: playing, every: 1.7) { open.toggle() })
        .onAppear { open = true }
    }
}

/// The widgets' shapes, breathing.
private struct WidgetsPreview: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let playing: Bool
    @State private var bars = [0.35, 0.6, 0.45, 0.8, 0.5, 0.3, 0.65, 0.4]
    @State private var ring = 0.62
    @State private var line = [0.3, 0.42, 0.36, 0.55, 0.5, 0.72, 0.6, 0.66, 0.48, 0.58, 0.8, 0.7]

    var body: some View {
        let light = palette.place(ExtensionPreview.hue(.widgets))
        VStack(alignment: .trailing, spacing: Space.md) {
            MenuBarStrip {
                columns(height: 14, width: 3).frame(height: 14)
                dial(size: 15, width: 2.5)
                trace.frame(width: 34, height: 13)
            }
            HStack(spacing: Space.xl) {
                columns(height: 52, width: 8)
                dial(size: 52, width: 7)
                trace.frame(height: 48)
            }
            .padding(Space.lg)
            .frame(maxWidth: 320)
            .background(palette.overlay.color, in: .rect(cornerRadius: Radius.lg, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(palette.edge) }
            .padding(.horizontal, Space.lg)
            Spacer(minLength: 0)
        }
        .foregroundStyle(light.color)
        .animation(.smooth(duration: 0.7), value: bars)
        .modifier(Playing(playing: playing, every: 0.7) {
            bars = bars.map { _ in Double.random(in: 0.2...0.95) }
            ring = Double.random(in: 0.4...0.85)
            line = Array(line.dropFirst()) + [Double.random(in: 0.2...0.95)]
        })
    }

    private func columns(height: CGFloat, width: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: width * 0.6) {
            ForEach(bars.indices, id: \.self) { Capsule().frame(width: width, height: max(width, height * bars[$0])) }
        }
        .frame(height: height, alignment: .bottom)
    }

    private func dial(size: CGFloat, width: CGFloat) -> some View {
        Circle().stroke(palette.fill.color, lineWidth: width)
            .overlay { Circle().trim(from: 0, to: ring).stroke(style: StrokeStyle(lineWidth: width, lineCap: .round)).rotationEffect(.degrees(-90)) }
            .frame(width: size, height: size)
    }

    private var trace: some View { Trace(values: line).stroke(style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)) }

    private nonisolated struct Trace: Shape {
        let values: [Double]
        func path(in rect: CGRect) -> Path {
            var path = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(x: rect.width * CGFloat(index) / CGFloat(max(1, values.count - 1)), y: rect.height * (1 - value))
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path
        }
    }
}
