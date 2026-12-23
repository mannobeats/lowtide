import SwiftUI

/// What a page shows before there is data: one object (the space's hero art,
/// or a symbol on a lit tile), what's missing in a few words, one line of why,
/// the one thing to do. One picture, never two.
struct EmptyState<Action: View>: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let symbol: String?
    let art: String?
    let title: String
    var message: String?
    @ViewBuilder var action: Action

    init(_ title: String, symbol: String, message: String? = nil, @ViewBuilder action: () -> Action = { EmptyView() }) {
        self.title = title
        self.symbol = symbol
        self.art = nil
        self.message = message
        self.action = action()
    }

    init(_ title: String, art: String, message: String? = nil, @ViewBuilder action: () -> Action = { EmptyView() }) {
        self.title = title
        self.symbol = nil
        self.art = art
        self.message = message
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 0) {
            picture.padding(.bottom, Space.lg)
            Text(title.masked).font(.ui(.lg, .semibold)).tracking(-0.2).foregroundStyle(palette.ink.color)
                .multilineTextAlignment(.center)
            if let message {
                Text(message.masked).font(.ui(.sm)).foregroundStyle(palette.ink3.color).lineSpacing(2)
                    .multilineTextAlignment(.center).frame(maxWidth: 360).padding(.top, 6)
            }
            HStack(spacing: Space.sm) { action }.padding(.top, Space.xl)
        }
        .padding(Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var picture: some View {
        let light = palette.hueTint(hue)
        if let art {
            HeroArt(art, size: 104).shadow(color: light.opacity(palette.dark ? 0.3 : 0.14).color, radius: 34, y: 12)
        } else if let symbol {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(palette.place(hue).color)
                .frame(width: 60, height: 60)
                .background(palette.face, in: .rect(cornerRadius: Radius.sheet, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).strokeBorder(palette.edge))
                .shadow(color: light.opacity(palette.dark ? 0.22 : 0.1).color, radius: 30, y: 10)
        }
    }
}

/// Lines where rows will be, with light passing over them: a list that is
/// being read, at the size it will have.
struct SkeletonRows: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var count = 6
    var rowHeight: CGFloat = 48

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { row in
                HStack(spacing: Space.md) {
                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous).frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().frame(width: [150, 110, 180, 130][row % 4], height: 9)
                        Capsule().frame(width: [90, 130, 70, 110][row % 4], height: 7).opacity(0.6)
                    }
                    Spacer()
                    Capsule().frame(width: 48, height: 9)
                }
                .padding(.horizontal, Space.lg)
                .frame(height: rowHeight)
                .opacity(1 - Double(row) / Double(count + 1))
            }
        }
        .foregroundStyle(palette.fill.color)
        .overlay {
            if !reduceMotion {
                Shimmer(color: palette.ink.opacity(0.05)).allowsHitTesting(false)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading")
    }
}

/// The light passing over a skeleton. The window server moves it: driven by
/// SwiftUI it cost a quarter of a core, even under other windows.
private struct Shimmer: NSViewRepresentable {
    let color: ColorValue

    func makeNSView(context: Context) -> ShimmerView { ShimmerView() }
    func updateNSView(_ view: ShimmerView, context: Context) {
        let clear = color.opacity(0).nsColor.cgColor
        view.light.colors = [clear, color.nsColor.cgColor, clear]
    }

    final class ShimmerView: NSView {
        let light = CAGradientLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            light.startPoint = CGPoint(x: 0, y: 0.5)
            light.endPoint = CGPoint(x: 1, y: 0.5)
            layer?.addSublayer(light)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let width = bounds.width / 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            light.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
            CATransaction.commit()
            let pass = CABasicAnimation(keyPath: "transform.translation.x")
            pass.fromValue = 0
            pass.toValue = bounds.width + width
            pass.duration = 1.5
            pass.repeatCount = .infinity
            pass.isRemovedOnCompletion = false
            light.add(pass, forKey: "pass")
        }
    }
}

/// A scan in progress: what's being looked at, how far along.
struct ScanningState: View {
    @Environment(\.palette) private var palette
    let title: String
    var detail: String?
    var progress: Double?

    var body: some View {
        VStack(spacing: Space.md) {
            if let progress {
                ProgressView(value: progress).progressViewStyle(.linear).frame(width: 220).tint(palette.brand.color)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(title).font(.ui(.sm, .medium)).foregroundStyle(palette.ink2.color)
            if let detail {
                Text(detail.masked).font(.mono(.xxs)).foregroundStyle(palette.ink3.color).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 420)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// An error in place of content, with a retry.
struct ErrorState: View {
    @Environment(\.palette) private var palette
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        EmptyState("Something went wrong", symbol: "exclamationmark.triangle", message: message) {
            if let retry { Button("Try Again", action: retry).buttonStyle(.secondary) }
        }
    }
}
