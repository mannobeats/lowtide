import LowtideKit
import SwiftUI

/// Network → Overnight report: what happened while you were away (or in
/// the last hour, on request), written up as a morning report.
struct OvernightPage: View {
    @Environment(\.palette) private var palette
    private var model = NetworkModel.shared
    @State private var picked: Int64?
    @State private var recent: Briefing?
    @State private var briefing = false
    /// Set by the "Brief me" action before opening the page.
    static var briefNow = false

    var body: some View {
        let list = (recent.map { [$0] } ?? []) + model.briefings
        let selected = list.first { $0.id == picked } ?? list.first
        VStack(spacing: 0) {
            PageHeader("Overnight", description: statusLine, compact: true) {
                EmptyView()
            } action: {
                if list.count > 1, let selected { chooser(list, selected) }
                Button("Last Hour", action: brief)
                    .buttonStyle(.lowtide(.secondary, size: .small))
                    .disabled(briefing)
                    .help("Report on the last hour now")
            }
            if let selected {
                ScrollView {
                    BriefingView(briefing: selected).id("\(selected.kind)-\(selected.id)")
                        .padding(.horizontal, Space.page + 4)
                        .padding(.bottom, Space.page * 2)
                        .frame(maxWidth: 880)
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                }
            } else {
                EmptyState("No reports yet", symbol: "moon.stars", message: "Step away for twenty minutes. A report is waiting when you're back.")
            }
        }
        .onAppear {
            model.refreshBriefings()
            if Self.briefNow {
                Self.briefNow = false
                brief()
            }
        }
        // Opening the page is reading the report: the tab's mark clears.
        .task(id: model.unseenBriefing?.id) {
            guard let id = model.unseenBriefing?.id else { return }
            await Task.detached { NightShift.shared.markSeen(id) }.value
            model.refreshBriefings()
        }
    }

    private var statusLine: String? {
        let status = NightShift.shared.status
        guard status.away else { return nil }
        return "On watch" + (status.since.map { " since \($0.date.timeOfDay)" } ?? "")
    }

    private func brief() {
        briefing = true
        Task {
            let report = await Task.detached { NightShift.shared.brief(minutes: 60) }.value
            withAnimation(Motion.base) {
                recent = report
                picked = report.id
            }
            briefing = false
        }
    }

    /// Older and newer, and every report by name in the menu between them.
    private func chooser(_ list: [Briefing], _ selected: Briefing) -> some View {
        let index = list.firstIndex { $0.id == selected.id } ?? 0
        func go(_ to: Int) { withAnimation(Motion.base) { picked = list[to].id } }
        return HStack(spacing: 2) {
            IconButton("chevron.left", help: "Older (←)") { go(index + 1) }
                .disabled(index >= list.count - 1).keyboardShortcut(.leftArrow, modifiers: [])
            Menu {
                ForEach(list, id: \.id) { briefing in
                    Button { withAnimation(Motion.base) { picked = briefing.id } } label: {
                        let name = "\(BriefingView.day(briefing.start)), \(briefing.start.date.timeOfDay)"
                        if briefing.attention > 0 { Label(name, systemImage: "exclamationmark.circle") } else { Text(name) }
                    }
                }
            } label: {
                Text("\(BriefingView.day(selected.start)), \(selected.start.date.timeOfDay)").font(.ui(.xs, .medium)).monospacedDigit()
            }
            .menuStyle(.button).buttonStyle(.lowtide(.quiet, size: .small)).fixedSize()
            IconButton("chevron.right", help: "Newer (→)") { go(index - 1) }
                .disabled(index == 0).keyboardShortcut(.rightArrow, modifiers: [])
        }
        .padding(.trailing, Space.sm)
    }
}

/// The time away as an arc from dusk to dawn: when the Mac slept, and a
/// mark for everything that happened. Pointing at a mark names it.
private struct NightArc: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let briefing: Briefing
    @State private var drawn = false
    @State private var named: String?

    private struct Mark: Identifiable {
        let id: Int
        let t: Millis
        let text: String
        let severity: String
        let install: Bool
    }

    private var marks: [Mark] {
        let events = briefing.events.map { ($0.t, $0.text, $0.severity, false) }
        let installs = briefing.installs.map { ($0.t, $0.command, $0.verdict, true) }
        return (events + installs).enumerated().map { Mark(id: $0.offset, t: $0.element.0, text: $0.element.1, severity: $0.element.2, install: $0.element.3) }
    }

    private nonisolated struct Arc: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            for step in 0...80 {
                let p = NightArc.point(Double(step) / 80, rect.size)
                if step == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            return path
        }
    }

    /// Half an ellipse, left to right.
    fileprivate nonisolated static func point(_ share: Double, _ size: CGSize) -> CGPoint {
        let angle = Double.pi * (1 - share)
        return CGPoint(x: size.width / 2 + cos(angle) * (size.width / 2 - 12), y: size.height - 4 - sin(angle) * (size.height - 16))
    }

    private func share(_ t: Millis) -> Double {
        min(max(Double(t - briefing.start) / Double(max(briefing.end - briefing.start, 1)), 0), 1)
    }

    var body: some View {
        VStack(spacing: Space.xs) {
            GeometryReader { geo in
                let size = geo.size
                ZStack(alignment: .topLeading) {
                    Arc().trim(from: 0, to: drawn ? 1 : 0)
                        .stroke(LinearGradient(colors: [palette.place(265).opacity(0.5).color, palette.brand.color, palette.warn.color],
                                               startPoint: .leading, endPoint: .trailing), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    // Asleep: the line goes quiet.
                    ForEach(Array(briefing.slept.enumerated()), id: \.offset) { _, nap in
                        if nap.count == 2 {
                            Arc().trim(from: share(nap[0]), to: share(nap[1]))
                                .stroke(palette.bg.color, style: StrokeStyle(lineWidth: 5, dash: [2, 5]))
                                .opacity(drawn ? 1 : 0)
                        }
                    }
                    ForEach(marks) { mark in
                        let tone = mark.severity == "alert" ? palette.bad : mark.severity == "notice" ? palette.warn : palette.ink2
                        let at = Self.point(share(mark.t), size)
                        Circle().fill(tone.color)
                            .overlay(Circle().strokeBorder(palette.bg.color, lineWidth: 2))
                            .frame(width: 13, height: 13)
                            .contentShape(Rectangle().inset(by: -5))
                            .onHover { named = $0 ? "\(mark.t.date.timeOfDay)  \(mark.text)" : nil }
                            .position(at)
                            .opacity(drawn ? 1 : 0)
                    }
                    VStack(spacing: 6) {
                        Text(briefing.headline.masked).font(.title(.xl)).tracking(-0.3).foregroundStyle(palette.ink.color)
                            .multilineTextAlignment(.center).lineLimit(3)
                        Group {
                            // What happened may be a command or a host.
                            if let named { Text(named).privacyBlur() } else { Text(length) }
                        }
                        .font(.ui(.sm)).monospacedDigit().foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: min(460, size.width * 0.62))
                    .position(x: size.width / 2, y: size.height * 0.68)
                }
            }
            .frame(height: 200)
            HStack {
                Label(briefing.start.date.timeOfDay, systemImage: Self.sky(briefing.start.date))
                Spacer()
                Label(briefing.end.date.timeOfDay, systemImage: Self.sky(briefing.end.date))
            }
            .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
        }
        .animation(Motion.fast, value: named)
        .onAppear { if reduceMotion { drawn = true } else { withAnimation(.easeInOut(duration: 0.9)) { drawn = true } } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(briefing.headline)
        .accessibilityValue(length)
    }

    private static func sky(_ date: Date) -> String {
        (7..<19).contains(Calendar.current.component(.hour, from: date)) ? "sun.max.fill" : "moon.fill"
    }

    private var length: String {
        let asleep = briefing.sleptMs > 60_000 ? ", asleep for \(LowtideFormat.duration(Double(briefing.sleptMs) / 1000))" : ""
        return "\(briefing.kind == "away" ? "Away" : "The last") \(LowtideFormat.duration(Double(briefing.end - briefing.start) / 1000))\(asleep)"
    }
}

/// A briefing as a morning report: the night as an arc, the figures, then
/// what happened, what got installed and who used the network.
struct BriefingView: View {
    @Environment(\.palette) private var palette
    let briefing: Briefing

    static func day(_ t: Millis) -> String {
        t.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            NightArc(briefing: briefing).frame(maxWidth: 640).frame(maxWidth: .infinity).padding(.top, Space.sm)
            figures
            if !briefing.newApps.isEmpty {
                Text("\(Text("New online:").foregroundStyle(palette.ink3.color)) \(Text(briefing.newApps.map(ProgramNames.title).joined(separator: ", ")).foregroundStyle(palette.ink.color))")
                    .font(.ui(.sm)).padding(.horizontal, Space.xs)
            }
            if !briefing.events.isEmpty { events }
            if !briefing.installs.isEmpty { installs }
            uploaders
        }
    }

    private var figures: some View {
        HStack(spacing: 0) {
            ForEach(Array([("Sent", LowtideFormat.bytes(briefing.uploaded)), ("Received", LowtideFormat.bytes(briefing.downloaded)),
                           ("Apps online", "\(briefing.appCount)"), ("Countries", "\(briefing.countries.count)")].enumerated()), id: \.offset) { i, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.0).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                    Text(item.1).font(.title(.lg)).monospacedDigit().foregroundStyle(palette.ink.color)
                }
                .padding(.horizontal, Space.lg)
                .padding(.vertical, Space.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) { if i > 0 { Rectangle().fill(palette.line.color).frame(width: 1) } }
            }
        }
        .card()
    }

    private func section<Content: View>(_ title: String, meta: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack {
                Text(title).font(.ui(.xs, .semibold)).foregroundStyle(palette.ink2.color)
                Spacer()
                if let meta { Text(meta).font(.ui(.xs)).foregroundStyle(palette.ink3.color).monospacedDigit() }
            }
            .padding(.horizontal, Space.xs)
            VStack(alignment: .leading, spacing: 0) { content() }.card()
        }
    }

    private var events: some View {
        section("Out of the ordinary", meta: "\(briefing.events.count)") {
            ForEach(Array(briefing.events.enumerated()), id: \.offset) { i, event in
                HStack(alignment: .firstTextBaseline, spacing: Space.md) {
                    Text(event.t.date.timeOfDay).font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink4.color).frame(width: 56, alignment: .leading)
                    Circle().fill((event.severity == "alert" ? palette.bad : palette.warn).color).frame(width: 6, height: 6)
                        .accessibilityLabel(event.severity == "alert" ? "Alert" : "Notice")
                    Text(event.text.masked).font(.ui(.sm)).foregroundStyle(palette.ink.color).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.lg)
                .padding(.vertical, 10)
                .overlay(alignment: .top) { if i > 0 { Hairline() } }
                .contextMenu {
                    if !event.subject.isEmpty, event.kind != "away" {
                        Button("Show \(ProgramNames.title(event.subject)) on the Map") {
                            NetworkModel.shared.pendingTarget = .app(event.subject)
                            AppModel.shared.open(.networkLive)
                        }
                    }
                    Button("Copy") { copy(event.text) }
                }
            }
        }
    }

    private var installs: some View {
        section("Installs", meta: "\(briefing.installs.count)") {
            ForEach(Array(briefing.installs.enumerated()), id: \.offset) { i, run in
                Button {
                    RunsStore.shared.focus = UInt64(exactly: run.id)
                    AppModel.shared.open(.installWatch)
                } label: {
                    HStack(spacing: Space.md) {
                        Text(run.t.date.timeOfDay).font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink4.color).frame(width: 56, alignment: .leading)
                        Text(run.command).font(.mono(.xs)).foregroundStyle(palette.ink2.color).lineLimit(1).truncationMode(.middle).privacyBlur()
                        Spacer(minLength: Space.sm)
                        Badge(run.verdict == "alert" ? "Alert" : run.verdict == "notice" ? "Notice" : "Clean",
                              tone: run.verdict == "alert" ? .bad : run.verdict == "notice" ? .warn : .neutral)
                    }
                    .padding(.horizontal, Space.lg)
                    .padding(.vertical, 10)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) { if i > 0 { Hairline() } }
            }
        }
    }

    @ViewBuilder
    private var uploaders: some View {
        let top = briefing.apps.filter { $0.bytesIn + $0.bytesOut > 0 }
        if !top.isEmpty {
            let most = Double(max(1, top.map { $0.bytesIn + $0.bytesOut }.max() ?? 1))
            section("Who used the network") {
                ForEach(Array(top.enumerated()), id: \.offset) { i, app in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(ProgramNames.title(app.name)).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1)
                            Spacer()
                            Text("↑ \(LowtideFormat.bytes(app.bytesOut))  ↓ \(LowtideFormat.bytes(app.bytesIn))")
                                .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                        }
                        GeometryReader { geo in
                            HStack(spacing: 1) {
                                Rectangle().fill(palette.brand.color).frame(width: geo.size.width * Double(app.bytesOut) / most)
                                Rectangle().fill(palette.ok.opacity(0.6).color).frame(width: geo.size.width * Double(app.bytesIn) / most)
                                Spacer(minLength: 0)
                            }
                            .background(palette.fill.color)
                            .clipShape(.capsule)
                        }
                        .frame(height: 4)
                        if !app.countries.isEmpty {
                            Text(app.countries.map { WorldData.shared.name($0) }.joined(separator: ", "))
                                .font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, Space.lg)
                    .padding(.vertical, Space.md)
                    .overlay(alignment: .top) { if i > 0 { Hairline() } }
                }
            }
        }
    }
}
