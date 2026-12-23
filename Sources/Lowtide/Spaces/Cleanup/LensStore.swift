import LowtideKit
import SwiftUI

/// The folder the Space lens shows, kept across navigation: finished
/// listings are remembered (going back up is instant) and leaving a folder
/// stops its walk.
@Observable
final class LensStore {
    static let shared = LensStore()

    private(set) var path: String = Paths.home.path
    private(set) var entries: [FolderEntry]?
    private(set) var error: String?
    private(set) var measuring = false
    /// Folders still being counted.
    private(set) var growing: Set<String> = []
    /// What's biggest inside each folder, for the map's inner tiles.
    private(set) var parts: [String: [FolderPart]] = [:]
    /// Whether the last move went into a folder (the map zooms in) or out.
    private(set) var deeper = true
    var checks = Checks<String>()
    private var cache: [String: ([FolderEntry], [String: [FolderPart]])] = [:]
    private var recent: [String] = []
    private var task: Task<Void, Never>?

    /// Opens a folder in the lens from anywhere.
    func show(_ path: String) {
        open(path)
        AppModel.shared.show(.spaceLens)
    }

    /// The page came up: lists the folder, or takes a count up where it stopped.
    func start() {
        if entries == nil, task == nil {
            load()
        } else if let entries, !measuring, !growing.isEmpty {
            measuring = true
            task = Task { [self] in await measure(path, entries, FolderScan.measurable(entries).filter(growing.contains), fresh: 24 * 3600) }
        }
    }

    /// Nobody is looking: a walk of the whole home can wait.
    func pause() {
        guard measuring, entries != nil else { return }
        task?.cancel()
        measuring = false
    }

    func open(_ next: String) {
        guard next != path || entries == nil else { return }
        deeper = !CleanupFS.isInside(path, next)
        path = next
        checks.clear()
        load()
    }

    func rescan() {
        cache[path] = nil
        load(fresh: 0)
    }

    func forget(_ removed: [String]) {
        let gone = Set(removed)
        entries?.removeAll { gone.contains($0.path) }
        checks.ids.subtract(gone)
        Sizes.forget(removed)
        // Every folder above changed size.
        cache = cache.filter { key, _ in !removed.contains { CleanupFS.isInside($0, key) } }
    }

    private func remember(_ path: String) {
        guard let entries else { return }
        cache[path] = (entries, parts)
        recent.removeAll { $0 == path }
        recent.append(path)
        if recent.count > 40 { cache[recent.removeFirst()] = nil }
    }

    /// Lists the folder at once, then sizes what's in it: remembered sizes
    /// first, the disk only for what's older than a day.
    private func load(fresh: TimeInterval = 24 * 3600) {
        task?.cancel()
        error = nil
        growing = []
        if let (listed, inside) = cache[path] {
            entries = listed
            parts = inside
            measuring = false
            task = nil
            return
        }
        entries = nil
        parts = [:]
        measuring = true
        let path = self.path
        task = Task { [self] in
            let listing = await Task.detached(priority: .userInitiated) { Result { try FolderScan.list(path) } }.value
            // Another folder was opened meanwhile: this one's news, good or
            // bad, isn't about what's on screen.
            guard !Task.isCancelled else { return }
            switch listing {
            case .failure(let failure):
                error = failure.localizedDescription
                measuring = false
            case .success(let listed):
                entries = listed
                let folders = FolderScan.measurable(listed)
                growing = Set(folders)
                await measure(path, listed, folders, fresh: fresh)
            }
        }
    }

    private func measure(_ path: String, _ listed: [FolderEntry], _ folders: [String], fresh: TimeInterval) async {
        let index = Dictionary(uniqueKeysWithValues: listed.enumerated().map { ($1.path, $0) })
        // Longer than the map takes to rearrange, so it comes to rest between
        // two counts instead of always sliding.
        for await batch in Sizes.stream(folders.map { Sizes.Wanted($0) }, fresh: fresh, parts: true, every: .milliseconds(1_000)) {
            guard !Task.isCancelled else { return }
            apply(batch, folders, index)
        }
        guard !Task.isCancelled else { return }
        growing = []
        measuring = false
        remember(path)
    }

    private func apply(_ batch: [DiskSize.Report], _ folders: [String], _ index: [String: Int]) {
        guard var list = entries else { return }
        var inside = parts, growing = self.growing
        for report in batch {
            let folder = folders[report.index]
            // Rows can have gone to the Trash since the listing.
            let at = index[folder].flatMap { list.indices.contains($0) && list[$0].path == folder ? $0 : nil } ?? list.firstIndex { $0.path == folder }
            guard let at else { continue }
            // Counted again after a pause: the number holds until it's passed.
            list[at].bytes = report.finished ? report.bytes : max(report.bytes ?? 0, list[at].bytes ?? 0)
            inside[folder] = report.parts
            if report.finished { growing.remove(folder) }
        }
        entries = list
        parts = inside
        self.growing = growing
    }
}
