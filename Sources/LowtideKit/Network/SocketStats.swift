import Darwin
import Foundation

/// This user's sockets straight from the kernel, through the framework
/// `nettop` itself is built on (NetworkStatistics, private, so every symbol
/// is looked up and the caller falls back to `nettop` without them).
///
/// A snapshot costs about 2 ms of CPU against `nettop`'s 200 ms and more,
/// and it says when each connection opened. Sockets that open and close
/// between two snapshots are kept until the next one, so short connections
/// are seen too. Without `nettop`'s entitlement the kernel only shows this
/// user's processes: the rest still come from `nettop`, less often.
final class SocketStats: @unchecked Sendable {
    // Everything mutable is only touched on `queue`, which is also where the
    // framework calls back.
    private typealias Handle = UnsafeMutableRawPointer
    private typealias SourceBlock = @convention(block) (Handle?) -> Void
    private typealias DictionaryBlock = @convention(block) (NSDictionary?) -> Void
    private typealias Block = @convention(block) () -> Void

    private struct API {
        let create: @convention(c) (CFAllocator?, DispatchQueue, @escaping SourceBlock) -> Handle?
        let addTCP: @convention(c) (Handle) -> Void
        let addUDP: @convention(c) (Handle) -> Void
        let query: @convention(c) (Handle, @escaping Block) -> Void
        let onDescription: @convention(c) (Handle, @escaping DictionaryBlock) -> Void
        let onCounts: @convention(c) (Handle, @escaping DictionaryBlock) -> Void
        let onRemoved: @convention(c) (Handle, @escaping Block) -> Void
        let destroy: @convention(c) (Handle) -> Void
        let keys: Keys

        struct Keys {
            let provider, pid, process, local, remote, interface, state, received, sent, minRTT, averageRTT, opened: NSString
        }

        init?() {
            guard let library = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_LAZY)
            else { return nil }
            func function<T>(_ name: String) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: T.self) } }
            func key(_ name: String) -> NSString? {
                dlsym(library, "kNStatSrcKey" + name)?.assumingMemoryBound(to: NSString?.self).pointee
            }
            guard let create: @convention(c) (CFAllocator?, DispatchQueue, @escaping SourceBlock) -> Handle? = function("NStatManagerCreate"),
                  let addTCP: @convention(c) (Handle) -> Void = function("NStatManagerAddAllTCP"),
                  let addUDP: @convention(c) (Handle) -> Void = function("NStatManagerAddAllUDP"),
                  let query: @convention(c) (Handle, @escaping Block) -> Void = function("NStatManagerQueryAllSourcesUpdate"),
                  let onDescription: @convention(c) (Handle, @escaping DictionaryBlock) -> Void = function("NStatSourceSetDescriptionBlock"),
                  let onCounts: @convention(c) (Handle, @escaping DictionaryBlock) -> Void = function("NStatSourceSetCountsBlock"),
                  let onRemoved: @convention(c) (Handle, @escaping Block) -> Void = function("NStatSourceSetRemovedBlock"),
                  let destroy: @convention(c) (Handle) -> Void = function("NStatManagerDestroy"),
                  let provider = key("Provider"), let pid = key("PID"), let process = key("ProcessName"),
                  let local = key("Local"), let remote = key("Remote"), let interface = key("Interface"), let state = key("TCPState"),
                  let received = key("RxBytes"), let sent = key("TxBytes"), let minRTT = key("MinRTT"), let averageRTT = key("AvgRTT"),
                  let opened = key("StartAbsoluteTime")
            else { return nil }
            (self.create, self.addTCP, self.addUDP, self.query) = (create, addTCP, addUDP, query)
            (self.onDescription, self.onCounts, self.onRemoved, self.destroy) = (onDescription, onCounts, onRemoved, destroy)
            keys = Keys(provider: provider, pid: pid, process: process, local: local, remote: remote, interface: interface,
                        state: state, received: received, sent: sent, minRTT: minRTT, averageRTT: averageRTT, opened: opened)
        }
    }

    private let queue = DispatchQueue(label: "dev.lowtide.network.sockets", qos: .utility)
    private let api: API
    private var manager: Handle?
    private var open: [Handle: NettopRow] = [:]
    /// The addresses `open`'s sockets were read from: reading them again
    /// every snapshot was most of its cost, and they rarely change.
    private var ends: [Handle: (local: Data, remote: Data)] = [:]
    private var closed: [NettopRow] = []
    private var interfaces: [UInt32: String] = [:]
    /// Mach ticks to milliseconds.
    private let tick: Double

    init?() {
        guard let api = API() else { return nil }
        self.api = api
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        tick = Double(base.numer) / Double(base.denom) / 1_000_000
        manager = api.create(nil, queue) { [weak self] source in
            guard let self, let source else { return }
            self.follow(source)
        }
        guard let manager else { return nil }
        api.addTCP(manager)
        api.addUDP(manager)
    }

    deinit { if let manager { api.destroy(manager) } }

    func stop() {
        queue.async { [self] in
            if let manager { api.destroy(manager) }
            manager = nil
            (open, ends) = ([:], [:])
            closed = []
        }
    }

    private func follow(_ source: Handle) {
        api.onDescription(source) { [weak self] facts in
            guard let self, let facts, let row = self.row(facts, of: source) else { return }
            self.open[source] = row
        }
        // A description repeats the bytes of the last count, so an open
        // socket only moves when the counts are asked for too.
        api.onCounts(source) { [weak self] facts in
            guard let self, let facts, let received = facts[self.api.keys.received] as? NSNumber,
                  let sent = facts[self.api.keys.sent] as? NSNumber else { return }
            self.open[source]?.bytesIn = received.int64Value
            self.open[source]?.bytesOut = sent.int64Value
        }
        api.onRemoved(source) { [weak self] in
            guard let self, var row = self.open.removeValue(forKey: source) else { return }
            self.ends[source] = nil
            // Only connections: a closed listener has nothing left to say.
            guard !row.socket.listening, self.closed.count < 2_000 else { return }
            row.closed = true
            self.closed.append(row)
        }
    }

    /// Every socket of this user's processes now, and those that closed
    /// since the last call. Nil when the kernel doesn't answer.
    func snapshot() async -> [NettopRow]? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let manager else { return continuation.resume(returning: nil) }
                var answered = false
                nonisolated(unsafe) let answer = { [self] (rows: [NettopRow]?) in
                    // On `queue`, whichever comes first.
                    guard !answered else { return }
                    answered = true
                    if rows != nil { closed = [] }
                    continuation.resume(returning: rows)
                }
                api.query(manager) { [self] in answer(open.isEmpty ? nil : Array(open.values) + closed) }
                queue.asyncAfter(deadline: .now() + 3) { answer(nil) }
            }
        }
    }

    private func row(_ facts: NSDictionary, of source: Handle) -> NettopRow? {
        let keys = api.keys
        func number(_ key: NSString) -> Double { (facts[key] as? NSNumber)?.doubleValue ?? 0 }
        guard let provider = facts[keys.provider] as? String, let local = facts[keys.local] as? Data,
              let remote = facts[keys.remote] as? Data, let pid = facts[keys.pid] as? NSNumber else { return nil }
        let socket: NetSocket
        if let known = open[source]?.socket, let last = ends[source], last == (local, remote) {
            socket = known
        } else {
            guard let read = NetSocket(proto: provider == "TCP" ? "tcp" : "udp", local: local, remote: remote) else { return nil }
            socket = read
            ends[source] = (local, remote)
        }
        let index = UInt32(number(keys.interface))
        let start = number(keys.opened)
        let age = start > 0 ? max(0, Double(mach_absolute_time()) - start) * tick : 0
        return NettopRow(pid: pid.int32Value, name: facts[keys.process] as? String ?? "", socket: socket, iface: interface(index),
                         state: facts[keys.state] as? String ?? "",
                         bytesIn: Int64(number(keys.received)), bytesOut: Int64(number(keys.sent)),
                         rttMin: rtt(number(keys.minRTT)), rttAvg: rtt(number(keys.averageRTT)),
                         opened: start > 0 ? .now - Millis(age) : nil)
    }

    private func rtt(_ seconds: Double) -> Double? { seconds > 0 ? seconds * 1000 : nil }

    private func interface(_ index: UInt32) -> String {
        guard index > 0 else { return "" }
        if let known = interfaces[index] { return known }
        var buffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        guard if_indextoname(index, &buffer) != nil else { return "" }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        interfaces[index] = name
        return name
    }
}

extension NetSocket {
    /// From two `sockaddr`s, written the way `nettop` writes them so both
    /// sources name a socket the same.
    init?(proto: String, local: Data, remote: Data) {
        guard let (localIP, localPort, v6) = Self.address(local), let (remoteIP, remotePort, _) = Self.address(remote) else { return nil }
        let dot = v6 ? "." : ":"
        func port(_ port: UInt16) -> String { port == 0 ? "*" : String(port) }
        self.init("\(proto)\(v6 ? 6 : 4) \(localIP)\(dot)\(port(localPort))<->\(remoteIP)\(dot)\(port(remotePort))")
    }

    private static func address(_ data: Data) -> (String, UInt16, Bool)? {
        data.withUnsafeBytes { raw -> (String, UInt16, Bool)? in
            guard raw.count >= MemoryLayout<sockaddr_in>.size else { return nil }
            let v6 = raw[1] == UInt8(AF_INET6)
            guard v6 ? raw.count >= MemoryLayout<sockaddr_in6>.size : raw[1] == UInt8(AF_INET) else { return nil }
            let port = UInt16(raw[2]) << 8 | UInt16(raw[3])
            let bytes = raw[(v6 ? 8 : 4)..<(v6 ? 24 : 8)]
            if bytes.allSatisfy({ $0 == 0 }) { return ("*", port, v6) }
            var ip = RunProcessTable.render(v6 ? AF_INET6 : AF_INET, UnsafeRawBufferPointer(rebasing: bytes),
                                            length: INET6_ADDRSTRLEN)
            // Link-local addresses keep the interface they belong to.
            if v6, bytes[bytes.startIndex] == 0xfe, bytes[bytes.startIndex + 1] & 0xc0 == 0x80 {
                // The kernel embeds the scope in the third and fourth byte.
                var clean = Array(bytes)
                let embedded = UInt32(clean[2]) << 8 | UInt32(clean[3])
                (clean[2], clean[3]) = (0, 0)
                let scope = raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self)
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                ip = clean.withUnsafeBytes { RunProcessTable.render(AF_INET6, $0, length: INET6_ADDRSTRLEN) }
                if if_indextoname(scope != 0 ? scope : embedded, &name) != nil {
                    ip += "%" + String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                }
            }
            return (ip, port, v6)
        }
    }
}
