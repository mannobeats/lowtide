import LowtideKit
import SwiftUI

/// System → Sensors and fans: the chip's heat at a glance, the rest of the
/// Mac below it, and every sensor behind the group it belongs to.
struct SensorsPage: View {
    @Environment(\.palette) private var palette
    var model = SystemModel.shared
    @State private var open: Set<Sensor.Place> = []

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("Sensors and fans", description: description, compact: true)
            content
        }
        .systemFeed("page.sensors", [.heat, .sensors])
    }

    private var groups: [SensorGroup] { SensorGroup.groups(model.detail?.sensors ?? []) }

    private var description: String? {
        guard let hottest = groups.max(by: { $0.hottest < $1.hottest }) else { return nil }
        return "\(Int(hottest.hottest.rounded()))°C at the hottest point, in \(Self.phrase(hottest.place))"
    }

    private static func phrase(_ place: Sensor.Place) -> String {
        switch place {
        case .gpu, .ssd: "the \(place.title)"
        case .cpuDie: "the CPU die"
        default: "the \(place.title.lowercased())"
        }
    }

    @ViewBuilder private var content: some View {
        let groups = groups
        // The samples before this page opened didn't read every sensor.
        let read = model.latest?.parts.contains(.sensors) ?? false
        if let detail = model.detail, !groups.isEmpty || (read && !detail.isEmpty) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        SplitLayout(threshold: 760, trailing: 264, spacing: Space.xl) {
                            HeatMap(groups: groups.filter(\.place.isChip)) { place in
                                open.insert(place)
                                withAnimation(Motion.base) { scroll.scrollTo(place, anchor: .center) }
                            }
                            VStack(spacing: Space.xl) {
                                if !detail.fans.isEmpty { FansPane(fans: detail.fans) }
                                if let battery = detail.battery { BatteryPane(battery: battery) }
                                Spacer(minLength: 0)
                            }
                        }
                        SensorList(title: "Around the Mac", groups: groups.filter { !$0.place.isChip }, open: $open)
                        SensorList(title: "On the chip", groups: groups.filter(\.place.isChip), open: $open)
                    }
                    .padding(.horizontal, Space.xxl)
                    .padding(.top, Space.sm)
                    .padding(.bottom, Space.xxl)
                    .frame(maxWidth: .infinity)
                }
                .scrollContentBackground(.hidden)
            }
        } else if read {
            EmptyState("No sensors to show", symbol: "thermometer.medium",
                       message: "This Mac didn't report any temperatures, fans or battery.")
        } else {
            ScanningState(title: "Reading sensors")
        }
    }
}

/// The chip, every sensor a cell glowing with its heat.
private struct HeatMap: View {
    @Environment(\.palette) private var palette
    let groups: [SensorGroup]
    let onOpen: (Sensor.Place) -> Void
    @State private var hovered: Sensor?

    /// The map's rows: the hot blocks on top, the package under it all.
    private var rows: [[SensorGroup]] {
        [[.performance, .efficiency, .gpu], [.cpuDie, .die, .memory], [.package]].map { places in
            places.compactMap { place in groups.first { $0.place == place } }
        }.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(alignment: .firstTextBaseline, spacing: Space.md) {
                Text(hovered.map { live($0).name } ?? "The chip now").font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                if let sensor = hovered.map(live) {
                    Text(reading(sensor)).font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink2.color)
                }
                Spacer(minLength: Space.md)
                legend
            }
            .lineLimit(1)
            .frame(height: 18)
            VStack(spacing: Space.sm) {
                ForEach(rows, id: \.first?.place) { row in
                    WeightedRow(weights: row.map(weight)) {
                        ForEach(row) { group in
                            HeatBlock(group: group, columns: columns(group), wide: group.place == .package, hovered: $hovered)
                                .onTapGesture { onOpen(group.place) }
                        }
                    }
                }
            }
        }
        .padding(Space.lg)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }

    /// The hovered sensor's newest reading.
    private func live(_ sensor: Sensor) -> Sensor {
        groups.first { $0.place == sensor.place }?.sensors.first { $0.id == sensor.id } ?? sensor
    }

    private func reading(_ s: Sensor) -> String {
        let average = String(format: "%.1f°C", s.celsius)
        return s.peak - s.celsius >= 0.5 ? "\(average), up to \(String(format: "%.1f°C", s.peak))" : average
    }

    private func weight(_ group: SensorGroup) -> CGFloat {
        switch group.place {
        case .performance: 5
        case .cpuDie: 4
        case .gpu, .die: 3
        default: 2
        }
    }

    private func columns(_ group: SensorGroup) -> Int {
        let n = group.sensors.count
        switch group.place {
        case .package: return min(n, 20)
        case .performance: return n <= 5 ? n : min((n + 1) / 2, 8)
        case .cpuDie: return n <= 5 ? n : 5
        default: return n <= 2 ? 1 : n <= 6 ? 2 : 4
        }
    }

    private var legend: some View {
        HStack(spacing: 6) {
            Text("30°")
            Capsule()
                .fill(LinearGradient(colors: stride(from: 30.0, through: 105, by: 15).map { HeatScale.color($0, palette).color },
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: 96, height: 6)
            Text("105°C")
        }
        .font(.ui(.xxs)).foregroundStyle(palette.ink3.color)
        .accessibilityHidden(true)
    }
}

/// Children side by side, each its share of the width, all as tall as the
/// tallest.
private struct WeightedRow: Layout {
    let weights: [CGFloat]
    let spacing: CGFloat

    @MainActor init(weights: [CGFloat], spacing: CGFloat = Space.sm) {
        self.weights = weights
        self.spacing = spacing
    }

    private func widths(_ width: CGFloat) -> [CGFloat] {
        let total = max(weights.reduce(0, +), 0.01), room = width - spacing * CGFloat(max(weights.count - 1, 0))
        return weights.map { room * $0 / total }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let height = zip(subviews, widths(width)).map { $0.sizeThatFits(.init(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(bounds.width)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

private struct HeatBlock: View {
    @Environment(\.palette) private var palette
    let group: SensorGroup
    let columns: Int
    /// Many small cells in a strip: no figures inside.
    let wide: Bool
    @Binding var hovered: Sensor?
    @State private var inside = false

    /// The block says enough about where it is to leave "cores" out.
    private var short: String {
        switch group.place {
        case .performance: "Performance"
        case .efficiency: "Efficiency"
        case .die: "Fabric"
        default: group.place.title
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    Text(short).fixedSize()
                    Text(group.place == .efficiency ? "E cores" : short)
                }
                .foregroundStyle((inside ? palette.ink : palette.ink2).color)
                Spacer(minLength: 0)
                Text("\(Int(group.average.rounded()))°").monospacedDigit().foregroundStyle(palette.ink.color)
            }
            .font(.ui(.xs)).lineLimit(1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 6), spacing: 3), count: max(columns, 1)), spacing: 3) {
                ForEach(group.sensors) { sensor in
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(HeatScale.color(sensor.celsius, palette).color)
                        .frame(height: wide ? 16 : 34)
                        .overlay {
                            if !wide {
                                Text("\(Int(sensor.celsius.rounded()))").font(.ui(.xxs, .medium)).monospacedDigit()
                                    .foregroundStyle(HeatScale.ink(sensor.celsius, palette).color)
                            }
                        }
                        .overlay {
                            if hovered?.id == sensor.id {
                                RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(palette.ink.color, lineWidth: 1.5)
                            }
                        }
                        .onHover { over in
                            if over { hovered = sensor } else if hovered?.id == sensor.id { hovered = nil }
                        }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.bg.opacity(0.5).color, in: .rect(cornerRadius: Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            .strokeBorder((inside ? palette.lineStrong : palette.line).color))
        .contentShape(.rect)
        .onHover { inside = $0 }
        .help("Show these sensors")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.place.title), \(Int(group.average.rounded())) degrees on average, \(Int(group.hottest.rounded())) at most")
        .accessibilityAddTraits(.isButton)
    }
}

/// Groups of sensors as rows; a row opens onto its sensors.
private struct SensorList: View {
    @Environment(\.palette) private var palette
    let title: String
    let groups: [SensorGroup]
    @Binding var open: Set<Sensor.Place>

    var body: some View {
        if !groups.isEmpty {
            Pane(title) {
                VStack(spacing: 0) {
                    ForEach(groups) { group in
                        Hairline()
                        SensorRow(group: group, open: open.contains(group.place)) {
                            if group.sensors.count > 1 { open.formSymmetricDifference([group.place]) }
                        }
                        .id(group.place)
                    }
                }
            }
        }
    }
}

private struct SensorRow: View {
    @Environment(\.palette) private var palette
    let group: SensorGroup
    let open: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: Space.md) {
                    Image(systemName: "chevron.right").font(.ui(.xxs, .semibold)).foregroundStyle(palette.ink3.color)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .opacity(group.sensors.count > 1 ? 1 : 0)
                        .frame(width: 10)
                    Text(group.place.title).foregroundStyle(palette.ink.color)
                    if group.sensors.count > 1 {
                        Text("\(group.sensors.count)").font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                    }
                    Spacer(minLength: Space.md)
                    HeatBar(low: group.average, high: group.hottest, height: 6).frame(minWidth: 60, maxWidth: 180)
                    Text("\(Int(group.average.rounded()))°").monospacedDigit().foregroundStyle(palette.ink.color)
                        .frame(width: 36, alignment: .trailing)
                    Text(group.hottest - group.average >= 1 ? "up to \(Int(group.hottest.rounded()))°" : "")
                        .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                        .frame(width: 64, alignment: .trailing)
                }
                .font(.ui(.sm)).lineLimit(1)
                .padding(.horizontal, Space.lg)
                .frame(height: 38)
                .background((hovering && group.sensors.count > 1 ? palette.hover : palette.hover.opacity(0)).color)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel("\(group.place.title), \(Int(group.average.rounded())) degrees")
            .accessibilityValue(group.sensors.count > 1 ? (open ? "Expanded" : "Collapsed") : "")
            if open, group.sensors.count > 1 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: Space.xxl)], spacing: 0) {
                    ForEach(group.sensors) { sensor in
                        HStack(spacing: Space.sm) {
                            Circle().fill(HeatScale.color(sensor.celsius, palette).color).frame(width: 8, height: 8)
                            Text(sensor.name).foregroundStyle(palette.ink2.color)
                            Spacer(minLength: Space.sm)
                            Text(String(format: "%.1f°", sensor.celsius)).monospacedDigit().foregroundStyle(palette.ink.color)
                        }
                        .font(.ui(.xs)).lineLimit(1)
                        .frame(height: 24)
                        .help(sensor.peak - sensor.celsius >= 0.5
                            ? "Up to \(String(format: "%.1f", sensor.peak))° at its hottest point. SMC key \(sensor.id)" : "SMC key \(sensor.id)")
                    }
                }
                .padding(.leading, 38).padding(.trailing, Space.lg).padding(.bottom, Space.md)
            }
        }
    }
}

private struct FansPane: View {
    @Environment(\.palette) private var palette
    let fans: [Fan]

    var body: some View {
        Pane("Fans") {
            HStack(spacing: Space.lg) {
                ForEach(fans.indices, id: \.self) { i in
                    VStack(spacing: Space.xs) {
                        Gauge(value: fans[i].share)
                            .overlay { Text("\(Int((fans[i].share * 100).rounded()))%").font(.ui(.xs, .medium)).monospacedDigit().foregroundStyle(palette.ink2.color) }
                            .frame(width: 64, height: 64)
                            .padding(Space.xs)
                        Text(fans[i].rpm < 1 ? "Resting" : "\(Int(fans[i].rpm.rounded()).formatted()) rpm")
                            .font(.ui(.sm)).monospacedDigit().foregroundStyle(palette.ink.color)
                        if fans.count > 1 {
                            Text("Fan \(i + 1)")
                                .font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .help("From \(Int(fans[i].min).formatted()) to \(Int(fans[i].max).formatted()) rpm")
                }
            }
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.lg)
        }
    }
}

private struct BatteryPane: View {
    @Environment(\.palette) private var palette
    let battery: BatteryState

    private var state: String {
        battery.charging ? "Charging" : battery.plugged ? "Plugged in, not charging" : "On battery"
    }

    private var facts: [(String, String)] {
        var facts = [("Health", battery.health > 0 ? "\(Int(battery.health.rounded()))% of new" : "–"),
                     ("Cycles", battery.cycles.formatted())]
        if battery.celsius > 0 { facts.append(("Temperature", String(format: "%.1f°C", battery.celsius))) }
        if battery.watts != 0 { facts.append(("Power", SystemFormat.watts(abs(battery.watts)))) }
        // Plugged in and not charging, the estimate means nothing.
        if let minutes = battery.minutes, battery.charging || !battery.plugged {
            facts.append((battery.charging ? "Until full" : "Until empty", SystemFormat.minutes(minutes)))
        }
        return facts
    }

    var body: some View {
        let low = battery.percent <= 20 && !battery.plugged
        Pane("Battery") {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(battery.percent.rounded()))%").font(.title(.xxl)).monospacedDigit()
                        .foregroundStyle(palette.ink.color)
                    Spacer()
                    Text(state).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                }
                Meter(value: battery.percent / 100, tone: low ? .warn : .ok, height: 10)
                VStack(spacing: 6) {
                    ForEach(facts, id: \.0) { key, value in
                        HStack {
                            Text(key).foregroundStyle(palette.ink3.color)
                            Spacer()
                            Text(value).foregroundStyle(palette.ink.color).monospacedDigit()
                        }
                        .font(.ui(.sm))
                    }
                }
                .padding(.top, Space.xs)
            }
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.lg)
        }
    }
}
