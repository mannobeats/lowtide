import LowtideKit
import SwiftUI

/// The apps about to go, each with the files found for it.
@Observable
final class UninstallPlan: Identifiable {
    struct Entry: Identifiable {
        let app: InstalledApp
        let files: FootprintModel
        var id: String { app.id }
    }

    let entries: [Entry]
    /// How many have been looked through.
    private(set) var found = 0
    var left: Set<String> = []

    init(_ apps: [InstalledApp], prefixes: [String]) {
        entries = apps.map { app in
            Entry(app: app, files: FootprintModel(
                locate: { try await Footprint.locate(Footprint.subject(app: app.path, prefixes: prefixes)) },
                remove: { _, _ in Footprint.RemoveResult() }))
        }
    }

    /// A few at a time: each search reads folders all over the disk.
    func find() async {
        await withTaskGroup(of: Void.self) { group in
            var next = entries.makeIterator()
            func add() {
                guard let entry = next.next() else { return }
                group.addTask {
                    await entry.files.load()
                    await self.count()
                }
            }
            for _ in 0..<3 { add() }
            while await group.next() != nil {
                if Task.isCancelled { return }
                add()
            }
        }
    }

    private func count() { found += 1 }

    var going: [Entry] { entries.filter { !left.contains($0.id) } }
    /// Every app was looked through: sizes may still be landing.
    var ready: Bool { entries.allSatisfy { $0.files.loaded || $0.files.failure != nil } }
    var bytes: Int64 { going.reduce(0) { $0 + size($1) } }
    var items: Int { going.reduce(0) { $0 + $1.files.plan.paths.count } }
    var needsAdmin: Bool { going.contains { $0.files.plan.admin > 0 } }

    /// What goes, or the app's own size until its files are found.
    func size(_ entry: Entry) -> Int64 { entry.files.loaded ? max(entry.files.plan.bytes, entry.files.sizing ? entry.app.bytes ?? 0 : 0) : entry.app.bytes ?? 0 }

    var removals: [InstalledAppsModel.Removal] {
        going.map { entry in
            // Nothing found (its search failed): the app itself still goes.
            var paths = entry.files.plan.paths
            if !paths.contains(where: { CleanupFS.isInside(entry.app.path, $0) }) { paths.insert(entry.app.path, at: 0) }
            return .init(app: entry.app, items: entry.files.items, paths: paths)
        }
    }
}

/// Before an uninstall: the apps, everything found with them and how much
/// comes back, live. One app shows its files by kind; several show each app.
struct UninstallSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    @Environment(\.dismiss) private var dismiss
    let plan: UninstallPlan
    let uninstall: ([InstalledAppsModel.Removal]) -> Void

    var body: some View {
        let single = plan.entries.count == 1 ? plan.entries[0] : nil
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                icons.padding(.bottom, Space.lg)
                Text(single.map { "Uninstall \($0.app.name)?" } ?? "Uninstall \(LowtideFormat.count(plan.going.count, "app"))?")
                    .font(.title(.lg)).tracking(-0.2).foregroundStyle(palette.ink.color).multilineTextAlignment(.center)
                    .contentTransition(.numericText())
                Text(plan.ready ? "\(LowtideFormat.bytes(plan.bytes)) in \(LowtideFormat.count(plan.items, "item"))"
                     : plan.entries.count == 1 ? "Finding its files" : "Finding their files, \(plan.found) of \(plan.entries.count)")
                    .font(.ui(.sm)).monospacedDigit().foregroundStyle(palette.ink3.color).padding(.top, 5)
                    .contentTransition(.numericText())
            }
            .padding(.top, Space.xxl).padding(.horizontal, Space.page).padding(.bottom, Space.xl)
            Group {
                if let single { SingleFiles(files: single.files) } else { apps }
            }
            .frame(height: single == nil ? min(CGFloat(plan.entries.count) * 44 + 16, 300) : 232)
            .hairline(.top)
            footer.hairline(.top)
        }
        .frame(width: 440)
        .background(palette.overlay.color)
        .animation(Motion.base, value: plan.ready)
        .task { await plan.find() }
    }

    /// The first few icons, fanned.
    private var icons: some View {
        let shown = Array(plan.going.prefix(5))
        return HStack(spacing: -14) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                AppsIcon(path: entry.app.path, size: shown.count == 1 ? 72 : 56)
                    .shadow(color: palette.hueTint(hue).opacity(palette.dark ? 0.25 : 0.12).color, radius: 16, y: 8)
                    .rotationEffect(.degrees(shown.count == 1 ? 0 : (Double(index) - Double(shown.count - 1) / 2) * 5))
                    .zIndex(Double(-index))
            }
        }
        .frame(height: 76)
        .animation(Motion.spring, value: shown.map(\.id))
    }

    private var apps: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(plan.entries) { entry in
                    let on = !plan.left.contains(entry.id)
                    HStack(spacing: Space.sm + 2) {
                        Checkbox(on, label: "Uninstall \(entry.app.name)") { toggle(entry.id) }
                        AppsIcon(path: entry.app.path, size: 26)
                        Text(entry.app.name).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1)
                        Spacer(minLength: Space.sm)
                        if entry.files.loaded {
                            Text(LowtideFormat.count(entry.files.plan.paths.count, "item")).font(.ui(.xs)).foregroundStyle(palette.ink4.color)
                        }
                        Text(LowtideFormat.bytes(plan.size(entry))).font(.mono(.xs)).foregroundStyle(palette.ink2.color)
                            .frame(minWidth: 64, alignment: .trailing).contentTransition(.numericText())
                    }
                    .monospacedDigit()
                    .opacity(on ? 1 : 0.5)
                    .padding(.horizontal, Space.lg).frame(height: 44)
                    .contentShape(.rect)
                    .onTapGesture { toggle(entry.id) }
                }
            }
            .padding(.vertical, Space.sm)
        }
    }

    private func toggle(_ id: String) {
        withAnimation(Motion.base) { if plan.left.contains(id) { plan.left.remove(id) } else { plan.left.insert(id) } }
    }

    private var footer: some View {
        HStack(spacing: Space.sm) {
            if plan.needsAdmin, PrivilegedHelper.state != .on {
                Image(systemName: "lock.fill").font(.system(size: 9))
                Text("Needs your password")
                SkipPasswordLink()
            } else {
                Text("Goes to the Trash")
            }
            Spacer(minLength: Space.sm)
            Button("Cancel") { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
            Button("Uninstall") {
                let removals = plan.removals
                dismiss()
                uninstall(removals)
            }
            .buttonStyle(.destructive)
            .disabled(!plan.ready || plan.going.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
        .font(.ui(.xs)).foregroundStyle(palette.ink3.color)
        .padding(.horizontal, Space.lg).frame(height: 56)
    }
}

/// One app's files by kind; a kind can stay.
private struct SingleFiles: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let files: FootprintModel

    var body: some View {
        if files.failure != nil {
            Text("Only the app itself goes.").font(.ui(.sm)).foregroundStyle(palette.ink3.color).frame(maxHeight: .infinity)
        } else if !files.loaded {
            SkeletonRows(count: 5, rowHeight: 40).padding(.top, Space.sm)
        } else {
            let groups = files.groups
            let biggest = Double(max(groups.map(\.bytes).max() ?? 1, 1))
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups, id: \.category) { group in
                        let on = group.items.filter { files.selected.contains($0.path) }.count
                        // Without the app this would be a reset, which its page offers.
                        let fixed = group.category == .app
                        HStack(spacing: Space.sm + 2) {
                            Checkbox(on == 0 ? .off : on == group.items.count ? .on : .mixed, label: "Remove \(group.category.label.lowercased())", enabled: !fixed) {
                                files.toggleGroup(group.items)
                            }
                            Text(group.category.label).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1)
                            Text("\(group.items.count)").font(.ui(.xs)).foregroundStyle(palette.ink4.color)
                            Spacer(minLength: Space.sm)
                            Capsule().fill(palette.place(hue).opacity(0.55).color)
                                .frame(width: max(3, 90 * Double(group.bytes) / biggest), height: 5)
                                .frame(width: 90, alignment: .trailing)
                                .animation(Motion.slow, value: group.bytes)
                            Text(LowtideFormat.bytes(group.bytes)).font(.mono(.xs)).foregroundStyle(palette.ink2.color)
                                .frame(minWidth: 66, alignment: .trailing).contentTransition(.numericText())
                        }
                        .monospacedDigit()
                        .opacity(on > 0 ? 1 : 0.5)
                        .padding(.horizontal, Space.lg).frame(height: 36)
                        .contentShape(.rect)
                        .onTapGesture { if !fixed { files.toggleGroup(group.items) } }
                    }
                }
                .padding(.vertical, Space.sm)
            }
        }
    }
}
