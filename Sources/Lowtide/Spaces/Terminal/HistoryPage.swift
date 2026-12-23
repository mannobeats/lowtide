import LowtideKit
import SwiftUI

/// Developer › History: receipts of the commands run in Lowtide's
/// terminals (Commands), and the record of package installs, updates and
/// cleanups (Packages).
struct HistoryPage: View {
    enum Tab: String, Hashable { case commands, packages }
    @AppStorage("history.tab") private var tab = Tab.commands

    var body: some View {
        Group {
            switch tab {
            case .commands: CommandHistory(tabs: tabs)
            case .packages: PackageHistory(tabs: tabs)
            }
        }
        // A receipt opens its run on Commands.
        .onAppear { if RunsStore.shared.focus != nil { tab = .commands } }
    }

    private var tabs: AnyView {
        AnyView(Segmented($tab, [(.commands, "Commands"), (.packages, "Packages")]))
    }
}

private struct CommandHistory: View {
    private var store = RunsStore.shared
    @State private var confirm: ConfirmRequest?
    let tabs: AnyView

    init(tabs: AnyView) { self.tabs = tabs }

    var body: some View {
        let list = store.runs
        let flagged = list.filter { $0.verdict != .info }.count
        VStack(spacing: 0) {
            PageHeader("History",
                       description: list.isEmpty ? nil
                        : LowtideFormat.count(list.count, "command") + (flagged > 0 ? " · \(flagged) worth a look" : "")) {
                tabs
            } action: {
                if !list.isEmpty {
                    Button("Clear…") {
                        confirm = ConfirmRequest(title: "Clear \(LowtideFormat.count(list.count, "command"))?",
                                                 message: "Their receipts go too.", confirm: "Clear") { Task { await store.clear() } }
                    }
                    .buttonStyle(.lowtide(.quiet, size: .small))
                }
            }
            let active = store.following.filter { $0.source == .terminal }
            if list.isEmpty, active.isEmpty {
                EmptyState("No commands yet", art: "developer", message: "What each one reached, changed and left running.") {
                    Button("New terminal") { TerminalActions.newTerminal() }.buttonStyle(.primary)
                }
            } else {
                RunsBrowser(runs: list, active: active, emptyTitle: "No commands yet",
                            emptyMessage: "What each one reached, changed and left running.") {
                    EmptyView()
                }
            }
        }
        .confirmation($confirm)
    }
}

/// Installs, updates, removals and cleanups, from the vault's activity log.
private struct PackageHistory: View {
    enum Filter: Hashable { case all, failed }
    @Environment(\.palette) private var palette
    @State private var entries: [ActivityEntry]?
    @State private var error: String?
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var confirm: ConfirmRequest?
    let tabs: AnyView

    var body: some View {
        let all = entries ?? []
        let failed = all.filter { !$0.succeeded }.count
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = all.filter { entry in
            (filter == .all || !entry.succeeded) && (needle.isEmpty || [entry.itemName, entry.sourceName, entry.action]
                .contains { $0.lowercased().contains(needle) })
        }
        VStack(spacing: 0) {
            PageHeader("History",
                       description: all.isEmpty ? nil
                        : LowtideFormat.count(all.count, "operation") + (failed > 0 ? " · \(failed) failed" : "")) {
                tabs
            } action: {
                if !all.isEmpty {
                    Button("Clear…") {
                        confirm = ConfirmRequest(
                            title: "Clear package history?", message: "The packages stay as they are.", confirm: "Clear") { clear() }
                    }
                    .buttonStyle(.lowtide(.quiet, size: .small))
                }
            }
            if !all.isEmpty {
                PageToolbar {
                    Segmented($filter, [(.all, "All"), (.failed, "Failed")], counts: [.all: all.count, .failed: failed])
                } trailing: {
                    FilterField(text: $query, prompt: "Filter")
                }
                .padding(.horizontal, Space.page + 4)
                .padding(.bottom, Space.md)
            }
            content(all: all, visible: visible).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await load() }
        .confirmation($confirm)
    }

    @ViewBuilder
    private func content(all: [ActivityEntry], visible: [ActivityEntry]) -> some View {
        if let error {
            ErrorState(message: error) { Task { await load() } }
        } else if entries == nil {
            DevList { SkeletonRows(count: 7, rowHeight: 48).card() }
        } else if all.isEmpty {
            EmptyState("No package history yet", art: "developer", message: "Installs, updates and removals.")
        } else if visible.isEmpty {
            EmptyState(filter == .failed && query.isEmpty ? "Nothing failed" : "No matches", symbol: "line.3.horizontal.decrease")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    ForEach(Self.days(visible)) { day in
                        Section {
                            ForEach(day.entries) { ActivityRow(entry: $0) }
                        } header: {
                            GroupHeading(day.title, trailing: "\(day.entries.count)")
                                .padding(.horizontal, Space.md).frame(height: 32).background(palette.bg.color)
                        }
                    }
                }
                .padding(.horizontal, Space.page + 4)
                .padding(.bottom, Space.page * 2)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
        }
    }

    private struct Day: Identifiable {
        let id: Date
        let title: String
        var entries: [ActivityEntry]
    }

    /// The log by day, newest first as it comes.
    private static func days(_ entries: [ActivityEntry]) -> [Day] {
        let calendar = Calendar.current
        var days: [Day] = []
        for entry in entries {
            let start = calendar.startOfDay(for: entry.createdAt)
            if days.last?.id == start {
                days[days.count - 1].entries.append(entry)
            } else {
                let title = calendar.isDateInToday(start) ? "Today" : calendar.isDateInYesterday(start) ? "Yesterday"
                    : start.formatted(.dateTime.weekday(.wide).day().month(.wide))
                days.append(Day(id: start, title: title, entries: [entry]))
            }
        }
        return days
    }

    private func load() async {
        do {
            entries = try await PackageActivity.list(limit: 2000)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func clear() {
        Task {
            do {
                try await PackageActivity.clear()
                entries = []
                Toasts.shared.show("Package history cleared")
            } catch {
                Toasts.shared.failure("Couldn't clear history", error)
            }
        }
    }
}

private struct ActivityRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let entry: ActivityEntry

    private var symbol: String {
        guard entry.succeeded else { return "xmark" }
        let action = entry.action.lowercased()
        return action.contains("uninstall") || action.contains("remov") ? "minus"
            : action.contains("install") ? "plus" : action.contains("clean") ? "sparkles" : "arrow.up"
    }

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle((entry.succeeded ? palette.ink2 : palette.bad).color)
                .frame(width: 24, height: 24)
                .background((entry.succeeded ? palette.fill : palette.badSoft).color, in: .circle)
                .accessibilityLabel(entry.succeeded ? "Done" : "Failed")
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Text(entry.itemName.masked).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    if let previous = entry.previousVersion {
                        Text(previous + (entry.resultingVersion.map { " → \($0)" } ?? ""))
                            .font(.mono(.xxs)).monospacedDigit().foregroundStyle(palette.ink3.color).lineLimit(1)
                    }
                }
                if let detail = entry.detail, !detail.isEmpty {
                    Text(detail.masked).font(.ui(.xs)).foregroundStyle((entry.succeeded ? palette.ink3 : palette.bad).color).lineLimit(1)
                        .help(detail.masked)
                }
            }
            Spacer(minLength: Space.sm)
            Text("\(entry.action.capitalized) · \(entry.sourceName)").font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
            Text(entry.createdAt.formatted(date: .omitted, time: .shortened)).font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink4.color)
                .frame(width: 60, alignment: .trailing)
                .help(entry.createdAt.formatted(date: .abbreviated, time: .standard)
                      + (entry.duration.map { ", took \(LowtideFormat.duration($0))" } ?? ""))
        }
        .padding(.horizontal, Space.md)
        .frame(height: 48)
        .background(hovering ? palette.hover.color : .clear, in: .rect(cornerRadius: Radius.md, style: .continuous))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy Name") { FileActions.copy(entry.itemName, what: "Name") }
            if let detail = entry.detail { Button("Copy Detail") { FileActions.copy(detail, what: "Detail") } }
        }
    }
}
