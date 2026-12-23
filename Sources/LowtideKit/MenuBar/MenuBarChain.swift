import Foundation

/// How Lowtide hides icons on macOS 27, from how MenuBarAgent lays the menu
/// bar out (measured on 27.3 with test status items, Dec 2026):
///
/// - Items that don't fit go into macOS's own overflow behind «, leftmost
///   first, on every display by itself.
/// - An item half as wide as the screen or wider is dropped, and then hides
///   nothing. Several narrower ones side by side aren't.
///
/// So a marker is a chain of blank items, each a little under half of the
/// narrowest screen, together wider than the widest one: whatever is left of
/// the chain never fits, on any display, whatever app is in front. There is
/// nothing to fit to the room left and nothing to keep correcting.
///
/// - An item nobody has moved lands at the far left when it's added, so
///   turning the manager on hides nothing. Sometimes a later one lands near
///   the clock instead, so where a new icon turns up says nothing.
/// - One moved with a ⌘-drag keeps its place across launches. One that
///   never was may land anywhere again, so Lowtide remembers which icons
///   were hidden and puts the chain back between them (`boundary`).
/// - A preferred position written before an item is added isn't used: it
///   moves other apps' icons that have none.
public enum MenuBarChain {
    /// A piece, as a part of the narrowest screen (0.48 is kept, 0.5 dropped).
    static let share = 0.46
    /// Never fewer: one piece can't cover a screen.
    static let least = 3

    public struct Plan: Sendable, Equatable {
        public var pieces: Int
        public var width: Double

        public init(pieces: Int, width: Double) {
            self.pieces = pieces
            self.width = width
        }
    }

    public static func plan(screens widths: [Double]) -> Plan {
        guard let narrow = widths.filter({ $0 > 0 }).min(), let wide = widths.max() else { return Plan(pieces: least, width: 690) }
        let width = (narrow * share).rounded(.down)
        return Plan(pieces: max(least, Int((wide / width).rounded(.up))), width: width)
    }

    /// A chain's pieces, from the right: `divider`, `divider.2`, `divider.3`.
    public static func names(_ marker: String, count: Int) -> [String] {
        (0..<max(count, 1)).map { $0 == 0 ? marker : "\(marker).\($0 + 1)" }
    }

    /// The pieces sit side by side in order, nothing between them.
    /// `keys` run from the right.
    public static func together(_ items: [MenuBarItem], _ keys: [String]) -> Bool {
        zip(keys.dropFirst(), keys).allSatisfy { MenuBarLayout.isBefore(items, $0, $1) }
    }

    /// The icon the chain belongs just left of, from the sections icons had:
    /// the place that puts the fewest of them on the wrong side. New icons
    /// count for neither. Nil when nothing is known yet.
    public static func boundary(_ order: [MenuBarItem], shown: Set<String>, hidden: Set<String>) -> String? {
        let icons = order.filter(MenuBarLayout.listed)
        guard !shown.isDisjoint(with: icons.map(\.key)) else { return nil }
        // Everything right of the boundary at first: hidden ones are wrong.
        var wrong = icons.count { hidden.contains($0.key) }
        var best = (at: 0, wrong: wrong)
        for (index, icon) in icons.enumerated() {
            if MenuBarLayout.fixed.contains(icon.identifier) { break }
            if hidden.contains(icon.key) { wrong -= 1 } else if shown.contains(icon.key) { wrong += 1 }
            // A tie goes right, so a new icon beside hidden ones stays hidden.
            if wrong <= best.wrong { best = (index + 1, wrong) }
        }
        return best.at < icons.count ? icons[best.at].key : nil
    }

    /// Icons that were shown and are now left of the divider without anyone
    /// moving them (an app that never had its icon moved puts it at the far
    /// left each time it opens), each with the icon it goes back before.
    public static func strays(_ entries: [MenuBarEntry], was: [MenuBarEntry]) -> [(key: String, before: String)] {
        let shownBefore = was.filter { $0.section == .shown }.map(\.key)
        let shownNow = Set(entries.filter { $0.section == .shown }.map(\.key))
        return entries.compactMap { entry in
            guard entry.section != .shown, let at = shownBefore.firstIndex(of: entry.key),
                  let next = shownBefore[(at + 1)...].first(where: shownNow.contains) else { return nil }
            return (entry.key, next)
        }
    }

    /// `fresh` with the icons of apps that aren't open put back between the
    /// neighbours they had, for when they are.
    public static func keeping(_ away: [MenuBarEntry], in fresh: [MenuBarEntry], order was: [MenuBarEntry]) -> [MenuBarEntry] {
        var all = fresh
        let old = was.map(\.key)
        for entry in away.reversed() {
            let after = old.firstIndex(of: entry.key).map { old[($0 + 1)...] } ?? []
            let at = after.lazy.compactMap { key in all.firstIndex { $0.key == key } }.first ?? all.startIndex
            all.insert(entry, at: at)
        }
        return all
    }
}
