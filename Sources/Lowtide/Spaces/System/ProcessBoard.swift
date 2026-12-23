import LowtideKit
import SwiftUI

/// One line of the Processes page: an app with its processes inside, or a
/// process on its own.
struct ProcessNode: Identifiable, Equatable {
    enum ID: Hashable { case group(String), process(Int32) }

    let id: ID
    var name: String
    var icon: String?
    var system = false
    var cpu: Double
    var gpu: Double
    var memory: UInt64
    var watts: Double
    var diskRate: Double
    var owned: Bool
    /// The process, or the one standing for its app.
    var process: ProcessRow
    /// Everything in it, itself included.
    var members: [ProcessRow]
    var children: [ProcessNode]?

    init(_ p: ProcessRow) {
        id = .process(p.pid)
        (name, icon, cpu, gpu, memory) = (p.name, p.app, p.cpu, p.gpu, p.memory)
        (watts, diskRate, owned, process, members) = (p.watts, p.diskRate, p.userOwned, p, [p])
    }

    init(_ g: ProcessGroup, sort: ProcessSort, reversed: Bool) {
        id = .group(g.id)
        (name, icon, cpu, gpu, memory) = (g.name, g.app, g.cpu, g.gpu, g.memory)
        (watts, diskRate, process, members) = (g.watts, g.diskRate, g.main, g.members)
        system = g.kind == .system
        owned = g.members.contains(where: \.userOwned)
        children = g.members.count > 1 ? sort.sorted(g.members, reversed: reversed).map(ProcessNode.init) : nil
    }
}

/// The list as the page shows it: filtered, grouped and ordered once per
/// reading, not once per row drawn. Figures change with every reading, places
/// with every other one: moving rows is most of what the page costs, and a
/// list that shuffles less reads better. While the pointer is over the list
/// rows keep their places, so what you're about to click doesn't move away.
@Observable
final class ProcessBoard {
    private(set) var nodes: [ProcessNode] = []
    private(set) var count = 0
    var search = "" { didSet { if search != oldValue { rebuild(hold: false) } } }
    var sort = ProcessSort.cpu
    var reversed = false
    var grouped = true { didSet { rebuild(hold: false) } }
    @ObservationIgnored var pointing = false
    @ObservationIgnored private var rows: [ProcessRow] = []
    @ObservationIgnored private var held = false

    func take(_ rows: [ProcessRow]) {
        self.rows = rows
        held = pointing || (!held && !nodes.isEmpty)
        rebuild(hold: held)
    }

    func order(by sort: ProcessSort, reversed: Bool) {
        self.sort = sort
        self.reversed = reversed
        rebuild(hold: false)
    }

    private func rebuild(hold: Bool) {
        let needle = search.trimmingCharacters(in: .whitespaces)
        let some = needle.isEmpty ? rows : rows.filter {
            $0.name.localizedCaseInsensitiveContains(needle) || String($0.pid) == needle
                || ($0.app?.split(separator: "/").last?.localizedCaseInsensitiveContains(needle) ?? false)
        }
        var next = grouped
            ? sort.sorted(ProcessGroup.groups(some), reversed: reversed).map { ProcessNode($0, sort: sort, reversed: reversed) }
            : sort.sorted(some, reversed: reversed).map(ProcessNode.init)
        if hold {
            let places = Dictionary(nodes.map { ($0.id, $0.children?.map(\.id) ?? []) }, uniquingKeysWith: { a, _ in a })
            next = ProcessSort.holding(nodes.map(\.id), next, id: \.id).map { node in
                guard let children = node.children, let order = places[node.id] else { return node }
                var node = node
                node.children = ProcessSort.holding(order, children, id: \.id)
                return node
            }
        }
        count = some.count
        nodes = next
    }

    func node(_ id: ProcessNode.ID) -> ProcessNode? {
        for node in nodes {
            if node.id == id { return node }
            if let child = node.children?.first(where: { $0.id == id }) { return child }
        }
        return nil
    }
}

/// A Processes column header's click, in the kit's terms.
struct ProcessColumn: SortComparator, Hashable {
    let sort: ProcessSort
    var order: SortOrder

    init(_ sort: ProcessSort) {
        self.sort = sort
        order = sort == .name ? .forward : .reverse
    }

    /// The board orders the rows; the table only shows which column does.
    func compare(_ a: ProcessNode, _ b: ProcessNode) -> ComparisonResult { .orderedSame }
}
