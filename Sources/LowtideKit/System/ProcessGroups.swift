import Foundation

/// One row of the Processes page: an app with all its helpers, macOS's own
/// services together, or every copy of one command-line tool.
public struct ProcessGroup: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable { case app, system, tool }

    /// The app's path, `macos`, or the tool's name: stable between lists.
    public var id: String
    public var kind: Kind
    public var name: String
    public var app: String?
    /// Busiest first.
    public var members: [ProcessRow]
    public var cpu: Double
    public var gpu: Double
    public var memory: UInt64
    public var watts: Double
    public var diskRate: Double

    init(id: String, kind: Kind, name: String, app: String?, members: [ProcessRow]) {
        self.id = id
        self.kind = kind
        self.name = name
        self.app = app
        self.members = members.sorted { ($1.cpu, $0.pid) < ($0.cpu, $1.pid) }
        cpu = members.reduce(0) { $0 + $1.cpu }
        gpu = min(members.reduce(0) { $0 + $1.gpu }, 100)
        memory = members.reduce(0) { $0 + $1.memory }
        watts = members.reduce(0) { $0 + $1.watts }
        diskRate = members.reduce(0) { $0 + $1.diskRate }
    }

    /// The process that stands for the group: the app itself, else the
    /// one the others came from.
    public var main: ProcessRow {
        if kind == .app, let own = members.first(where: { $0.kind == "App" }) { return own }
        let pids = Set(members.map(\.pid))
        return members.filter { !pids.contains($0.ppid) }.min { $0.pid < $1.pid } ?? members[0]
    }

    public static func groups(_ rows: [ProcessRow]) -> [ProcessGroup] {
        var order: [String] = []
        var buckets: [String: (kind: Kind, name: String, app: String?, members: [ProcessRow])] = [:]
        for row in rows {
            let id: String, kind: Kind, name: String
            if let app = row.app {
                (id, kind) = (app, .app)
                name = String(app.split(separator: "/").last?.dropLast(4) ?? "")
            } else if let path = row.path, ProcessTable.isSystemPath(path) || path.hasPrefix("/Library/Apple/") {
                (id, kind, name) = ("macos", .system, "macOS")
            } else {
                (id, kind, name) = ("tool:\(row.name)", .tool, row.name)
            }
            if buckets[id] == nil { order.append(id); buckets[id] = (kind, name, row.app, []) }
            buckets[id]?.members.append(row)
        }
        return order.compactMap { id in
            buckets[id].map { ProcessGroup(id: id, kind: $0.kind, name: $0.name, app: $0.app, members: $0.members) }
        }
    }
}

/// How the Processes page orders its rows.
public enum ProcessSort: String, Sendable, CaseIterable {
    case name, cpu, gpu, memory, watts, disk

    /// Rows by this measure, highest first (names A to Z), or the reverse.
    /// Equal rows keep one order (name, then pid), so quiet ones never
    /// shuffle from second to second.
    public func sorted(_ rows: [ProcessRow], reversed: Bool = false) -> [ProcessRow] {
        order(rows, reversed: reversed, name: \.name, value: { value($0.cpu, $0.gpu, $0.memory, $0.watts, $0.diskRate) },
              tie: { $0.pid < $1.pid })
    }

    public func sorted(_ groups: [ProcessGroup], reversed: Bool = false) -> [ProcessGroup] {
        order(groups, reversed: reversed, name: \.name, value: { value($0.cpu, $0.gpu, $0.memory, $0.watts, $0.diskRate) },
              tie: { $0.id < $1.id })
    }

    private func value(_ cpu: Double, _ gpu: Double, _ memory: UInt64, _ watts: Double, _ disk: Double) -> Double {
        // Rounded to what the table shows: an invisible difference must not
        // swap two rows.
        switch self {
        case .name: 0
        case .cpu: (cpu * 10).rounded()
        case .gpu: (gpu * 10).rounded()
        case .memory: (Double(memory) / 1_048_576).rounded()
        case .watts: (watts * 100).rounded()
        case .disk: (disk / 1024).rounded()
        }
    }

    private func order<T>(_ items: [T], reversed: Bool, name: (T) -> String, value: (T) -> Double,
                          tie: (T, T) -> Bool) -> [T] {
        let keyed = items.map { (item: $0, name: name($0).lowercased(), value: value($0)) }
        return keyed.sorted { a, b in
            if self == .name {
                if a.name != b.name { return (a.name < b.name) != reversed }
            } else {
                if a.value != b.value { return (a.value > b.value) != reversed }
                if a.name != b.name { return a.name < b.name }
            }
            return tie(a.item, b.item)
        }.map(\.item)
    }

    /// New rows in the places they had, for while someone points at the
    /// list: what's gone leaves, what's new joins at the end.
    public static func holding<ID: Hashable, T>(_ order: [ID], _ rows: [T], id: (T) -> ID) -> [T] {
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return rows.enumerated().sorted { a, b in
            (place[id(a.element)] ?? .max, a.offset) < (place[id(b.element)] ?? .max, b.offset)
        }.map(\.element)
    }
}
