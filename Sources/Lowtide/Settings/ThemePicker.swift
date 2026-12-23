import LowtideKit
import SwiftUI

/// Every theme as a small window of itself. In Settings and in setup.
struct ThemePicker: View {
    @Bindable private var themes = ThemeStore.shared

    var body: some View {
        let known = Dictionary(uniqueKeysWithValues: themes.themes.compactMap { theme in Palette(theme).map { (theme.id, $0) } })
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.md), count: 4), alignment: .leading, spacing: Space.md) {
            ThemeSwatch(name: "Automatic", palette: known["paper"] ?? .fallback, dark: known["situation"] ?? .fallback,
                        selected: themes.choice == ThemeStore.automatic) { pick(ThemeStore.automatic) }
            ForEach(themes.themes) { theme in
                if let palette = known[theme.id] {
                    ThemeSwatch(name: theme.name, palette: palette, selected: themes.choice == theme.id) { pick(theme.id) }
                }
            }
        }
    }

    private func pick(_ id: String) { withAnimation(Motion.base) { themes.choice = id } }
}

private struct ThemeSwatch: View {
    @Environment(\.palette) private var current
    let name: String
    let palette: Palette
    /// Automatic shows both halves: light by day, dark by night.
    var dark: Palette?
    let selected: Bool
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        Button(action: pick) {
            VStack(spacing: 6) {
                ZStack {
                    window(palette)
                    if let dark {
                        window(dark).mask(alignment: .trailing) { GeometryReader { geo in
                            Rectangle().frame(width: geo.size.width / 2).offset(x: geo.size.width / 2)
                        } }
                    }
                }
                .frame(height: 68)
                .clipShape(shape)
                .overlay { shape.strokeBorder((selected ? current.brand : hovering ? current.lineStrong : current.line).color, lineWidth: selected ? 2 : 1) }
                Text(name).font(.ui(.xs)).foregroundStyle((selected ? current.ink : current.ink3).color).lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A rail, a card, a title and a button, in the theme's own colors.
    private func window(_ p: Palette) -> some View {
        HStack(spacing: 5) {
            VStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { Circle().fill(($0 == 0 ? p.brand : p.ink4).color).frame(width: 5, height: 5) }
                Spacer(minLength: 0)
            }
            .padding(.top, 9)
            .frame(width: 14)
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(p.ink.color).frame(width: 38, height: 5)
                Capsule().fill(p.ink3.color).frame(width: 54, height: 4)
                Spacer(minLength: 0)
                Capsule().fill(p.brand.color).frame(width: 26, height: 8)
            }
            .padding(Space.sm)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(p.bg.color, in: .rect(cornerRadius: Radius.sm, style: .continuous))
        }
        .padding(5)
        .background(p.panel.color)
    }
}
