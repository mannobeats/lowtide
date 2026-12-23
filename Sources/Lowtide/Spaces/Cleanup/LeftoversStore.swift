import LowtideKit
import SwiftUI

/// What deleted apps left: their files, and the grants and start-up items
/// macOS still keeps for them. The sidebar's count comes from the last scan;
/// a new one runs quietly now and then, and when the page asks.
@Observable
final class LeftoversStore {
    static let shared = LeftoversStore()

    private(set) var leftovers: [Leftover] = []
    private(set) var context = LeftoverScanner.Context()
    private(set) var scanning = false
    private(set) var scanned: Date?
    private(set) var gone: GonePermissions?
    private(set) var goneScanning = false
    /// Leftovers whose size isn't known yet.
    private(set) var measuring: Set<String> = []
    var checks = Checks<String>()
    var selectedID: String?
    private var maps: [String: FootprintModel] = [:]
    private var wantsSizes = false
    /// The current list has been measured, or is being.
    private var sized = false

    static let prompt = "Lowtide needs your password to move files a deleted app installed to the Trash."

    /// What the last scan counted, for the sidebar until the next one.
    private nonisolated struct Tally: Codable, Sendable {
        var count: Int
        var failing: Bool
        var at: Date
    }
    private static var tallyFile: URL { Paths.cache.appending(path: "leftovers.json") }

    /// At launch: the last count at once, and a new scan only when that's
    /// from another day, well after the first window is up.
    func launch() async {
        let tally = (try? Data(contentsOf: Self.tallyFile)).flatMap { try? JSONStore.decoder.decode(Tally.self, from: $0) }
        if let tally { badge(tally.count, failing: tally.failing) }
        let age = tally.map { Date().timeIntervalSince($0.at) } ?? .infinity
        guard age > 20 * 3600 else { return }
        try? await Task.sleep(for: .seconds(tally == nil ? 20 : 90))
        guard !Task.isCancelled, scanned == nil else { return }
        scan(quiet: true, measured: false)
        scanPermissions(loginItems: false)
    }

    /// Both scans, quietly: the page's first visit.
    func refresh(quiet: Bool = true, loginItems: Bool = false) {
        scan(quiet: quiet)
        scanPermissions(loginItems: loginItems || gone?.loginItemsRead != nil)
    }

    /// The page is up: a new scan when the last is old, and the sizes the
    /// launch's scan left out.
    func startIfStale() {
        wantsSizes = true
        if scanned.map({ Date().timeIntervalSince($0) > 300 }) ?? true {
            refresh()
        } else if !scanning, !sized {
            Task { await measure(fresh: 24 * 3600, nil) }
        }
    }

    /// `measured`: sizes too. Nobody reads them at launch.
    func scan(quiet: Bool, measured: Bool = true) {
        guard !scanning else { return }
        scanning = true
        let work: @MainActor (Jobs.Job?) async -> Void = { [self] job in
            defer { scanning = false }
            var found = await LeftoverScanner.scan()
            let known = Dictionary(leftovers.map { ($0.id, $0.bytes) }, uniquingKeysWith: { a, _ in a })
            for index in found.leftovers.indices { found.leftovers[index].bytes = known[found.leftovers[index].id] ?? nil }
            context = found
            leftovers = found.leftovers
            maps = [:]
            checks.ids.formIntersection(Set(found.leftovers.map(\.id)))
            if let id = selectedID, !found.leftovers.contains(where: { $0.id == id }) { selectedID = nil }
            scanned = Date()
            sized = false
            updateBadge()
            if measured || wantsSizes { await measure(fresh: quiet ? 24 * 3600 : 0, job) }
        }
        if quiet {
            Task { await work(nil) }
        } else {
            Jobs.shared.start("Looking for leftovers", page: .leftovers) { job in await work(job) }
        }
    }

    /// Containers are measured only when opened: reading inside one makes
    /// macOS ask for access to other apps' data.
    private func measure(fresh: TimeInterval, _ job: Jobs.Job?) async {
        sized = true
        let paths = leftovers.flatMap { leftover in LeftoverScanner.measurable(leftover).map { (leftover.id, $0) } }
        var sums: [String: [Int: Int64]] = [:]
        var left = Dictionary(paths.map { ($0.0, 1) }, uniquingKeysWith: +)
        measuring = Set(left.keys)
        for await batch in Sizes.stream(paths.map { Sizes.Wanted($0.1) }, fresh: fresh) {
            for report in batch {
                let id = paths[report.index].0
                sums[id, default: [:]][report.index] = report.bytes ?? 0
                if report.finished { left[id, default: 1] -= 1 }
            }
            var next = leftovers
            for index in next.indices {
                // A sum shows once it's whole: half of one reads as the answer.
                if let parts = sums[next[index].id], left[next[index].id] ?? 0 <= 0 || next[index].bytes == nil {
                    next[index].bytes = parts.values.reduce(0, +)
                }
            }
            leftovers = next
            measuring = Set(left.filter { $0.value > 0 }.keys)
            job?.progress = 1 - Double(measuring.count) / Double(max(left.count, 1))
        }
        measuring = []
    }

    func scanPermissions(loginItems: Bool) {
        guard !goneScanning else { return }
        goneScanning = true
        Task {
            gone = await LeftoverPermissions.scan(includeLoginItems: loginItems)
            goneScanning = false
            updateBadge()
        }
    }

    /// The sidebar counts what Leftovers would show: apps' files and gone
    /// apps' grants and start-up items; amber when one fails at login.
    func updateBadge() {
        // Half the answer isn't a count.
        guard let scanned, let gone else { return }
        let tally = Tally(count: leftovers.count + gone.apps.count, failing: gone.apps.contains { !$0.startup.isEmpty }, at: scanned)
        badge(tally.count, failing: tally.failing)
        JSONStore.write(tally, to: Self.tallyFile)
    }

    private func badge(_ count: Int, failing: Bool) {
        SidebarBadges.shared.counts[.leftovers] = count > 0 ? count : nil
        if failing {
            SidebarBadges.shared.warning.insert(.leftovers)
        } else {
            SidebarBadges.shared.warning.remove(.leftovers)
        }
    }

    func map(for leftover: Leftover) -> FootprintModel {
        if let known = maps[leftover.id] { return known }
        let context = self.context
        let model = FootprintModel(locate: { await Footprint.locate(LeftoverScanner.subject(for: leftover, in: context)) },
                                   remove: { paths, _ in await Footprint.remove(paths, prompt: Self.prompt) })
        maps[leftover.id] = model
        return model
    }

    func forget(_ ids: [String]) {
        let gone = Set(ids)
        Sizes.forget(leftovers.filter { gone.contains($0.id) }.flatMap(\.paths))
        leftovers.removeAll { gone.contains($0.id) }
        checks.ids.subtract(gone)
        for id in ids { maps[id] = nil }
        if let id = selectedID, gone.contains(id) { selectedID = nil }
        updateBadge()
    }

    /// Several leftovers in one removal, so root-owned files ask for the
    /// password once. Each is gone when its own files are.
    func remove(_ list: [Leftover]) {
        Jobs.shared.start("Removing \(LowtideFormat.count(list.count, "leftover"))", page: .leftovers) { [self] job in
            var plans: [(Leftover, [Footprint.Item])] = []
            for (index, leftover) in list.enumerated() {
                try Task.checkCancellation()
                job.detail = "Mapping \(leftover.name)"
                job.progress = Double(index) / Double(list.count) * 0.8
                plans.append((leftover, await Footprint.locate(LeftoverScanner.subject(for: leftover, in: context))))
            }
            var paths: [String] = []
            for (leftover, items) in plans {
                for path in leftover.paths + items.filter(\.preselected).map(\.path) where !paths.contains(path) { paths.append(path) }
            }
            job.detail = "Moving to the Trash"
            job.progress = 0.85
            let result = await Footprint.remove(paths, prompt: Self.prompt)
            let removed = Set(result.removed)
            let done = plans.filter { leftover, _ in leftover.paths.allSatisfy { removed.contains($0) || !CleanupFS.exists($0) } }.map(\.0)
            let bytes = plans.filter { done.map(\.id).contains($0.0.id) }.reduce(Int64(0)) { $0 + ($1.0.bytes ?? 0) }
            forget(done.map(\.id))
            let stayed = list.filter { leftover in !done.contains { $0.id == leftover.id } }
            Clean.Removal.report(moved: result.removed.count, bytes: bytes,
                                 refused: stayed.map { ($0.name, "some files stayed, open it to see which") },
                                 undo: result.undo, restored: { [self] in scan(quiet: true) })
        }
    }

    // MARK: Permissions

    func revoke(_ app: GoneApp) {
        guard let id = app.bundleID else { return }
        Jobs.shared.start("Removing \(app.name)'s grants", page: .leftovers, success: "Removed \(app.name)'s grants") { [self] _ in
            try await LeftoverPermissions.revoke(service: "All", bundleID: id)
            scanPermissions(loginItems: gone?.loginItemsRead != nil)
        }
    }

    func removeStartup(_ items: [GoneApp.Startup]) {
        Jobs.shared.start("Removing \(LowtideFormat.count(items.count, "start-up item"))", page: .leftovers) { [self] _ in
            let result = await LeftoverPermissions.remove(items)
            Clean.Removal.report(moved: result.removed.count, bytes: 0, refused: result.failed.map { (Clean.tilde($0.path), $0.reason) },
                                 undo: result.undo, restored: { [self] in scanPermissions(loginItems: false) })
            scanPermissions(loginItems: gone?.loginItemsRead != nil)
        }
    }

    /// Every grant that can be reset and every broken start-up item, with
    /// one password prompt for those in /Library.
    func cleanAll() {
        let apps = gone?.apps ?? []
        Jobs.shared.start("Cleaning up after deleted apps", page: .leftovers) { [self] job in
            var failures = 0
            for (index, app) in apps.enumerated() where app.grants.contains(where: \.revocable) {
                job.detail = app.name
                job.progress = Double(index) / Double(max(apps.count, 1))
                if let id = app.bundleID {
                    do { try await LeftoverPermissions.revoke(service: "All", bundleID: id) } catch { failures += 1 }
                }
            }
            let startup = apps.flatMap(\.startup)
            var result = Footprint.RemoveResult()
            if !startup.isEmpty { result = await LeftoverPermissions.remove(startup) }
            failures += result.failed.count
            Toasts.shared.show(failures == 0 ? "Cleaned up after \(LowtideFormat.count(apps.count, "deleted app"))"
                               : "\(failures) couldn't be removed here", detail: failures > 0 ? "System Settings can remove those." : nil,
                               tone: failures > 0 ? .warn : .ok)
            scanPermissions(loginItems: gone?.loginItemsRead != nil)
        }
    }
}

