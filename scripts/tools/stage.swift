// Talks to a running test copy (App/Stage.swift) and finds its window.
//   stage <pid> window            prints the main window's id
//   stage <pid> send page home    sends one message
import AppKit

let args = CommandLine.arguments
guard args.count >= 3, let pid = Int(args[1]) else { exit(2) }
if args[2] == "window" {
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    let mine = list.filter { $0["kCGWindowOwnerPID"] as? Int == pid && $0["kCGWindowLayer"] as? Int == 0 }
    func area(_ w: [String: Any]) -> Double {
        let b = w["kCGWindowBounds"] as? [String: Double] ?? [:]
        return (b["Width"] ?? 0) * (b["Height"] ?? 0)
    }
    guard let best = mine.max(by: { area($0) < area($1) }), area(best) > 100_000, let id = best["kCGWindowNumber"] as? Int else { exit(1) }
    print(id)
} else {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("dev.lowtide.stage.\(pid)"), object: args.dropFirst(3).joined(separator: " "),
        userInfo: nil, deliverImmediately: true)
}
