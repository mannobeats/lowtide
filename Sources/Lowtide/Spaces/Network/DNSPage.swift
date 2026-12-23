import LowtideKit
import SwiftUI

/// Network → DNS: every lookup answered while packets are captured. The
/// names learned here label connections and packets everywhere.
struct DNSPage: View {
    @Environment(\.palette) private var palette
    private var model = NetworkModel.shared
    @State private var records: [DNSRecord] = []
    @State private var query = ""
    @State private var show: Show = .all
    @State private var selection = Set<DNSRecord.ID>()
    @State private var sort = [KeyPathComparator(\DNSRecord.t, order: .reverse)]

    enum Show: Hashable { case all, failed, odd }

    /// Answers only: each lookup appears once, with what it resolved to.
    private var answered: [DNSRecord] { records.filter { $0.rcode != nil } }

    private func matches(_ record: DNSRecord, _ show: Show) -> Bool {
        switch show {
        case .all: true
        case .failed: record.rcode != nil && record.rcode != "NOERROR"
        case .odd: record.suspicious != nil
        }
    }

    var body: some View {
        let capturing = model.overview.capture.running
        let answered = answered
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let rows = answered.filter { matches($0, show) }
            .filter { needle.isEmpty || "\($0.name) \($0.answers.joined(separator: " "))".lowercased().contains(needle) }
            .sorted(using: sort)
        VStack(spacing: 0) {
            PageHeader("DNS", description: capturing || !answered.isEmpty ? LowtideFormat.count(answered.count, "lookup") : nil, compact: true) {
                EmptyView()
            } action: {
                if capturing || !answered.isEmpty { CaptureButton(primary: false) }
            }
            if !answered.isEmpty {
                TopDomains(records: answered, query: $query)
                    .padding(.horizontal, Space.page + 4)
                    .padding(.bottom, Space.lg)
                PageToolbar {
                    Segmented($show, [(.all, "All"), (.failed, "Failed"), (.odd, "Odd names")],
                              counts: [.all: answered.count, .failed: answered.filter { matches($0, .failed) }.count,
                                       .odd: answered.filter { matches($0, .odd) }.count])
                } trailing: {
                    FilterField(text: $query, prompt: "Filter lookups")
                }
                .padding(.horizontal, Space.page + 4)
                .padding(.bottom, Space.md)
            }
            if rows.isEmpty {
                if answered.isEmpty {
                    EmptyState(capturing ? "Listening…" : "See every name this Mac looks up", art: "network") {
                        if !capturing { CaptureButton() }
                    }
                } else {
                    EmptyState("Nothing matches", symbol: "line.3.horizontal.decrease") {
                        Button("Clear Filter") { (query, show) = ("", .all) }.buttonStyle(.secondary)
                    }
                }
            } else {
                table(rows).card().padding(.horizontal, Space.page + 4).padding(.bottom, Space.page)
            }
        }
        .watchesNetwork()
        .task(id: capturing) {
            let engine = model.engine
            @MainActor func read() async {
                let now = await Task.detached { engine.dns(limit: 3_000) }.value
                if now != records { records = now }
            }
            if capturing { await LivePoll.run(every: .seconds(1.5), read) } else { await read() }
        }
    }

    private func table(_ rows: [DNSRecord]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sort) {
            TableColumn("Time", value: \.t) { record in
                Text(NetFormat.clock(record.t)).font(.mono(.xxs)).monospacedDigit().foregroundStyle(palette.ink4.color)
            }
            .width(min: 60, ideal: 68, max: 80)
            TableColumn("Type", value: \.qtype) { record in
                Text(record.qtype).font(.mono(.xxs)).foregroundStyle(palette.ink3.color)
            }
            .width(min: 40, ideal: 52, max: 64)
            TableColumn("Name", value: \.name) { record in
                Text(record.name).font(.mono(.xs))
                    .foregroundStyle((record.suspicious != nil ? palette.warn : palette.ink).color)
                    .lineLimit(1).truncationMode(.middle)
                    .privacyBlur()
                    .modifier(MaskedHelp(text: record.suspicious ?? record.name))
            }
            .width(min: 160, ideal: 280)
            TableColumn("Answer") { record in
                Text(record.answers.joined(separator: ", ")).font(.mono(.xs)).foregroundStyle(palette.ink3.color)
                    .lineLimit(1).truncationMode(.tail).privacyBlur().modifier(MaskedHelp(text: record.answers.joined(separator: ", ")))
            }
            .width(min: 160, ideal: 360)
            TableColumn("Result", value: \.result) { record in
                Group {
                    if record.rcode == "NOERROR" {
                        Text("OK").font(.ui(.xs)).foregroundStyle(palette.ink4.color)
                    } else {
                        Text(record.rcode ?? "").font(.mono(.xxs)).foregroundStyle(palette.bad.color)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 80, max: 100)
        }
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: DNSRecord.ID.self) { ids in
            if let record = records.first(where: { ids.contains($0.id) }) {
                Button("Copy Name") { copy(record.name) }
                if !record.answers.isEmpty { Button("Copy Answers") { copy(record.answers.joined(separator: "\n")) } }
                Divider()
                Button("Show Its Packets") { showPackets("dns \(record.name)") }
                if let first = record.answers.first(where: { MMDBReader.parse($0) != nil }) {
                    Button("Show Traffic to \(first)") { showPackets("host:\(first)") }
                }
            }
        }
        .onCopyCommand {
            records.filter { selection.contains($0.id) }.map { NSItemProvider(object: $0.name as NSString) }
        }
    }
}

/// The names looked up most, each a click from its own lookups.
private struct TopDomains: View {
    @Environment(\.palette) private var palette
    let records: [DNSRecord]
    @Binding var query: String

    /// `cdn.example.co.uk` counts for `example.co.uk`, near enough: the last
    /// two labels, three when the second is a short one under a country.
    static func site(_ name: String) -> String {
        let labels = name.split(separator: ".")
        guard labels.count > 2 else { return name }
        let short = labels[labels.count - 1].count == 2 && labels[labels.count - 2].count <= 3
        return labels.suffix(short ? 3 : 2).joined(separator: ".")
    }

    var body: some View {
        let sites = Dictionary(records.map { (Self.site($0.name), 1) }, uniquingKeysWith: +)
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(8)
        let top = Double(sites.first?.value ?? 1)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: Space.xl)], alignment: .leading, spacing: Space.md) {
            ForEach(Array(sites), id: \.key) { site, count in
                Button { query = query == site ? "" : site } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(site).font(.ui(.xs, .medium)).foregroundStyle((query == site ? palette.brand : palette.ink).color)
                                .lineLimit(1).truncationMode(.middle).privacyBlur()
                            Spacer(minLength: Space.sm)
                            Text("\(count)").font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                        }
                        Meter(value: Double(count) / top, tone: .brand, height: 3)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

extension DNSRecord {
    var result: String { rcode ?? "" }
}
