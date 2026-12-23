import Darwin
import Foundation

/// Sizes on disk as `du -x` counts them: allocated blocks (sparse files by
/// what they really hold, APFS clones in full), never following links,
/// never crossing onto another disk, a hard-linked file counted once (in
/// full, even when its other links live outside the tree, as `du` does).
public enum DiskSize {
    /// How hard a walk works.
    public enum Pace: Sendable {
        /// Someone is looking at the numbers land.
        case watched
        /// Refreshing numbers already on screen, or work nobody asked for:
        /// two threads macOS keeps on the efficiency cores and slows down
        /// whenever anything else wants the disk.
        case quiet

        var threads: Int { self == .watched ? 6 : 2 }
        var qos: QualityOfService { self == .watched ? .utility : .background }
    }

    /// Works through `walk` on `threads` threads that share its folders, so
    /// one giant tree (a pnpm store, Caches) is split across all of them
    /// instead of one walker holding it.
    fileprivate static func run(_ walk: TreeWalk, threads: Int, qos: QualityOfService) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let left = CleanupLock(max(1, threads))
            for _ in 0..<max(1, threads) {
                let thread = Thread {
                    walk.work()
                    if left.update({ $0 -= 1; return $0 == 0 }) { continuation.resume() }
                }
                thread.stackSize = 1 << 20
                thread.qualityOfService = qos
                thread.start()
            }
        }
    }

    /// Measures every folder in `roots` together. Calls `done(index, bytes)`
    /// as each finishes, never for one that can't be opened; returns early
    /// once `stop` says so (unfinished roots are never reported).
    public static func measureEach(
        _ roots: [String], threads: Int = 6,
        stop: @escaping @Sendable () -> Bool = { false },
        done: @escaping @Sendable (Int, Int64) -> Void
    ) async {
        guard !roots.isEmpty else { return }
        await run(TreeWalk(roots: roots, detailed: false, stop: stop, done: done), threads: threads, qos: .utility)
    }

    /// What a walk knows about one path so far.
    public struct Report: Sendable {
        public let index: Int
        /// Nil once finished: it can't be read.
        public let bytes: Int64?
        /// The biggest things directly inside, when asked for.
        public let parts: [FolderPart]
        public let finished: Bool
    }

    /// Several paths measured together, with running totals: a batch of
    /// what changed every `every`, so a folder that takes a minute grows on
    /// screen and never holds back the small ones that are done.
    public static func stream(_ paths: [String], pace: Pace = .watched, parts: Bool = false,
                              every: Duration = .milliseconds(150)) -> AsyncStream<[Report]> {
        AsyncStream { continuation in
            let stopped = CleanupLock(false)
            let task = Task.detached(priority: pace == .watched ? .utility : .background) {
                var folders: [Int] = []
                var ready: [Report] = []
                for (index, path) in paths.enumerated() {
                    let info = CleanupFS.info(path)
                    if let info, (info.st_mode & S_IFMT) == S_IFDIR {
                        folders.append(index)
                    } else {
                        ready.append(Report(index: index, bytes: info.map { Int64($0.st_blocks) * 512 }, parts: [], finished: true))
                    }
                }
                if !ready.isEmpty { continuation.yield(ready) }
                guard !folders.isEmpty, !stopped.value else { return continuation.finish() }
                let order = folders
                let walk = TreeWalk(roots: order.map { paths[$0] }, detailed: parts, stop: { stopped.value }, done: { _, _ in })
                @Sendable func flush() {
                    let batch = walk.changes().map { Report(index: order[$0.root], bytes: $0.bytes, parts: $0.parts, finished: $0.finished) }
                    if !batch.isEmpty { continuation.yield(batch) }
                }
                let ticker = Task.detached(priority: .utility) {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: every)
                        if !Task.isCancelled { flush() }
                    }
                }
                await run(walk, threads: pace.threads, qos: pace.qos)
                ticker.cancel()
                await ticker.value
                if !stopped.value { flush() }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                stopped.value = true
                task.cancel()
            }
        }
    }

    /// One path's size; `nil` when it can't be read or the walk ran past
    /// `timeout` (or the task was cancelled). Folders use a few threads:
    /// callers usually measure several paths at once.
    public static func measure(_ path: String, timeout: Duration = .seconds(120)) async -> Int64? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        if (info.st_mode & S_IFMT) != S_IFDIR { return Int64(info.st_blocks) * 512 }
        let deadline = ContinuousClock.now + timeout
        let result = CleanupLock<Int64?>(nil)
        let cancelled = CleanupLock(false)
        await withTaskCancellationHandler {
            await measureEach([path], threads: 4, stop: {
                cancelled.value || ContinuousClock.now > deadline
            }, done: { _, bytes in result.value = bytes })
        } onCancel: {
            cancelled.value = true
        }
        return result.value
    }

    /// Several paths, in input order; `nil` for one that can't be read.
    public static func measure(_ paths: [String], pace: Pace = .watched) async -> [Int64?] {
        var sizes = [Int64?](repeating: nil, count: paths.count)
        for await batch in stream(paths, pace: pace) {
            for report in batch where report.finished { sizes[report.index] = report.bytes }
        }
        return sizes
    }

    /// Several paths, each reported as `onEach(index, bytes)` when it's done.
    public static func measureAll(_ paths: [String], width: Int = 6, onEach: @escaping @Sendable (Int, Int64?) -> Void) async {
        for await batch in stream(paths) {
            for report in batch where report.finished { onEach(report.index, report.bytes) }
        }
    }

    /// Free and total bytes of the volume holding `path`, as Finder counts
    /// them: free "for important usage" includes what macOS purges on demand
    /// (caches, local snapshots), which `df` reports as used.
    public static func volume(at path: String) -> (available: Int64, total: Int64)? {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        let values = try? url.resourceValues(forKeys: keys)
        var fs = statfs()
        let fallback: (Int64, Int64)? = statfs(path, &fs) == 0
            ? (Int64(fs.f_bavail) * Int64(fs.f_bsize), Int64(fs.f_blocks) * Int64(fs.f_bsize)) : nil
        guard let available = values?.volumeAvailableCapacityForImportantUsage ?? fallback?.0,
              let total = (values?.volumeTotalCapacity).map(Int64.init) ?? fallback?.1 else { return nil }
        return (available, total)
    }
}

/// A value shared between threads, behind a lock.
final class CleanupLock<Value>: @unchecked Sendable {
    // Every access goes through `lock`.
    private var _value: Value
    private let lock = NSLock()
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
    func update<T>(_ change: (inout Value) -> T) -> T { lock.withLock { change(&_value) } }
}

/// Something directly inside a measured folder.
public struct FolderPart: Codable, Sendable, Hashable {
    public let name: String
    public let bytes: Int64
    public let isDir: Bool

    public init(name: String, bytes: Int64, isDir: Bool) {
        self.name = name
        self.bytes = bytes
        self.isDir = isDir
    }
}

/// The shared state of one walk: per root, a stack of folders still to read,
/// its bytes so far and how many of its folders are waiting or being read
/// (the root is measured when that reaches zero). Workers take the roots in
/// turn, so all of them grow together and a small one is done early.
private final class TreeWalk: @unchecked Sendable {
    // Every mutable field is guarded by `condition`.
    private struct Job {
        let root: Int
        let path: String
        let device: dev_t
        /// The root itself.
        var top = false
        /// Which thing directly inside the root this belongs to.
        var part = 0
    }
    struct Change { let root: Int; let bytes: Int64?; let parts: [FolderPart]; let finished: Bool }

    private let condition = NSCondition()
    private var stacks: [[Job]]
    private var waiting: Int
    private var turn = 0
    private var bytes: [Int64]
    private var pending: [Int]
    private var busy = 0
    /// Roots that couldn't be opened at all: no size, not zero.
    private var unreadable: Set<Int> = []
    /// Per root, the inodes of hard-linked files already counted. Only files
    /// with more than one link are remembered (pnpm's node_modules: all).
    private var linked: [Set<UInt64>]
    /// With `detailed`: per root, what's directly inside and its bytes.
    private let detailed: Bool
    private var parts: [[(name: String, bytes: Int64, isDir: Bool)]]
    private var changed: Set<Int> = []
    private let stop: @Sendable () -> Bool
    private let done: @Sendable (Int, Int64) -> Void

    /// Files at the top of a root smaller than this don't get a part.
    private static let notable: Int64 = 1_000_000

    init(roots: [String], detailed: Bool, stop: @escaping @Sendable () -> Bool, done: @escaping @Sendable (Int, Int64) -> Void) {
        self.stop = stop
        self.done = done
        self.detailed = detailed
        bytes = Array(repeating: 0, count: roots.count)
        pending = Array(repeating: 1, count: roots.count)
        linked = Array(repeating: [], count: roots.count)
        parts = Array(repeating: [], count: roots.count)
        waiting = roots.count
        stacks = roots.enumerated().map { index, root in
            var info = stat()
            let device = stat(root, &info) == 0 ? info.st_dev : 0
            return [Job(root: index, path: root, device: device, top: true)]
        }
    }

    /// Roots whose numbers moved since the last call.
    func changes() -> [Change] {
        condition.lock()
        defer { condition.unlock() }
        let out = changed.sorted().map { root in
            Change(root: root, bytes: unreadable.contains(root) ? nil : bytes[root],
                   parts: detailed ? parts[root].filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }.prefix(16)
                       .map { FolderPart(name: $0.name, bytes: $0.bytes, isDir: $0.isDir) } : [],
                   finished: pending[root] == 0)
        }
        changed = []
        return out
    }

    func work() {
        while let job = next() {
            var read = Reading()
            self.read(job, into: &read)
            var finished: (Int, Int64)?
            condition.lock()
            for (inode, blocks) in read.links where linked[job.root].insert(inode).inserted { read.total += blocks }
            if detailed {
                if !job.top {
                    parts[job.root][job.part].bytes += read.total
                } else {
                    let base = parts[job.root].count
                    parts[job.root] += read.folders.map { ($0.name, 0, true) }
                    for index in read.folders.indices { read.folders[index].job.part = base + index }
                    parts[job.root] += read.files.map { ($0.0, $0.1, false) }
                }
            }
            if !read.opened, job.top { unreadable.insert(job.root) }
            bytes[job.root] += read.total
            pending[job.root] += read.folders.count
            if !read.folders.isEmpty {
                stacks[job.root].append(contentsOf: read.folders.map(\.job))
                waiting += read.folders.count
                condition.broadcast()
            }
            pending[job.root] -= 1
            if read.total > 0 || pending[job.root] == 0 { changed.insert(job.root) }
            if pending[job.root] == 0, !unreadable.contains(job.root) { finished = (job.root, bytes[job.root]) }
            busy -= 1
            if busy == 0, waiting == 0 { condition.broadcast() }
            condition.unlock()
            if let finished { done(finished.0, finished.1) }
        }
    }

    private func next() -> Job? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if stop() {
                condition.broadcast()
                return nil
            }
            if waiting > 0 {
                for _ in stacks.indices {
                    turn = (turn + 1) % stacks.count
                    if let job = stacks[turn].popLast() {
                        waiting -= 1
                        busy += 1
                        return job
                    }
                }
            }
            if busy == 0 {
                condition.broadcast()
                return nil
            }
            _ = condition.wait(until: Date().addingTimeInterval(0.1))
        }
    }

    /// What one folder held.
    private struct Reading {
        var opened = false
        var total: Int64 = 0
        var folders: [(name: String, job: Job)] = []
        var files: [(String, Int64)] = []
        var links: [(UInt64, Int64)] = []
    }

    private func read(_ job: Job, into out: inout Reading) {
        guard let dir = opendir(job.path) else { return }
        defer { closedir(dir) }
        out.opened = true
        let fd = dirfd(dir)
        let prefix = job.path.hasSuffix("/") ? job.path : job.path + "/"
        let top = detailed && job.top
        var info = stat()
        func name(_ entry: UnsafeMutablePointer<dirent>) -> String {
            withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
        }
        while let entry = readdir(dir) {
            let skip = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: 3) { name in
                    name[0] == 0x2E && (name[1] == 0 || (name[1] == 0x2E && name[2] == 0))
                }
            }
            if skip { continue }
            let ok = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { name in
                    fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0
                }
            }
            guard ok else { continue }
            let blocks = Int64(info.st_blocks) * 512
            if (info.st_mode & S_IFMT) == S_IFDIR {
                guard info.st_dev == job.device else { continue }
                let name = name(entry)
                out.folders.append((name, Job(root: job.root, path: prefix + name, device: job.device, part: job.part)))
            } else if info.st_nlink > 1 {
                out.links.append((info.st_ino, blocks))
            } else {
                out.total += blocks
                if top, blocks >= Self.notable { out.files.append((name(entry), blocks)) }
            }
        }
    }
}
