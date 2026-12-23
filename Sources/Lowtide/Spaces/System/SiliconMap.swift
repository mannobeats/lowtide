import LowtideKit
import SwiftUI

/// The chip as a floorplan. Every core is a window onto its own last
/// minute, the GPU's cores share one, and memory and the engines run along
/// the bottom. Point at a core and its block says more.
struct SiliconMap: View {
    @Environment(\.palette) private var palette
    var model = SystemModel.shared

    var body: some View {
        if let chip = model.chip, let sample = model.latest {
            VStack(spacing: Space.md) {
                SplitLayout(threshold: 640, ratio: 0.56) {
                    CPUSide(chip: chip, sample: sample, model: model)
                    GPUSide(chip: chip, sample: sample, points: model.series(.chip, last: 63, \.gpu))
                }
                SplitLayout(threshold: 640, ratio: 0.56) {
                    MemoryStrip(chip: chip, sample: sample)
                    HStack(spacing: Space.md) {
                        EngineBlock(label: "Neural Engine", client: "Neural Engine", watts: sample.power.ane, sample: sample, model: model)
                        EngineBlock(label: "Media engines", client: "Media", watts: 0, sample: sample, model: model)
                    }
                }
            }
            .padding(Space.md)
            .card(radius: Radius.xl)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(chip.name): live load, clocks, temperatures and power")
        } else {
            // The map's own shape, so nothing jumps when it fills in.
            VStack(spacing: Space.md) {
                HStack(spacing: Space.md) { ghost; ghost }.frame(height: 268)
                HStack(spacing: Space.md) { ghost; ghost }.frame(height: 96)
            }
            .padding(Space.md)
            .card(radius: Radius.xl)
            .accessibilityLabel("Reading the chip")
        }
    }

    private var ghost: some View {
        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).fill(palette.fill.color)
    }
}

/// A block of the floorplan: its name, a line of what it's doing, its heat.
private struct Block<Content: View>: View {
    @Environment(\.palette) private var palette
    let label: String
    let meta: String
    var heat: SensorGroup?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text(label).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                Spacer(minLength: 0)
                if let heat { HeatChip(heat: heat) }
            }
            Text(meta).font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color).lineLimit(1)
                .padding(.top, 2).padding(.bottom, 10)
            content
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.bg.opacity(0.5).color, in: .rect(cornerRadius: Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(palette.line.color))
    }
}

/// A temperature with its color on the heat scale beside it.
private struct HeatChip: View {
    @Environment(\.palette) private var palette
    let heat: SensorGroup

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(HeatScale.color(heat.average, palette).color).frame(width: 8, height: 8)
                .overlay(Circle().strokeBorder(palette.lineStrong.color, lineWidth: 0.5))
            Text("\(Int(heat.average.rounded()))°C").font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink2.color)
        }
        .help("Average of \(LowtideFormat.count(heat.sensors.count, "sensor")), the hottest point \(Int(heat.hottest.rounded()))°C")
    }
}

/// One core: its last minute flowing behind its load and clock.
private struct CoreTile: View {
    @Environment(\.palette) private var palette
    let core: CoreLoad
    let points: [ChartPoint]
    let lit: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(Text("\(Int(core.usage.rounded()))").font(.title(.lg)).foregroundStyle(palette.ink.color))\(Text("%").font(.ui(.xs)).foregroundStyle(palette.ink3.color))")
                .monospacedDigit()
            Spacer(minLength: Space.xs)
            Text(core.mhz > 0 ? SystemFormat.clock(core.mhz) : "Idle")
                .font(.ui(.xxs)).monospacedDigit().foregroundStyle(palette.ink2.color).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, Space.sm)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        // The history dims behind the number, so both read.
        .background(LinearGradient(colors: [palette.surface.opacity(0.8).color, palette.surface.opacity(0).color],
                                   startPoint: .leading, endPoint: .init(x: 0.75, y: 0.5)))
        .background(FlowChart(points: points, maxValue: 100, color: palette.brand, fill: 0.24, line: 1.25))
        .background(palette.fill.color)
        .clipShape(.rect(cornerRadius: Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            .strokeBorder((lit ? palette.brand.opacity(0.7) : palette.line).color))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(core.kind == .efficiency ? "Efficiency" : "Performance") core, \(Int(core.usage.rounded())) percent busy")
    }
}

private struct CPUSide: View {
    let chip: ChipInfo
    let sample: SystemSample
    let model: SystemModel
    @State private var hovered: Int?

    var body: some View {
        let performance = sample.cores.indices.filter { sample.cores[$0].kind == .performance }
        let efficiency = sample.cores.indices.filter { sample.cores[$0].kind == .efficiency }
        VStack(spacing: Space.md) {
            block("Performance cores", performance, sample.clusters.filter { $0.name.hasPrefix("PCPU") },
                  heat: sample.heat.first { $0.place == .performance } ?? sample.heat.first { $0.place == .cpuDie })
            if !efficiency.isEmpty {
                block("Efficiency cores", efficiency, sample.clusters.filter { $0.name.hasPrefix("ECPU") },
                      heat: sample.heat.first { $0.place == .efficiency })
            }
        }
    }

    private func block(_ label: String, _ cores: [Int], _ clusters: [ClusterLoad], heat: SensorGroup?) -> some View {
        let columns = cores.count <= 4 ? max(cores.count, 1) : cores.count <= 12 ? (cores.count + 1) / 2 : 8
        return Block(label: label, meta: meta(cores, clusters), heat: heat) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: max(columns, cores.count == 2 ? 4 : columns)),
                      spacing: 6) {
                ForEach(cores, id: \.self) { i in
                    CoreTile(core: sample.cores[i], points: model.series(last: 63) { i < $0.cores.count ? $0.cores[i].usage : 0 },
                             lit: hovered == i)
                        .onHover { inside in
                            if inside { hovered = i } else if hovered == i { hovered = nil }
                        }
                }
            }
        }
    }

    /// The block's own figures, or those of the core under the pointer.
    private func meta(_ cores: [Int], _ clusters: [ClusterLoad]) -> String {
        if let hovered, let place = cores.firstIndex(of: hovered) {
            let minute = model.series(last: 60) { hovered < $0.cores.count ? $0.cores[hovered].usage : 0 }.map(\.value)
            let average = minute.isEmpty ? 0 : minute.reduce(0, +) / Double(minute.count)
            return "Core \(place + 1): \(Int(average.rounded()))% on average this minute, \(Int((minute.max() ?? 0).rounded()))% at most"
        }
        let load = cores.isEmpty ? 0 : cores.reduce(0) { $0 + sample.cores[$1].usage } / Double(cores.count)
        let clocks = clusters.map(\.mhz).filter { $0 > 0 }
        let busy = "\(Int(load.rounded()))% busy"
        guard let slow = clocks.min(), let fast = clocks.max() else { return busy }
        return fast - slow < 100 ? "\(busy) at \(SystemFormat.clock(fast))"
            : "\(busy), \(SystemFormat.clock(slow)) to \(SystemFormat.clock(fast))"
    }
}

/// The GPU is one engine: its cores are one window onto its last minute.
private struct GPUSide: View {
    @Environment(\.palette) private var palette
    let chip: ChipInfo
    let sample: SystemSample
    let points: [ChartPoint]

    var body: some View {
        let count = max(chip.gpuCores, 8)
        let columns = count >= 24 ? 8 : Int(Double(count).squareRoot().rounded(.up))
        Block(label: chip.gpuCores > 0 ? "GPU, \(chip.gpuCores) cores" : "GPU", meta: meta,
              heat: sample.heat.first { $0.place == .gpu }) {
            ZStack {
                CoreGrid(count: count, columns: columns).fill(palette.fill.color)
                FlowChart(points: points, maxValue: 100, color: palette.brand, fill: 0.55, line: 0)
                    .mask(CoreGrid(count: count, columns: columns))
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("GPU, \(Int(sample.gpu.rounded())) percent busy")
    }

    private var meta: String {
        var parts = ["\(Int(sample.gpu.rounded()))% busy" + (sample.gpuMHz > 0 ? " at \(SystemFormat.clock(sample.gpuMHz))" : "")]
        if sample.power.gpu > 0 { parts.append(SystemFormat.watts(sample.power.gpu)) }
        return parts.joined(separator: " · ")
    }
}

/// The GPU's cores as one shape.
nonisolated private struct CoreGrid: Shape {
    let count: Int
    let columns: Int
    var gap: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        let rows = max(Int((Double(count) / Double(columns)).rounded(.up)), 1)
        let width = (rect.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let height = (rect.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        guard width > 0, height > 0 else { return Path() }
        return Path { path in
            for i in 0..<count {
                let cell = CGRect(x: rect.minX + CGFloat(i % columns) * (width + gap),
                                  y: rect.minY + CGFloat(i / columns) * (height + gap), width: width, height: height)
                path.addRoundedRect(in: cell, cornerSize: CGSize(width: 5, height: 5), style: .continuous)
            }
        }
    }
}

private struct MemoryStrip: View {
    @Environment(\.palette) private var palette
    let chip: ChipInfo
    let sample: SystemSample

    private var parts: [(label: String, value: UInt64, color: Color)] {
        let m = sample.memory
        return [("Apps", m.app, palette.brand.color), ("Wired", m.wired, palette.brand.opacity(0.55).color),
                ("Compressed", m.compressed, palette.brand.opacity(0.3).color), ("Cached", m.cached, palette.ink4.color)]
    }

    var body: some View {
        let m = sample.memory
        let total = m.total > 0 ? m.total : max(chip.memory, 1)
        Block(label: "Unified memory", meta: meta(m, total)) {
            VStack(alignment: .leading, spacing: Space.sm) {
                StackedBar(parts: parts.map { .init(id: $0.label, value: Double($0.value), color: $0.color,
                                                    help: "\($0.label): \(SystemFormat.memory($0.value))") },
                           total: Double(total), height: 10)
                HStack(spacing: Space.lg) {
                    ForEach(parts, id: \.label) { part in
                        HStack(spacing: 6) {
                            LegendDot(color: part.color)
                            Text(part.label).foregroundStyle(palette.ink3.color)
                            Text(SystemFormat.memory(part.value)).foregroundStyle(palette.ink2.color)
                        }
                        .font(.ui(.xxs)).monospacedDigit().lineLimit(1).fixedSize()
                    }
                }
            }
        }
    }

    private func meta(_ m: MemoryState, _ total: UInt64) -> String {
        var text = "\(SystemFormat.memory(m.used)) of \(SystemFormat.memory(total)) used"
        if m.swapUsed > 0 { text += ", \(SystemFormat.memory(m.swapUsed)) swapped" }
        switch m.pressure {
        case .normal: return text
        case .warning: return text + " · pressure is high"
        case .critical: return text + " · pressure is critical"
        }
    }
}

/// The Neural Engine or the video engines: known by the memory they move,
/// which works even where macOS keeps their watts to itself.
private struct EngineBlock: View {
    @Environment(\.palette) private var palette
    let label: String
    let client: String
    let watts: Double
    let sample: SystemSample
    let model: SystemModel

    var body: some View {
        let points = model.series(.chip, last: 63) { $0.traffic(client) }
        let rate = sample.traffic(client)
        Block(label: label, meta: watts > 0.01 ? SystemFormat.watts(watts) : rate > 1e6 ? SystemFormat.rate(rate) : "Idle") {
            FlowChart(points: points, maxValue: max(points.map(\.value).max() ?? 0, 5e7) * 1.1, color: palette.brand)
                .frame(maxWidth: .infinity, minHeight: 26, maxHeight: .infinity)
                .background(alignment: .bottom) { Hairline() }
        }
        .help(client == "Media" ? "Video encoding and decoding" : "Runs machine learning")
    }
}
