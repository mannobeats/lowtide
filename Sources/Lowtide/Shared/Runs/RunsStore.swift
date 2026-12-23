import LowtideKit
import SwiftUI

/// The receipts every runs view shows (Install watch, Developer › History):
/// finished runs from the engine, and what it follows right now, polled
/// once a second only while a runs view is on screen.
@Observable
final class RunsStore {
    static let shared = RunsStore()

    private(set) var runs: [Run] = []
    private(set) var following: [ActiveRun] = []
    private(set) var loaded = false
    /// A run to show when a runs view next appears (a terminal's receipt,
    /// the overnight report, a threat).
    var focus: UInt64?
    private var watchers = 0
    private var poll: Task<Void, Never>?

    var installs: [Run] { runs.filter { $0.ecosystem != nil } }

    // MARK: Reviewed

    private static let reviewedKey = "runs.reviewed"
    /// Alerts the person has looked at and is fine with.
    private(set) var reviewed = Set((UserDefaults.standard.array(forKey: reviewedKey) as? [NSNumber] ?? []).map(\.uint64Value))

    static let week: TimeInterval = 7 * 86_400

    /// Whether a run is one of the installs that need the person: flagged,
    /// from the last week, not reviewed.
    func needsLook(_ run: Run) -> Bool {
        run.ecosystem != nil && run.verdict == .alert && !reviewed.contains(run.id)
            && run.startedAt.timeIntervalSinceNow > -Self.week
    }

    func review(_ ids: [UInt64], _ on: Bool = true) {
        if on { reviewed.formUnion(ids) } else { reviewed.subtract(ids) }
        // Only what is still in the list needs remembering.
        let known = Set(runs.map(\.id))
        if loaded { reviewed.formIntersection(known) }
        UserDefaults.standard.set(reviewed.map { NSNumber(value: $0) }, forKey: Self.reviewedKey)
        ProtectionModel.shared.updateBadges()
    }

    // MARK: Receipts

    func reload() async {
        runs = await RunEngine.shared.list()
        following = await RunEngine.shared.following()
        loaded = true
    }

    /// A finished run arrived.
    func add(_ run: Run) {
        runs.removeAll { $0.id == run.id }
        runs.insert(run, at: 0)
        following.removeAll { $0.id == run.id }
    }

    /// A runs view appeared: keep "Following now" live while it shows.
    func watch() {
        watchers += 1
        guard poll == nil else { return }
        poll = Task {
            await LivePoll.run(every: .seconds(1)) {
                let now = await RunEngine.shared.following()
                if now != self.following { self.following = now }
            }
        }
    }

    func unwatch() {
        watchers = max(watchers - 1, 0)
        if watchers == 0 {
            poll?.cancel()
            poll = nil
        }
    }

    func clear() async {
        await RunEngine.shared.clear()
        runs = []
    }

    /// Stops a process a run left behind.
    func stop(_ child: RunChild) async {
        do {
            try await RunEngine.shared.stopLeftBehind(pid: child.pid, force: false)
            Toasts.shared.show("Stopped \(child.name)")
        } catch {
            Toasts.shared.failure("Couldn't stop \(child.name)", error)
        }
    }
}
