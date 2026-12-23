import AppKit
import LowtideKit
import SwiftUI

/// The live machine for every space: the latest sample, ten minutes of
/// history for charts and sparklines, the slow detail (sensors, fans,
/// battery) and, when asked, the process list.
///
/// It samples only while something needs it, and reads only what that
/// needs. A consumer says so with `retain("home")` and stops with
/// `release("home")`; pages use `.systemFeed(...)`, which also pauses while
/// their window is hidden.
@Observable
final class SystemModel {
    static let shared = SystemModel()

    /// What a consumer needs. CPU, memory, network and disk come with any.
    struct Feeds: OptionSet, Hashable {
        let rawValue: Int
        /// Clocks, the GPU and memory bandwidth.
        static let chip = Feeds(rawValue: 1)
        /// CPU and GPU temperatures and the fans.
        static let heat = Feeds(rawValue: 2)
        static let power = Feeds(rawValue: 4)
        /// Every temperature sensor.
        static let sensors = Feeds(rawValue: 8)
        /// The process table (a heavier read, every 2 s).
        static let processes = Feeds(rawValue: 16)
        static let base = Feeds([])
        static let metrics: Feeds = [.chip, .heat, .power]

        var parts: SystemMonitor.Parts {
            SystemMonitor.Parts(rawValue: rawValue & SystemMonitor.Parts.all.rawValue)
        }
    }

    /// Ten minutes at one sample a second.
    static let historyLength = 600
    /// Two minutes of each process's CPU while watching.
    static let processHistoryLength = 60

    private(set) var chip: ChipInfo?
    private(set) var latest: SystemSample?
    private(set) var samples: [SystemSample] = []
    private(set) var detail: SystemDetail?
    /// nil until the first list arrives.
    private(set) var processes: [ProcessRow]?
    private(set) var processHistory: [Int32: [Double]] = [:]

    private var reasons: [String: Feeds] = [:]
    @ObservationIgnored private var parts: SystemMonitor.Parts = []
    private var metricsTask: Task<Void, Never>?
    private var processTask: Task<Void, Never>?
    private let monitor = SystemMonitor.shared

    /// Called with each reading, for what isn't a view (the menu bar strip).
    @ObservationIgnored var listeners: [String: () -> Void] = [:]

    var isSampling: Bool { metricsTask != nil }

    /// One measure over time, as (seconds ago, value), oldest first. Only
    /// samples that read it: the time before a page opened is a gap, not
    /// a zero.
    func series(_ needs: SystemMonitor.Parts = [], last seconds: Double = 600, _ value: (SystemSample) -> Double) -> [ChartPoint] {
        guard let now = samples.last?.time else { return [] }
        return samples.compactMap { sample in
            let age = now.timeIntervalSince(sample.time)
            return age <= seconds && sample.parts.isSuperset(of: needs) ? ChartPoint(age: age, value: value(sample)) : nil
        }
    }

    // MARK: Demand

    /// Starts sampling for `reason` (idempotent per reason).
    func retain(_ reason: String, _ feeds: Feeds = .metrics) {
        guard reasons[reason] != feeds else { return }
        reasons[reason] = feeds
        update()
    }

    func release(_ reason: String) {
        guard reasons.removeValue(forKey: reason) != nil else { return }
        update()
    }

    private var wanted: Feeds { reasons.values.reduce(into: Feeds()) { $0.formUnion($1) } }

    private func update() {
        let wanted = wanted
        parts = wanted.parts
        if !reasons.isEmpty, metricsTask == nil {
            metricsTask = Task { [weak self] in await self?.runMetrics() }
        } else if reasons.isEmpty, let task = metricsTask {
            task.cancel()
            metricsTask = nil
        }
        if wanted.contains(.processes), processTask == nil {
            processTask = Task { [weak self] in await self?.runProcesses() }
        } else if !wanted.contains(.processes), let task = processTask {
            task.cancel()
            processTask = nil
        }
    }

    // MARK: Loops

    private func runMetrics() async {
        if chip == nil { chip = await monitor.chip() }
        await monitor.prime(parts)
        // A short first interval, so a page has numbers almost at once.
        try? await Task.sleep(for: .milliseconds(300))
        let clock = ContinuousClock()
        var next = clock.now
        while !Task.isCancelled {
            let update = await monitor.step(parts)
            guard !Task.isCancelled else { break }
            apply(update)
            next = max(next.advanced(by: .seconds(1)), clock.now.advanced(by: .milliseconds(200)))
            try? await Task.sleep(until: next, clock: clock)
        }
    }

    private func apply(_ update: SystemUpdate) {
        latest = update.sample
        // One array assignment, so a chart redraws once per second, not twice.
        var samples = samples
        samples.append(update.sample)
        if samples.count > Self.historyLength { samples.removeFirst(samples.count - Self.historyLength) }
        self.samples = samples
        if var detail = update.detail {
            // Keep the last full set while only the chip's are being read.
            if detail.sensors.isEmpty, let known = self.detail { detail.sensors = known.sensors }
            if detail != self.detail { self.detail = detail }
        }
        for listener in listeners.values { listener() }
    }

    private func runProcesses() async {
        await monitor.resetProcesses()
        _ = await monitor.processList()
        try? await Task.sleep(for: .milliseconds(700))
        while !Task.isCancelled {
            let list = await monitor.processList()
            guard !Task.isCancelled else { break }
            apply(list)
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func apply(_ list: [ProcessRow]) {
        // In place: a thousand small arrays, each kept.
        var history = processHistory
        let live = Set(list.map(\.pid))
        for pid in history.keys where !live.contains(pid) { history[pid] = nil }
        for row in list {
            history[row.pid, default: []].append(row.cpu)
            if history[row.pid]!.count > Self.processHistoryLength { history[row.pid]!.removeFirst() }
        }
        processHistory = history
        processes = list
    }

    /// Re-reads the process table now (after ending one).
    func refreshProcesses() {
        guard processTask != nil else { return }
        Task {
            // Long enough for what was just asked to quit to be gone.
            try? await Task.sleep(for: .milliseconds(350))
            apply(await monitor.processList())
        }
    }
}

extension View {
    /// Keeps the system model sampling while this view is on screen and its
    /// window is visible (not minimised, hidden or covered).
    func systemFeed(_ reason: String, _ feeds: SystemModel.Feeds = .metrics) -> some View {
        background(SystemFeedAnchor(reason: reason, feeds: feeds).frame(width: 0, height: 0))
    }
}

/// Watches its window's occlusion and holds the feed while it's visible.
private struct SystemFeedAnchor: NSViewRepresentable {
    let reason: String
    let feeds: SystemModel.Feeds

    func makeNSView(context: Context) -> FeedView { FeedView(reason: reason, feeds: feeds) }
    func updateNSView(_ view: FeedView, context: Context) {}
    static func dismantleNSView(_ view: FeedView, coordinator: ()) { view.stop() }

    final class FeedView: NSView {
        let reason: String
        let feeds: SystemModel.Feeds
        private var observer: NSObjectProtocol?
        private var holding = false

        init(reason: String, feeds: SystemModel.Feeds) {
            self.reason = reason
            self.feeds = feeds
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return stop() }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
            sync()
        }

        private func sync() {
            let visible = window?.occlusionState.contains(.visible) ?? false
            guard visible != holding else { return }
            holding = visible
            visible ? SystemModel.shared.retain(reason, feeds) : SystemModel.shared.release(reason)
        }

        func stop() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if holding { SystemModel.shared.release(reason) }
            holding = false
        }
    }
}
