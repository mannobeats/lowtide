import LowtideKit
import SwiftUI

/// Every package install on the Mac, followed from start to finish: what it
/// reached, spawned, changed and left behind.
struct InstallWatchPage: View {
    @Environment(\.palette) private var palette
    private var store = RunsStore.shared

    var body: some View {
        let list = store.installs
        let following = store.following.filter { $0.ecosystem != nil }
        let needs = list.filter(store.needsLook)
        VStack(spacing: 0) {
            PageHeader("Install watch", description: description(list, needs.count, following.count)) {
                EmptyView()
            } action: {
                if !list.isEmpty { InstallStrip(runs: list, days: 14, height: 34).frame(minWidth: 90, maxWidth: 200) }
                if needs.count > 1 {
                    Button("Mark All Reviewed") { store.review(needs.map(\.id)) }
                        .buttonStyle(.lowtide(.secondary, size: .small)).fixedSize().padding(.leading, Space.md)
                }
            }
            RunsBrowser(runs: list, active: following, installsOnly: true, emptyTitle: "Watching for installs",
                        emptyMessage: "npm, pip, Homebrew, Cargo and more, from any terminal.") {
                EmptyView()
            }
        }
    }

    private func description(_ list: [Run], _ needs: Int, _ following: Int) -> String? {
        guard store.loaded else { return "Reading…" }
        return [
            needs > 0 ? "\(needs) to review" : nil,
            list.isEmpty ? nil : "\(LowtideFormat.count(list.count, "install")) followed",
            following == 0 ? nil : "\(following) running now",
        ].compactMap { $0 }.joined(separator: " · ")
    }
}
