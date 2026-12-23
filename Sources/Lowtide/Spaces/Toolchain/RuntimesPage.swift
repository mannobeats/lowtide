import LowtideKit
import SwiftUI

/// The runtimes on this Mac, kept while navigating (ten minutes fresh).
@Observable
final class RuntimesModel {
    static let shared = RuntimesModel()
    private(set) var runtimes: [LanguageRuntime]?
    private(set) var checking = false
    private var checkedAt: Date?

    func load(force: Bool = false) {
        guard !checking else { return }
        if !force, let checkedAt, Date().timeIntervalSince(checkedAt) < 600 { return }
        checking = true
        Task {
            let found = await Runtimes.all()
            runtimes = found
            checkedAt = .now
            checking = false
        }
    }
}

/// Developer › Toolchain › Runtimes: each language's installed release on
/// one timeline, from the day it came out to the day fixes stop. A click
/// says where it runs from, what else is installed and how to update it.
struct RuntimesPage: View {
    @Environment(\.palette) private var palette
    private var model = RuntimesModel.shared
    @State private var open: String?

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("Runtimes", description: description) {
                EmptyView()
            } action: {
                IconButton("arrow.clockwise", help: "Check again") { model.load(force: true) }
                    .disabled(model.checking)
            }
            content
        }
        .onAppear { model.load() }
    }

    private var description: String? {
        guard let runtimes = model.runtimes, !runtimes.isEmpty else { return nil }
        let ended = runtimes.count { !$0.isApples && $0.standing == .eol }
        let behind = runtimes.count { !$0.isApples && $0.standing == .behind }
        let known = runtimes.contains { $0.standing != .unknown }
        let parts = [ended > 0 ? "\(ended) no longer supported" : nil, behind > 0 ? LowtideFormat.count(behind, "update") : nil].compactMap { $0 }
        return LowtideFormat.count(runtimes.count, "runtime") + " · "
            + (!known ? "support dates need a connection" : parts.isEmpty ? "all supported" : parts.joined(separator: " · "))
    }

    @ViewBuilder
    private var content: some View {
        if let runtimes = model.runtimes, runtimes.isEmpty {
            EmptyState("No runtimes yet", symbol: "cube", message: "Node, Python, Go and others show up once they're on your PATH.")
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    if let runtimes = model.runtimes {
                        HStack(spacing: Space.lg) {
                            Color.clear.frame(width: RuntimeRow.nameWidth, height: 1)
                            YearLabels()
                            Color.clear.frame(width: RuntimeRow.stateWidth, height: 1)
                        }
                        .padding(.horizontal, Space.lg)
                        .frame(height: 34)
                        ForEach(runtimes) { runtime in
                            Hairline()
                            RuntimeRow(runtime: runtime, open: open == runtime.id) {
                                withAnimation(Motion.base) { open = open == runtime.id ? nil : runtime.id }
                            }
                        }
                    } else {
                        SkeletonRows(count: 6, rowHeight: 60)
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.lg, style: .continuous))
                .card()
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.page + 4)
                .padding(.top, Space.xs)
                .padding(.bottom, Space.xxl)
            }
        }
    }
}

/// The shared time axis: two years back, four and a half ahead.
private struct Axis {
    let start: Date
    let end: Date
    let now: Date

    init(now: Date = .now) {
        self.now = now
        start = now.addingTimeInterval(-2 * Self.year)
        end = now.addingTimeInterval(4.5 * Self.year)
    }

    static let year: TimeInterval = 365.25 * 86_400

    /// 0…1 along the axis; beyond it for dates outside.
    func place(_ date: Date) -> CGFloat { CGFloat(date.timeIntervalSince(start) / end.timeIntervalSince(start)) }

    /// Each January 1 on the axis.
    var years: [(year: Int, at: CGFloat)] {
        let calendar = Calendar(identifier: .gregorian)
        let first = calendar.component(.year, from: start) + 1, last = calendar.component(.year, from: end)
        return (first...last).compactMap { year in
            calendar.date(from: DateComponents(year: year, month: 1, day: 1)).map { (year, place($0)) }
        }
    }

    static func date(_ text: String?) -> Date? {
        text.flatMap { try? Date($0, strategy: .iso8601.year().month().day()) }
    }
}

private struct YearLabels: View {
    @Environment(\.palette) private var palette
    var body: some View {
        let axis = Axis()
        GeometryReader { geo in
            // Every other year when they'd touch.
            let step = geo.size.width / 6.5 < 44 ? 2 : 1
            ForEach(axis.years, id: \.year) { year, at in
                if at > 0.02, at < 0.96, year % step == 0 {
                    Text(String(year)).font(.ui(.xxs)).foregroundStyle(palette.ink4.color).monospacedDigit().fixedSize()
                        .position(x: geo.size.width * at, y: geo.size.height / 2)
                }
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}

private struct RuntimeRow: View {
    @Environment(\.palette) private var palette
    let runtime: LanguageRuntime
    let open: Bool
    let toggle: () -> Void

    static let nameWidth: CGFloat = 190
    static let stateWidth: CGFloat = 150

    private static let marks: Set<String> = ["node", "python", "ruby", "go", "rust", "php", "deno", "bun", "java"]

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: Space.lg) {
                    HStack(spacing: Space.md) {
                        SourceTile(mark: Self.marks.contains(runtime.id) ? runtime.id : "terminal")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(runtime.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                            Text(runtime.version).font(.mono(.xs)).foregroundStyle(palette.ink3.color).monospacedDigit().lineLimit(1)
                        }
                    }
                    .frame(width: Self.nameWidth, alignment: .leading)
                    Lifespan(runtime: runtime)
                    state.frame(width: Self.stateWidth, alignment: .leading)
                }
                .padding(.horizontal, Space.lg)
                .frame(height: 60)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .toolRowHover(selected: open)
            .accessibilityHint(open ? "Hides the details" : "Shows the details")
            if open { details.transition(.opacity) }
        }
        .contextMenu {
            if let hint = runtime.upgradeHint { Button("Copy Update Command") { ToolClipboard.copy(hint, what: "Command") } }
            Button("Copy Path") { ToolClipboard.copy(runtime.path, what: "Path") }
            Button("Show in Finder") { Files.reveal([runtime.path]) }
        }
    }

    /// The one thing to know, and under it when support ends.
    private var state: some View {
        let ends = Axis.date(runtime.eol)?.formatted(.dateTime.month(.abbreviated).year())
        let title: String, tone: ColorValue
        var line = ends.map { "Fixes until \($0)" } ?? (runtime.cycle != nil ? "Rolling releases" : "No support dates")
        switch runtime.standing {
        case _ where runtime.isApples: (title, tone, line) = ("Part of macOS", palette.ink2, "Apple updates it")
        case .eol: (title, tone, line) = ("No longer supported", palette.bad, ends.map { "Since \($0)" } ?? "Its release line ended")
        case .behind: (title, tone) = ("\(runtime.cycleLatest ?? "An update") is out", palette.warn)
        case .current: (title, tone) = ("Up to date", palette.ink2)
        case .unknown: (title, tone) = ("Not checked", palette.ink3)
        }
        return VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.ui(.sm)).foregroundStyle(tone.color).lineLimit(1)
            Text(line).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
        }
        .monospacedDigit()
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            VStack(alignment: .leading, spacing: 0) {
                fact("From", runtime.manager)
                if let cycle = runtime.cycle {
                    fact("Release", cycle + (runtime.lts ? ", long-term support" : "")
                         + (runtime.latest.flatMap { $0 != runtime.cycleLatest ? "  (newest is \($0))" : nil } ?? ""))
                }
                fact("Runs", Paths.tilde(runtime.path), mono: true)
                ForEach(Array(runtime.shadowed.enumerated()), id: \.offset) { index, path in
                    fact(index == 0 ? "Also here" : "", Paths.tilde(path), mono: true)
                }
            }
            if let hint = runtime.upgradeHint, runtime.standing != .current {
                ToolCommandLine(text: hint)
            }
        }
        .padding(.leading, Space.lg + 44)
        .padding(.trailing, Space.lg)
        .padding(.bottom, Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ key: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.md) {
            Text(key).font(.ui(.xs)).foregroundStyle(palette.ink3.color).frame(width: 72, alignment: .leading)
            Text(value.masked).font(mono ? .mono(.xs) : .ui(.xs)).foregroundStyle(palette.ink.color)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .frame(minHeight: 24)
    }
}

/// A release line's life on the shared axis. Lived time is solid, what's
/// left is lighter, and a line with no end date fades out ahead.
private struct Lifespan: View {
    @Environment(\.palette) private var palette
    let runtime: LanguageRuntime

    var body: some View {
        let axis = Axis()
        let tone = tone(axis)
        let from = Axis.date(runtime.released).map(axis.place) ?? axis.place(axis.now)
        let to = Axis.date(runtime.eol).map(axis.place)
        let known = runtime.cycle != nil
        Canvas { context, size in
            let middle = size.height / 2, now = axis.place(axis.now)
            for (_, at) in axis.years {
                let x = (size.width * at).rounded()
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(palette.line.color))
            }
            func bar(_ a: CGFloat, _ b: CGFloat) -> Path {
                let x = max(0, min(1, a)) * size.width, end = max(0, min(1, b)) * size.width
                return Path(roundedRect: CGRect(x: x, y: middle - 5, width: max(end - x, 6), height: 10), cornerRadius: 5)
            }
            if known {
                let end = to ?? (runtime.standing == .eol ? now : 1)
                let whole = bar(from, end)
                if to == nil, runtime.standing != .eol {
                    // No end date: it goes on, for as long as the project does.
                    context.fill(whole, with: .linearGradient(Gradient(colors: [tone.opacity(0.4).color, tone.opacity(0).color]),
                                                              startPoint: CGPoint(x: now * size.width, y: 0),
                                                              endPoint: CGPoint(x: size.width * 0.8, y: 0)))
                } else {
                    context.fill(whole, with: .color(tone.opacity(0.4).color))
                }
                context.fill(bar(from, min(now, end)), with: .color(tone.color))
            } else {
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: middle)); $0.addLine(to: CGPoint(x: size.width, y: middle)) },
                               with: .color(palette.lineStrong.color), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
            }
            let x = (now * size.width).rounded()
            context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1.5, height: size.height)), with: .color(palette.ink3.color))
        }
        .accessibilityHidden(true)
    }

    private func tone(_ axis: Axis) -> ColorValue {
        if runtime.isApples { return palette.ink3 }
        if runtime.standing == .eol { return palette.bad }
        if let end = Axis.date(runtime.eol), end.timeIntervalSince(axis.now) < Axis.year / 2 { return palette.warn }
        return palette.ok
    }
}
