import LowtideKit
import SwiftUI

/// Developer › Toolchain › Overview: every package on this Mac as a cell,
/// by manager, the ones behind lit; and what happened lately.
struct ToolchainPage: View {
    @Environment(\.palette) private var palette
    private var model = ToolchainModel.shared

    struct ManagerRow: Identifiable {
        var id: String
        var name: String
        var icon: String
        var packages: [ToolPackage]
        var outdated: Int
        var loading: Bool
        var error: String?
    }

    private var managers: [ManagerRow] {
        model.sources
            // Every GUI app update, the App Store's included, is Apps › Updates'.
            .filter { $0.id != "mas" }
            .map { source in
                let scan = model.scans[source.id]
                let packages = model.packages(source.id) ?? []
                return ManagerRow(id: source.id, name: source.name, icon: source.icon, packages: packages,
                                  outdated: packages.count(where: \.needsUpdate),
                                  loading: scan?.loading ?? true, error: scan?.error)
            }
            .filter { $0.loading || !$0.packages.isEmpty || $0.error != nil }
            .sorted { ($0.outdated, $0.packages.count) > ($1.outdated, $1.packages.count) }
    }

    var body: some View {
        let managers = managers
        let total = model.toolUpdateCount
        PageScaffold {
            PageHero(headline(managers, total: total), detail: detail(managers), art: "developer") {
                if total > 0 {
                    Button("Review updates") { AppModel.shared.open(.appsUpdates) }
                        .buttonStyle(.primary)
                }
                Button { model.refresh() } label: {
                    Label(model.isScanning ? "Checking…" : "Check again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(total > 0 ? .quiet : .secondary)
                .disabled(model.isScanning)
            }
        } content: {
            OperationsPane()
            if managers.isEmpty, !model.isScanning {
                EmptyState("No package managers here", symbol: "shippingbox", message: "Homebrew, npm, Cargo and others show up once they're installed.")
                    .frame(height: 240)
                    .card()
            } else {
                Pane("Installed") {
                    if total > 0 { CellLegend() }
                } content: {
                    if managers.isEmpty {
                        SkeletonRows(count: 4, rowHeight: 56)
                    }
                    ForEach(managers) { row in
                        Hairline()
                        ManagerRowView(row: row) {
                            model.inventoryManager = row.id
                            AppModel.shared.open(.inventory)
                        }
                    }
                }
            }
            if !model.batches.isEmpty {
                Pane("Recent activity") {
                    Button("Show all") { model.historyOpen = true }
                        .buttonStyle(.lowtide(.quiet, size: .small))
                } content: {
                    RecentToolActivity(batches: model.batches)
                }
            }
        }
        .onAppear { model.start(); model.refreshIfStale() }
        .sheet(isPresented: Bindable(model).historyOpen) { PackageHistorySheet() }
    }

    /// The answer to "what needs me?", in one sentence.
    private func headline(_ managers: [ManagerRow], total: Int) -> String {
        if model.isLoading { return "Checking your toolchain" }
        if total == 0 {
            let failed = managers.filter { $0.error != nil && $0.packages.isEmpty }.map(\.name)
            return failed.isEmpty ? "Your toolchain is up to date" : "\(ToolList.names(failed)) couldn't be checked"
        }
        return "\(LowtideFormat.count(total, "update")) waiting in \(ToolList.names(managers.filter { $0.outdated > 0 }.map(\.name)))"
    }

    private func detail(_ managers: [ManagerRow]) -> String? {
        let installed = managers.reduce(0) { $0 + $1.packages.count }
        guard installed > 0 else { return nil }
        let counts = "\(LowtideFormat.count(installed, "package")) from \(LowtideFormat.count(managers.count, "manager"))"
        return counts + (model.lastScan.map { " · Checked \(LowtideFormat.ago($0))" } ?? "")
    }
}

/// What a lit cell means.
private struct CellLegend: View {
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(palette.warn.color).frame(width: CellLayout.side, height: CellLayout.side)
            Text("Update waiting").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
        }
        .accessibilityHidden(true)
    }
}

/// A package manager and everything it installed, one cell each. Pointing
/// at a cell names it; a click opens the manager.
private struct ManagerRowView: View {
    @Environment(\.palette) private var palette
    let row: ToolchainPage.ManagerRow
    let open: () -> Void
    @State private var hovered: ToolPackage?

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: Space.lg) {
                HStack(spacing: Space.md) {
                    SourceTile(mark: row.icon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                        Text(meta).font(.ui(.xs)).monospacedDigit().foregroundStyle(tone.color)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(width: 220, alignment: .leading)
                PackageCells(packages: row.packages, hovered: $hovered)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.ink4.color)
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .toolRowHover()
        .help(row.error?.masked ?? "")
        .accessibilityLabel("\(row.name), \(LowtideFormat.count(row.packages.count, "package")), \(row.outdated) to update")
        .contextMenu {
            Button("Open \(row.name)", action: open)
            if row.outdated > 0 { Button("Review Updates") { AppModel.shared.open(.appsUpdates) } }
        }
    }

    private var failed: Bool { row.error != nil && row.packages.isEmpty }
    private var tone: ColorValue {
        if let hovered { return hovered.needsUpdate ? palette.warn : palette.ink2 }
        return failed ? palette.bad : row.outdated > 0 ? palette.warn : palette.ink3
    }

    private var meta: String {
        if let hovered {
            let step = hovered.needsUpdate ? hovered.latestVersion.map { " → \($0)" } ?? "" : ""
            return "\(hovered.name) \(hovered.currentVersion)\(step)"
        }
        if row.packages.isEmpty { return failed ? "Couldn't be read" : "Checking…" }
        return row.outdated > 0 ? "\(row.outdated) of \(row.packages.count) behind" : LowtideFormat.count(row.packages.count, "package")
    }
}

/// Every recorded install, update and removal, searchable, with failures
/// one click away.
struct PackageHistorySheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    private var model = ToolchainModel.shared
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var confirm: ConfirmRequest?

    enum Filter: Hashable { case all, failed }

    private var visible: [ActivityEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return model.activity.filter { entry in
            (filter == .all || !entry.succeeded)
                && (q.isEmpty || entry.itemName.lowercased().contains(q) || entry.sourceName.lowercased().contains(q)
                    || entry.action.lowercased().contains(q))
        }
    }

    var body: some View {
        let entries = model.activity
        let failed = entries.filter { !$0.succeeded }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("History").font(.ui(.lg, .semibold)).foregroundStyle(palette.ink.color)
                    if !entries.isEmpty {
                        Text(LowtideFormat.count(entries.count, "operation") + (failed > 0 ? " · \(failed) failed" : ""))
                            .font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                    }
                }
                Spacer()
                if !entries.isEmpty {
                    Button("Clear…", systemImage: "trash") {
                        confirm = ConfirmRequest(
                            title: "Clear package history?",
                            message: "Delete the record of installs, updates and removals on this Mac. The packages themselves stay as they are.",
                            confirm: "Clear History") {
                                Task {
                                    do {
                                        try await model.clearActivity()
                                        Toasts.shared.show("Package history cleared")
                                    } catch { Toasts.shared.failure("Couldn't clear the history", error) }
                                }
                            }
                    }
                    .buttonStyle(.lowtide(.quiet, size: .small))
                }
                Button("Done") { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
            }
            .padding(Space.xl)
            if !entries.isEmpty {
                PageToolbar {
                    Segmented($filter, [(.all, "All"), (.failed, "Failed")], counts: [.all: entries.count, .failed: failed])
                } trailing: {
                    FilterField(text: $query, prompt: "Search history")
                }
                .padding(.horizontal, Space.xl).padding(.bottom, Space.md)
            }
            Group {
                if !model.activityLoaded {
                    ScanningState(title: "Reading the history")
                } else if entries.isEmpty {
                    EmptyState("No package history yet", symbol: "clock.arrow.circlepath",
                               message: "Installs, updates and removals show up here.")
                } else if visible.isEmpty {
                    EmptyState("No matches", symbol: "magnifyingglass",
                               message: query.isEmpty ? "Nothing has failed." : "Nothing matches “\(query.trimmingCharacters(in: .whitespaces))”.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(visible) { entry in
                                HistoryRow(entry: entry)
                                Hairline()
                            }
                        }
                        .clipShape(.rect(cornerRadius: Radius.lg))
                        .card()
                        .padding(.horizontal, Space.xl).padding(.bottom, Space.xl)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 760, height: 560)
        .background(palette.overlay.color)
        .confirmation($confirm)
        .task { await model.loadActivity() }
    }
}

private struct HistoryRow: View {
    @Environment(\.palette) private var palette
    let entry: ActivityEntry

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: entry.succeeded ? "checkmark.circle" : "xmark.circle")
                .font(.system(size: 14)).foregroundStyle((entry.succeeded ? palette.ok : palette.bad).color)
                .accessibilityLabel(entry.succeeded ? "Done" : "Failed")
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Text(entry.action.capitalized).font(.ui(.sm)).foregroundStyle(palette.ink2.color)
                    Text(entry.itemName).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color).lineLimit(1)
                    if let previous = entry.previousVersion {
                        Text(previous + (entry.resultingVersion.map { " → \($0)" } ?? ""))
                            .font(.mono(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                    }
                }
                if let detail = entry.detail {
                    Text(detail.masked).font(.ui(.xs)).foregroundStyle((entry.succeeded ? palette.ink3 : palette.bad).color)
                        .lineLimit(1).help(detail.masked)
                }
            }
            Spacer(minLength: Space.sm)
            Text(entry.sourceName).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
            if let duration = entry.duration {
                Text(LowtideFormat.duration(duration)).font(.ui(.xs)).foregroundStyle(palette.ink4.color).monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }
            Text(LowtideFormat.ago(entry.createdAt)).font(.ui(.xs)).foregroundStyle(palette.ink3.color).monospacedDigit()
                .frame(width: 80, alignment: .trailing)
                .help(entry.createdAt.formatted(date: .abbreviated, time: .standard))
        }
        .padding(.horizontal, Space.lg)
        .frame(minHeight: 48)
        .textSelection(.enabled)
        .contextMenu {
            if let detail = entry.detail { Button("Copy Output") { ToolClipboard.copy(detail, what: "Output") } }
            Button("Copy Name") { ToolClipboard.copy(entry.itemName, what: "Name") }
        }
    }
}
