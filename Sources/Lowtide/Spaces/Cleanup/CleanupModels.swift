import LowtideKit
import SwiftUI

/// What the Cleanup space remembers between launches: the folders searched
/// for build output, and the folders Space lens and Duplicates track.
@Observable
final class CleanupSettings {
    static let shared = CleanupSettings()
    private nonisolated struct Stored: Codable, Sendable {
        var roots: [String]?
        /// The person added or removed one: an empty list is their choice.
        var rootsChosen: Bool?
        var folders: [String]?
    }

    /// `nil` until the first visit suggests some.
    private(set) var roots: [String]?
    private var rootsChosen = false
    /// `nil` until seeded with Downloads, Desktop, Documents…
    var folders: [String]? { didSet { save() } }

    private init() {
        let stored = JSONStore.load("cleanup.json", default: Stored())
        rootsChosen = stored.rootsChosen ?? false
        // Nothing was found last time: look again.
        roots = stored.roots?.isEmpty == true && !rootsChosen ? nil : stored.roots
        // First use: seed with Downloads, Desktop, Documents… (here, not in a
        // view's body, which mustn't change state).
        folders = stored.folders ?? Self.standardFolders
    }

    private func save() { JSONStore.save(Stored(roots: roots, rootsChosen: rootsChosen, folders: folders), to: "cleanup.json") }

    func setRoots(_ next: [String], chosen: Bool) {
        roots = next
        rootsChosen = rootsChosen || chosen
        save()
    }

    /// The usual folders in HOME people keep their own files in.
    static var standardFolders: [String] {
        ["Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures"]
            .map { Paths.home.appending(path: $0).path }
            .filter(CleanupFS.isFolder)
    }

    var tracked: [String] { folders ?? [] }

    func track(_ path: String) {
        if !tracked.contains(path) { folders = tracked + [path] }
    }

    func untrack(_ path: String) { folders = tracked.filter { $0 != path } }

    /// The native folder picker.
    static func chooseFolder(prompt: String = "Choose") -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.directoryURL = Paths.home
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// One line in the activity log (Vault), for History.
enum CleanupActivity {
    static func write(_ item: String, ok: Bool, detail: String, started: Date) {
        let duration = Int(Date().timeIntervalSince(started) * 1000)
        Task.detached(priority: .background) {
            _ = try? await Vault.shared?.execute(
                "INSERT INTO activity_log (id, action, item_name, source_name, status, detail, created_at, duration_ms) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                [UUID().uuidString, "cleanup", item, "Cleanup", ok ? "success" : "failure", detail, Vault.now(), duration])
        }
    }
}

// MARK: Caches and build files

@Observable
final class CleanupStore {
    static let shared = CleanupStore()

    enum ItemState: Equatable {
        case idle, cleaning
        case cleaned(Int64)
        case failed(String)
    }

    private(set) var items: [String: Reclaimable] = [:]
    var checks = Checks<String>()
    private(set) var states: [String: ItemState] = [:]
    private(set) var scanningCaches = false
    private(set) var scanningProjects = false
    private(set) var scannedCaches = false
    private(set) var scannedProjects = false
    /// Places whose size isn't known yet.
    private(set) var unsized: Set<String> = []
    /// Biggest first; unmeasured last.
    private(set) var all: [Reclaimable] = []
    private(set) var disk: (available: Int64, total: Int64)?
    /// The scan that may write: a newer one (a folder added meanwhile)
    /// takes over and the older one's results are dropped.
    private var cacheRun = 0
    private var projectRun = 0
    private var cacheJob: Jobs.Job?
    private var projectJob: Jobs.Job?

    var scanning: Bool { scanningCaches || scanningProjects }
    /// Numbers are still climbing.
    var counting: Bool { scanning && (!unsized.isEmpty || !scannedCaches || !scannedProjects) }
    var cleaning: Bool { states.values.contains(.cleaning) }

    var freed: Int64 {
        states.values.reduce(0) { sum, state in if case .cleaned(let bytes) = state { sum + bytes } else { sum } }
    }

    /// Places not cleaned yet.
    var waiting: [Reclaimable] {
        all.filter { item in
            if case .cleaned = states[item.id] { return false }
            return item.bytes != 0 || unsized.contains(item.id)
        }
    }

    /// The hero's number: what can safely go.
    var safeBytes: Int64 { waiting.filter { $0.safety == .safe }.reduce(0) { $0 + ($1.bytes ?? 0) } }

    func state(_ id: String) -> ItemState { states[id] ?? .idle }

    /// How old a size may be before a visit measures it again.
    private static let fresh: TimeInterval = 12 * 3600

    /// A visit: what's remembered at once, the disk only for what's old.
    func start() {
        if !scannedCaches, !scanningCaches { scan() }
        if CleanupSettings.shared.roots == nil {
            guard !scanningProjects else { return }
            scanningProjects = true
            Task { await suggestRoots() }
        } else if !scannedProjects, !scanningProjects {
            scanProjects()
        }
    }

    /// Measures everything again.
    func rescan() {
        scan(fresh: 0)
        scanProjects(fresh: 0)
    }

    func refreshDisk() async {
        let home = Paths.home.path
        let now = await Task.detached { DiskSize.volume(at: home) }.value
        if now?.available != disk?.available || now?.total != disk?.total { disk = now }
    }

    /// First visit: project folders from the usual names, from where the
    /// terminal has been used and from the Mac's other disks.
    private func suggestRoots() async {
        let rows = (try? await Vault.shared?.query("SELECT DISTINCT cwd FROM command_history WHERE cwd != '' LIMIT 2000")) ?? []
        let dirs = rows.compactMap { $0.string("cwd") }
        let roots = await Task.detached(priority: .utility) {
            let found = CleanupTargets.defaultRoots(recentDirs: dirs)
            guard Permission.fullDiskAccess.state == .granted else { return found }
            let external = CleanupTargets.externalRoots().filter { root in !found.contains { CleanupFS.isInside(root, $0) || CleanupFS.isInside($0, root) } }
            return found + external.prefix(8)
        }.value
        if CleanupSettings.shared.roots == nil { CleanupSettings.shared.setRoots(roots, chosen: false) }
        scanProjects()
    }

    /// Several changes, one redraw.
    private func change(_ edit: (inout [String: Reclaimable]) -> Void) {
        var next = items
        edit(&next)
        items = next
        all = next.values.sorted { ($0.bytes ?? -1, $1.name) > ($1.bytes ?? -1, $0.name) }
    }

    private func add(_ found: [Reclaimable]) {
        change { items in
            for item in found {
                var item = item
                item.bytes = items[item.id]?.bytes
                items[item.id] = item
                states[item.id] = .idle
                if item.bytes == nil { unsized.insert(item.id) }
                if item.preselected() { checks.ids.insert(item.id) }
            }
        }
    }

    private func drop(_ ids: some Sequence<String>) {
        let gone = Set(ids)
        guard !gone.isEmpty else { return }
        change { items in for id in gone { items[id] = nil } }
        for id in gone { states[id] = nil }
        unsized.subtract(gone)
        checks.ids.subtract(gone)
    }

    /// Sizes for `list` as they land. `live` says whether this scan may
    /// still write.
    private func measure(_ list: [Reclaimable], fresh: TimeInterval, live: () -> Bool, progress: (Int, Int) -> Void) async {
        let wanted = list.flatMap { item in item.counted.map { (item.id, $0) } }
        var sums: [String: [Int: Int64]] = [:]
        var left = Dictionary(list.map { ($0.id, $0.counted.count) }, uniquingKeysWith: { a, _ in a })
        for await batch in Sizes.stream(wanted.map { Sizes.Wanted($0.1) }, fresh: fresh) {
            guard live() else { return }
            for report in batch {
                let id = wanted[report.index].0
                if let bytes = report.bytes { sums[id, default: [:]][report.index] = bytes }
                if report.finished { left[id, default: 1] -= 1 }
            }
            let touched = Set(batch.map { wanted[$0.index].0 })
            change { items in
                for id in touched { if let parts = sums[id] { items[id]?.bytes = parts.values.reduce(0, +) } }
            }
            for id in touched {
                if left[id] == 0 { unsized.remove(id) }
                // Nothing to reclaim: drop it from the plan.
                if left[id] == 0, items[id]?.bytes == 0 { checks.ids.remove(id) }
            }
            progress(left.values.filter { $0 <= 0 }.count, list.count)
        }
    }

    /// Caches, Xcode and tool data: every place listed at once, then sized,
    /// each shown as it lands (a 30 GB store mustn't hold back the small ones).
    func scan(fresh: TimeInterval = fresh) {
        cacheJob?.cancel()
        cacheRun += 1
        let run = cacheRun
        scanningCaches = true
        cacheJob = Jobs.shared.start("Measuring caches", page: .cleanup) { [self] job in
            defer {
                if run == cacheRun {
                    scanningCaches = false
                    scannedCaches = true
                }
            }
            let places = await CleanupTargets.cachePlaces()
            guard run == cacheRun, !Task.isCancelled else { return }
            let listed = Set(places.map(\.id))
            drop(items.values.filter { $0.group != .projects && !listed.contains($0.id) }.map(\.id))
            add(places)
            await measure(places, fresh: fresh, live: { run == self.cacheRun }) { done, count in
                job.progress = Double(done) / Double(max(count, 1))
                job.detail = "\(done) of \(count)"
            }
        }
    }

    /// Build folders in the project folders, each listed as it's found.
    func scanProjects(fresh: TimeInterval = fresh) {
        projectJob?.cancel()
        projectRun += 1
        let run = projectRun
        guard let roots = CleanupSettings.shared.roots, !roots.isEmpty else {
            scanningProjects = false
            scannedProjects = true
            return
        }
        scanningProjects = true
        projectJob = Jobs.shared.start("Looking for build folders", page: .cleanup) { [self] job in
            defer {
                if run == projectRun {
                    scanningProjects = false
                    scannedProjects = true
                }
            }
            let stream = AsyncStream<Reclaimable> { continuation in
                let task = Task.detached(priority: .utility) {
                    CleanupTargets.findArtifacts(in: roots, stop: { Task.isCancelled }) { continuation.yield($0) }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            var list: [Reclaimable] = []
            var batch: [Reclaimable] = []
            var shown = ContinuousClock.now
            for await item in stream {
                guard run == projectRun else { return }
                list.append(item)
                batch.append(item)
                if ContinuousClock.now - shown > .milliseconds(150) {
                    add(batch)
                    batch = []
                    shown = .now
                    job.detail = "\(list.count) found"
                }
            }
            guard run == projectRun, !Task.isCancelled else { return }
            add(batch)
            let listed = Set(list.map(\.id))
            drop(items.values.filter { $0.group == .projects && !listed.contains($0.id) }.map(\.id))
            await measure(list, fresh: fresh, live: { run == self.projectRun }) { done, count in
                job.progress = Double(done) / Double(max(count, 1))
                job.detail = "\(done) of \(count)"
            }
        }
    }

    func addRoot(_ path: String) {
        let path = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let roots = CleanupSettings.shared.roots ?? []
        guard path.hasPrefix("/"), CleanupFS.isFolder(path), !roots.contains(path) else { return }
        CleanupSettings.shared.setRoots(roots + [path], chosen: true)
        scanProjects()
    }

    func removeRoot(_ path: String) {
        let roots = (CleanupSettings.shared.roots ?? []).filter { $0 != path }
        CleanupSettings.shared.setRoots(roots, chosen: true)
        drop(items.values.filter { item in item.group == .projects && !roots.contains { CleanupFS.isInside(item.path, $0) } }.map(\.id))
        // A scan under way was still looking in it.
        if scanningProjects { scanProjects() }
    }

    /// Cleans these places one at a time: several are the same tool, and
    /// each is measured before and after.
    func clean(_ ids: [String]) {
        let targets = ids.compactMap { items[$0] }.filter { $0.bytes != 0 }
        guard !targets.isEmpty else { return }
        for item in targets { states[item.id] = .cleaning }
        Jobs.shared.start("Cleaning \(LowtideFormat.count(targets.count, "place"))", page: .cleanup) { [self] job in
            var freed: Int64 = 0
            var failures = 0
            var undo: [Trash.Moved] = []
            for (index, item) in targets.enumerated() {
                if Task.isCancelled { break }
                let label = item.project.map { "\($0) · \(item.name)" } ?? item.name
                job.detail = Clean.shown(label, item.name)
                job.progress = Double(index) / Double(targets.count)
                let started = Date()
                do {
                    let result = try await CleanupTargets.clean(item)
                    freed += result.freed
                    undo += result.undo
                    states[item.id] = .cleaned(result.freed)
                    checks.ids.remove(item.id)
                    CleanupActivity.write(label, ok: true,
                                          detail: "Freed \(LowtideFormat.bytes(result.freed))\(result.toTrash ? " · recoverable from the Trash" : "")",
                                          started: started)
                } catch {
                    failures += 1
                    states[item.id] = .failed(error.localizedDescription)
                    CleanupActivity.write(label, ok: false, detail: error.localizedDescription, started: started)
                }
            }
            for item in targets where states[item.id] == .cleaning { states[item.id] = .idle }
            Sizes.forget(targets.flatMap(\.counted))
            await refreshDisk()
            let title = failures > 0 ? "Freed \(LowtideFormat.bytes(freed)) · \(failures) failed" : "Freed \(LowtideFormat.bytes(freed))"
            if undo.isEmpty {
                Toasts.shared.show(title, tone: failures > 0 ? .warn : .ok)
            } else {
                // What went to the Trash comes back; tools' cleans don't.
                Toasts.shared.show(title, tone: failures > 0 ? .warn : .ok,
                                   action: "Undo") { [self] in Toasts.shared.putBack(undo) { self.rescan() } }
            }
        }
    }
}

// MARK: Downloads and installers

@Observable
final class DownloadsStore {
    static let shared = DownloadsStore()

    private(set) var items: [Download] = []
    private(set) var loading = false
    private(set) var loaded = false
    private(set) var error: String?
    private(set) var measuring = false
    var checks = Checks<String>()
    private var loadedAt: Date?

    func start() {
        if loadedAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true { refresh() }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        error = nil
        Task {
            defer { loading = false }
            do {
                var list = try await Downloads.list()
                let folders = Downloads.unmeasured(list)
                // Folders keep the size they had until it's measured again.
                let known = Dictionary(items.map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a })
                for index in list.indices where list[index].bytes == nil { list[index].bytes = known[list[index].path] ?? nil }
                items = list
                loaded = true
                loadedAt = Date()
                checks.ids.formIntersection(Set(list.map(\.path)))
                await measureFolders(folders)
            } catch {
                self.error = error.localizedDescription
                loaded = true
            }
        }
    }

    private func measureFolders(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        measuring = true
        defer { measuring = false }
        for await batch in DiskSize.stream(paths) {
            var next = items
            for report in batch {
                if let at = next.firstIndex(where: { $0.path == paths[report.index] }) { next[at].bytes = report.bytes }
            }
            items = next
        }
    }

    func forget(_ paths: [String]) {
        let gone = Set(paths)
        items.removeAll { gone.contains($0.path) }
        checks.ids.subtract(gone)
    }
}

// MARK: Docker

@Observable
final class DockerStore {
    static let shared = DockerStore()

    private(set) var inventory: DockerInventory?
    private(set) var loading = false
    private(set) var starting = false
    private(set) var pruning: Bool?
    var checks = Checks<String>()
    private var loadedAt: Date?

    func start() {
        if loadedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true { refresh() }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        Task {
            inventory = await Docker.inventory()
            loadedAt = Date()
            loading = false
        }
    }

    func startDocker() {
        guard !starting else { return }
        starting = true
        Task {
            defer { starting = false }
            do {
                try await Docker.start()
                // The engine takes between a few seconds and a minute.
                for _ in 0..<30 {
                    try? await Task.sleep(for: .seconds(3))
                    let now = await Docker.inventory()
                    guard now.state == .running else { continue }
                    inventory = now
                    loadedAt = Date()
                    return
                }
                Toasts.shared.show("Docker is still starting", tone: .warn)
            } catch {
                Toasts.shared.failure("Docker didn’t start", error)
            }
        }
    }

    /// `sizes`: what each one holds, so the toast counts only what went.
    func remove(_ kind: Docker.Kind, _ ids: [String], sizes: [String: Int64]) {
        let noun = kind.rawValue
        Jobs.shared.start("Deleting \(LowtideFormat.count(ids.count, "Docker \(noun)"))", page: .cleanup) { [self] _ in
            let result = await Docker.remove(kind, ids)
            checks.clear()
            if !result.removed.isEmpty {
                Toasts.shared.show("Deleted \(LowtideFormat.count(result.removed.count, noun))", detail: LowtideFormat.bytes(result.removed.compactMap { sizes[$0] }.reduce(0, +)))
            }
            if let first = result.failed.first {
                Toasts.shared.show("\(LowtideFormat.count(result.failed.count, noun)) stayed", detail: "\(first.0.prefix(19)): \(first.1)", tone: .bad)
            }
            loadedAt = nil
            refresh()
        }
    }

    func prune(all: Bool) {
        pruning = all
        Jobs.shared.start(all ? "Clearing the Docker build cache" : "Clearing unused Docker build cache", page: .cleanup,
                          success: all ? "Build cache cleared" : "Unused build cache cleared") { [self] _ in
            defer { pruning = nil }
            try await Docker.pruneBuildCache(all: all)
            refresh()
        }
    }
}
