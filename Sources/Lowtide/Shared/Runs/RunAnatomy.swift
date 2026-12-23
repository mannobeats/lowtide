import LowtideKit
import SwiftUI

/// A run drawn as it happened: a line per process, where it started and how
/// long it lived, package scripts and anything flagged standing out.
struct RunAnatomy: View {
    @Environment(\.palette) private var palette
    @State private var hovered: Int32?
    let run: Run
    let onOpen: () -> Void

    private static let lanes = 12

    /// The processes worth a line: flagged, then package scripts, then the
    /// longest; shown in the order they started.
    static func pick(_ run: Run, limit: Int = lanes) -> [RunProc] {
        let flagged = Set(run.procs.notable.map(\.pid))
        func rank(_ proc: RunProc) -> Int { flagged.contains(proc.pid) ? 0 : proc.script != nil ? 1 : 2 }
        func lived(_ proc: RunProc) -> UInt64 { max(proc.ended ?? run.ended, proc.started) - proc.started }
        return run.procs.tree.sorted { (rank($0), lived($1)) < (rank($1), lived($0)) }.prefix(limit).sorted { $0.started < $1.started }
    }

    var body: some View {
        let procs = Self.pick(run)
        if procs.count > 1, run.took > 0 {
            let flagged = Dictionary(run.procs.notable.map { ($0.pid, $0.severity ?? .info) }, uniquingKeysWith: max)
            Pane("Timeline", subtitle: procs.count < run.procs.count ? "\(procs.count) of \(run.procs.count) processes" : nil) {
                Button("All Processes", action: onOpen).buttonStyle(.lowtide(.quiet, size: .small))
            } content: {
                VStack(spacing: 0) {
                    ForEach(Array(procs.enumerated()), id: \.offset) { _, proc in lane(proc, flagged[proc.pid]) }
                    HStack {
                        Text("0s")
                        Spacer()
                        Text(RunWords.duration(run.took))
                    }
                    .font(.ui(.xxs)).monospacedDigit().foregroundStyle(palette.ink4.color)
                    .padding(.leading, 120 + Space.md).padding(.trailing, 64 + Space.md).padding(.top, Space.xs)
                }
                .padding(.horizontal, Space.lg)
                .padding(.bottom, Space.md)
            }
        }
    }

    private func lane(_ proc: RunProc, _ severity: Severity?) -> some View {
        let total = Double(max(run.took, 1))
        let from = Double(proc.started > run.started ? proc.started - run.started : 0) / total
        let to = Double(max(proc.ended ?? run.ended, proc.started) - min(run.started, proc.started)) / total
        let color = severity.map { $0 == .info ? palette.ink3 : $0.tone.color(palette) }
            ?? (proc.script != nil ? palette.brand : palette.ink3.opacity(0.7))
        let hot = hovered == proc.pid
        return HStack(spacing: Space.md) {
            Text(proc.package.map(RunPackages.name) ?? proc.name).font(.mono(.xxs))
                .foregroundStyle((hot ? palette.ink : palette.ink3).color).lineLimit(1).truncationMode(.middle)
                .frame(width: 120, alignment: .leading)
            GeometryReader { geo in
                let start = min(max(from, 0), 1) * geo.size.width
                let width = max((min(to, 1) - min(max(from, 0), 1)) * geo.size.width, 4)
                ZStack(alignment: .leading) {
                    Rectangle().fill(palette.line.color).frame(height: 1)
                    Capsule().fill(color.color).frame(width: width, height: hot ? 8 : 6)
                        .offset(x: min(start, geo.size.width - width))
                }
                .frame(maxHeight: .infinity)
            }
            Text(hot ? RunWords.duration(max(proc.ended ?? run.ended, proc.started) - proc.started) : proc.script ?? "")
                .font(.ui(.xxs)).monospacedDigit().foregroundStyle(palette.ink3.color).lineLimit(1)
                .frame(width: 64, alignment: .trailing)
        }
        .frame(height: 18)
        .contentShape(.rect)
        .onHover { hovered = $0 ? proc.pid : hovered == proc.pid ? nil : hovered }
        .animation(Motion.fast, value: hot)
        .help(proc.command.masked)
    }
}
