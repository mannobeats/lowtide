import LowtideKit
import SwiftUI

/// Protection's front page: one verdict, what needs you, then each layer
/// with its live state.
struct ProtectionOverviewPage: View {
    @Environment(\.palette) private var palette
    private var model = ProtectionModel.shared
    private var store = RunsStore.shared
    @State private var pointed: String?

    /// One layer of Protection, summed up from its own page's data.
    struct Layer: Identifiable {
        var id: String { name }
        let glyph: String
        let name: String
        var state: PostureRing.State
        /// The big line: a count or a quiet word.
        var value: String
        /// One line under it.
        var meta: String
        let open: () -> Void
    }

    var body: some View {
        let needs = model.needs
        let layers = [threats, installs, secrets, decoys, permissions]
        let ready = !layers.contains { $0.state == .reading }
        PageScaffold {
            HStack(spacing: Space.xl) {
                PageHero(title(ready: ready, needs: needs.count), detail: detail(ready: ready, needs: needs.count, layers: layers),
                         art: "protection") {
                    hero(ready: ready, needs: needs)
                }
                PostureRing(layers: layers.map { ($0.id, $0.state) }, pointed: pointed)
                    .padding(.trailing, Space.sm)
            }
        } content: {
            if !needs.isEmpty {
                Pane("Needs you", subtitle: "\(needs.count)") {
                    RowStack(items: Array(needs.prefix(5))) { NeedRow(finding: $0) }
                    if needs.count > 5 {
                        Hairline(inset: Space.lg)
                        Button("Show All \(needs.count)") { AppModel.shared.show(.threats) }
                            .buttonStyle(.lowtide(.quiet, size: .small))
                            .padding(Space.sm)
                    }
                }
            }
            grid(layers)
            let recent = recent
            if !recent.isEmpty {
                Pane("Lately") {
                    RowStack(items: recent) { event in
                        EventRow(title: event.title, detail: event.detail, at: event.at, open: event.open) {
                            GlyphTile(glyph: event.glyph, quiet: event.tone == nil, tone: event.tone)
                        }
                    }
                }
            }
        }
        .animation(Motion.base, value: needs.map(\.id))
        .task {
            await model.loadPermissions(full: false)
            await LivePoll.run(every: .seconds(15)) {
                await model.reloadNetwork()
                await model.reloadDecoys()
            }
        }
    }

    // MARK: The verdict

    private func title(ready: Bool, needs: Int) -> String {
        guard ready else { return "Checking your protection…" }
        return needs == 0 ? "Your Mac looks protected" : "\(CountWords.word(needs)) \(needs == 1 ? "thing needs" : "things need") you"
    }

    private func detail(ready: Bool, needs: Int, layers: [Layer]) -> String? {
        guard ready else { return nil }
        let off = layers.filter { $0.state == .off }.map { $0.name.lowercased() }
        if off.isEmpty { return "Every layer is on." }
        let names = off.formatted(.list(type: .and))
        return "\(names.prefix(1).uppercased())\(names.dropFirst()) \(off.count == 1 && !names.hasSuffix("s") ? "is" : "are") off."
    }

    /// The one next step: the worst finding, else the first layer still off.
    @ViewBuilder
    private func hero(ready: Bool, needs: [ThreatFinding]) -> some View {
        if ready, let first = needs.first {
            Button("Review") { model.open(first) }.buttonStyle(.primary)
        } else if ready, model.exposure == nil {
            Button(model.scanning ? "Scanning…" : "Scan for Secrets") { model.scanSecrets() }
                .buttonStyle(.primary).disabled(model.scanning)
        } else if ready, (model.decoys?.planted ?? 0) == 0 {
            Button("Plant Decoys") { Task { await model.plantDecoys() } }.buttonStyle(.primary).disabled(model.decoyBusy)
        }
    }

    // MARK: Lately

    private struct Event: Identifiable {
        let id: String
        let glyph: String
        var tone: Tone?
        let title: String
        var detail: String?
        let at: Date
        let open: () -> Void
    }

    /// The newest things Protection saw, whatever layer saw them. What needs
    /// a look is already at the top.
    private var recent: [Event] {
        let installs = store.installs.filter { !store.needsLook($0) }.sorted { $0.started > $1.started }.prefix(6).map { run in
            Event(id: "run \(run.id)", glyph: "install-watch", tone: run.verdict == .notice ? .warn : nil,
                  title: ([run.ecosystem.map { "\($0.label) install" } ?? "Install"] + RunWords.receiptParts(run)).joined(separator: " · "),
                  detail: RunWords.shortCommand(run.command), at: run.startedAt) {
                store.focus = run.id
                AppModel.shared.show(.installWatch)
            }
        }
        let reads = (model.decoys?.decoys ?? []).flatMap { decoy in
            decoy.trips.map { trip in
                Event(id: "read \(decoy.id) \(trip.t)", glyph: "decoys", tone: .bad, title: "Decoy \(decoy.imitates) was read",
                      detail: trip.suspects.first.map { ProgramNames.title($0.comm) }, at: Clock.date(trip.t)) { model.openSecrets(.decoys) }
            }
        }
        var scans: [Event] = []
        if let report = model.exposure {
            scans = [Event(id: "scan", glyph: "secrets", title: "Scanned \(LowtideFormat.count(report.scanned, "file")) for secrets",
                           at: Clock.date(report.at)) { model.openSecrets(.exposed) }]
        }
        return Array((installs + reads + scans).sorted { $0.at > $1.at }.prefix(6))
    }

    // MARK: The layers

    /// Two wide cards with a chart, three under them; one column when small.
    @ViewBuilder
    private func grid(_ layers: [Layer]) -> some View {
        ViewThatFits(in: .horizontal) {
            VStack(spacing: Space.md) {
                HStack(spacing: Space.md) { card(layers[0]); card(layers[1]) }.fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.md) { card(layers[2]); card(layers[3]); card(layers[4]) }.fixedSize(horizontal: false, vertical: true)
            }
            .frame(minWidth: 720)
            VStack(spacing: Space.md) { ForEach(layers) { card($0) } }
        }
    }

    private func card(_ layer: Layer) -> some View {
        Button(action: layer.open) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.sm) {
                    NavIcon(layer.glyph, size: 16).foregroundStyle(palette.place(290).color)
                    Text(layer.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink2.color)
                    Spacer(minLength: 0)
                    if layer.state == .needs { StatusDot(tone: .warn) }
                }
                Group {
                    if layer.state == .reading {
                        Text("Reading…").foregroundStyle(palette.ink3.color)
                    } else {
                        Text(layer.value).foregroundStyle((layer.state == .off ? palette.ink3 : palette.ink).color)
                            .contentTransition(.numericText())
                    }
                }
                .font(.title(.lg)).tracking(-0.2).lineLimit(1).padding(.top, Space.md)
                Text(layer.meta.isEmpty ? " " : layer.meta).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1).padding(.top, 2)
                Spacer(minLength: Space.md)
                picture(layer).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(Space.lg)
            .frame(maxWidth: .infinity, minHeight: 148, maxHeight: .infinity, alignment: .topLeading)
        }
        .buttonStyle(.card)
        .onHover { pointed = $0 ? layer.id : pointed == layer.id ? nil : pointed }
        .accessibilityLabel("\(layer.name), \(layer.value)")
        .accessibilityHint(layer.meta)
    }

    /// What each layer looks like at work.
    @ViewBuilder
    private func picture(_ layer: Layer) -> some View {
        switch layer.name {
        case "Threats":
            let scored = (model.network ?? []).filter { $0.kind == .app }.sorted { $0.score > $1.score }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(scored.prefix(2)) { app in
                    HStack(spacing: Space.sm) {
                        if let path = app.appPath { FileIcon(path: path, size: 14) } else { NavIcon("processes", size: 12).frame(width: 14) }
                        Text(ProgramNames.title(app.title)).font(.ui(.xs)).lineLimit(1).frame(width: 130, alignment: .leading)
                        ScoreBar(app: app)
                        Text("\(app.score)").font(.ui(.xs)).monospacedDigit().frame(width: 22, alignment: .trailing)
                    }
                    .foregroundStyle(palette.ink3.color)
                }
            }
            .frame(minHeight: 40, alignment: .bottom)
        case "Install watch":
            InstallStrip(runs: store.installs)
        case "Secrets":
            let active = model.activeSecrets
            if !active.isEmpty { LevelBar(findings: active) }
        case "Decoys":
            HStack(spacing: 6) {
                ForEach(model.decoys?.decoys ?? []) { decoy in
                    NavIcon("decoys", size: 14)
                        .foregroundStyle((!decoy.trips.isEmpty ? palette.bad : decoy.state.planted ? palette.place(290) : palette.ink4).color)
                        .help(decoy.imitates)
                }
            }
            .frame(height: 22)
        default:
            let apps = model.permissions?.apps ?? []
            let strong = apps.filter(\.powerful)
            let shown = (strong.isEmpty ? apps.filter(\.startsAtLogin) : strong)
            IconRun(paths: shown.filter(\.installed).compactMap(\.path), count: shown.count)
        }
    }

    private var threats: Layer {
        var layer = Layer(glyph: "threats", name: "Threats", state: .off, value: "Off", meta: "") { AppModel.shared.show(.threats) }
        guard model.networkWired else { return layer }
        guard let network = model.network else {
            layer.state = .reading
            return layer
        }
        let flagged = model.flaggedApps.count
        let glance = network.count { $0.kind == .app && $0.score > 0 } - flagged
        layer.state = flagged > 0 ? .needs : .clear
        layer.value = flagged > 0 ? "\(LowtideFormat.count(flagged, "app")) flagged" : "Nothing flagged"
        layer.meta = glance > 0 ? "\(LowtideFormat.count(glance, "app")) with a low score" : "Every app on the network looks normal"
        return layer
    }

    private var installs: Layer {
        var layer = Layer(glyph: "install-watch", name: "Install watch", state: .reading, value: "", meta: "") {
            AppModel.shared.show(.installWatch)
        }
        guard store.loaded else { return layer }
        let list = store.installs, alerts = model.installAlerts
        layer.state = alerts > 0 ? .needs : .clear
        layer.value = alerts > 0 ? "\(alerts) to review" : list.isEmpty ? "Watching" : "\(LowtideFormat.count(list.count, "install")) followed"
        layer.meta = list.map(\.started).max().map { "Last \(LowtideFormat.ago(Clock.date($0)))" } ?? "Any terminal, start to finish"
        return layer
    }

    private var secrets: Layer {
        var layer = Layer(glyph: "secrets", name: "Secrets", state: .reading, value: "", meta: "") { model.openSecrets(.exposed) }
        guard model.exposureLoaded else { return layer }
        guard let report = model.exposure else {
            layer.state = .off
            layer.value = model.scanning ? "Scanning…" : "Not scanned"
            layer.meta = "Keys left in files and shell history"
            return layer
        }
        let active = model.activeSecrets.count, critical = model.criticalSecrets
        layer.state = critical > 0 ? .needs : .clear
        layer.value = critical > 0 ? "\(critical) critical" : active > 0 ? "\(active) to know about" : "Nothing exposed"
        layer.meta = "\(report.scanned.formatted()) files, \(LowtideFormat.ago(Clock.date(report.at)))"
        return layer
    }

    private var decoys: Layer {
        var layer = Layer(glyph: "decoys", name: "Decoys", state: .reading, value: "", meta: "") { model.openSecrets(.decoys) }
        guard let status = model.decoys else { return layer }
        guard status.planted > 0 else {
            layer.state = .off
            layer.value = "Not planted"
            layer.meta = "Fake keys that catch stealers"
            return layer
        }
        let read = model.decoyReads
        layer.state = read > 0 ? .needs : .clear
        layer.value = read > 0 ? "\(read) read" : "\(status.planted) armed"
        layer.meta = status.reads.max().map { "Last read \(LowtideFormat.ago(Clock.date($0)))" } ?? "Never touched"
        return layer
    }

    private var permissions: Layer {
        var layer = Layer(glyph: "permissions", name: "Permissions", state: .reading, value: "", meta: "") {
            AppModel.shared.show(.permissions)
        }
        guard let map = model.permissions else { return layer }
        layer.state = map.broken > 0 ? .needs : .clear
        layer.value = map.broken > 0 ? "\(map.broken) broken" : map.grantsReadable ? "\(map.powerful) powerful" : LowtideFormat.count(map.apps.count, "app")
        layer.meta = "\(map.startAtLogin) start at login"
        return layer
    }
}
