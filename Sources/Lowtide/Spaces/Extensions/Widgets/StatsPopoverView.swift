import LowtideKit
import SwiftUI

/// Today's traffic and the busiest apps on the network, from the network
/// space's monitor (it registers `WidgetsLifecycle.networkFacts`). Without
/// it the popover shows the interface rates only.
struct NetworkFacts {
    var todayIn: Double
    var todayOut: Double
    /// Name, download and upload per second, busiest first.
    var top: [(name: String, down: Double, up: Double)]
}

/// The popover under the menu-bar widgets: a section for each kind of
/// widget shown, colored like its widgets in the strip.
struct StatsPopoverView: View {
    static let width: CGFloat = 320
    @Environment(\.palette) private var palette
    private var model = SystemModel.shared
    private var store = WidgetsStore.shared
    @State private var contentHeight: CGFloat = 0

    /// What its sections read: the processes only for the CPU's.
    static var feeds: SystemModel.Feeds {
        let shown = WidgetsStore.shared.widgets.map { section($0.metric) }
        return shown.isEmpty || shown.contains(.cpu) ? [.metrics, .processes] : .metrics
    }

    enum Section: Hashable { case cpu, gpu, memory, network, disk, battery, sensors }

    private static func section(_ metric: WidgetMetric) -> Section {
        switch metric {
        case .cpu: .cpu
        case .gpu: .gpu
        case .memory: .memory
        case .network: .network
        case .disk: .disk
        case .battery: .battery
        case .fans, .power, .temperature: .sensors
        }
    }

    private var sections: [Section] {
        let ids = store.widgets.map { Self.section($0.metric) }
        var seen = Set<Section>()
        return (ids.isEmpty ? [.cpu, .memory, .network] : ids).filter { seen.insert($0).inserted }
    }

    /// Whether a section takes the strip's colors: like its widgets, or the
    /// strip's preset for a section shown by default.
    private func tinted(_ section: Section) -> Bool {
        let own = store.widgets.filter { Self.section($0.metric) == section }
        let colors = own.isEmpty ? [store.color] : own.map { $0.color ?? store.color }
        return colors.contains { $0 != .mono }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.element) { i, section in
                        if i > 0 { Hairline() }
                        view(section)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(contentHeight, 1), 640))
            footer
        }
        .frame(width: Self.width)
        .background {
            ZStack {
                VisualEffectBackground(material: .popover)
                palette.overlay.opacity(0.8).color
            }
        }
        .clipShape(.rect(cornerRadius: Radius.xl))
        .overlay(RoundedRectangle(cornerRadius: Radius.xl).strokeBorder(palette.lineStrong.color))
        .foregroundStyle(palette.ink2.color)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(model.latest.map { SystemFormat.mood(thermal: $0.thermal, peak: $0.cpuPeak, cpu: $0.cpu, gpu: $0.gpu) } ?? "Reading…")
                .font(.ui(.base, .semibold)).foregroundStyle(palette.ink.color).lineLimit(1)
            Spacer()
            if let watts = model.latest?.power.total, watts > 0 {
                Text(SystemFormat.watts(watts)).font(.ui(.sm)).monospacedDigit().foregroundStyle(palette.ink2.color)
            }
        }
        .padding(.horizontal, Space.lg)
        .frame(height: 44)
        .hairline()
    }

    private var footer: some View {
        HStack {
            Button("Open Lowtide") {
                StatsPopover.shared.hide()
                AppModel.shared.show(.systemOverview)
            }
            .buttonStyle(.lowtide(.quiet, size: .small))
            if sections.contains(.cpu) {
                Button("Processes") {
                    StatsPopover.shared.hide()
                    AppModel.shared.show(.processes)
                }
                .buttonStyle(.lowtide(.quiet, size: .small))
            }
            Spacer()
            Button {
                StatsPopover.shared.hide()
                AppModel.shared.show(.widgets)
            } label: {
                NavIcon("settings", size: 16).frame(width: 26, height: 26).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.ink3.color)
            .help("Widget settings")
            .accessibilityLabel("Widget settings")
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, 6)
        .hairline(.top)
    }

    @ViewBuilder private func view(_ section: Section) -> some View {
        switch section {
        case .cpu: CPUSection(model: model, tinted: tinted(.cpu))
        case .gpu: GPUSection(model: model, tinted: tinted(.gpu))
        case .memory: MemorySection(model: model, tinted: tinted(.memory))
        case .network: NetworkSection(model: model)
        case .disk: DiskSection(sample: model.latest, tinted: tinted(.disk))
        case .battery: if let battery = model.detail?.battery { BatterySection(battery: battery, tinted: tinted(.battery)) }
        case .sensors: SensorsSection(sample: model.latest, fans: model.detail?.fans ?? [])
        }
    }
}

// MARK: Pieces

private struct PopoverSection<Value: View, Content: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    @ViewBuilder var value: Value
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.ui(.xs, .semibold)).foregroundStyle(palette.ink2.color)
                Spacer(minLength: Space.md)
                value.font(.ui(.base, .semibold)).monospacedDigit().foregroundStyle(palette.ink.color)
            }
            content
        }
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.md)
        .padding(.bottom, 14)
    }
}

/// Label left, figure right; the figure's slot never moves.
private struct Fact<Label: View>: View {
    @Environment(\.palette) private var palette
    @ViewBuilder var label: Label
    let value: String
    var tone: Tone?

    var body: some View {
        HStack(spacing: Space.md) {
            HStack(spacing: 6) { label }.foregroundStyle(palette.ink3.color).lineLimit(1)
            Spacer(minLength: 0)
            Text(value).monospacedDigit().foregroundStyle((tone?.color(palette) ?? palette.ink2).color)
        }
        .font(.ui(.xs))
        .frame(height: 20)
    }
}

extension Fact where Label == Text {
    init(_ label: String, _ value: String, tone: Tone? = nil) {
        self.label = Text(label)
        self.value = value
        self.tone = tone
    }
}

/// The Load ramp in the theme's state colors: ok, warn at ½, bad at 1.
private func heatColor(_ heat: Double, _ p: Palette) -> ColorValue {
    let h = min(max(heat, 0), 1)
    return h <= 0.5 ? p.warn.mixed(with: p.ok, h * 2) : p.bad.mixed(with: p.warn, (h - 0.5) * 2)
}

/// A minute gliding by, newest at the right; `second` drawn as a line on
/// the same scale.
private struct MinuteChart: View {
    @Environment(\.palette) private var palette
    let points: [ChartPoint]
    let max: Double
    var color: ColorValue?
    var second: [ChartPoint]?

    var body: some View {
        ZStack {
            FlowChart(points: points, maxValue: max, color: color ?? palette.brand, fill: 0.18, line: 1.25)
            if let second { FlowChart(points: second, maxValue: max, color: palette.ink3, fill: 0, line: 1) }
        }
        .frame(height: 40)
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityHidden(true)
    }
}

/// A share of something, as a thin track.
private struct ShareBar: View {
    @Environment(\.palette) private var palette
    let share: Double
    var color: Color?

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(palette.fill.color)
                .overlay(alignment: .leading) {
                    Capsule().fill(color ?? palette.ink2.color).frame(width: geo.size.width * min(max(share, 0), 1))
                }
        }
        .frame(height: 4)
        .animation(Motion.base, value: share)
    }
}

/// Three rows' room whether or not they are filled, so nothing below jumps.
private struct Rows<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 2) { content }.frame(minHeight: 64, alignment: .top)
    }
}

private func pct(_ v: Double) -> String { "\(Int(v.rounded()))%" }

// MARK: Sections

private struct CPUSection: View {
    @Environment(\.palette) private var palette
    let model: SystemModel
    let tinted: Bool

    private func color(_ usage: Double) -> ColorValue? {
        tinted ? heatColor(WidgetScale.usage.heat(usage / 100), palette) : nil
    }

    var body: some View {
        let s = model.latest
        PopoverSection(title: "CPU") { Text(s.map { pct($0.cpu) } ?? "–") } content: {
            MinuteChart(points: model.series(last: 63) { $0.cpu }, max: 100, color: s.flatMap { color($0.cpu) })
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array((s?.cores ?? []).enumerated()), id: \.offset) { i, core in
                    // Apart from the other kind, without taking width from its first core.
                    if i > 0, core.kind != s?.cores[i - 1].kind { Color.clear.frame(width: 3, height: 1) }
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3).fill(palette.fill.color)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill((color(core.usage) ?? (core.kind == .efficiency ? palette.ink3 : palette.ink2)).color)
                                    .frame(height: geo.size.height * min(core.usage, 100) / 100)
                            }
                            .clipShape(.rect(cornerRadius: 3))
                    }
                    .help("\(core.kind == .efficiency ? "Efficiency" : "Performance") core: \(pct(core.usage))"
                        + (core.mhz > 0 ? " at \(SystemFormat.clock(core.mhz))" : ""))
                }
            }
            .frame(height: 24)
            Rows {
                ForEach(busiest) { group in
                    Fact(label: {
                        if group.kind == .system {
                            Image(systemName: "apple.logo").font(.ui(.xs)).frame(width: 14)
                        } else {
                            ProcessIcon(app: group.app, size: 14)
                        }
                        Text(group.name.masked).foregroundStyle(palette.ink2.color)
                    }, value: String(format: "%.1f%%", group.cpu))
                }
            }
        }
    }

    private var busiest: [ProcessGroup] {
        Array(ProcessSort.cpu.sorted(ProcessGroup.groups(model.processes ?? [])).prefix(3))
    }
}

private struct GPUSection: View {
    @Environment(\.palette) private var palette
    let model: SystemModel
    let tinted: Bool

    var body: some View {
        let s = model.latest
        PopoverSection(title: "GPU") { Text(s.map { pct($0.gpu) } ?? "–") } content: {
            MinuteChart(points: model.series(.chip, last: 63) { $0.gpu }, max: 100,
                        color: tinted ? s.map { heatColor(WidgetScale.usage.heat($0.gpu / 100), palette) } : nil)
            VStack(spacing: 2) {
                Fact("Clock", s.map { $0.gpuMHz > 0 ? SystemFormat.clock($0.gpuMHz) : "Idle" } ?? "–")
                Fact("Power", s.map { SystemFormat.watts($0.power.gpu) } ?? "–")
                Fact("Temperature", s.map { SystemFormat.celsius($0.gpuTemp) } ?? "–")
            }
        }
    }
}

private struct MemorySection: View {
    @Environment(\.palette) private var palette
    let model: SystemModel
    let tinted: Bool

    var body: some View {
        let m = model.latest?.memory
        let scale = WidgetScale(calm: WidgetScale.memory.calm, hot: WidgetScale.memory.hot,
                                floor: m?.pressure == .critical ? 1 : m?.pressure == .warning ? 0.65 : 0)
        PopoverSection(title: "Memory") {
            Text(m.map { "\(SystemFormat.memory($0.used)) of \(SystemFormat.memory($0.total))" } ?? "–")
        } content: {
            MinuteChart(points: model.series(last: 63) { $0.memory.usedShare }, max: 1,
                        color: tinted ? m.map { heatColor(scale.heat($0.usedShare), palette) } : nil)
            VStack(spacing: 2) {
                if let m, m.pressure != .normal {
                    Fact("Pressure", m.pressure == .critical ? "Critical" : "High", tone: m.pressure == .critical ? .bad : .warn)
                }
                Fact("Apps", m.map { SystemFormat.memory($0.app) } ?? "–")
                Fact("Compressed", m.map { SystemFormat.memory($0.compressed) } ?? "–")
                Fact("Swapped to disk", m.map { $0.swapUsed > 0 ? SystemFormat.memory($0.swapUsed) : "None" } ?? "–")
            }
        }
    }
}

private struct NetworkSection: View {
    @Environment(\.palette) private var palette
    let model: SystemModel

    var body: some View {
        let now = model.latest?.network ?? NetworkRate()
        let down = model.series(last: 63) { $0.network.bytesIn }, up = model.series(last: 63) { $0.network.bytesOut }
        let facts = WidgetsLifecycle.networkFacts?()
        PopoverSection(title: "Network") {
            HStack(spacing: Space.md) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "arrow.down").foregroundStyle(palette.brand.color)
                    Text(SystemFormat.rate(now.bytesIn))
                }
                HStack(spacing: Space.xs) {
                    Image(systemName: "arrow.up").foregroundStyle(palette.ink3.color)
                    Text(SystemFormat.rate(now.bytesOut)).foregroundStyle(palette.ink2.color)
                }
            }
            .font(.ui(.sm, .semibold))
        } content: {
            MinuteChart(points: down, max: max(10_000, (down + up).map(\.value).max() ?? 0) * 1.1, second: up)
            if let facts {
                Fact("Today", "↓ \(SystemFormat.amount(facts.todayIn))  ↑ \(SystemFormat.amount(facts.todayOut))")
                Rows {
                    ForEach(facts.top.prefix(3), id: \.name) { row in
                        Fact(label: { Text(row.name.masked).foregroundStyle(palette.ink2.color) },
                             value: "↓ \(SystemFormat.rate(row.down))  ↑ \(SystemFormat.rate(row.up))")
                    }
                }
            }
        }
    }
}

private struct DiskSection: View {
    @Environment(\.palette) private var palette
    let sample: SystemSample?
    let tinted: Bool

    var body: some View {
        let disk = sample?.disk
        let used = disk?.usedShare ?? 0
        PopoverSection(title: "Disk") { Text(disk.map { _ in pct(used * 100) } ?? "–") } content: {
            ShareBar(share: used, color: tinted ? heatColor(WidgetScale.disk.heat(used), palette).color
                     : used > 0.9 ? palette.warn.color : nil)
            Fact("Free", disk.map { "\(SystemFormat.amount(Double($0.available))) of \(SystemFormat.amount(Double($0.total)))" } ?? "–")
            Fact("Reading and writing", sample.map { SystemFormat.rate($0.diskRead + $0.diskWrite) } ?? "–")
        }
    }
}

private struct BatterySection: View {
    @Environment(\.palette) private var palette
    let battery: BatteryState
    let tinted: Bool

    var body: some View {
        let state = battery.charging ? "Charging" : battery.plugged ? "Plugged in" : "On battery"
        let charge = battery.charging ? palette.ok : heatColor(WidgetScale.battery.heat(battery.percent / 100), palette)
        PopoverSection(title: "Battery") {
            HStack(spacing: Space.xs) {
                if battery.charging { Image(systemName: "bolt.fill").font(.ui(.xs)).foregroundStyle(palette.ok.color) }
                Text(pct(battery.percent))
            }
        } content: {
            ShareBar(share: battery.percent / 100, color: tinted ? charge.color : battery.percent < 15 ? palette.bad.color : nil)
            VStack(spacing: 2) {
                // Plugged in and not charging, the estimate means nothing.
                Fact(state, battery.plugged && !battery.charging ? "Not charging"
                     : battery.minutes.map { SystemFormat.minutes($0) + (battery.charging ? " to full" : " left") } ?? "–")
                Fact("Health", battery.health > 0 ? pct(battery.health) : "–")
                Fact("Cycles", battery.cycles.formatted())
            }
        }
    }
}

private struct SensorsSection: View {
    let sample: SystemSample?
    let fans: [Fan]

    var body: some View {
        let thermal = sample?.thermal ?? .nominal
        PopoverSection(title: "Heat and fans") { Text(sample.map { SystemFormat.celsius($0.cpuTemp) } ?? "–") } content: {
            HeatBar(low: sample?.cpuTemp ?? 0, high: sample?.cpuPeak ?? 0, height: 6)
            VStack(spacing: 2) {
                if thermal != .nominal { Fact("Slowed down by heat", thermal.title, tone: Tone.thermal(thermal)) }
                Fact("GPU", sample.map { SystemFormat.celsius($0.gpuTemp) } ?? "–")
                ForEach(fans.indices, id: \.self) { i in
                    Fact(fans.count > 1 ? "Fan \(i + 1)" : "Fan",
                         fans[i].rpm < 1 ? "Resting" : "\(Int(fans[i].rpm.rounded()).formatted()) rpm")
                }
            }
        }
    }
}
