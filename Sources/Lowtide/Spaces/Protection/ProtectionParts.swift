import AppKit
import LowtideKit
import SwiftUI

/// One of the app's glyphs on a small raised tile, the leading mark of an
/// area or a decoy row.
struct GlyphTile: View {
    @Environment(\.palette) private var palette
    let glyph: String
    var quiet = false
    var tone: Tone?

    var body: some View {
        NavIcon(glyph, size: 16)
            .foregroundStyle((tone?.color(palette) ?? (quiet ? palette.ink4 : palette.ink2)).color)
            .frame(width: 32, height: 32)
            .background((tone?.soft(palette) ?? palette.fill).color, in: .rect(cornerRadius: Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(palette.line.color))
    }
}

/// "Two things need you": counts as words, up to five.
enum CountWords {
    private static let words = ["No", "One", "Two", "Three", "Four", "Five"]
    static func word(_ n: Int) -> String { words.indices.contains(n) ? words[n] : "\(n)" }
}

/// One thing that happened: a tile, what, the command or file behind it, when.
struct EventRow<Leading: View>: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let title: String
    let detail: String?
    let at: Date?
    let open: () -> Void
    @ViewBuilder let leading: Leading

    var body: some View {
        Button(action: open) {
            HStack(spacing: Space.md) {
                leading
                VStack(alignment: .leading, spacing: 1) {
                    Text(title.masked).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    if let detail {
                        // A command or a file is personal as a whole.
                        Text(detail.masked).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                            .lineLimit(1).truncationMode(.middle).privacyBlur()
                    }
                }
                Spacer(minLength: Space.md)
                if let at {
                    Text(LowtideFormat.ago(at)).font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle((hovering ? palette.ink3 : palette.ink4).color)
                    .offset(x: hovering ? 2 : 0)
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.sm + 2)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(hovering ? palette.hover.color : .clear)
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
    }
}

/// Something that needs the person, in one row that opens where it can be
/// dealt with. Installs can be marked reviewed right here.
struct NeedRow: View {
    let finding: ThreatFinding
    private var model: ProtectionModel { .shared }

    init(finding: ThreatFinding) { self.finding = finding }

    var body: some View {
        EventRow(title: title, detail: detail, at: finding.at) { model.open(finding) } leading: {
            if finding.kind == .app, let app = finding.appPath {
                FileIcon(path: app, size: 32)
            } else {
                GlyphTile(glyph: glyph, tone: finding.severity == .alert ? .bad : .warn)
            }
        }
        .contextMenu {
            Button("Open") { model.open(finding) }
            if let id = finding.runID {
                Button("Mark as Reviewed") { RunsStore.shared.review([id]) }
            }
            if let path = finding.appPath ?? finding.path {
                Divider()
                Button("Show in Finder") { FileActions.reveal(path) }
                Button("Copy Path") { FileActions.copy(FileActions.expand(path)) }
            }
        }
    }

    /// What happened, never the command itself: that goes under it.
    private var title: String {
        switch finding.kind {
        case .install: finding.detail.map { String($0.prefix { $0 != ":" }) } ?? "An install did something unusual"
        case .app: "\(ProgramNames.title(finding.title)) looks suspicious"
        default: finding.title
        }
    }

    private var detail: String? {
        switch finding.kind {
        case .install: finding.title + (evidence.map { " · \($0)" } ?? "")
        case .app: finding.reasons.map(\.label).joined(separator: " · ")
        default: finding.detail.map(Paths.tilde)
        }
    }

    /// The file or command an install's finding names, when it's short enough to help.
    private var evidence: String? {
        guard let text = finding.detail, let colon = text.firstIndex(of: ":") else { return nil }
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty || rest.count > 40 ? nil : rest
    }

    private var glyph: String {
        switch finding.kind {
        case .install: "install-watch"
        case .decoy: "decoys"
        case .secret: "secrets"
        case .startup: "login-items"
        default: "threats"
        }
    }
}

/// Two weeks of installs, a column a day: how many, and which needed a look.
struct InstallStrip: View {
    @Environment(\.palette) private var palette
    let runs: [Run]
    var days = 14
    var height: CGFloat = 40

    private struct Day: Identifiable {
        let id: Int
        let date: Date
        var clean = 0, notable = 0, alerts = 0
        var total: Int { clean + notable + alerts }
    }

    private var columns: [Day] {
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        var list = (0..<days).map { Day(id: $0, date: calendar.date(byAdding: .day, value: $0 - days + 1, to: today) ?? today) }
        for run in runs {
            let back = calendar.dateComponents([.day], from: calendar.startOfDay(for: run.startedAt), to: today).day ?? days
            guard back >= 0, back < days else { continue }
            switch run.verdict {
            case .alert: list[days - 1 - back].alerts += 1
            case .notice: list[days - 1 - back].notable += 1
            case .info: list[days - 1 - back].clean += 1
            }
        }
        return list
    }

    var body: some View {
        let list = columns
        let top = max(list.map(\.total).max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(list) { day in
                VStack(spacing: 1) {
                    Spacer(minLength: 0)
                    part(day.alerts, of: top, palette.bad)
                    part(day.notable, of: top, palette.warn)
                    part(day.clean, of: top, palette.place(290).opacity(0.75))
                    if day.total == 0 { Capsule().fill(palette.fill.color).frame(height: 3) }
                }
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
                .help("\(day.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))): \(LowtideFormat.count(day.total, "install"))")
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("\(LowtideFormat.count(list.reduce(0) { $0 + $1.total }, "install")) in the last \(days) days")
    }

    @ViewBuilder
    private func part(_ count: Int, of top: Int, _ color: ColorValue) -> some View {
        if count > 0 {
            // A square-root scale: one install still shows next to forty.
            let share = (Double(count) / Double(top)).squareRoot()
            RoundedRectangle(cornerRadius: Radius.sm / 3, style: .continuous).fill(color.color)
                .frame(height: max(4, share * (height - 6)))
        }
    }
}

/// Protection at a glance: a ring with an arc per layer, lit when the layer
/// is on, in the color of what it found. Pointing at a card lights its arc.
struct PostureRing: View {
    enum State: Hashable { case off, reading, clear, needs }

    @Environment(\.palette) private var palette
    let layers: [(id: String, state: State)]
    var pointed: String?

    var body: some View {
        let on = layers.count { $0.state == .clear || $0.state == .needs }
        let step = 1 / Double(max(layers.count, 1)), gap = 0.022
        ZStack {
            ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                let hot = pointed == layer.id
                Circle()
                    .trim(from: Double(index) * step + gap, to: Double(index + 1) * step - gap)
                    .stroke(color(layer.state).color, style: StrokeStyle(lineWidth: hot ? 11 : 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color(layer.state).opacity(hot && layer.state != .off ? 0.5 : 0).color, radius: 8)
            }
            VStack(spacing: 0) {
                Text("\(on)/\(layers.count)").font(.title(.lg)).monospacedDigit().foregroundStyle(palette.ink.color)
                    .contentTransition(.numericText())
                Text("on").font(.ui(.xxs)).foregroundStyle(palette.ink3.color)
            }
        }
        .padding(6)
        .frame(width: 104, height: 104)
        .animation(Motion.base, value: pointed)
        .animation(Motion.slow, value: layers.map(\.state))
        .accessibilityElement()
        .accessibilityLabel("\(on) of \(layers.count) protections on")
    }

    private func color(_ state: State) -> ColorValue {
        switch state {
        case .off, .reading: palette.fill
        case .clear: palette.place(290)
        case .needs: palette.warn
        }
    }
}

/// Small app icons in a row, then how many more.
struct IconRun: View {
    @Environment(\.palette) private var palette
    let paths: [String]
    var count: Int
    var limit = 7

    var body: some View {
        HStack(spacing: 5) {
            ForEach(paths.prefix(limit), id: \.self) { FileIcon(path: $0, size: 20) }
            if count > min(paths.count, limit) {
                Text("+\(count - min(paths.count, limit))").font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }
}

/// Found secrets by how bad they are, as one bar.
struct LevelBar: View {
    @Environment(\.palette) private var palette
    let findings: [ExposureFinding]
    /// The level a list under it shows alone.
    var picked: ExposureFinding.Level?
    var height: CGFloat = 6

    var body: some View {
        let levels = ExposureFinding.Level.allCases.map { level in (level, findings.count { $0.severity == level }) }.filter { $0.1 > 0 }
        GeometryReader { geo in
            let total = CGFloat(max(findings.count, 1)), room = geo.size.width - CGFloat(max(levels.count - 1, 0)) * 2
            // Never thinner than its rounded ends.
            HStack(spacing: 2) {
                ForEach(levels, id: \.0) { level, count in
                    Capsule().fill(Self.color(level, palette).opacity(picked == nil || picked == level ? 1 : 0.3).color)
                        .frame(width: max(height, room * CGFloat(count) / total))
                }
            }
        }
        .frame(height: height)
        .animation(Motion.base, value: picked)
        .accessibilityElement()
        .accessibilityLabel(levels.map { "\($0.1) \($0.0.rawValue)" }.joined(separator: ", "))
    }

    static func color(_ level: ExposureFinding.Level, _ palette: Palette) -> ColorValue {
        switch level {
        case .critical: palette.bad
        case .high: palette.warn
        case .medium: palette.place(290)
        case .low: palette.ink4
        }
    }
}
