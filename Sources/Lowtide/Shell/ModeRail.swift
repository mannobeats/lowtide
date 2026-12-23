import SwiftUI

/// The rail: the logo and search (⌘K), then each space as its glyph over
/// its name (the name is what tells them apart at a glance), and privacy
/// mode and Settings at the bottom. The
/// current space's glyph turns solid in the space's own hue, on a lit tile
/// that glides from one space to the next.
struct ModeRail: View {
    @Environment(\.palette) private var palette
    private var model = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tile
    @State private var shown = SpaceID.allCases.filter { SpaceState.isOn($0) }

    var body: some View {
        VStack(spacing: 0) {
            TitlebarArea().frame(height: 48)
            Logo(size: 28).padding(.bottom, 10)
            RailIcon(glyph: "search", on: false, help: "Search pages and actions (⌘K)") { model.paletteOpen = true }
                .padding(.bottom, 10)
            VStack(spacing: 4) {
                ForEach(Array(shown.enumerated()), id: \.element) { index, space in
                    let current = model.page.space == space
                    RailButton(glyph: space.glyph, label: space.title, active: current, hue: space.hue, tile: tile,
                               help: "\(space.title) (⌘\(index + 1))") {
                        // The current space again brings back a hidden sidebar.
                        if current, model.hasSidebar, model.sidebarHidden { model.toggleSidebar() } else { model.open(space) }
                    }
                }
            }
            .animation(Motion.spring(reduceMotion), value: model.page.space)
            TitlebarArea(doubleClick: .none).frame(maxHeight: .infinity)
            RailIcon(glyph: "privacy", on: model.privacy,
                     help: model.privacy ? "Privacy mode is on: addresses, names and paths are hidden (⇧⌘P)"
                                         : "Privacy mode: hide addresses, names and paths for demos (⇧⌘P)") {
                model.privacy.toggle()
            }
            .padding(.bottom, 6)
            RailButton(glyph: "settings", label: "Settings", active: false, hue: 0, tile: tile, help: "Settings (⌘,)") {
                WindowRouter.showSettings()
            }
            .padding(.bottom, 12)
        }
        .frame(width: 72)
        .onReceive(NotificationCenter.default.publisher(for: SpaceState.changed)) { _ in
            withAnimation(Motion.base) { shown = SpaceID.allCases.filter { SpaceState.isOn($0) } }
        }
    }
}

private struct RailButton: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let glyph: String
    let label: String
    let active: Bool
    let hue: Double
    let tile: Namespace.ID
    let help: String
    let action: () -> Void

    var body: some View {
        let place = palette.place(hue)
        Button(action: action) {
            VStack(spacing: 3) {
                NavIcon(glyph, filled: active, size: 20)
                    .foregroundStyle((active ? place : hovering ? palette.ink : palette.ink3).color)
                    .frame(width: 46, height: 30)
                    .background {
                        if active {
                            Capsule()
                                .fill(place.opacity(palette.dark ? 0.16 : 0.13).color)
                                .overlay(Capsule().strokeBorder(LinearGradient(
                                    colors: [place.opacity(0.42).color, place.opacity(0.06).color], startPoint: .top, endPoint: .bottom)))
                                .shadow(color: place.opacity(palette.dark ? 0.3 : 0.1).color, radius: 10, y: 3)
                                .matchedGeometryEffect(id: "tile", in: tile)
                        } else if hovering {
                            Capsule().fill(palette.hover.color)
                        }
                    }
                Text(label)
                    .font(.ui(.xxs, active ? .medium : .regular))
                    .foregroundStyle((active || hovering ? palette.ink : palette.ink3).color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: 68)
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(RailPress())
        .help(help)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
        .animation(Motion.fast, value: active)
    }
}

/// A rail tool without a label: search, privacy mode. Lit in the brand
/// colour while it is on.
private struct RailIcon: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let glyph: String
    let on: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            NavIcon(glyph, filled: on, size: 18)
                .foregroundStyle((on ? palette.brand : hovering ? palette.ink : palette.ink3).color)
                .frame(width: 46, height: 30)
                .background((on ? palette.brandSoft : hovering ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color,
                            in: .capsule)
                .contentShape(.rect)
        }
        .buttonStyle(RailPress())
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
        .animation(Motion.fast, value: on)
    }
}

private struct RailPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.96 : 1).animation(Motion.fast, value: configuration.isPressed)
    }
}
