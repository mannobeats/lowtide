import AppKit
import LowtideKit
import SwiftUI

/// Package managers' and runtimes' marks (`Resources/sources/<name>.svg`,
/// Tabler brand marks), drawn as template images.
enum SourceMarks {
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage {
        if let hit = cache[name] { return hit }
        let url = AppResources.url("sources/\(name).svg")
        let image = (try? Data(contentsOf: url)).flatMap(NSImage.init(data:))
            ?? (name == "package" ? NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)! : image("package"))
        image.isTemplate = true
        cache[name] = image
        return image
    }
}

/// The outlined square a mark sits in at the start of a row or a header.
struct SourceTile: View {
    @Environment(\.palette) private var palette
    let mark: String
    var size: CGFloat = 32
    var tone: Tone = .neutral

    var body: some View {
        Image(nsImage: SourceMarks.image(mark))
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size / 2, height: size / 2)
            .foregroundStyle((tone == .neutral ? palette.ink2 : tone.color(palette)).color)
            .frame(width: size, height: size)
            .background((tone == .neutral ? palette.fill : tone.soft(palette)).color, in: .rect(cornerRadius: size > 36 ? Radius.md : Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: size > 36 ? Radius.md : Radius.sm).strokeBorder(palette.line.color))
            .accessibilityHidden(true)
    }
}

/// The mark for an inventory item: its manager's, or an app or terminal.
extension InventoryItem {
    var mark: String {
        switch itemType {
        case .app: "app-window"
        case .cli: sourceID == "standalone" ? "terminal" : (ToolchainModel.shared.info(sourceID)?.icon ?? "terminal")
        case .package: ToolchainModel.shared.info(sourceID)?.icon ?? "package"
        }
    }
}

/// Hover fill for rows people click.
struct ToolRowHover: ViewModifier {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    var selected = false

    func body(content: Content) -> some View {
        content
            .background((selected ? palette.selected : hovering ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color)
            .onHover { hovering = $0 }
            .animation(Motion.fast, value: hovering)
    }
}

extension View {
    func toolRowHover(selected: Bool = false) -> some View { modifier(ToolRowHover(selected: selected)) }
}

enum ToolClipboard {
    static func copy(_ text: String, what: String) {
        Files.copy(text)
        Toasts.shared.show("\(what) copied")
    }
}

/// A mono line people copy: a path, a command.
struct ToolCommandLine: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let text: String
    var what = "Command"
    var symbol = "terminal"

    var body: some View {
        Button { ToolClipboard.copy(text, what: what) } label: {
            HStack(spacing: Space.sm) {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(palette.ink3.color)
                Text(text).font(.mono(.xs)).foregroundStyle(palette.ink.color).lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "doc.on.doc").font(.system(size: 11)).foregroundStyle(palette.ink4.color)
                    .opacity(hovering ? 1 : 0)
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, 7)
            .background((hovering ? palette.hover : palette.fill).color, in: .rect(cornerRadius: Radius.md))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Copy \(what.lowercased())")
        .contextMenu { Button("Copy") { ToolClipboard.copy(text, what: what) } }
    }
}

/// What happened lately, newest first. Packages updated together are one line.
struct RecentToolActivity: View {
    @Environment(\.palette) private var palette
    let batches: [ActivityBatch]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(batches.prefix(6)) { batch in
                Hairline(inset: Space.lg + 32)
                HStack(spacing: Space.md) {
                    Image(systemName: Self.symbol(batch)).font(.system(size: 12, weight: .medium))
                        .foregroundStyle((batch.succeeded ? palette.ink3 : palette.bad).color)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    Text(batch.title).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1).layoutPriority(1)
                    if let detail = batch.detail {
                        Text(detail).font(batch.entries.count == 1 ? .mono(.xs) : .ui(.xs)).foregroundStyle(palette.ink3.color)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: Space.sm)
                    Text(batch.sourceName).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                    Text(LowtideFormat.ago(batch.at)).font(.ui(.xs)).foregroundStyle(palette.ink4.color).monospacedDigit()
                        .frame(width: 84, alignment: .trailing)
                        .help(batch.at.formatted(date: .abbreviated, time: .shortened))
                }
                .padding(.horizontal, Space.lg)
                .frame(height: 38)
                .help((batch.entries[0].detail ?? "").masked)
                .accessibilityElement(children: .combine)
            }
        }
    }

    static func symbol(_ batch: ActivityBatch) -> String {
        guard batch.succeeded else { return "exclamationmark.circle" }
        return switch batch.action.lowercased() {
        case "update": "arrow.up.circle"
        case "uninstall", "remove": "trash"
        case "install": "plus.circle"
        default: "checkmark.circle"
        }
    }
}

/// Every package of a manager as a cell, the ones behind first and lit.
/// One drawing, however many there are.
struct PackageCells: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let packages: [ToolPackage]
    @Binding var hovered: ToolPackage?

    var body: some View {
        CellLayout(count: packages.count) {
            Canvas { context, size in
                let columns = CellLayout.columns(size.width)
                let quiet = palette.hueTint(hue).opacity(palette.dark ? 0.26 : 0.32).color
                let unknown = palette.lineStrong.color
                for (index, package) in packages.enumerated() {
                    let rect = CellLayout.rect(index, columns: columns)
                    let color = package.needsUpdate ? palette.warn.color : !package.checked ? unknown : quiet
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
                    if package.id == hovered?.id {
                        context.stroke(Path(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 3), with: .color(palette.ink.color), lineWidth: 1.5)
                    }
                }
            }
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = package(at: point)
                case .ended: hovered = nil
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
        .accessibilityHidden(true)
    }

    @State private var width: CGFloat = 0

    private func package(at point: CGPoint) -> ToolPackage? {
        let columns = CellLayout.columns(width)
        let column = Int(point.x / CellLayout.step), row = Int(point.y / CellLayout.step)
        guard column >= 0, row >= 0, column < columns else { return nil }
        let index = row * columns + column
        return packages.indices.contains(index) ? packages[index] : nil
    }
}

/// As tall as `count` cells need at the width it gets.
nonisolated struct CellLayout: Layout {
    let count: Int
    static let side: CGFloat = 9
    static let step: CGFloat = 12

    /// SwiftUI also asks with no width, zero and infinity: endless room is one row.
    static func columns(_ width: CGFloat) -> Int {
        guard width.isFinite else { return width == .infinity ? 1 << 20 : 1 }
        return max(1, Int(min(width, 1e6) + step - side) / Int(step))
    }
    static func rect(_ index: Int, columns: Int) -> CGRect {
        CGRect(x: CGFloat(index % columns) * step + 1.5, y: CGFloat(index / columns) * step + 1.5, width: side, height: side)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 240, height: 0)).width
        guard width > 0 else { return CGSize(width: 0, height: Self.step + 1) }
        let columns = Self.columns(width)
        return CGSize(width: width, height: CGFloat((max(count, 1) + columns - 1) / columns) * Self.step + 1)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0 else { return }
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
