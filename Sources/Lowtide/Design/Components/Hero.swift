import SwiftUI

/// The top of a space: its glass object on the left, the answer in one
/// sentence, a line of detail and the one action. The art takes the space's
/// hue. Short windows get a compact hero so the list under it keeps room.
struct PageHero<Actions: View>: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let art: String
    let title: String
    var detail: String?
    @ViewBuilder var actions: Actions

    init(_ title: String, detail: String? = nil, art: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.art = art
        self.actions = actions()
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            layout(compact: false)
            layout(compact: true)
        }
        .animation(Motion.base, value: title)
    }

    private func layout(compact: Bool) -> some View {
        HStack(alignment: .center, spacing: compact ? Space.lg : Space.page) {
            HeroArt(art, size: compact ? 60 : 96)
                .shadow(color: palette.hueTint(hue).opacity(palette.dark ? 0.28 : 0.14).color, radius: 28, y: 10)
            VStack(alignment: .leading, spacing: 0) {
                Text(title.masked)
                    .font(.title(compact ? .xl : .xxl))
                    .tracking(-0.5)
                    .foregroundStyle(palette.ink.color)
                    .contentTransition(.numericText())
                    .lineLimit(2)
                if let detail {
                    Text(detail.masked).font(.ui(.sm)).foregroundStyle(palette.ink3.color).lineLimit(2).padding(.top, 6)
                }
                HStack(spacing: Space.sm) { actions }.padding(.top, compact ? 10 : Space.lg)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, compact ? 0 : Space.sm)
    }
}

/// The masthead a page without a hero shares: the title, one line of meta,
/// views under it, and the page's one action on the right.
struct PageHeader<Action: View, Tabs: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    var description: String?
    /// One row (title, its line of facts, the action) for pages that are
    /// mostly a live list: the rows start right under it.
    var compact = false
    @ViewBuilder var tabs: Tabs
    @ViewBuilder var action: Action

    init(_ title: String, description: String? = nil, compact: Bool = false,
         @ViewBuilder tabs: () -> Tabs = { EmptyView() },
         @ViewBuilder action: () -> Action = { EmptyView() }) {
        self.title = title
        self.description = description
        self.compact = compact
        self.tabs = tabs()
        self.action = action()
    }

    var body: some View {
        if compact { row } else { masthead }
    }

    private var row: some View {
        HStack(alignment: .center, spacing: Space.md) {
            Text(title).font(.title(.lg)).tracking(-0.2).foregroundStyle(palette.ink.color).fixedSize()
            if let description {
                Text(description.masked).font(.ui(.sm)).foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.tail)
                    .help(description.masked)
            }
            Spacer(minLength: Space.md)
            HStack(spacing: 6) { action }.fixedSize()
        }
        .frame(minHeight: 32)
        .padding(.horizontal, Space.page + 4)
        .padding(.top, Space.md)
        .padding(.bottom, Space.sm)
    }

    private var masthead: some View {
        HStack(alignment: .bottom, spacing: Space.lg) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title(.xl)).tracking(-0.2).foregroundStyle(palette.ink.color)
                if let description {
                    Text(description.masked).font(.ui(.sm)).foregroundStyle(palette.ink3.color).frame(maxWidth: 640, alignment: .leading)
                }
                tabs.padding(.top, 8)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) { action }
        }
        .padding(.horizontal, Space.page + 4)
        .padding(.top, Space.page)
        .padding(.bottom, Space.lg)
    }
}

/// Each space's hue, set by the shell: its wash and its hero's rim light.
extension EnvironmentValues {
    @Entry var spaceHue: Double = 195
}

/// The space's light on the canvas: a pool of its hue behind the hero and a
/// neighbouring hue fading in from the far corner, under a grain so fine it
/// only reads as material (and keeps dark gradients from banding).
struct SpaceWash: View {
    @Environment(\.palette) private var palette
    let hue: Double

    var body: some View {
        ZStack {
            EllipticalGradient(colors: [palette.wash(hue: hue).color, palette.wash(hue: hue).opacity(0).color],
                               center: UnitPoint(x: 0.12, y: -0.05), startRadiusFraction: 0, endRadiusFraction: 0.75)
            EllipticalGradient(colors: [palette.wash(hue: hue + 38).opacity(0.6).color, palette.wash(hue: hue + 38).opacity(0).color],
                               center: UnitPoint(x: 1.02, y: -0.15), startRadiusFraction: 0, endRadiusFraction: 0.62)
        }
        .frame(height: 460)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay { Grain() }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.5), value: hue)
        .accessibilityHidden(true)
    }
}

/// A still, tiled film grain, drawn once.
struct Grain: View {
    @Environment(\.palette) private var palette
    var body: some View {
        Image(nsImage: Self.tile)
            .resizable(resizingMode: .tile)
            .opacity(palette.dark ? 0.018 : 0.025)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private static let tile: NSImage = {
        let side = 256
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let pixels = context.data!.bindMemory(to: UInt8.self, capacity: side * side * 4)
        for i in 0..<(side * side) {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            let v = UInt8(truncatingIfNeeded: state >> 32)
            pixels[i * 4] = v; pixels[i * 4 + 1] = v; pixels[i * 4 + 2] = v; pixels[i * 4 + 3] = 255
        }
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: side / 2, height: side / 2))
    }()
}
