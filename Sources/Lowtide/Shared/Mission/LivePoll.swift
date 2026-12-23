import Observation
import SwiftUI

/// Re-reads something live while the window can be seen, and nothing at all
/// while it can't: covered, minimized or on another Space, the loop sleeps
/// until the window is back and then reads at once.
enum LivePoll {
    static func run(every interval: Duration, _ work: () async -> Void) async {
        while !Task.isCancelled {
            await visible()
            guard !Task.isCancelled else { return }
            await work()
            try? await Task.sleep(for: interval)
        }
    }

    /// Returns once the main window can be seen (or the task is cancelled).
    static func visible() async {
        while !WindowVisibility.shared.mainVisible, !Task.isCancelled {
            let (changes, change) = AsyncStream.makeStream(of: Void.self)
            withObservationTracking { _ = WindowVisibility.shared.mainVisible } onChange: { change.finish() }
            guard !WindowVisibility.shared.mainVisible else { return }
            // Ends on the change or when the page goes away.
            for await _ in changes {}
            // onChange fires before the new value is set.
            await Task.yield()
        }
    }
}
