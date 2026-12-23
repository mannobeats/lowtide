import LowtideKit
import SwiftUI

/// Every threat in one place: what Protection found on this Mac, apps the
/// network monitor scores as suspicious, breaks from an app's normal and
/// odd domain lookups (when the network space is wired).
struct ThreatsPage: View {
    @Environment(\.palette) private var palette
    private var model = ProtectionModel.shared

    var body: some View {
        let network = model.network ?? []
        let apps = network.filter { $0.kind == .app && $0.score > 0 }.sorted { ($0.score, $1.title) > ($1.score, $0.title) }
        let flagged = apps.filter(\.flagged), low = apps.filter { !$0.flagged }
        let events = network.filter { $0.kind == .event }
        let domains = network.filter { $0.kind == .domain }
        let local = model.local
        let reading = model.networkWired && model.network == nil
        PageScaffold {
            PageHero(title(needs: local.count + flagged.count, reading: reading),
                     detail: detail(low: low.count, domains: domains.count, reading: reading), art: "protection") {
                ScoreGuideButton()
            }
        } content: {
            if !local.isEmpty {
                Pane("On this Mac", subtitle: "\(local.count)") { RowStack(items: local) { NeedRow(finding: $0) } }
            }
            if !flagged.isEmpty {
                Pane("Flagged apps", subtitle: "\(flagged.count)") { RowStack(items: flagged) { SuspectRow(app: $0) } }
            }
            if !low.isEmpty {
                Pane("Low scores", subtitle: "\(low.count)") { RowStack(items: low) { SuspectRow(app: $0) } }
            }
            if reading { SkeletonRows(count: 5).card() }
            if !events.isEmpty {
                Pane("Breaks from normal", subtitle: "Last hour") {
                    RowStack(items: events) { TimedRow(at: $0.at, text: $0.title, tone: $0.severity == .alert ? .bad : nil) }
                }
            }
            if !domains.isEmpty {
                Pane("Odd domain lookups", subtitle: "\(domains.count)") {
                    RowStack(items: domains) { TimedRow(at: $0.at, text: $0.title, host: true, trailing: $0.detail) }
                }
            }
        }
        .animation(Motion.base, value: local.map(\.id))
        .task {
            await model.loadPermissions(full: false)
            await LivePoll.run(every: .seconds(5)) { await model.reloadNetwork() }
        }
    }

    private func title(needs: Int, reading: Bool) -> String {
        if needs > 0 { return "\(CountWords.word(needs)) \(needs == 1 ? "thing needs" : "things need") you" }
        return reading ? "Scoring every app that talks…" : "Nothing suspicious"
    }

    private func detail(low: Int, domains: Int, reading: Bool) -> String? {
        guard model.networkWired, !reading else { return nil }
        let parts = [low > 0 ? "\(LowtideFormat.count(low, "app")) with a low score" : nil,
                     domains > 0 ? LowtideFormat.count(domains, "odd lookup") : nil].compactMap { $0 }
        return parts.isEmpty ? "Every app on the network is signed and behaving." : parts.joined(separator: " · ")
    }
}

/// A suspicion score as a bar: each reason a segment of its points, with a
/// mark where flagging starts.
struct ScoreBar: View {
    @Environment(\.palette) private var palette
    let app: ThreatFinding
    var height: CGFloat = 5

    var body: some View {
        let tone = Self.tone(app.score)
        GeometryReader { geo in
            let scale = geo.size.width / 100
            ZStack(alignment: .leading) {
                Capsule().fill(palette.fill.color)
                HStack(spacing: 1) {
                    ForEach(Array(app.reasons.enumerated()), id: \.offset) { index, reason in
                        Rectangle().fill((tone == .neutral ? palette.ink3 : tone.color(palette)).opacity(1 - Double(index % 4) * 0.18).color)
                            .frame(width: max(CGFloat(reason.points) * scale - 1, 1))
                    }
                }
                .frame(width: CGFloat(min(app.score, 100)) * scale, alignment: .leading)
                .clipShape(.capsule)
                Rectangle().fill(palette.lineStrong.color).frame(width: 1).offset(x: CGFloat(ThreatFinding.flag) * scale)
            }
        }
        .frame(height: height)
        .animation(Motion.base, value: app.score)
        .accessibilityHidden(true)
    }

    static func tone(_ score: Int) -> Tone {
        switch ThreatFinding.level(score) {
        case .high: .bad
        case .medium: .warn
        default: .neutral
        }
    }
}

/// An app the network scores: its score as a bar, opening to the reasons,
/// where it lives and what it does.
private struct SuspectRow: View {
    @Environment(\.palette) private var palette
    let app: ThreatFinding

    var body: some View {
        let name = ProgramNames.title(app.title)
        ExpandRow {
            HStack(spacing: Space.md) {
                if let bundle = app.appPath { FileIcon(path: bundle, size: 28) } else { GlyphTile(glyph: "processes", quiet: true).scaleEffect(0.875).frame(width: 28, height: 28) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    Text(app.reasons.map(\.label).joined(separator: " · ").masked).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ScoreBar(app: app).frame(minWidth: 60, maxWidth: 180)
                Text("\(app.score)").font(.ui(.sm, .medium)).monospacedDigit()
                    .foregroundStyle((app.flagged ? ScoreBar.tone(app.score).color(palette) : palette.ink3).color)
                    .frame(width: 28, alignment: .trailing)
            }
            .padding(.vertical, 5)
        } detail: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(app.reasons, id: \.label) { reason in
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Text("+\(reason.points)").monospacedDigit().foregroundStyle(palette.ink3.color).frame(width: 28, alignment: .trailing)
                        Text(reason.label.masked).foregroundStyle(palette.ink2.color)
                    }
                }
            }
            if let summary = app.summary { Text(summary).foregroundStyle(palette.ink3.color) }
            if let path = app.path { PathLine(path: path) }
            HStack(spacing: Space.sm) {
                Button("Connections", action: showConnections)
                Button("Packets") { showPackets("app:\(app.title)") }
            }
            .buttonStyle(.lowtide(.secondary, size: .small))
        }
        .contextMenu {
            Button("Show Its Connections", action: showConnections)
            Button("Show Its Packets") { showPackets("app:\(app.title)") }
            if let path = app.appPath ?? app.path {
                Divider()
                Button("Show in Finder") { FileActions.reveal(path) }
                Button("Copy Path") { FileActions.copy(path) }
            }
        }
    }

    private func showConnections() {
        let network = NetworkModel.shared
        network.connectionsQuery = app.title
        network.liveView = .connections
        AppModel.shared.show(.networkLive)
    }
}

/// A timed line: an event or a lookup.
private struct TimedRow: View {
    @Environment(\.palette) private var palette
    let at: Date?
    let text: String
    var tone: Tone?
    var host = false
    var trailing: String?

    var body: some View {
        HStack(spacing: Space.md) {
            Text(at?.timeOfDay ?? "").font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink4.color)
                .frame(width: 64, alignment: .leading)
            Group {
                if host { Text(text).font(.mono(.xs)).privacyBlur() } else { Text(text.masked).font(.ui(.sm)) }
            }
            .foregroundStyle((tone?.color(palette) ?? (host ? palette.ink : palette.ink2)).color)
            .lineLimit(1).textSelection(.enabled)
            Spacer(minLength: Space.sm)
            if let trailing { Text(trailing.masked).font(.ui(.xs)).foregroundStyle(palette.warn.color) }
        }
        .padding(.horizontal, Space.lg)
        .frame(minHeight: 36)
        .contextMenu { Button("Copy") { FileActions.copy(text, what: host ? "Name" : "Event") } }
    }
}

/// The signals and what each adds, a click away.
private struct ScoreGuideButton: View {
    @Environment(\.palette) private var palette
    @State private var open = false

    static let signals: [(Int, String)] = [
        (30, "No code signature"), (25, "Runs from a hidden or temporary folder"), (20, "Calls a server on a fixed timer"),
        (15, "Uploads far more than it downloads"), (15, "Talks to over 60 hosts at once"), (15, "Ad-hoc signature"),
        (10, "Accepts connections from the network"), (10, "Unusual ports"),
    ]

    var body: some View {
        Button("How Scores Work") { open = true }
            .buttonStyle(.lowtide(.secondary, size: .small))
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Self.signals, id: \.1) { points, label in
                        HStack(spacing: Space.md) {
                            Text("+\(points)").monospacedDigit().foregroundStyle(palette.ink3.color).frame(width: 28, alignment: .trailing)
                            Text(label).foregroundStyle(palette.ink.color)
                        }
                    }
                    Text("\(ThreatFinding.flag) and up is flagged. Apple's own software scores 0.")
                        .foregroundStyle(palette.ink3.color).padding(.top, Space.xs)
                }
                .font(.ui(.sm))
                .padding(Space.lg)
            }
    }
}
