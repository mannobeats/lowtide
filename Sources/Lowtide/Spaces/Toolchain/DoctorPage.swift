import LowtideKit
import SwiftUI

/// The doctor's last run, kept while navigating. Every check runs at once
/// and lands as soon as it finishes; the slow ones (`brew doctor`) never
/// hold back the rest.
@Observable
final class DoctorModel {
    static let shared = DoctorModel()
    let planned = Doctor.planned
    private(set) var results: [String: DoctorCheck] = [:]
    private(set) var path: [Doctor.PathStop] = []
    /// Checks that finished in the current run.
    private(set) var fresh: Set<String> = []
    private(set) var running = false
    private(set) var ranAt: Date?
    /// Fix ids being applied.
    private(set) var fixing: Set<String> = []

    func run() {
        guard !running else { return }
        running = true
        fresh = []
        Task {
            await Doctor.refreshPath()
            path = await Doctor.pathMap()
            await withTaskGroup(of: DoctorCheck.self) { group in
                for check in planned { group.addTask { await Doctor.run(check.id) } }
                for await check in group {
                    withAnimation(Motion.base) {
                        results[check.id] = check
                        fresh.insert(check.id)
                    }
                }
            }
            ranAt = .now
            running = false
        }
    }

    func fix(_ fix: DoctorFix) {
        fixing.insert(fix.id)
        Task {
            do {
                Toasts.shared.show(try await Doctor.fix(fix.id))
            } catch {
                Toasts.shared.failure("\(fix.label) didn't work", error)
            }
            fixing.remove(fix.id)
            run()
        }
    }

    func count(_ status: DoctorStatus) -> Int { results.values.count { $0.status == status } }

    /// Checks with something to fix, broken before untidy.
    var troubled: [DoctorCheck] {
        let found = planned.compactMap { results[$0.id] }.filter { $0.status > .pass }
        return found.filter { $0.status == .fail } + found.filter { $0.status == .warn }
    }
}

/// Developer › Toolchain › Doctor: what's worth fixing, each thing once,
/// with its fix; the PATH as the shell walks it; and what's fine.
struct DoctorPage: View {
    @Environment(\.palette) private var palette
    private var model = DoctorModel.shared
    @State private var pendingFix: DoctorFix?

    var body: some View {
        let troubled = model.troubled
        PageScaffold {
            PageHero(headline(troubled), detail: detail, art: "developer") {
                Button { model.run() } label: {
                    Label(model.running ? "Checking…" : "Check again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.secondary)
                .disabled(model.running)
            }
        } content: {
            if !model.path.isEmpty { PathMapPane(stops: model.path) }
            ForEach(troubled) { check in
                TroubleCard(check: check, onFix: { pendingFix = $0 })
            }
            passing
        }
        .onAppear { if model.ranAt == nil { model.run() } }
        .confirmation(Binding(
            get: { pendingFix.map { fix in
                ConfirmRequest(title: "\(fix.label)?", message: fix.command, confirm: fix.label, destructive: false) { model.fix(fix) }
            } },
            set: { if $0 == nil { pendingFix = nil } }))
    }

    private func headline(_ troubled: [DoctorCheck]) -> String {
        if model.results.isEmpty { return "Checking your setup" }
        if troubled.isEmpty { return model.running ? "All good so far" : "Everything checks out" }
        let broken = model.count(.fail)
        return broken > 0 ? "\(LowtideFormat.count(broken, "thing")) to fix"
            + (troubled.count > broken ? ", \(troubled.count - broken) to tidy" : "")
            : "\(LowtideFormat.count(troubled.count, "thing")) to tidy up"
    }

    private var detail: String {
        if model.running { return "\(model.fresh.count) of \(model.planned.count) checks done" }
        return "\(model.count(.pass)) of \(model.planned.count - model.count(.skip)) checks pass"
            + (model.ranAt.map { " · Checked \(LowtideFormat.ago($0))" } ?? "")
    }

    /// Everything without a problem, small: it's there to reassure.
    private var passing: some View {
        let rest = model.planned.filter { (model.results[$0.id]?.status ?? .pass) <= .pass }
        return Pane("Fine as it is", subtitle: model.count(.pass) > 0 ? model.count(.pass).formatted() : nil) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: Space.xl)], alignment: .leading, spacing: Space.md) {
                ForEach(rest) { plan in
                    FineCell(plan: plan, check: model.results[plan.id])
                }
            }
            .padding(.horizontal, Space.lg)
            .padding(.top, Space.xs)
            .padding(.bottom, Space.lg)
        }
    }
}

private struct FineCell: View {
    @Environment(\.palette) private var palette
    let plan: PlannedCheck
    let check: DoctorCheck?

    var body: some View {
        let skipped = check?.status == .skip
        HStack(alignment: .top, spacing: 10) {
            StatusGlyph(status: check?.status)
            VStack(alignment: .leading, spacing: 1) {
                Text(plan.title).font(.ui(.sm)).foregroundStyle((skipped ? palette.ink3 : palette.ink).color).lineLimit(1)
                let summary = Text((check?.summary ?? "Checking…").masked).font(.ui(.xs))
                    .foregroundStyle((skipped ? palette.ink4 : palette.ink3).color).lineLimit(1).truncationMode(.middle)
                if isPersonal { summary.privacyBlur() } else { summary }
            }
        }
        .help(isPersonal ? "" : (check?.summary ?? "").masked)
        .accessibilityElement(children: .combine)
    }

    /// The commit identity is a name and an email.
    private var isPersonal: Bool { plan.id == "git-identity" }
}

private struct StatusGlyph: View {
    @Environment(\.palette) private var palette
    let status: DoctorStatus?

    var body: some View {
        Group {
            switch status {
            case nil: ProgressView().controlSize(.mini)
            case .pass: Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.ok.color)
            case .warn: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.warn.color)
            case .fail: Image(systemName: "xmark.octagon.fill").foregroundStyle(palette.bad.color)
            case .skip: Image(systemName: "minus.circle").foregroundStyle(palette.ink4.color)
            }
        }
        .font(.system(size: 13))
        .frame(width: 16, height: 16)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch status {
        case nil: "Checking"
        case .pass: "Passed"
        case .warn: "Warning"
        case .fail: "Failing"
        case .skip: "Not applicable"
        }
    }
}

/// The PATH as a strip: folders in the order the shell looks, each as wide
/// as the commands it holds. A command that an earlier folder also has never
/// runs from a later one: that part is hatched.
private struct PathMapPane: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let stops: [Doctor.PathStop]
    @State private var hovered: Int?

    var body: some View {
        Pane("Your PATH", subtitle: "Searched left to right") {
            VStack(alignment: .leading, spacing: 10) {
                GeometryReader { geo in
                    let widths = widths(geo.size.width)
                    HStack(spacing: gap) {
                        ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                            segment(stop, width: widths[index])
                        }
                    }
                }
                .frame(height: 40)
                caption.frame(height: 18)
            }
            .padding(.horizontal, Space.lg)
            .padding(.top, Space.xs)
            .padding(.bottom, Space.md)
        }
    }

    private let gap: CGFloat = 3

    /// Square roots, so one folder with a thousand commands leaves room for
    /// the ones with three.
    private func widths(_ total: CGFloat) -> [CGFloat] {
        let least: CGFloat = 14
        let free = max(0, total - gap * CGFloat(stops.count - 1) - least * CGFloat(stops.count))
        let weights = stops.map { sqrt(Double($0.tools)) }
        let sum = max(weights.reduce(0, +), 1)
        return weights.map { least + free * CGFloat($0 / sum) }
    }

    private func segment(_ stop: Doctor.PathStop, width: CGFloat) -> some View {
        let lit = hovered == stop.id
        let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        let share = stop.tools > 0 ? CGFloat(stop.hidden) / CGFloat(stop.tools) : 0
        return shape.fill(fill(stop).opacity(lit ? 1 : 0.8).color)
            .overlay(alignment: .trailing) {
                if share > 0 { Hatch().stroke(palette.bg.opacity(0.45).color, lineWidth: 1).frame(width: width * share) }
            }
            .overlay {
                if stop.state == .repeated || stop.state == .missing {
                    shape.strokeBorder(palette.warn.color, style: StrokeStyle(lineWidth: 1.5, dash: stop.state == .missing ? [3, 3] : []))
                }
            }
            .overlay { if lit { shape.strokeBorder(palette.ink.color, lineWidth: 1.5) } }
            .clipShape(shape)
            .frame(width: width)
            .onHover { inside in
                if inside { hovered = stop.id } else if hovered == stop.id { hovered = nil }
            }
            .contextMenu {
                Button("Show in Finder") { Files.reveal([stop.path]) }
                Button("Copy Path") { ToolClipboard.copy(stop.path, what: "Path") }
            }
            .accessibilityElement()
            .accessibilityLabel("\(Paths.tilde(stop.path)), \(describe(stop))")
    }

    private func fill(_ stop: Doctor.PathStop) -> ColorValue {
        switch stop.state {
        case .fine: palette.hueTint(hue).opacity(palette.dark ? 0.62 : 0.72)
        case .system: palette.lineStrong
        case .repeated, .missing: palette.warnSoft
        }
    }

    @ViewBuilder
    private var caption: some View {
        if let stop = stops.first(where: { $0.id == hovered }) {
            HStack(spacing: Space.sm) {
                Text(Paths.tilde(stop.path).masked).font(.mono(.xs)).foregroundStyle(palette.ink.color).lineLimit(1).truncationMode(.middle)
                Text(describe(stop)).font(.ui(.xs)).foregroundStyle((stop.state == .repeated || stop.state == .missing ? palette.warn : palette.ink3).color)
            }
        } else {
            HStack(spacing: Space.lg) {
                key(palette.hueTint(hue).opacity(0.62), "Yours")
                key(palette.lineStrong, "macOS")
                if stops.contains(where: { $0.state == .repeated || $0.state == .missing }) { key(palette.warn, "Repeated or missing") }
                Text("Hatched: hidden by an earlier folder").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
            }
            .accessibilityHidden(true)
        }
    }

    private func key(_ color: ColorValue, _ label: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color.color).frame(width: 9, height: 9)
            Text(label).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
        }
    }

    private func describe(_ stop: Doctor.PathStop) -> String {
        switch stop.state {
        case .missing: "doesn't exist"
        case .repeated: "already searched"
        case .fine, .system:
            LowtideFormat.count(stop.tools, "command") + (stop.hidden > 0 ? ", \(stop.hidden) hidden by an earlier folder" : "")
        }
    }
}

/// Diagonal lines, drawn once per size.
nonisolated private struct Hatch: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: 5) {
                path.move(to: CGPoint(x: x, y: rect.maxY))
                path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            }
        }
    }
}

/// A check with something to fix.
private struct TroubleCard: View {
    let check: DoctorCheck
    let onFix: (DoctorFix) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(check.issues.enumerated()), id: \.element.id) { index, issue in
                if index > 0 { Hairline(inset: Space.lg + 28) }
                IssueBlock(check: check, issue: issue, onFix: onFix)
            }
        }
        .card()
    }
}

/// One problem: what it is, why it matters in a line, where, and the fix.
private struct IssueBlock: View {
    @Environment(\.palette) private var palette
    private var model = DoctorModel.shared
    let check: DoctorCheck
    let issue: DoctorIssue
    let onFix: (DoctorFix) -> Void
    @State private var open = false

    init(check: DoctorCheck, issue: DoctorIssue, onFix: @escaping (DoctorFix) -> Void) {
        self.check = check
        self.issue = issue
        self.onFix = onFix
    }

    /// A tool's own report (brew doctor's), shown on request.
    private var report: String? { issue.detail.contains("\n") || issue.detail.count > 160 ? issue.detail : nil }
    private var advice: String { [report == nil ? issue.detail : "", issue.suggestion].filter { !$0.isEmpty }.joined(separator: " ") }
    private static let few = 5

    var body: some View {
        HStack(alignment: .top, spacing: Space.md) {
            StatusGlyph(status: check.status).padding(.top, 2)
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .top, spacing: Space.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.title.masked).font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                            .fixedSize(horizontal: false, vertical: true)
                        if !advice.isEmpty {
                            Text(advice.masked).font(.ui(.sm)).foregroundStyle(palette.ink3.color).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: Space.md)
                    action
                }
                if !issue.places.isEmpty { places }
                if !issue.names.isEmpty { names }
                if let command = issue.command, issue.fix == nil { ToolCommandLine(text: command) }
                if open, let report {
                    ScrollView {
                        Text(report.masked).font(.mono(.xxs)).foregroundStyle(palette.ink2.color).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(Space.md)
                    }
                    .frame(maxHeight: 220)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(palette.fill.color, in: .rect(cornerRadius: Radius.md))
                }
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            if let command = issue.command { Button("Copy Command") { ToolClipboard.copy(command, what: "Command") } }
            Button("Copy Problem") {
                ToolClipboard.copy(([issue.title, issue.detail, issue.suggestion] + issue.places.map(\.path)).filter { !$0.isEmpty }.joined(separator: "\n"), what: "Problem")
            }
        }
    }

    @ViewBuilder
    private var action: some View {
        if let fix = issue.fix {
            Button { onFix(fix) } label: {
                HStack(spacing: 6) {
                    if model.fixing.contains(fix.id) { ProgressView().controlSize(.mini) }
                    Text(fix.label)
                }
            }
            .buttonStyle(.lowtide(.secondary, size: .small))
            .disabled(model.fixing.contains(fix.id))
        } else if check.id == "disk-space" {
            Button("Open Cleanup") { AppModel.shared.open(Page.cleanup) }.buttonStyle(.lowtide(.secondary, size: .small))
        } else if report != nil {
            Button(open ? "Hide details" : "Details") { withAnimation(Motion.base) { open.toggle() } }
                .buttonStyle(.lowtide(.quiet, size: .small))
        }
    }

    /// The folders, one a line; the tool they belong to once, on its first.
    private var places: some View {
        let shown = open ? issue.places : Array(issue.places.prefix(Self.few))
        let labelled = issue.places.contains { $0.label != nil }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, place in
                HStack(spacing: Space.md) {
                    if labelled {
                        Text(index > 0 && shown[index - 1].label == place.label ? "" : place.label ?? "")
                            .font(.ui(.xs, .medium)).foregroundStyle(palette.ink2.color).frame(width: 64, alignment: .leading)
                    }
                    Text(Paths.tilde(place.path).masked).font(.mono(.xs)).foregroundStyle(palette.ink2.color)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if let note = place.note { Text(note).font(.ui(.xs)).foregroundStyle(palette.ink3.color).fixedSize() }
                    Spacer(minLength: 0)
                    if let source = place.source { SourceLink(source: source) }
                }
                .frame(minHeight: 26)
            }
            if issue.places.count > Self.few {
                Button(open ? "Show fewer" : "Show all \(issue.places.count)") { withAnimation(Motion.base) { open.toggle() } }
                    .buttonStyle(.lowtide(.quiet, size: .small))
                    .padding(.leading, -Space.sm)
            }
        }
    }

    private var names: some View {
        let shown = issue.names.prefix(16)
        return FlowLayout(spacing: 6) {
            ForEach(Array(shown), id: \.self) { name in
                Text(name).font(.mono(.xxs)).foregroundStyle(palette.ink2.color)
                    .padding(.horizontal, 7).frame(height: 20)
                    .background(palette.fill.color, in: .rect(cornerRadius: Radius.sm))
            }
            if issue.names.count > shown.count {
                Text("\(issue.names.count - shown.count) more").font(.ui(.xs)).foregroundStyle(palette.ink3.color).frame(height: 20)
                    .help(issue.names.dropFirst(shown.count).joined(separator: ", "))
            }
        }
    }
}

/// The shell config line a problem comes from; a click opens it there.
private struct SourceLink: View {
    let source: String
    var body: some View {
        let parts = Paths.tilde(source).split(separator: ":")
        Button {
            Task {
                do { try await Doctor.openInEditor(source) } catch { Toasts.shared.failure("Couldn't open the file", error) }
            }
        } label: {
            Text(parts.count == 2 ? "\(parts[0]), line \(parts[1])" : Paths.tilde(source))
        }
        .buttonStyle(.lowtide(.quiet, size: .small))
        .help("Open this line in your editor")
    }
}
