import SwiftUI

extension View {
    /// A group on the canvas: a face a hair lighter at the top and an edge
    /// that catches the light, no shadow. Lists, panes and cards.
    func card(radius: CGFloat = Radius.lg, padding: CGFloat? = nil) -> some View {
        modifier(CardModifier(radius: radius, padding: padding))
    }

    /// Floating layer (selection bars, toasts, ⌘K): Liquid Glass in the
    /// theme's overlay colour, so what's under it stays readable through it.
    func overlaySurface(radius: CGFloat = Radius.lg) -> some View {
        modifier(OverlayModifier(radius: radius))
    }

    /// Small controls over a canvas (the map's zoom, a floating dossier):
    /// clear glass in the canvas colour, no shadow.
    func flatSurface(radius: CGFloat = Radius.lg) -> some View {
        modifier(FlatSurfaceModifier(radius: radius))
    }

    /// A hairline under a view.
    func hairline(_ edge: Edge = .bottom) -> some View { modifier(HairlineModifier(edge: edge)) }
}

private struct CardModifier: ViewModifier {
    @Environment(\.palette) private var palette
    let radius: CGFloat
    let padding: CGFloat?
    func body(content: Content) -> some View {
        content
            .padding(padding ?? 0)
            .background(palette.face, in: .rect(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(palette.edge, lineWidth: 1).allowsHitTesting(false))
    }
}

private struct OverlayModifier: ViewModifier {
    @Environment(\.palette) private var palette
    let radius: CGFloat
    func body(content: Content) -> some View {
        content
            .glassEffect(.regular.tint(palette.overlay.opacity(palette.dark ? 0.86 : 0.7).color), in: .rect(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(palette.edge, lineWidth: 1).allowsHitTesting(false))
            .shadow(color: .black.opacity(palette.dark ? 0.34 : 0.12), radius: 22, y: 12)
    }
}

private struct FlatSurfaceModifier: ViewModifier {
    @Environment(\.palette) private var palette
    let radius: CGFloat
    func body(content: Content) -> some View {
        content
            .glassEffect(.regular.tint(palette.bg.opacity(0.6).color), in: .rect(cornerRadius: radius, style: .continuous))
    }
}

private struct HairlineModifier: ViewModifier {
    @Environment(\.palette) private var palette
    let edge: Edge
    func body(content: Content) -> some View {
        content.overlay(alignment: edge == .top ? .top : edge == .bottom ? .bottom : edge == .leading ? .leading : .trailing) {
            if edge == .top || edge == .bottom {
                Rectangle().fill(palette.line.color).frame(height: 1)
            } else {
                Rectangle().fill(palette.line.color).frame(width: 1)
            }
        }
    }
}

/// A titled group: a pane with a heading row and its content.
struct Pane<Content: View, Accessory: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String? = nil,
         @ViewBuilder accessory: () -> Accessory = { EmptyView() },
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text(title.masked).font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color)
                if let subtitle {
                    Text(subtitle.masked).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                }
                Spacer(minLength: Space.sm)
                accessory
            }
            .padding(.horizontal, Space.lg)
            .frame(minHeight: 44)
            content
        }
        .card()
    }
}

/// A thin rule between rows.
struct Hairline: View {
    @Environment(\.palette) private var palette
    var inset: CGFloat = 0
    var body: some View {
        Rectangle().fill(palette.line.color).frame(height: 1).padding(.leading, inset)
    }
}

/// A card that is itself a button: it lifts a point and its edge lights in
/// the space's hue under the pointer.
struct CardButtonStyle: ButtonStyle {
    var radius: CGFloat = Radius.lg
    func makeBody(configuration: Configuration) -> some View { CardButtonBody(configuration: configuration, radius: radius) }
}

private struct CardButtonBody: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let configuration: ButtonStyleConfiguration
    let radius: CGFloat

    var body: some View {
        let light = palette.place(hue)
        configuration.label
            .card(radius: radius)
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [light.opacity(0.6).color, light.opacity(0.1).color], startPoint: .top, endPoint: .bottom))
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .shadow(color: light.opacity(hovering ? (palette.dark ? 0.16 : 0.12) : 0).color, radius: 18, y: 8)
            .offset(y: hovering && !reduceMotion ? -1 : 0)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .contentShape(.rect(cornerRadius: radius))
            .onHover { hovering = $0 }
            .animation(Motion.spring, value: hovering)
            .animation(Motion.fast, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == CardButtonStyle {
    static var card: CardButtonStyle { CardButtonStyle() }
}
