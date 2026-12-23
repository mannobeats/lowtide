import LowtideKit
import SwiftUI

/// Secrets › Decoys: fake credential files in the places stealers look,
/// and what read them.
struct DecoysView: View {
    @Environment(\.palette) private var palette
    private var model = ProtectionModel.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                if let status = model.decoys {
                    if status.planted == 0 {
                        EmptyState("Catch credential stealers", art: "protection",
                                   message: "Fake keys where stealers look. Nothing honest reads them, so a read is an alarm.") {
                            Button("Plant Decoys") { Task { await model.plantDecoys() } }
                                .buttonStyle(.primary).disabled(model.decoyBusy)
                        }
                        .frame(minHeight: 400)
                    } else {
                        ReadStrip(decoys: status.decoys)
                        Pane("Decoys", subtitle: "\(status.planted) planted") {
                            RowStack(items: status.decoys) { DecoyRow(decoy: $0) }
                        }
                    }
                    if !status.errors.isEmpty {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            ForEach(status.errors, id: \.self) { Text($0.masked) }
                        }
                        .font(.ui(.xs)).foregroundStyle(palette.warn.color)
                    }
                } else {
                    SkeletonRows().card()
                }
            }
            .padding(.horizontal, Space.page + 4)
            .padding(.top, Space.lg)
            .padding(.bottom, Space.page * 2)
            .frame(maxWidth: 1180, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .top) { Hairline() }
        .task { await LivePoll.run(every: Decoys.pollInterval) { await model.reloadDecoys() } }
    }
}

/// A month of every decoy on one line each: quiet, or a mark where
/// something read it.
private struct ReadStrip: View {
    @Environment(\.palette) private var palette
    let decoys: [Decoys.View]
    static let days = 30.0

    var body: some View {
        let now = Date.now
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ForEach(Array(decoys.enumerated()), id: \.element.id) { index, decoy in
                        let y = (CGFloat(index) + 0.5) * geo.size.height / CGFloat(max(decoys.count, 1))
                        let from = decoy.armedAt.map { x(Clock.date($0), now, geo.size.width) } ?? geo.size.width
                        Capsule().fill(palette.fill.color).frame(width: geo.size.width, height: 3).offset(y: y - 1.5)
                        if decoy.state.planted {
                            Capsule().fill(palette.place(290).opacity(0.7).color)
                                .frame(width: max(geo.size.width - from, 3), height: 3).offset(x: from, y: y - 1.5)
                        }
                        ForEach(decoy.trips, id: \.self) { trip in
                            let at = x(Clock.date(trip.t), now, geo.size.width)
                            Circle().fill(palette.bad.color).frame(width: 9, height: 9)
                                .offset(x: min(max(at - 4.5, 0), geo.size.width - 9), y: y - 4.5)
                                .help("\(decoy.imitates), read \(Clock.date(trip.t).formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                }
            }
            .frame(height: CGFloat(decoys.count) * 13)
            HStack {
                Text("30 days ago")
                Spacer()
                Text("Now")
            }
            .font(.ui(.xxs)).foregroundStyle(palette.ink4.color).padding(.top, Space.sm)
        }
        .accessibilityElement()
        .accessibilityLabel("Reads in the last 30 days: \(decoys.reduce(0) { $0 + $1.trips.count })")
    }

    private func x(_ date: Date, _ now: Date, _ width: CGFloat) -> CGFloat {
        width * CGFloat(min(max(1 - now.timeIntervalSince(date) / (Self.days * 86_400), 0), 1))
    }
}

private struct DecoyRow: View {
    @Environment(\.palette) private var palette
    private var model = ProtectionModel.shared
    let decoy: Decoys.View

    init(decoy: Decoys.View) { self.decoy = decoy }

    var body: some View {
        let tripped = !decoy.trips.isEmpty
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(spacing: Space.md) {
                GlyphTile(glyph: "decoys", quiet: !decoy.state.planted, tone: tripped ? .bad : nil)
                VStack(alignment: .leading, spacing: 1) {
                    Text(decoy.imitates).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    Text(decoy.path.masked).font(.mono(.xxs)).foregroundStyle(palette.ink3.color)
                        .lineLimit(1).textSelection(.enabled)
                }
                Spacer(minLength: Space.md)
                meta.font(.ui(.xs)).monospacedDigit()
                if decoy.state == .absent || decoy.state == .missing {
                    Button("Plant") { Task { await model.plantDecoys([decoy.id]) } }
                        .buttonStyle(.lowtide(.quiet, size: .small)).disabled(model.decoyBusy)
                }
            }
            if let trip = decoy.trips.first {
                Suspects(trip: trip).padding(.leading, 32 + Space.md)
            }
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .background(tripped ? palette.badSoft.opacity(0.5).color : .clear)
        .contextMenu {
            if decoy.state.planted {
                Button("Show in Finder") { FileActions.reveal(decoy.path) }
            }
            Button("Copy Path") { FileActions.copy(FileActions.expand(decoy.path)) }
        }
    }

    private static func when(_ ms: UInt64) -> String { Clock.date(ms).formatted(date: .abbreviated, time: .shortened) }

    @ViewBuilder private var meta: some View {
        if let last = decoy.trips.first {
            Text("Read \(Self.when(last.t))" + (decoy.trips.count > 1 ? ", \(decoy.trips.count) times" : ""))
                .foregroundStyle(palette.bad.color)
        } else if decoy.state == .armed, let armed = decoy.armedAt {
            Text("Armed \(LowtideFormat.ago(Clock.date(armed)))").foregroundStyle(palette.ink3.color)
        } else {
            Text(label).foregroundStyle((decoy.state == .missing ? palette.warn : palette.ink4).color)
        }
    }

    private var label: String {
        switch decoy.state {
        case .absent: "Not planted"
        case .armed: "Armed"
        case .arming: "Arming…"
        case .missing: "Deleted since planting"
        case .taken: "Your own file is here"
        }
    }
}

/// Processes that started around a read: leads, not proof.
private struct Suspects: View {
    @Environment(\.palette) private var palette
    let trip: Decoys.Trip

    var body: some View {
        if trip.suspects.isEmpty {
            Text("Nothing had just started: the reader was already running.")
                .font(.ui(.xs)).foregroundStyle(palette.ink3.color)
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Started around then").font(.ui(.xs, .semibold)).foregroundStyle(palette.ink2.color)
                    .help("Leads, not proof: a file's access time can't say who read it. Your own cat or a backup trips a decoy too.")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(trip.suspects, id: \.self) { s in
                        HStack(alignment: .firstTextBaseline, spacing: Space.md) {
                            Text(Clock.date(s.started).timeOfDay).monospacedDigit().foregroundStyle(palette.ink4.color)
                                .frame(width: 56, alignment: .leading)
                            Text(s.comm).font(.mono(.xs)).foregroundStyle((s.system ? palette.ink3 : palette.ink).color).fixedSize()
                            Text(s.path.map(Paths.tilde) ?? "pid \(s.pid)").font(.mono(.xxs)).privacyBlur()
                                .foregroundStyle(palette.ink4.color).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading).help(s.path?.masked ?? "")
                            if let parent = s.parent { Text("from \(parent)").foregroundStyle(palette.ink3.color).fixedSize() }
                        }
                        .font(.ui(.xs))
                        .frame(minHeight: 22)
                        .contextMenu {
                            if let path = s.path {
                                Button("Show in Finder") { FileActions.reveal(path) }
                                Button("Copy Path") { FileActions.copy(path) }
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.xs + 2)
                .background(palette.fill.color, in: .rect(cornerRadius: Radius.md))
            }
        }
    }
}
