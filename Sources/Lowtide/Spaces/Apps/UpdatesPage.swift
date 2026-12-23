import LowtideKit
import SwiftUI

/// Mac apps and command-line tools with newer versions: one Updates page,
/// two views. Apps are grouped by what it takes to update them; each row
/// opens to what's new and how it installs.
struct UpdatesPage: View {
    @Environment(\.palette) private var palette
    @Bindable private var model = AppUpdatesModel.shared
    @State private var search = ""
    @State private var source: Source = .all
    @State private var openID: String?
    @State private var checks = Checks<String>()

    /// What an update needs from the person.
    enum Step: CaseIterable {
        case ready, store, developer, skipped

        var label: String {
            switch self {
            case .ready: "Ready to install"
            case .store: "In the App Store"
            case .developer: "From the developer"
            case .skipped: "Skipped"
            }
        }
    }

    enum Source: String, CaseIterable {
        case all = "Every Source", developer = "Developers", homebrew = "Homebrew", appStore = "App Store"

        func has(_ method: AppUpdate.Method) -> Bool {
            switch self {
            case .all: true
            case .appStore: method == .appStore
            case .homebrew: method == .cask || method == .homebrew
            case .developer: [.electron, .sparkle, .vendor].contains(method)
            }
        }
    }

    var body: some View {
        let ready = model.pending.filter { step($0) == .ready && model.progress[$0.id]?.busy != true }
        VStack(spacing: 0) {
            PageHeader("Updates", description: description) {
                Segmented($model.view, [(.apps, "Apps"), (.tools, "Command-line tools")],
                          counts: [.apps: model.pending.count, .tools: model.toolUpdates])
            } action: {
                if model.view == .apps {
                    IconButton("arrow.clockwise", help: model.checking ? "Checking" : "Check again") { model.check(force: true) }
                        .disabled(model.checking)
                    if !ready.isEmpty {
                        Button(ready.count == 1 ? "Update \(ready[0].name)" : "Update \(ready.count) apps") { model.install(ready) }.buttonStyle(.primary)
                    }
                }
            }
            if model.view == .tools {
                ScrollView {
                    ToolUpdatesSection()
                        .padding(.horizontal, Space.page + 4)
                        .padding(.vertical, Space.lg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .hairline(.top)
            } else {
                apps
            }
        }
        .onAppear {
            if model.scan == nil { model.check(force: false) }
            if let name = AppsLaunchView.select { openID = model.all.first { $0.name == name }?.id }
        }
    }

    /// The sidebar's number, taken apart: apps and tools.
    private var description: String? {
        guard let scan = model.scan else { return nil }
        let parts = [model.pending.isEmpty ? nil : LowtideFormat.count(model.pending.count, "app"),
                     model.toolUpdates > 0 ? LowtideFormat.count(model.toolUpdates, "tool") : nil].compactMap(\.self)
        let what = parts.isEmpty ? "Everything is up to date" : "\(parts.joined(separator: " and ")) to update"
        return "\(what) · \(model.checking ? "checking" : "checked \(LowtideFormat.ago(scan.checkedAt))")"
    }

    private func step(_ update: AppUpdate) -> Step {
        if model.isSkipped(update) { return .skipped }
        if update.method == .appStore { return .store }
        return update.installsHere(homebrew: model.homebrew) ? .ready : .developer
    }

    private var visible: [AppUpdate] {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        return model.all.filter { source.has($0.method) && (needle.isEmpty || $0.name.lowercased().contains(needle)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var apps: some View {
        let visible = visible
        let selected = visible.filter { checks.has($0.id) }
        let installable = selected.filter { step($0) == .ready }
        return ScrollView {
            content(visible)
                .padding(.horizontal, Space.page + 4)
                .padding(.top, Space.xs)
                .padding(.bottom, Space.page)
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SelectionBar(count: selected.count, noun: "app", clear: { checks.clear() }) {
                Button("Skip") {
                    for update in selected where !model.isSkipped(update) { model.toggleSkip(update) }
                    checks.clear()
                }
                .buttonStyle(.lowtide(.secondary, size: .small))
                Button(installable.count == selected.count ? "Update" : "Update \(installable.count)") {
                    model.install(installable)
                    checks.clear()
                }
                .buttonStyle(.lowtide(.primary, size: .small)).disabled(installable.isEmpty)
            }
            .frame(maxWidth: 560).padding(selected.isEmpty ? 0 : Space.lg)
            .animation(Motion.spring, value: selected.isEmpty)
        }
        .onChange(of: model.all.map(\.id)) { _, ids in checks.keep(Set(ids)) }
        .onExitCommand { if openID != nil { withAnimation(Motion.base) { openID = nil } } else { checks.clear() } }
    }

    @ViewBuilder
    private func content(_ visible: [AppUpdate]) -> some View {
        if model.scan == nil {
            if let error = model.error {
                ErrorState(message: error) { model.check(force: true) }.frame(minHeight: 360)
            } else {
                SkeletonRows(count: 6, rowHeight: 54).card()
            }
        } else if model.all.isEmpty {
            EmptyState("Everything is up to date", art: "apps", message: model.toolUpdates > 0 ? "\(LowtideFormat.count(model.toolUpdates, "tool")) can be updated." : nil) {
                if model.toolUpdates > 0 { Button("Show tools") { model.view = .tools }.buttonStyle(.secondary) }
            }
            .frame(minHeight: 380)
        } else {
            LazyVStack(alignment: .leading, spacing: Space.xl) {
                if model.all.count > 6 {
                    PageToolbar {
                        FilterField(text: $search, prompt: "Search updates")
                    } trailing: {
                        if source != .all { Clean.Chip(source.rawValue, symbol: "xmark", on: true) { source = .all } }
                        IconMenu("line.3.horizontal.decrease", help: "Filter") {
                            Picker("Source", selection: $source) { ForEach(Source.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                        }
                    }
                }
                if visible.isEmpty { EmptyState("Nothing matches", symbol: "magnifyingglass").frame(minHeight: 300) }
                ForEach(Step.allCases, id: \.self) { step in
                    let list = visible.filter { self.step($0) == step }
                    if !list.isEmpty { section(step, list, order: visible.map(\.id)) }
                }
            }
        }
    }

    private func section(_ step: Step, _ list: [AppUpdate], order: [String]) -> some View {
        let ids = list.map(\.id)
        return VStack(spacing: 0) {
            HStack(spacing: Space.md) {
                Checkbox(checks.state(of: ids), label: "Select all: \(step.label)") { checks.set(ids, on: checks.state(of: ids) != .on) }
                Text(step.label).font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                Text("\(list.count)").font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                Spacer()
                if step == .store {
                    Button("Open App Store") { NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!) }
                        .buttonStyle(.lowtide(.secondary, size: .small))
                } else if step == .ready {
                    let size = list.compactMap(\.size).reduce(0, +)
                    if size > 0 { Text(LowtideFormat.bytes(size)).font(.mono(.xs)).foregroundStyle(palette.ink3.color) }
                }
            }
            .padding(.horizontal, Space.lg).frame(height: 46)
            ForEach(list) { update in
                UpdateRow(update: update, checked: checks.has(update.id), open: openID == update.id,
                          targets: checks.targets(update.id).compactMap { id in model.all.first { $0.id == id } },
                          onCheck: { checks.toggle(update.id, in: order) },
                          onToggle: { withAnimation(Motion.base) { openID = openID == update.id ? nil : update.id } })
            }
        }
        .card()
        .opacity(step == .skipped ? 0.75 : 1)
    }
}

/// One app's update: icon, name, the version step or the install's
/// progress, its size and its own action; opens to the detail.
private struct UpdateRow: View {
    @Environment(\.palette) private var palette
    private var model = AppUpdatesModel.shared
    let update: AppUpdate
    let checked: Bool
    let open: Bool
    /// What the menu's Update acts on: the selection when checked.
    let targets: [AppUpdate]
    let onCheck: () -> Void
    let onToggle: () -> Void
    @State private var hovering = false

    init(update: AppUpdate, checked: Bool, open: Bool, targets: [AppUpdate], onCheck: @escaping () -> Void, onToggle: @escaping () -> Void) {
        self.update = update
        self.checked = checked
        self.open = open
        self.targets = targets
        self.onCheck = onCheck
        self.onToggle = onToggle
    }

    var body: some View {
        let progress = model.progress[update.id]
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: Space.md) {
                Checkbox(checked, label: "Select \(update.name)", toggle: onCheck)
                AppsIcon(path: update.id, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(update.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    if let progress, progress.stage != .opened {
                        ProgressLine(progress: progress)
                    } else {
                        HStack(spacing: Space.sm) {
                            AppsVersionStep(from: update.installed, to: update.available)
                            Text(update.method.label).font(.ui(.xxs)).foregroundStyle(palette.ink4.color).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: Space.sm)
                Text(update.size.map(LowtideFormat.bytes) ?? "").font(.mono(.xxs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                    .frame(width: 70, alignment: .trailing)
                action(progress).frame(width: 104, alignment: .trailing)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.ink4.color)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, Space.lg)
            .frame(minHeight: 52)
            .background((hovering ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color)
            .contentShape(.rect)
            .onTapGesture(perform: onToggle)
            .onHover { hovering = $0 }
            .contextMenu {
                let ready = targets.filter { !model.isSkipped($0) && ($0.installsHere(homebrew: model.homebrew) || targets.count == 1) }
                Button(ready.count > 1 ? "Update \(ready.count) Apps" : "Update") { model.install(ready) }.disabled(ready.isEmpty)
                Button(model.isSkipped(update) ? "Don’t Skip" : "Skip This Version") { model.toggleSkip(update) }
                Divider()
                PathMenu(update.id)
            }
            if open { UpdateDetail(update: update).transition(.opacity) }
        }
    }

    /// The row's own action: update here, or go where it can be.
    @ViewBuilder private func action(_ progress: AppUpdatesModel.Progress?) -> some View {
        if progress?.busy == true || progress?.stage == .done {
            EmptyView()
        } else if model.isSkipped(update) {
            Button("Don’t skip") { model.toggleSkip(update) }.buttonStyle(.lowtide(.quiet, size: .small))
        } else {
            let here = update.installsHere(homebrew: model.homebrew)
            Button(update.method == .appStore ? "Open" : !here ? (update.homepage == nil ? "Open app" : "Website") : progress?.stage == .failed ? "Try again" : "Update") {
                model.install([update])
            }
            .buttonStyle(.lowtide(.secondary, size: .small))
            .help(here || update.homepage != nil ? "" : "It updates itself")
        }
    }
}

/// Where an install is: the stage, and a bar while it runs.
private struct ProgressLine: View {
    @Environment(\.palette) private var palette
    let progress: AppUpdatesModel.Progress

    var body: some View {
        HStack(spacing: Space.sm) {
            Text(progress.label).font(.ui(.xxs))
                .foregroundStyle((progress.stage == .failed ? palette.bad : progress.stage == .done ? palette.ok : palette.ink2).color)
            if progress.busy {
                if let fraction = progress.fraction {
                    Meter(value: fraction, height: 3).frame(maxWidth: 160)
                } else {
                    ProgressView().progressViewStyle(.linear).controlSize(.mini).tint(palette.brand.color).frame(maxWidth: 160)
                }
            }
        }
    }
}

/// Opened under its row: what's new, the facts, and the quieter actions.
private struct UpdateDetail: View {
    @Environment(\.palette) private var palette
    private var model = AppUpdatesModel.shared
    let update: AppUpdate

    init(update: AppUpdate) { self.update = update }

    var body: some View {
        let progress = model.progress[update.id]
        HStack(alignment: .top, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.sm) {
                Text("What’s new").font(.ui(.xs, .semibold)).foregroundStyle(palette.ink2.color)
                if let notes = update.notes {
                    ScrollView {
                        Text(notes).font(.ui(.sm)).foregroundStyle(palette.ink2.color).lineSpacing(3)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 190)
                } else {
                    Text("No release notes").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                }
                if let link = (update.notesURL ?? update.homepage).flatMap(URL.init(string:)) {
                    Button { NSWorkspace.shared.open(link) } label: {
                        Label(update.notesURL != nil ? "Full release notes" : "Developer’s website", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(.plain).font(.ui(.xs)).foregroundStyle(palette.brand.color)
                }
                if let error = progress?.error {
                    Text(error.masked).font(.ui(.xs)).foregroundStyle(palette.bad.color).textSelection(.enabled)
                }
                if let line = progress?.line {
                    Text(line.masked).font(.mono(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: Space.sm) {
                VStack(spacing: 0) {
                    if let size = update.size { fact("Download", LowtideFormat.bytes(size)) }
                    if let date = released { fact("Released", date) }
                    fact("Found through", update.method.label)
                }
                Text(update.howItUpdates(homebrew: model.homebrew)).font(.ui(.xxs)).foregroundStyle(palette.ink3.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button(model.isSkipped(update) ? "Don’t skip" : "Skip this version") { model.toggleSkip(update) }
                        .buttonStyle(.lowtide(.secondary, size: .small))
                    Button("Show in Finder") { Files.reveal([update.id]) }
                        .buttonStyle(.lowtide(.quiet, size: .small))
                }
            }
            .frame(width: 250, alignment: .leading)
        }
        .padding(.leading, 70)
        .padding(.trailing, Space.lg)
        .padding(.vertical, Space.lg)
        .background(palette.bg.opacity(0.5).color)
    }

    private func fact(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).foregroundStyle(palette.ink3.color)
            Spacer()
            Text(value).foregroundStyle(palette.ink.color)
        }
        .font(.ui(.xs))
        .frame(height: 24)
    }

    /// The release date in the person's style, or as the feed wrote it.
    private var released: String? {
        guard let text = update.released else { return nil }
        let date = Self.precise.date(from: text) ?? Self.plain.date(from: text) ?? Self.rss.date(from: text)
        return date?.formatted(date: .abbreviated, time: .omitted) ?? text
    }

    private static let plain = ISO8601DateFormatter()
    private static let precise: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()
    private static let rss: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return format
    }()
}
