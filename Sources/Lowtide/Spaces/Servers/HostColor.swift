import LowtideKit
import SwiftUI

/// A host's own color: a hue of the theme, kept as `hue:245`, so it fits
/// every theme. Hosts from before may hold a CSS color; those still work.
enum HostColor {
    static let hues: [(hue: Double, name: String)] = [(195, "Teal"), (245, "Blue"), (290, "Violet"), (330, "Pink"),
                                                       (25, "Red"), (65, "Amber"), (145, "Green")]

    static func color(_ stored: String?, _ palette: Palette) -> ColorValue? {
        guard let stored, !stored.isEmpty else { return nil }
        if stored.hasPrefix("hue:"), let hue = Double(stored.dropFirst(4)) { return palette.place(hue) }
        return ColorValue.parse(stored)
    }
}

/// A small server glyph in the host's color, with a light when connected.
struct HostDot: View {
    @Environment(\.palette) private var palette
    let host: RemoteHost

    var body: some View {
        NavIcon("hosts", filled: true, size: 15)
            .foregroundStyle((HostColor.color(host.color, palette) ?? palette.ink3).color)
            .overlay(alignment: .bottomTrailing) {
                if RemoteStore.shared.isConnected(host) {
                    Circle().fill(palette.ok.color).frame(width: 6, height: 6).offset(x: 3, y: 2)
                }
            }
    }
}

/// A host's glyph on a tile of its color; a light in the corner while a
/// session to it is open.
struct HostTile: View {
    @Environment(\.palette) private var palette
    let host: RemoteHost
    var size: CGFloat = 32

    var body: some View {
        let color = HostColor.color(host.color, palette)
        NavIcon("hosts", filled: color != nil, size: size / 2)
            .foregroundStyle((color ?? palette.ink2).color)
            .frame(width: size, height: size)
            .background((color?.opacity(0.14) ?? palette.fill).color, in: .rect(cornerRadius: size < 24 ? Radius.sm : Radius.md, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if RemoteStore.shared.isConnected(host) {
                    Circle().fill(palette.ok.color).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(palette.bg.color, lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                        .transition(.scale.combined(with: .opacity))
                }
            }
    }
}

/// The hosts behind something (a group, a credential), as a few overlapping
/// tiles and how many more.
struct HostStack: View {
    @Environment(\.palette) private var palette
    let hosts: [RemoteHost]
    var limit = 5

    var body: some View {
        HStack(spacing: -5) {
            ForEach(hosts.prefix(limit)) { host in
                HostTile(host: host, size: 22)
                    .background(palette.bg.color, in: .rect(cornerRadius: Radius.sm, style: .continuous))
            }
            if hosts.count > limit {
                Text("+\(hosts.count - limit)").font(.ui(.xxs, .medium)).monospacedDigit()
                    .foregroundStyle(palette.ink3.color).padding(.leading, 10)
            }
        }
        .help(hosts.map(\.name).joined(separator: ", ").masked)
        .accessibilityElement()
        .accessibilityLabel(LowtideKitFormat.count(hosts.count, "host"))
    }
}

/// Which rows of a list are picked: click, ⌘-click, ⇧-click and the arrow
/// keys, the way Finder does it.
struct RowSelection: Equatable {
    var ids: Set<String> = []
    private var anchor: String?
    private var lead: String?

    mutating func click(_ id: String, in order: [String], _ flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if flags.contains(.command) {
            if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
            anchor = id
        } else if flags.contains(.shift), let range = range(to: id, in: order) {
            ids = range
        } else {
            ids = [id]
            anchor = id
        }
        lead = id
    }

    /// Moves by rows; with ⇧ the selection grows.
    mutating func move(_ step: Int, in order: [String], extending: Bool) {
        guard !order.isEmpty else { return }
        let from = lead.flatMap(order.firstIndex) ?? (step > 0 ? -1 : order.count)
        let id = order[min(max(from + step, 0), order.count - 1)]
        if extending, let range = range(to: id, in: order) {
            ids = range
        } else {
            ids = [id]
            anchor = id
        }
        lead = id
    }

    mutating func clear() { self = RowSelection() }

    private func range(to id: String, in order: [String]) -> Set<String>? {
        guard let anchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) else { return nil }
        return Set(order[min(a, b)...max(a, b)])
    }
}

extension View {
    /// Arrow keys, ⎋ and ⌫ for a list of rows. It takes the keyboard when
    /// it appears and when a row is clicked.
    func rowKeys(_ selection: Binding<RowSelection>, order: [String], step: Int = 1, focus: FocusState<Bool>.Binding,
                 delete: @escaping () -> Void) -> some View {
        focusable()
            .focusEffectDisabled()
            .focused(focus)
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                selection.wrappedValue.move(press.key == .upArrow ? -step : step, in: order, extending: press.modifiers.contains(.shift))
                return .handled
            }
            .onKeyPress(keys: ["a"]) { press in
                guard press.modifiers.contains(.command) else { return .ignored }
                selection.wrappedValue.ids = Set(order)
                return .handled
            }
            .onKeyPress(.escape) {
                guard !selection.wrappedValue.ids.isEmpty else { return .ignored }
                selection.wrappedValue.clear()
                return .handled
            }
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                guard !selection.wrappedValue.ids.isEmpty else { return .ignored }
                delete()
                return .handled
            }
            .onAppear { focus.wrappedValue = true }
    }
}

/// The frame every Developer list page shares: rows on the canvas, room
/// for a selection bar under them.
struct DevList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) { content }
                .padding(.horizontal, Space.page + 4)
                .padding(.bottom, Space.page * 3)
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }
}

/// A row's ground: picked, under the pointer, or nothing.
struct RowGround: ViewModifier {
    @Environment(\.palette) private var palette
    let selected: Bool
    let hovering: Bool

    func body(content: Content) -> some View {
        content
            .background(selected ? palette.selectedBrand.color : hovering ? palette.hover.color : .clear)
            .contentShape(.rect)
            .animation(Motion.fast, value: hovering)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
