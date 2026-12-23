import LowtideKit
import SwiftUI

/// Where the space goes, as a map: area by size, lit in the space's hue,
/// with icons, what's inside each folder, and a line under it that reads out
/// whatever the pointer is on. Installed, Space lens, Leftovers, Duplicates
/// and the footprint of one app all draw with it.
struct SpaceMap<Menu: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let groups: [MapGroup]
    /// Under the map while nothing is pointed at.
    var caption: String
    var key: MapKey?
    /// Sizes still coming in: a tile that changes places dissolves into the
    /// new one instead of crossing the others.
    var counting = false
    var onTap: (MapTile, UnitPoint) -> Void
    @ViewBuilder var menu: (MapTile) -> Menu
    @State private var pointer = MapPointer()

    init(_ groups: [MapGroup], caption: String, key: MapKey? = nil, counting: Bool = false, onTap: @escaping (MapTile, UnitPoint) -> Void,
         @ViewBuilder menu: @escaping (MapTile) -> Menu) {
        self.groups = groups
        self.caption = caption
        self.key = key
        self.counting = counting
        self.onTap = onTap
        self.menu = menu
    }

    init(_ tiles: [MapTile], caption: String, key: MapKey? = nil, counting: Bool = false, onTap: @escaping (MapTile, UnitPoint) -> Void,
         @ViewBuilder menu: @escaping (MapTile) -> Menu) {
        self.init([MapGroup(id: "all", tiles: tiles)], caption: caption, key: key, counting: counting, onTap: onTap, menu: menu)
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let placed = place(in: geo.size)
                ZStack(alignment: .topLeading) {
                    ForEach(placed.titles) { title in
                        GroupTitle(title: title.group.title ?? "", bytes: title.group.bytes)
                            .frame(width: title.rect.width, height: Self.heading, alignment: .leading)
                            .offset(x: title.rect.minX, y: title.rect.minY)
                    }
                    ForEach(placed.tiles) { item in
                        MapTileView(tile: item.tile, size: item.rect.size, pointer: pointer) {
                            onTap(item.tile, UnitPoint(x: item.rect.midX / max(geo.size.width, 1), y: item.rect.midY / max(geo.size.height, 1)))
                        }
                        .contextMenu { menu(item.tile) }
                        .offset(x: item.rect.minX, y: item.rect.minY)
                        .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: groups.map { $0.tiles.map(\.weight) })
            }
            MapReadout(pointer: pointer, caption: caption, key: key)
        }
        .accessibilityElement(children: .contain)
    }

    private static var heading: CGFloat { 18 }

    private struct Placed {
        struct Item: Identifiable { let tile: MapTile; let rect: CGRect; let id: String }
        struct Title: Identifiable { let group: MapGroup; let rect: CGRect; var id: String { group.id } }
        var tiles: [Item] = []
        var titles: [Title] = []
    }

    private func place(in size: CGSize) -> Placed {
        var out = Placed()
        let outer = TreemapLayout.rects(groups.map { $0.tiles.reduce(0) { $0 + $1.weight } }, in: CGRect(origin: .zero, size: size))
        for (group, box) in zip(groups, outer) where !box.isNull {
            var inner = box
            if group.title != nil, box.height > 44, box.width > 76 {
                out.titles.append(.init(group: group, rect: box))
                inner = CGRect(x: box.minX, y: box.minY + Self.heading, width: box.width, height: box.height - Self.heading)
            }
            for (rank, (tile, rect)) in zip(group.tiles, TreemapLayout.rects(group.tiles.map(\.weight), in: inner)).enumerated() where !rect.isNull {
                out.tiles.append(.init(tile: tile, rect: rect.insetBy(dx: min(1.5, rect.width / 4), dy: min(1.5, rect.height / 4)),
                                       id: counting ? "\(rank) \(tile.id)" : tile.id))
            }
        }
        return out
    }
}

struct MapGroup: Identifiable {
    let id: String
    var title: String?
    var bytes: Int64?
    var tiles: [MapTile]
}

/// One thing on the map.
struct MapTile: Identifiable, Equatable {
    enum Look: Equatable {
        /// Lit in the space's hue, 0…1.
        case lit(Double)
        /// There, but not what this map is about.
        case quiet
        /// Picked, to be removed.
        case chosen
        /// Shared with something else.
        case shared
        /// Staying.
        case kept
        /// Everything too small for a tile of its own.
        case rest
    }

    let id: String
    var name: String
    var bytes: Int64?
    /// What the area follows: bytes, or a softened weight.
    var weight: Double
    var look: Look = .lit(0.5)
    var path: String?
    var icon = false
    var inside: [FolderPart] = []
    /// A file's or a project's name: blurred in Privacy Mode.
    var personal = false
    /// Still being counted.
    var live = false
    /// More about it, in the readout.
    var note: String?
}

/// What bright and dim mean on a map.
struct MapKey {
    let dim: String
    let bright: String
}

/// What the pointer is on. Only the readout reads it, so moving over the
/// map never redraws the page.
@Observable
final class MapPointer {
    var tile: MapTile?
}

private struct GroupTitle: View {
    @Environment(\.palette) private var palette
    let title: String
    let bytes: Int64?
    var body: some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(palette.ink3.color)
            if let bytes { Text(LowtideFormat.bytes(bytes)).foregroundStyle(palette.ink4.color).monospacedDigit() }
        }
        .font(.ui(.xxs)).lineLimit(1).padding(.leading, 4)
    }
}

private struct MapReadout: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let pointer: MapPointer
    let caption: String
    let key: MapKey?

    var body: some View {
        HStack(spacing: Space.sm) {
            if let tile = pointer.tile {
                Group {
                    if tile.personal { Text(tile.name).privacyBlur() } else { Text(tile.name) }
                }
                .foregroundStyle(palette.ink.color).truncationMode(.middle)
                if let bytes = tile.bytes { Text(LowtideFormat.bytes(bytes)).foregroundStyle(palette.ink2.color).layoutPriority(1) }
                if let note = tile.note { Text(note.masked) }
            } else {
                Text(caption)
            }
            Spacer(minLength: Space.sm)
            if let key {
                HStack(spacing: 6) {
                    Text(key.dim)
                    Capsule()
                        .fill(LinearGradient(colors: [palette.fill.color, palette.place(hue).opacity(0.7).color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 44, height: 6)
                    Text(key.bright)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
        }
        .font(.ui(.xs)).monospacedDigit()
        .foregroundStyle(palette.ink3.color)
        .lineLimit(1)
        .padding(.horizontal, Space.sm)
        .frame(height: 28)
    }
}

/// A tile: its material, what's inside it, and its name where it fits.
private struct MapTileView: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tile: MapTile
    let size: CGSize
    let pointer: MapPointer
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let light = tone
        let shape = RoundedRectangle(cornerRadius: min(Radius.md, size.width / 3, size.height / 3), style: .continuous)
        let strength = strength
        Button(action: action) {
            shape
                .fill(LinearGradient(colors: [light.opacity(strength * 1.2).color, light.opacity(strength * 0.8).color], startPoint: .top, endPoint: .bottom))
                .overlay { if !tile.inside.isEmpty, size.width > 60, size.height > 84 { inside(light) } }
                .overlay(alignment: .topLeading) { label }
                .overlay { if tile.live, !reduceMotion { Breath(shape: shape, light: light) } }
                .overlay {
                    if hovering {
                        shape.strokeBorder(light.opacity(0.9).color, lineWidth: 1.5)
                    } else {
                        shape.strokeBorder(palette.edge).opacity(tile.look == .kept ? 0.9 : 0.75)
                    }
                }
                .contentShape(shape)
                .clipShape(shape)
        }
        .buttonStyle(.plain)
        .frame(width: size.width, height: size.height)
        .brightness(hovering ? (palette.dark ? 0.05 : -0.02) : 0)
        .onHover { inside in
            hovering = inside
            if inside { pointer.tile = tile } else if pointer.tile?.id == tile.id { pointer.tile = nil }
        }
        // The number under a resting pointer keeps up while it's counted.
        .onChange(of: tile) { if hovering { pointer.tile = tile } }
        .onDisappear { if pointer.tile?.id == tile.id { pointer.tile = nil } }
        .accessibilityLabel("\(tile.personal ? Clean.shown(tile.name, "Item") : tile.name), \(tile.bytes.map(LowtideFormat.bytes) ?? "not measured")")
    }

    /// Neighbours differ a little, always the same way for the same thing.
    private var drift: Double {
        let sum = tile.id.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return Double(sum % 57) - 28
    }

    private var tone: ColorValue {
        switch tile.look {
        case .lit: palette.place(hue + drift)
        case .quiet, .kept, .rest: palette.ink
        case .chosen: palette.bad
        case .shared: palette.warn
        }
    }

    private var strength: Double {
        switch tile.look {
        case .lit(let amount): (palette.dark ? 0.11 : 0.13) + min(max(amount, 0), 1) * (palette.dark ? 0.29 : 0.25)
        case .quiet: 0.055
        case .kept: 0.02
        case .rest: 0.03
        case .chosen: 0.3
        case .shared: 0.24
        }
    }

    private var dim: Bool { tile.look == .kept }

    private var iconSize: CGFloat {
        let room = min(size.width, size.height) * 0.36
        return min(max((room / 8).rounded(.down) * 8, 16), 56)
    }

    @ViewBuilder private var label: some View {
        let icon = tile.icon && tile.path != nil && min(size.width, size.height) >= 22
        if tile.look == .rest {
            if size.width > 56, size.height > 18 {
                name.foregroundStyle(palette.ink3.color).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if icon, size.width >= 76, size.height >= iconSize + 48 {
            VStack(alignment: .leading, spacing: 0) {
                picture
                Spacer(minLength: 2)
                name
                bytes
            }
            .padding(Space.sm)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        } else if icon, size.width >= 84, size.height >= 30 {
            HStack(spacing: 6) {
                picture
                VStack(alignment: .leading, spacing: 0) {
                    name
                    if size.height >= 42 { bytes }
                }
            }
            .padding(.horizontal, 7)
            .frame(maxHeight: .infinity)
        } else if icon {
            picture.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if size.width > 52, size.height > 22 {
            VStack(alignment: .leading, spacing: 0) {
                name
                if size.height > 40 { bytes }
            }
            .padding(.horizontal, 7).padding(.top, 5)
        }
    }

    private var picture: some View { FileIcon(path: tile.path ?? "", size: iconSize).opacity(dim ? 0.4 : 1) }

    @ViewBuilder private var name: some View {
        let big = size.width > 190 && size.height > 120
        let text = Text(tile.name).font(.ui(big ? .sm : .xxs, .medium)).foregroundStyle((dim ? palette.ink4 : palette.ink).color).lineLimit(1).truncationMode(.middle)
        if tile.personal { text.privacyBlur() } else { text }
    }

    private var bytes: some View {
        Text(tile.bytes.map(LowtideFormat.bytes) ?? "")
            .font(.ui(.xxs)).monospacedDigit().foregroundStyle((dim ? palette.ink4 : palette.ink2).color).lineLimit(1)
            .contentTransition(.numericText())
    }

    /// What's inside a folder, as tiles in the tile, under its own name.
    private func inside(_ light: ColorValue) -> some View {
        let top: CGFloat = 40
        let hidden = AppModel.shared.privacy
        return Canvas { context, canvas in
            let box = CGRect(x: 4, y: top, width: canvas.width - 8, height: canvas.height - top - 4)
            guard box.width > 20, box.height > 20 else { return }
            let known = tile.inside.reduce(Int64(0)) { $0 + $1.bytes }
            let other = max(0, (tile.bytes ?? known) - known)
            let rects = TreemapLayout.rects(tile.inside.map { Double($0.bytes) } + [Double(other)], in: box)
            for (index, part) in tile.inside.enumerated() where !rects[index].isNull {
                let rect = rects[index].insetBy(dx: 1, dy: 1)
                guard rect.width > 2, rect.height > 2 else { continue }
                let path = Path(roundedRect: rect, cornerRadius: min(Radius.sm, rect.width / 3, rect.height / 3), style: .continuous)
                context.fill(path, with: .color(light.opacity(part.isDir ? 0.17 : 0.09).color))
                guard !hidden, rect.width > 58, rect.height > 20 else { continue }
                var clipped = context
                clipped.clip(to: Path(rect.insetBy(dx: 5, dy: 0)))
                clipped.draw(Text(part.name).font(.ui(.xxs)).foregroundStyle(palette.ink2.color), at: CGPoint(x: rect.minX + 6, y: rect.minY + 4), anchor: .topLeading)
            }
        }
        .allowsHitTesting(false)
    }

    /// Light passing over a tile that is still being counted.
    private struct Breath: View {
        let shape: RoundedRectangle
        let light: ColorValue
        var body: some View {
            shape.fill(light.opacity(0.14).color)
                .phaseAnimator([0.0, 1.0]) { view, phase in view.opacity(phase) } animation: { _ in .easeInOut(duration: 1.1) }
                .allowsHitTesting(false)
        }
    }
}

/// A map before there's anything to put on it: tiles where tiles will be.
struct SpaceMapSkeleton: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let rects = TreemapLayout.rects([9, 6, 5, 4, 3, 2.4, 2, 1.6, 1.2, 1, 0.8, 0.6], in: CGRect(origin: .zero, size: geo.size))
            ForEach(rects.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous).fill(palette.fill.color)
                    .frame(width: max(rects[index].width - 3, 1), height: max(rects[index].height - 3, 1))
                    .offset(x: rects[index].minX, y: rects[index].minY)
                    .phaseAnimator(reduceMotion ? [1.0] : [0.45, 1.0]) { view, phase in view.opacity(phase) } animation: { _ in
                        .easeInOut(duration: 0.9).delay(Double(index) * 0.06)
                    }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Measuring")
    }
}

/// LowtideKit's formatting, under a name that can't clash with a view's own.
typealias LowtideFormat = LowtideKitFormat
