import LowtideKit
import SwiftUI

/// One thing about this Mac: a count, what it means, where to act.
struct HomeCheck: Identifiable, Equatable {
    let id: String
    /// Something to act on (amber), or just worth knowing (quiet).
    var attention: Bool
    /// The number the row leads with, large: "17", "55 GB".
    var figure: String
    /// What the figure counts, read after it: "apps left things behind".
    var label: String
    var detail: String
    /// The check as a phrase inside the hero's sentence.
    var phrase: String
    var title: String
    var page: Page
}

/// How busy this Mac is, as Home's water shows it.
struct Tide: Equatable {
    var cpu: Double
    var memory: Double
    var battery: Double?

    /// 0 (still) to 1: mostly the processors, with a little of the memory in
    /// use past the half everyone uses.
    var level: Double { min(1, max(0, cpu * 0.85 + max(0, memory - 0.5) * 0.3)) }
    var title: String { level < 0.25 ? "Low tide" : level < 0.55 ? "Tide's coming in" : "High tide" }
}

/// Reads every space's state into Home's checks. Only what the person
/// switched on speaks up here.
@Observable
final class HomeModel {
    static let shared = HomeModel()

    private(set) var disk: (free: Int64, total: Int64) = (0, 0)
    private(set) var tide: Tide?
    /// The last few minutes of processor load, for its line.
    private(set) var cpu: [Double] = []
    private var started = false
    private let launched = Date()

    /// The list appears once, whole, instead of row by row as each source
    /// answers and pushes the rest down.
    var ready: Bool {
        let network = !SpaceState.isOn(.network) || !NetworkModel.shared.series.isEmpty
        let protection = !SpaceState.isOn(.protection) || ProtectionModel.shared.permissions != nil
        return (network && protection) || Date().timeIntervalSince(launched) > 8
    }

    func start() async {
        refreshDisk()
        guard !started else { return }
        started = true
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            refreshDisk()
        }
    }

    /// Reads the load every two seconds while Home is on screen.
    func watchTide() async {
        var sampler = IslandSampler()
        _ = sampler.sample()
        try? await Task.sleep(for: .milliseconds(400))
        while !Task.isCancelled {
            if WindowVisibility.shared.mainVisible {
                let now = sampler.sample()
                if let load = now.cpu {
                    // Smoothed: a tide, not a splash.
                    let before = tide?.cpu ?? load
                    tide = Tide(cpu: before * 0.6 + load * 0.4, memory: now.memory ?? 0, battery: now.battery)
                    cpu = Array((cpu + [load]).suffix(60))
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func refreshDisk() {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        disk = (values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeTotalCapacity ?? 0))
    }

    var diskLow: Bool { disk.total > 0 && Double(disk.free) / Double(disk.total) < 0.1 }

    var checks: [HomeCheck] {
        var checks: [HomeCheck] = []
        let on = SpaceState.isOn
        if on(.cleanup), diskLow {
            checks.append(HomeCheck(id: "disk", attention: true, figure: LowtideFormat.bytes(disk.free), label: "free on your disk",
                                    detail: "Almost full · \(LowtideFormat.bytes(disk.total)) in all", phrase: "a nearly full disk",
                                    title: "Your disk is almost full", page: .cleanup))
        }
        if on(.network), !NetworkModel.shared.series.isEmpty {
            let flagged = NetworkModel.shared.flaggedApps.count
            if flagged > 0 {
                checks.append(HomeCheck(
                    id: "threats", attention: true, figure: "\(flagged)", label: "\(flagged == 1 ? "app" : "apps") flagged on the network",
                    detail: "Talking to servers on blocklists or behaving unusually",
                    phrase: "\(Self.some(flagged, "app")) flagged on the network",
                    title: "\(LowtideFormat.count(flagged, "app")) flagged on the network", page: .threats))
            }
        }
        if on(.protection) {
            let protection = ProtectionModel.shared
            let critical = protection.criticalSecrets
            if critical > 0 {
                checks.append(HomeCheck(id: "secrets", attention: true, figure: "\(critical)",
                                        label: critical == 1 ? "secret exposed" : "secrets exposed",
                                        detail: "Live keys in files that sync, git or other users can read",
                                        phrase: Self.some(critical, "exposed secret"),
                                        title: "\(LowtideFormat.count(critical, "secret")) exposed", page: .secrets))
            }
            let reads = protection.decoyReads
            if reads > 0 {
                checks.append(HomeCheck(id: "decoys", attention: true, figure: "\(reads)",
                                        label: reads == 1 ? "decoy key read" : "decoy keys read",
                                        detail: "Something read a decoy key in the last day",
                                        phrase: Self.some(reads, "decoy key read"),
                                        title: "\(LowtideFormat.count(reads, "decoy key")) read", page: .secrets))
            }
            let installs = protection.installAlerts
            if installs > 0 {
                checks.append(HomeCheck(id: "installs", attention: true, figure: "\(installs)",
                                        label: installs == 1 ? "install did something unusual" : "installs did something unusual",
                                        detail: "Follow what each one touched in Install watch",
                                        phrase: Self.some(installs, "unusual install"),
                                        title: "\(LowtideFormat.count(installs, "install")) need a look", page: .installWatch))
            }
        }
        let pending = on(.apps) && AppUpdatesModel.shared.scan != nil ? AppUpdatesModel.shared.pending : []
        if !pending.isEmpty {
            let n = pending.count
            checks.append(HomeCheck(
                id: "updates", attention: true, figure: "\(n)", label: n == 1 ? "app update" : "app updates",
                detail: pending.prefix(3).map(\.name).joined(separator: ", ") + (n > 3 ? " and \(n - 3) more" : ""),
                phrase: Self.some(n, "app update"), title: "\(LowtideFormat.count(n, "app")) can be updated", page: .appsUpdates))
        }
        if on(.cleanup), let leftovers = SidebarBadges.shared.counts[.leftovers], leftovers > 0 {
            checks.append(HomeCheck(
                id: "leftovers", attention: SidebarBadges.shared.warning.contains(.leftovers), figure: "\(leftovers)",
                label: "\(leftovers == 1 ? "app" : "apps") left things behind",
                detail: "Files, permissions and start-up items",
                phrase: "leftovers from \(LowtideFormat.count(leftovers, "app"))",
                title: "\(LowtideFormat.count(leftovers, "app")) left things behind", page: .leftovers))
        }
        if on(.protection), let map = ProtectionModel.shared.permissions {
            if map.broken > 0 {
                checks.append(HomeCheck(id: "broken", attention: true, figure: "\(map.broken)",
                                        label: map.broken == 1 ? "broken start-up item" : "broken start-up items",
                                        detail: "Launch items whose program is gone",
                                        phrase: Self.some(map.broken, "broken start-up item"),
                                        title: "\(LowtideFormat.count(map.broken, "start-up item")) broken", page: .permissions))
            }
            let login = map.startAtLogin
            if login > 0 {
                checks.append(HomeCheck(id: "login", attention: false, figure: "\(login)", label: "open at login",
                                        detail: "", phrase: LowtideFormat.count(login, "login item"),
                                        title: "\(LowtideFormat.count(login, "app")) open when you log in", page: .permissions))
            }
        }
        if on(.developer) {
            let tools = ToolchainModel.shared.toolUpdateCount
            if tools > 0 {
                checks.append(HomeCheck(id: "tools", attention: false, figure: "\(tools)",
                                        label: tools == 1 ? "tool update" : "tool updates",
                                        detail: "Homebrew, npm and other tools",
                                        phrase: Self.some(tools, "tool update"),
                                        title: "\(LowtideFormat.count(tools, "command-line tool")) can be updated", page: .appsUpdates))
            }
        }
        return checks
    }

    /// "an app" for one, "3 apps" for more.
    static func some(_ n: Int, _ one: String) -> String {
        n == 1 ? "\(one.first.map { "aeiou".contains($0.lowercased()) } == true ? "an" : "a") \(one)" : "\(n) \(one)s"
    }

    /// The answer to "is anything wrong?", in one sentence and one detail line.
    static func answer(ready: Bool, attention: [HomeCheck], fine: [HomeCheck]) -> (title: String, detail: String) {
        guard ready else { return ("Looking over this Mac…", " ") }
        if attention.isEmpty {
            return ("Your Mac looks good", "Nothing needs you right now.")
        }
        let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven"]
        let n = attention.count
        let detail = ListFormatter.localizedString(byJoining: attention.map(\.phrase)) + "."
        return ("\(n < words.count ? words[n] : "\(n)") \(n == 1 ? "thing needs" : "things need") a look",
                detail.prefix(1).uppercased() + detail.dropFirst())
    }
}
