import Foundation

/// Sizes measured before, kept between launches: a page shows them at once
/// and only walks the disk again when they're old or the thing changed.
public struct SizeCache: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var bytes: Int64
        var at: Date
        /// What the thing looked like then (an app's version).
        var mark: String?
        /// The biggest things inside, for a map.
        var parts: [FolderPart]?
    }

    private(set) var entries: [String: Entry] = [:]

    public init() {}

    static var file: URL { Paths.cache.appending(path: "sizes.json") }

    public static func load(from url: URL? = nil) -> SizeCache {
        guard let data = try? Data(contentsOf: url ?? file) else { return SizeCache() }
        return (try? JSONStore.decoder.decode(SizeCache.self, from: data)) ?? SizeCache()
    }

    /// Entries nobody renewed for two months go.
    public func save(to url: URL? = nil, now: Date = .now) {
        var kept = self
        kept.entries = entries.filter { now.timeIntervalSince($0.value.at) < 60 * 86_400 }
        JSONStore.write(kept, to: url ?? Self.file)
    }

    public subscript(_ path: String) -> Int64? { entries[path]?.bytes }
    public func parts(_ path: String) -> [FolderPart]? { entries[path]?.parts }

    /// Measured within `age` and, when a mark is given, unchanged since.
    public func isFresh(_ path: String, within age: TimeInterval, mark: String? = nil, now: Date = .now) -> Bool {
        guard let entry = entries[path], now.timeIntervalSince(entry.at) < age else { return false }
        return mark == nil || entry.mark == mark
    }

    public mutating func record(_ path: String, _ bytes: Int64, mark: String? = nil, parts: [FolderPart]? = nil, at: Date = .now) {
        entries[path] = Entry(bytes: bytes, at: at, mark: mark, parts: parts)
    }

    /// Drops the sizes a removal of `paths` makes wrong: theirs, and those of
    /// every folder they were in.
    public mutating func forget(_ paths: some Collection<String>) {
        entries = entries.filter { key, _ in !paths.contains { CleanupFS.isInside($0, key) || CleanupFS.isInside(key, $0) } }
    }
}

/// Sizes for the pages, through one cache: what was measured before is there
/// at once, and only what's old or changed is walked again.
public enum Sizes {
    private static let cache = CleanupLock<SizeCache?>(nil)

    static func with<T>(_ change: (inout SizeCache) -> T) -> T {
        cache.update { stored in
            var value = stored ?? SizeCache.load()
            defer { stored = value }
            return change(&value)
        }
    }

    public static func known(_ path: String) -> Int64? { with { $0[path] } }

    /// After a removal: the next look measures again.
    public static func forget(_ paths: [String]) {
        with { cache in
            cache.forget(paths)
            cache.save()
        }
    }

    public struct Wanted: Sendable {
        let path: String
        let mark: String?
        public init(_ path: String, mark: String? = nil) {
            self.path = path
            self.mark = mark
        }
    }

    /// Sizes as they're known: remembered ones first (finished when younger
    /// than `fresh` and unchanged), then what had to be walked. A size being
    /// measured again only reports when it's done, so nothing on screen
    /// drops to zero and climbs back.
    public static func stream(_ wanted: [Wanted], fresh: TimeInterval, parts: Bool = false,
                              every: Duration = .milliseconds(150)) -> AsyncStream<[DiskSize.Report]> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .utility) {
                var walk: [Int] = []
                var known: Set<Int> = []
                let first: [DiskSize.Report] = with { cache in
                    wanted.enumerated().compactMap { index, item in
                        let inside = parts ? cache.parts(item.path) : nil
                        let isFresh = cache.isFresh(item.path, within: fresh, mark: item.mark) && (!parts || inside != nil)
                        if !isFresh { walk.append(index) }
                        guard let bytes = cache[item.path] else { return nil }
                        known.insert(index)
                        return DiskSize.Report(index: index, bytes: bytes, parts: inside ?? [], finished: isFresh)
                    }
                }
                if !first.isEmpty { continuation.yield(first) }
                // Numbers are already on screen: nobody waits for these.
                let pace: DiskSize.Pace = walk.allSatisfy(known.contains) ? .quiet : .watched
                for await batch in DiskSize.stream(walk.map { wanted[$0].path }, pace: pace, parts: parts, every: every) {
                    if Task.isCancelled { break }
                    let reports = batch.compactMap { report -> DiskSize.Report? in
                        let index = walk[report.index]
                        guard report.finished || !known.contains(index) else { return nil }
                        return DiskSize.Report(index: index, bytes: report.bytes, parts: report.parts, finished: report.finished)
                    }
                    with { cache in
                        for report in reports where report.finished {
                            let item = wanted[report.index]
                            // A walk without parts keeps the ones known.
                            if let bytes = report.bytes { cache.record(item.path, bytes, mark: item.mark, parts: parts ? report.parts : cache.parts(item.path)) }
                        }
                    }
                    if !reports.isEmpty { continuation.yield(reports) }
                }
                if !walk.isEmpty { with { $0.save() } }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
