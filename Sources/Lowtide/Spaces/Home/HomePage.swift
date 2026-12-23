import LowtideKit
import SwiftUI

/// Home, as one composition rather than a stack of boxes: on the left the
/// answer in large type, this Mac's vitals and what needs you; on the right
/// the radar; under it all the tide, which rises with how busy the Mac is.
/// Narrow windows stack, radar last.
struct HomePage: View {
    private var model = HomeModel.shared

    var body: some View {
        let checks = model.checks
        let attention = checks.filter(\.attention)
        let fine = checks.filter { !$0.attention }
        let answer = HomeModel.answer(ready: model.ready, attention: attention, fine: fine)
        // The radar has no width of its own, so the layout follows the card's.
        GeometryReader { geo in
            let wide = geo.size.width >= 900
            // Stacked, the page scrolls over the water: it stays at the foot.
            // A short window gets a lower tide, clear of the rows.
            TideWater(level: model.tide?.level ?? 0.08, height: wide ? min(260, max(56, geo.size.height * 0.55 - 250)) : 56)
                .frame(maxHeight: .infinity, alignment: .bottom)
            if wide {
                HStack(alignment: .top, spacing: 56) {
                    ScrollView {
                        column(answer: answer, attention: attention, fine: fine)
                            .padding(.top, 48)
                            .padding(.bottom, 72)
                    }
                    .scrollIndicators(.never)
                    .frame(width: min(540, max(400, geo.size.width * 0.42)))
                    scope
                        .padding(.top, 40)
                        .padding(.bottom, 72)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .padding(.horizontal, 40)
                .frame(maxWidth: 1480)
                .frame(maxWidth: .infinity)
                TideLabel().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 40) {
                        column(answer: answer, attention: attention, fine: fine)
                        scope.frame(height: 420)
                        TideLabel().frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 40)
                    .padding(.bottom, 64)
                }
            }
        }
        .task { await model.start() }
        .task { await model.watchTide() }
    }

    private func column(answer: (title: String, detail: String), attention: [HomeCheck], fine: [HomeCheck]) -> some View {
        VStack(alignment: .leading, spacing: 32) {
            Answer(title: answer.title, detail: answer.detail, needs: !attention.isEmpty, ready: model.ready)
            Vitals()
            if model.ready {
                if !attention.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(attention) { check in
                            FindingRow(check: check)
                            if check != attention.last { Hairline(inset: 60) }
                        }
                    }
                    .card()
                }
                if !fine.isEmpty { WorthKnowing(checks: fine) }
                RecentlyNoticed()
            } else {
                SkeletonRows(count: 3)
            }
        }
        .animation(Motion.base, value: model.ready)
    }

    @ViewBuilder private var scope: some View {
        if SpaceState.isOn(.network) { NetworkScope() } else { NetworkScopeAtRest() }
    }
}

private struct Answer: View {
    @Environment(\.palette) private var palette
    let title: String
    let detail: String
    let needs: Bool
    let ready: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.sm) {
                Circle().fill((needs ? palette.warn : palette.ok).color).frame(width: 6, height: 6)
                    .shadow(color: (needs ? palette.warn : palette.ok).opacity(0.8).color, radius: 5)
                Text(needs ? "Needs you" : "All clear")
                    .font(.ui(.xs, .medium))
                    .foregroundStyle((needs ? palette.warn : palette.ok).color)
            }
            .opacity(ready ? 1 : 0)
            .padding(.bottom, Space.md)
            Text(title)
                .font(.system(size: TextSize.display.rawValue, weight: .semibold))
                .tracking(-0.8)
                .foregroundStyle(palette.ink.color)
                .contentTransition(.numericText())
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.ui(.sm)).lineSpacing(3)
                .foregroundStyle(palette.ink3.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
    }
}

/// One thing that needs you: its space's glyph in its hue, the figure in the
/// sentence, and where a click goes.
private struct FindingRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let check: HomeCheck

    var body: some View {
        Button { AppModel.shared.open(check.page) } label: {
            HStack(spacing: Space.md) {
                let hue = palette.place(check.page.space.hue)
                NavIcon(check.page.space.glyph, size: 16)
                    .foregroundStyle(hue.color)
                    .frame(width: 32, height: 32)
                    .background(hue.opacity(0.14).color, in: .rect(cornerRadius: Radius.md, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Text(check.figure).fontWeight(.semibold).monospacedDigit()) \(check.label)")
                        .font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1)
                    if !check.detail.isEmpty {
                        Text(check.detail).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                    }
                }
                Spacer(minLength: Space.sm)
                Image(systemName: "chevron.right")
                    .font(.ui(.xxs, .semibold))
                    .foregroundStyle((hovering ? palette.ink2 : palette.ink4).color)
                    .offset(x: hovering ? 2 : 0)
            }
            .padding(.horizontal, Space.lg)
            .frame(minHeight: 60)
            .background(hovering ? palette.hover.color : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(check.title)
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
    }
}

/// What's only worth knowing, as figures in a row.
private struct WorthKnowing: View {
    let checks: [HomeCheck]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: "Worth knowing")
            HStack(alignment: .top, spacing: Space.md) {
                ForEach(checks) { Figure(check: $0) }
            }
            .padding(.top, Space.md)
        }
    }

    private struct Figure: View {
        @Environment(\.palette) private var palette
        @State private var hovering = false
        let check: HomeCheck

        var body: some View {
            Button { AppModel.shared.open(check.page) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(check.figure)
                        .font(.title(.xl)).monospacedDigit().tracking(-0.4)
                        .foregroundStyle((hovering ? palette.place(check.page.space.hue) : palette.ink).color)
                    Text(check.label).font(.ui(.xs)).foregroundStyle((hovering ? palette.ink2 : palette.ink3).color).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(check.title)
            .onHover { hovering = $0 }
            .animation(Motion.fast, value: hovering)
        }
    }
}

private struct SectionLabel: View {
    @Environment(\.palette) private var palette
    let text: String
    var body: some View {
        Text(text)
            .font(.ui(.xs, .medium))
            .foregroundStyle(palette.ink3.color)
            .padding(.bottom, Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hairline()
    }
}

/// This Mac at a glance: processors, free space, and live traffic when
/// Network is on.
private struct Vitals: View {
    private var home = HomeModel.shared
    private var network = NetworkModel.shared

    var body: some View {
        HStack(alignment: .top, spacing: Space.xl) {
            Vital(label: "CPU", value: home.tide.map { LowtideFormat.percent($0.cpu) } ?? "–",
                  meta: home.tide.map { "Memory \(LowtideFormat.percent($0.memory))" } ?? "", page: .systemOverview) {
                Sparkline(values: home.cpu, maxValue: max(0.25, home.cpu.max() ?? 0))
            }
            Vital(label: "Disk", value: home.disk.total > 0 ? "\(LowtideFormat.bytes(home.disk.free)) free" : "–",
                  meta: "", tone: home.diskLow ? .bad : .neutral, page: .spaceLens) {
                Meter(value: home.disk.total > 0 ? 1 - Double(home.disk.free) / Double(home.disk.total) : 0,
                      tone: home.diskLow ? .bad : .brand, height: 4)
            }
            if SpaceState.isOn(.network) {
                let last = network.series.last
                Vital(label: "Network", value: "↓ \(LowtideFormat.rate(Double(last?.bytesIn ?? 0)))",
                      meta: "", page: .networkLive) {
                    Sparkline(values: network.series.suffix(90).map { Double($0.bytesIn + $0.bytesOut) })
                }
                .help("↑ \(LowtideFormat.rate(Double(last?.bytesOut ?? 0))) · \(LowtideFormat.count(last?.active ?? 0, "open connection"))")
            }
        }
    }
}

private struct Vital<Graphic: View>: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let label: String
    let value: String
    let meta: String
    var tone: Tone = .neutral
    let page: Page
    @ViewBuilder var graphic: Graphic

    var body: some View {
        Button { AppModel.shared.open(page) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.ui(.xs)).foregroundStyle((hovering ? palette.ink2 : palette.ink3).color)
                Text(value).font(.ui(.base, .medium)).monospacedDigit()
                    .foregroundStyle((tone == .neutral ? palette.ink : tone.color(palette)).color)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.8)
                graphic.frame(height: 22, alignment: .bottom).padding(.top, Space.xs)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(meta)
        .onHover { hovering = $0 }
    }
}

/// What the watchers noticed lately, as quiet lines of type.
private struct RecentlyNoticed: View {
    @Environment(\.palette) private var palette
    private var network = NetworkModel.shared

    static let glyphs: [String: String] = [
        "away": "overnight", "canary": "decoys", "exposure": "secrets", "firstApp": "apps", "flagged": "threats",
        "fleet": "fleet", "newCountry": "network", "tripwire": "threats", "uploadSpike": "network",
    ]

    var body: some View {
        let events = Array(network.overview.events.reversed().prefix(4))
        if SpaceState.isOn(.network), !events.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(text: "Lately")
                ForEach(events) { event in
                    Button {
                        AppModel.shared.open(event.kind == "flagged" ? .threats : .networkLive)
                    } label: {
                        HStack(spacing: 12) {
                            NavIcon(Self.glyphs[event.kind] ?? "network", size: 14)
                                .foregroundStyle((event.severity == .alert ? palette.warn : palette.ink4).color)
                            Text(event.text.masked)
                                .font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(LowtideFormat.ago(Date(timeIntervalSince1970: Double(event.t) / 1000)))
                                .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink4.color)
                        }
                        .frame(height: 36)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
