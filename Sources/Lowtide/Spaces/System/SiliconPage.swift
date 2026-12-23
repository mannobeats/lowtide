import LowtideKit
import SwiftUI

/// System → Silicon: how the Mac is doing, the chip as a live floorplan,
/// where the watts and the memory bandwidth go, heat, and ten minutes of
/// history.
struct SiliconPage: View {
    @Environment(\.palette) private var palette
    var model = SystemModel.shared

    @ViewBuilder
    private func panels(_ sample: SystemSample) -> some View {
        Group {
            PowerPanel(sample: sample)
            BandwidthPanel(sample: sample, chip: model.chip)
            ThermalPanel(sample: sample, fans: model.detail?.fans ?? [])
        }
        .frame(minWidth: 180, idealWidth: 180, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .card(padding: Space.lg)
    }

    var body: some View {
        PageScaffold {
            PageHero(title, detail: detail, art: "system") {
                Button("Show Processes") { AppModel.shared.open(.processes) }.buttonStyle(.primary)
            }
        } content: {
            SiliconMap()
            if let sample = model.latest {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Space.xl) { panels(sample) }.fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: Space.xl) { panels(sample) }
                }
            }
            Timelines(model: model)
        }
        .systemFeed("page.silicon")
    }

    private var title: String {
        guard let sample = model.latest else { return model.chip?.name ?? "This Mac" }
        // Words only: the hero animates its title, and a figure in it would
        // have the whole header redrawing every second.
        return SystemFormat.mood(thermal: sample.thermal, peak: sample.cpuPeak, cpu: sample.cpu, gpu: sample.gpu)
    }

    private var detail: String {
        guard let chip = model.chip else { return "Reading the chip…" }
        var parts = ["\(chip.name) with \(chip.performance) performance and \(chip.efficiency) efficiency cores"]
        if chip.efficiency == 0 { parts = ["\(chip.name) with \(chip.cores) cores"] }
        if chip.gpuCores > 0 { parts.append("\(chip.gpuCores) GPU cores") }
        parts.append("\(SystemFormat.memory(chip.memory)) of memory")
        let about = parts.joined(separator: ", ")
        guard let watts = model.latest?.power.total, watts > 0 else { return about }
        return "Drawing \(Int(watts.rounded())) W. \(about)"
    }
}

/// Where the watts go: the chip's blocks, the rest of it, the rest of the Mac.
private struct PowerPanel: View {
    @Environment(\.palette) private var palette
    let sample: SystemSample

    private struct Part: Identifiable {
        let id: String
        let watts: Double
        let color: Color
        var about = false
        var help = ""
    }

    private var parts: [Part] {
        let p = sample.power
        var parts: [Part] = []
        // Zero CPU watts only means nobody said.
        if p.cpu > 0 {
            parts.append(Part(id: "CPU", watts: p.cpu, color: palette.brand.color, about: p.cpuEstimated,
                              help: p.cpuEstimated ? "Added up from every process: this version of macOS doesn't report the CPU's total" : ""))
        }
        parts.append(Part(id: "GPU", watts: p.gpu, color: palette.brand.opacity(0.6).color))
        if p.ane > 0 { parts.append(Part(id: "Neural Engine", watts: p.ane, color: palette.brand.opacity(0.35).color)) }
        if p.dram > 0 { parts.append(Part(id: "Memory", watts: p.dram, color: palette.ink2.color)) }
        if p.soc > 0 {
            parts.append(Part(id: "Rest of the chip", watts: p.restOfChip, color: palette.ink3.color,
                              help: "Memory, its controllers and the other engines"))
        }
        if p.system > 0 {
            parts.append(Part(id: "Rest of the Mac", watts: p.restOfMac, color: palette.ink4.color, help: "Display, SSD, radios and fans"))
        }
        return parts
    }

    var body: some View {
        let total = sample.power.total
        VStack(alignment: .leading, spacing: Space.md) {
            PanelHeading(title: "Power", value: total > 0 ? SystemFormat.watts(total) : "–")
            StackedBar(parts: parts.map { .init(id: $0.id, value: $0.watts, color: $0.color, help: "\($0.id): \(SystemFormat.watts($0.watts))") },
                       total: total, height: 10)
            VStack(spacing: 6) {
                ForEach(parts) { part in
                    FactRow(label: part.id, value: (part.about ? "about " : "") + SystemFormat.watts(part.watts), dot: part.color)
                        .help(part.help)
                }
            }
        }
    }
}

/// Memory bandwidth: how much, against the chip's peak, and who moves it.
private struct BandwidthPanel: View {
    @Environment(\.palette) private var palette
    let sample: SystemSample
    let chip: ChipInfo?

    private static let mainClients = ["CPU", "GPU", "Display"]

    /// The same four rows every second, so nothing below jumps.
    private var rows: [(String, Double)] {
        let main = Self.mainClients.map { ($0, sample.traffic($0)) }
        let other = sample.memTraffic.filter { !Self.mainClients.contains($0.client) }.reduce(0) { $0 + $1.bytes }
        return main + [("Other", other)]
    }

    var body: some View {
        let total = sample.memoryBandwidth
        let peak = chip.flatMap { SystemFormat.peakBandwidth($0.name) }
        let top = max(1, rows.map(\.1).max() ?? 1)
        VStack(alignment: .leading, spacing: Space.md) {
            PanelHeading(title: "Memory traffic", value: SystemFormat.bandwidth(total))
            Meter(value: total / 1e9 / (peak ?? max(total / 1e9, 1)), height: 10)
                .help("\(SystemFormat.bandwidth(sample.memRead)) read, \(SystemFormat.bandwidth(sample.memWrite)) written")
            if let peak {
                Text("\(Int((total / 1e9 / peak * 100).rounded()))% of the \(Int(peak)) GB/s it can move")
                    .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color).lineLimit(1)
            }
            VStack(spacing: 6) {
                ForEach(rows, id: \.0) { client, bytes in
                    HStack(spacing: Space.sm) {
                        Text(client).foregroundStyle(palette.ink2.color).frame(width: 56, alignment: .leading)
                        Meter(value: bytes / top).opacity(0.75)
                        Text(bytes >= 5e7 ? SystemFormat.bandwidth(bytes) : "–")
                            .foregroundStyle(palette.ink.color).monospacedDigit()
                            .frame(width: 72, alignment: .trailing)
                    }
                    .font(.ui(.xs)).lineLimit(1)
                }
            }
        }
    }
}

private struct ThermalPanel: View {
    @Environment(\.palette) private var palette
    let sample: SystemSample
    let fans: [Fan]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            PanelHeading(title: "Heat", value: SystemFormat.celsius(sample.cpuPeak), tone: Tone.heat(sample.cpuPeak) == .neutral ? nil : Tone.heat(sample.cpuPeak))
            HeatBar(low: sample.cpuTemp, high: sample.cpuPeak)
            Text(sample.thermal == .nominal ? "Not slowing down for heat" : "macOS is slowing the chip to cool it")
                .font(.ui(.xs)).foregroundStyle((sample.thermal == .nominal ? palette.ink3 : palette.warn).color).lineLimit(1)
            VStack(spacing: 6) {
                FactRow(label: "CPU, average", value: SystemFormat.celsius(sample.cpuTemp))
                FactRow(label: "GPU, average", value: SystemFormat.celsius(sample.gpuTemp))
                ForEach(fans.indices, id: \.self) { i in
                    FactRow(label: fans.count > 1 ? "Fan \(i + 1)" : "Fan",
                            value: fans[i].rpm < 1 ? "Resting" : "\(Int(fans[i].rpm.rounded()).formatted()) rpm")
                        .help("\(Int((fans[i].share * 100).rounded()))% of its range")
                }
            }
        }
        .contentShape(.rect)
        .contextMenu { Button("Show All Sensors") { AppModel.shared.open(.sensors) } }
    }
}

/// A stretch of the heat scale, from an average to the hottest point.
struct HeatBar: View {
    @Environment(\.palette) private var palette
    let low: Double
    let high: Double
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let a = HeatScale.share(low) * geo.size.width, b = HeatScale.share(high) * geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(palette.fill.color)
                Capsule()
                    .fill(LinearGradient(colors: stride(from: 30.0, through: 105, by: 15).map { HeatScale.color($0, palette).color },
                                         startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) { Capsule().frame(width: max(b, height)) }
                if b - a > 3 {
                    Rectangle().fill(palette.surface.color).frame(width: 2).offset(x: a)
                }
            }
        }
        .frame(height: height)
        .help("\(Int(low.rounded()))°C on average, \(Int(high.rounded()))°C at the hottest point")
        .accessibilityHidden(true)
    }
}

/// Ten minutes of each measure. Point at any of them and all show that
/// moment.
private struct Timelines: View {
    @Environment(\.palette) private var palette
    let model: SystemModel
    /// Seconds before the newest reading.
    @State private var moment: Double?

    var body: some View {
        let total = Double(model.latest?.memory.total ?? 0) / 1_073_741_824
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(alignment: .firstTextBaseline) {
                Text("Last 10 minutes").font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                Spacer()
                if let moment {
                    Text(Self.ago(moment)).font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Space.xxl, alignment: .top)],
                      alignment: .leading, spacing: Space.xl) {
                timeline("CPU", model.series { $0.cpu }, max: 100) { "\(Int($0.rounded()))%" }
                timeline("GPU", model.series(.chip) { $0.gpu }, max: 100) { "\(Int($0.rounded()))%" }
                timeline("Power", model.series(.power) { $0.power.total }) { SystemFormat.watts($0) }
                timeline("CPU temperature", model.series(.heat) { $0.cpuTemp }, max: 110) { "\(Int($0.rounded()))°C" }
                timeline("Memory used", model.series { Double($0.memory.used) / 1_073_741_824 }, max: total > 0 ? total : nil) {
                    String(format: "%.1f GB", $0)
                }
                timeline("Memory traffic", model.series(.chip) { $0.memoryBandwidth }) { SystemFormat.bandwidth($0) }
                timeline("Disk", model.series { $0.diskRead + $0.diskWrite }) { SystemFormat.rate($0) }
                timeline("Network", model.series { $0.network.bytesIn + $0.network.bytesOut }) { SystemFormat.rate($0) }
            }
        }
    }

    private func timeline(_ label: String, _ points: [ChartPoint], max: Double? = nil, _ format: @escaping (Double) -> String) -> some View {
        Timeline(label: label, points: points, max: max, format: format, moment: $moment)
    }

    private static func ago(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s < 60 ? "\(s) s ago" : "\(s / 60) min \(s % 60) s ago"
    }
}

private struct Timeline: View {
    @Environment(\.palette) private var palette
    let label: String
    let points: [ChartPoint]
    var max: Double?
    let format: (Double) -> String
    @Binding var moment: Double?

    /// The reading shown: the one under the pointer, else the newest.
    private var shown: ChartPoint? {
        guard let moment else { return points.last }
        return points.min { abs($0.age - moment) < abs($1.age - moment) }.flatMap { abs($0.age - moment) < 5 ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(palette.ink3.color).lineLimit(1)
                Spacer(minLength: Space.sm)
                Text(shown.map { format($0.value) } ?? "–").foregroundStyle(palette.ink.color).monospacedDigit()
            }
            .font(.ui(.xs))
            FlowChart(points: points, span: 600, maxValue: max ?? Swift.max(1, points.map(\.value).max() ?? 1) * 1.15,
                      color: palette.brand, glides: false)
                .frame(height: 48)
                .overlay(alignment: .bottom) { Hairline() }
                .overlay {
                    GeometryReader { geo in
                        if let moment {
                            Rectangle().fill(palette.ink3.color).frame(width: 1)
                                .offset(x: geo.size.width * (1 - moment / 600))
                        }
                        Color.clear.contentShape(.rect).onContinuousHover { phase in
                            switch phase {
                            case .active(let at): moment = min(Swift.max(600 * (1 - at.x / Swift.max(geo.size.width, 1)), 0), 600)
                            case .ended: moment = nil
                            }
                        }
                    }
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(points.last.map { format($0.value) } ?? "no reading yet")")
    }
}
