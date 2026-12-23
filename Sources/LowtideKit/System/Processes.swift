import AppKit
import Darwin
import Foundation
import IOKit
import Security

/// One process this second.
public struct ProcessRow: Sendable, Identifiable, Equatable {
    public var pid: Int32
    public var ppid: Int32
    public var name: String
    public var path: String?
    /// The app bundle it belongs to (the outermost `.app`), for its icon.
    public var app: String?
    /// Percent of one core (100 = one core fully busy).
    public var cpu: Double
    /// Real memory (the footprint Activity Monitor shows).
    public var memory: UInt64
    /// What it draws: its own energy counter, plus its share of the GPU's.
    public var watts: Double
    /// Bytes per second read and written.
    public var diskRate: Double
    /// Share of the GPU's time, 0–100.
    public var gpu: Double
    public var userOwned: Bool
    /// Start time, milliseconds since the epoch: with the pid, which
    /// process this is even after the pid is used again.
    public var started: UInt64

    public var id: Int32 { pid }

    public init(pid: Int32, ppid: Int32, name: String, path: String?, app: String?, cpu: Double, memory: UInt64,
                watts: Double, diskRate: Double, gpu: Double, userOwned: Bool, started: UInt64 = 0) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.path = path
        self.app = app
        self.cpu = cpu
        self.memory = memory
        self.watts = watts
        self.diskRate = diskRate
        self.gpu = gpu
        self.userOwned = userOwned
        self.started = started
    }

    /// What kind of process, from where it lives.
    public var kind: String { ProcessKind.of(app: app, path: path) }
}

public enum ProcessKind {
    public static func of(app: String?, path: String?) -> String {
        if app != nil {
            return (path?.contains(".app/Contents/MacOS/") ?? false) && !(path?.contains("Helper") ?? false)
                ? "App" : "Part of an app"
        }
        if let path, path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec") { return "macOS service" }
        return "Command-line tool"
    }

    /// A readable name: a versioned install (`~/.local/share/claude/versions/2.1.325`)
    /// is named after the folder it belongs to, not its version.
    public static func displayName(_ name: String, path: String?) -> String {
        guard name.first?.isNumber == true, let path else { return name }
        let skip: Set<String> = ["versions", "bin", "libexec", "current"]
        let parts = path.split(separator: "/").dropLast().reversed()
        return parts.first { part in !skip.contains(String(part)) && part.first?.isNumber == false }.map(String.init) ?? name
    }

    /// `/Applications/Claude.app/Contents/Frameworks/…/Helper` → the Claude app.
    public static func appBundle(_ path: String) -> String? {
        if let range = path.range(of: ".app/") { return String(path[..<range.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }
}

/// A connected internet socket's far end.
public struct ProcessPeer: Sendable, Hashable {
    public var ip: String
    public var port: UInt16
}

/// Everything worth knowing about one process.
public struct ProcessDetail: Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public var path: String?
    public var app: String?
    public var command: String?
    public var cwd: String?
    public var user: String
    public var started: Date
    public var parent: (pid: Int32, name: String)?
    public var children: [(pid: Int32, name: String)]
    public var threads: Int?
    /// Total CPU time since it started, seconds.
    public var cpuSeconds: Double
    public var memory: UInt64
    public var peakMemory: UInt64
    public var diskRead: UInt64
    public var diskWritten: UInt64
    /// Instructions per cycle over its life: how efficiently it runs.
    public var ipc: Double?
    public var gpuSeconds: Double
    public var connections: [ProcessPeer]
    /// The developer team that signed it, when readable.
    public var team: String?
    public var apple: Bool

    public static func == (a: ProcessDetail, b: ProcessDetail) -> Bool {
        a.pid == b.pid && a.started == b.started && a.cpuSeconds == b.cpuSeconds && a.gpuSeconds == b.gpuSeconds
            && a.memory == b.memory && a.diskRead == b.diskRead && a.diskWritten == b.diskWritten
            && a.parent?.pid == b.parent?.pid && a.children.map(\.pid) == b.children.map(\.pid)
            && a.connections == b.connections && a.threads == b.threads && a.team == b.team
    }
}

/// The process table, straight from the kernel (`libproc`, no child processes).
public enum ProcessTable {
    struct Info {
        var pid: Int32
        var ppid: Int32
        var uid: uid_t
        var name: String
        var started: Date
    }

    static func info(_ pid: Int32) -> Info? {
        ProcTable.entry(pid).map {
            Info(pid: $0.pid, ppid: $0.ppid, uid: $0.uid, name: $0.name, started: Date(timeIntervalSince1970: Double($0.started) / 1000))
        }
    }

    /// The far ends of a process's connected internet sockets (only this
    /// user's processes).
    static func peers(_ pid: Int32) -> [ProcessPeer] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let count = Int(bytes) / MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let written = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, bytes)
        guard written > 0 else { return [] }
        var seen = Set<ProcessPeer>()
        var out: [ProcessPeer] = []
        for fd in fds.prefix(Int(written) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  let peer = peer(info), seen.insert(peer).inserted else { continue }
            out.append(peer)
        }
        return out
    }

    static func peer(_ info: socket_fdinfo) -> ProcessPeer? {
        let kind = info.psi.soi_kind
        guard kind == SOCKINFO_IN || kind == SOCKINFO_TCP else { return nil }
        let sock = info.psi.soi_proto.pri_in
        let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: sock.insi_fport))
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        var address = sock.insi_faddr
        switch Int32(sock.insi_vflag) {
        case INI_IPV4:
            var v4 = address.ina_46.i46a_addr4
            guard v4.s_addr != 0 else { return nil }
            inet_ntop(AF_INET, &v4, &text, socklen_t(text.count))
        case INI_IPV6:
            guard withUnsafeBytes(of: &address.ina_6, { $0.contains { $0 != 0 } }) else { return nil }
            inet_ntop(AF_INET6, &address.ina_6, &text, socklen_t(text.count))
        default:
            return nil
        }
        guard port != 0 else { return nil }
        return ProcessPeer(ip: String(cBuffer: text), port: port)
    }

    static func userName(_ uid: uid_t) -> String {
        guard let record = getpwuid(uid), let name = record.pointee.pw_name else { return String(uid) }
        return String(cString: name)
    }

    /// The developer team that signed a file or bundle, read from its
    /// signature without running `codesign`.
    static func team(_ path: String) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code
        else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// GPU time per pid (nanoseconds), summed over the pid's GPU clients.
    static func gpuTime() -> [Int32: UInt64] {
        var out: [Int32: UInt64] = [:]
        IORegistry.withServices("IOAccelerator") { accelerators in
            for accelerator in accelerators {
                let children = IORegistry.children(accelerator)
                defer { IORegistry.release(children) }
                for child in children {
                    guard let creator = IORegistry.property(child, "IOUserClientCreator") as? String,
                          let pid = gpuClientPID(creator),
                          let uses = IORegistry.property(child, "AppUsage") as? [[String: Any]] else { continue }
                    let used = uses.reduce(UInt64(0)) { $0 + UInt64(max(($1["accumulatedGPUTime"] as? NSNumber)?.int64Value ?? 0, 0)) }
                    out[pid, default: 0] += used
                }
            }
        }
        return out
    }

    /// `pid 812, WindowServer` → 812.
    static func gpuClientPID(_ creator: String) -> Int32? {
        guard creator.hasPrefix("pid ") else { return nil }
        return Int32(creator.dropFirst(4).prefix { $0.isNumber })
    }

    /// Everything about one process; nil once it's gone. What can't change
    /// (its file, command and signature) comes from `known` when that is
    /// the same process: reading a signature is slow.
    @concurrent
    public static func detail(_ pid: Int32, known: ProcessDetail? = nil) async -> ProcessDetail? {
        guard let info = info(pid) else { return nil }
        let known = known.flatMap { $0.pid == pid && $0.started == info.started ? $0 : nil }
        let usage = ProcessUsage.read(pid)
        var task = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        let threads = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize ? Int(task.pti_threadnum) : nil
        let table = ProcTable.pids().compactMap(Self.info)
        let path = known?.path ?? ProcTable.path(pid)
        let app = path.flatMap(ProcessKind.appBundle)
        let parentName: String? = info.ppid > 0
            ? table.first { $0.pid == info.ppid }?.name ?? (info.ppid == 1 ? "launchd" : "pid \(info.ppid)") : nil
        let signed = app ?? path
        let team = known.map(\.team) ?? signed.flatMap(Self.team)
        let apple = team == nil && (signed.map(isSystemPath) ?? false)
        return ProcessDetail(
            pid: pid, name: ProcessKind.displayName(info.name, path: path), path: path, app: app, command: known?.command ?? ProcTable.arguments(pid)?.joined(separator: " "), cwd: ProcTable.cwd(pid),
            user: userName(info.uid), started: info.started,
            parent: parentName.map { (info.ppid, $0) },
            children: table.filter { $0.ppid == pid }.map { ($0.pid, $0.name) },
            threads: threads,
            cpuSeconds: usage.map { ProcessUsage.cpuNS($0) / 1e9 } ?? 0,
            memory: usage?.ri_phys_footprint ?? 0,
            peakMemory: usage?.ri_lifetime_max_phys_footprint ?? 0,
            diskRead: usage?.ri_diskio_bytesread ?? 0,
            diskWritten: usage?.ri_diskio_byteswritten ?? 0,
            ipc: usage.flatMap { $0.ri_cycles > 0 ? Double($0.ri_instructions) / Double($0.ri_cycles) : nil },
            gpuSeconds: Double(gpuTime()[pid] ?? 0) / 1e9,
            connections: peers(pid), team: team, apple: apple)
    }

    static func isSystemPath(_ path: String) -> Bool {
        path.hasPrefix("/System/") || (path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/"))
            || path.hasPrefix("/sbin/") || path.hasPrefix("/bin/")
    }

    /// Nanoseconds per Mach time unit (1 on Intel, 125/3 on Apple silicon).
    static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info.denom == 0 ? 1 : Double(info.numer) / Double(info.denom)
    }()
}

/// Rates per process between calls. Owned by the system monitor.
final class ProcessSampler {
    struct Counters {
        var started: UInt64
        var cpuNS: Double
        var disk: UInt64
        var gpuNS: UInt64
        var energyNJ: UInt64
    }

    private var previous: (at: ContinuousClock.Instant, counters: [Int32: Counters])?
    private let me = getuid()
    /// What never changes about a process; reading its path is the
    /// costliest call. Keyed by pid and start time, so a reused pid reads
    /// afresh.
    private struct Known {
        var started: UInt64
        var path: String?
        var app: String?
        var name: String
    }
    private var known: [Int32: Known] = [:]

    func reset() { previous = nil }

    /// Every process this user can read. Power is each process's own energy
    /// counter plus its share of `gpuWatts`; where the kernel keeps no such
    /// counter, `cpuWatts` is shared out by CPU time instead. `load` is the
    /// machine's CPU (percent of one core, summed) and GPU percent, so the
    /// shares stay true when some processes can't be read.
    func list(cpuWatts: Double, gpuWatts: Double, load: (cpu: Double, gpu: Double)) -> [ProcessRow] {
        let now = ContinuousClock.now
        let gpu = ProcessTable.gpuTime()
        let seconds = previous.map { (now - $0.at).seconds } ?? 0
        var counters: [Int32: Counters] = [:]
        var rows: [ProcessRow] = []
        var live: [Int32: Known] = [:]
        for pid in ProcTable.pids() {
            guard let usage = ProcessUsage.read(pid), let info = ProcTable.entry(pid) else { continue }
            let c = Counters(started: info.started, cpuNS: ProcessUsage.cpuNS(usage),
                             disk: usage.ri_diskio_bytesread + usage.ri_diskio_byteswritten, gpuNS: gpu[pid] ?? 0,
                             energyNJ: usage.ri_energy_nj)
            counters[pid] = c
            let rates = Self.rates(from: previous?.counters[pid], to: c, seconds: seconds)
            let this = known[pid].flatMap { $0.started == info.started ? $0 : nil } ?? {
                let path = ProcTable.path(pid)
                return Known(started: info.started, path: path, app: path.flatMap(ProcessKind.appBundle),
                             name: ProcessKind.displayName(info.name, path: path))
            }()
            live[pid] = this
            rows.append(ProcessRow(pid: pid, ppid: info.ppid, name: this.name, path: this.path, app: this.app,
                                   cpu: rates.cpu, memory: usage.ri_phys_footprint, watts: rates.watts,
                                   diskRate: rates.disk, gpu: rates.gpu, userOwned: info.uid == me, started: info.started))
        }
        known = live
        previous = (now, counters)
        Self.sharePower(&rows, cpuWatts: cpuWatts, gpuWatts: gpuWatts, load: load)
        return rows
    }

    /// What changed between two readings of one process, per second. A
    /// reused pid is a different process: nothing to compare.
    static func rates(from before: Counters?, to now: Counters, seconds: Double)
        -> (cpu: Double, gpu: Double, disk: Double, watts: Double) {
        guard seconds > 0, let before, before.started == now.started else { return (0, 0, 0, 0) }
        func grown(_ key: KeyPath<Counters, UInt64>) -> Double {
            let a = before[keyPath: key], b = now[keyPath: key]
            return b >= a ? Double(b - a) / seconds : 0
        }
        return (max(now.cpuNS - before.cpuNS, 0) / seconds / 1e7, min(grown(\.gpuNS) / 1e7, 100),
                grown(\.disk), grown(\.energyNJ) / 1e9)
    }

    /// Adds the GPU's watts by GPU time and, when no process reported any
    /// energy of its own, the CPU's by CPU time.
    static func sharePower(_ rows: inout [ProcessRow], cpuWatts: Double, gpuWatts: Double, load: (cpu: Double, gpu: Double)) {
        let measured = rows.contains { $0.watts > 0 }
        let cpuSum = max(load.cpu, rows.reduce(0) { $0 + $1.cpu })
        let gpuSum = max(load.gpu, rows.reduce(0) { $0 + $1.gpu })
        for i in rows.indices {
            if !measured, cpuSum > 0 { rows[i].watts = rows[i].cpu / cpuSum * cpuWatts }
            if gpuSum > 0 { rows[i].watts += rows[i].gpu / gpuSum * gpuWatts }
        }
    }
}

/// The kernel's running totals for one process.
enum ProcessUsage {
    static func read(_ pid: Int32) -> rusage_info_v6? {
        var usage = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        return status == 0 ? usage : nil
    }

    static func cpuNS(_ usage: rusage_info_v6) -> Double {
        Double(usage.ri_user_time + usage.ri_system_time) * ProcessTable.timebase
    }
}

/// Energy and CPU time of every readable process together, between calls:
/// how the CPU's watts are known when the chip doesn't report them.
final class EnergyMeter {
    private var previous: (at: ContinuousClock.Instant, totals: [Int32: (energy: UInt64, cpu: Double)])?

    func reset() { previous = nil }

    /// Watts, and CPU as percent of one core summed; nil on the first call.
    func step() -> (watts: Double, cpu: Double)? {
        let now = ContinuousClock.now
        var totals: [Int32: (energy: UInt64, cpu: Double)] = [:]
        var energy = 0.0, cpu = 0.0
        for pid in ProcTable.pids() {
            guard let usage = ProcessUsage.read(pid) else { continue }
            let next = (energy: usage.ri_energy_nj, cpu: ProcessUsage.cpuNS(usage))
            totals[pid] = next
            if let before = previous?.totals[pid], next.energy >= before.energy, next.cpu >= before.cpu {
                energy += Double(next.energy - before.energy)
                cpu += next.cpu - before.cpu
            }
        }
        defer { previous = (now, totals) }
        guard let previous else { return nil }
        let seconds = max((now - previous.at).seconds, 0.05)
        return (energy / 1e9 / seconds, cpu / 1e7 / seconds)
    }
}

/// Ends processes. Only this user's processes; the kernel refuses others.
public enum ProcessControl {
    public enum Mode: Sendable {
        /// Asks it to quit. An app is asked the way its own Quit command
        /// does, so it can offer to save; anything else gets SIGTERM.
        case quit
        /// Stops it at once (SIGKILL).
        case forceQuit
        /// Asks it and everything it started to quit, children first.
        case quitTree
    }

    /// Whether quitting it goes through the app itself.
    @MainActor public static func isRunningApp(_ pid: Int32) -> Bool { app(pid) != nil }

    @MainActor private static func app(_ pid: Int32) -> NSRunningApplication? {
        NSRunningApplication(processIdentifier: pid).flatMap { $0.activationPolicy == .prohibited ? nil : $0 }
    }

    @MainActor private static func askApp(_ pid: Int32) -> Bool { app(pid)?.terminate() ?? false }

    /// `root` and its descendants, deepest first, from a (pid, ppid) table.
    static func treeOrder(_ root: Int32, table: [(pid: Int32, ppid: Int32)]) -> [Int32] {
        var children: [Int32: [Int32]] = [:]
        for row in table { children[row.ppid, default: []].append(row.pid) }
        var order = [root]
        var seen: Set<Int32> = [root]
        var i = 0
        while i < order.count {
            for kid in children[order[i]] ?? [] where seen.insert(kid).inserted { order.append(kid) }
            i += 1
        }
        return order.reversed()
    }

    /// Ends one process (and with `.quitTree` its children first).
    /// `started` is when the process you chose began: if its pid now
    /// belongs to another one, nothing is ended.
    @concurrent
    public static func end(_ pid: Int32, started: UInt64? = nil, mode: Mode) async throws {
        guard pid > 1 else { throw LowtideError.denied("That process can't be ended.") }
        let me = getuid()
        let owned = ProcTable.pids().compactMap(ProcTable.entry).filter { $0.uid == me }
        guard let target = owned.first(where: { $0.pid == pid }), started == nil || started == 0 || target.started == started else {
            throw LowtideError.notFound("That process (or one you own)")
        }
        let targets = mode == .quitTree ? treeOrder(pid, table: owned.map { ($0.pid, $0.ppid) }) : [target.pid]
        var sent = 0
        var failure = EPERM
        for target in targets where target > 1 && target != getpid() {
            if mode != .forceQuit, await askApp(target) { sent += 1; continue }
            if kill(target, mode == .forceQuit ? SIGKILL : SIGTERM) == 0 { sent += 1 } else { failure = errno }
        }
        guard sent > 0 else { throw LowtideError.denied(String(cString: strerror(failure)).capitalizedFirst) }
    }
}

extension String {
    /// "operation not permitted" → "Operation not permitted".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
