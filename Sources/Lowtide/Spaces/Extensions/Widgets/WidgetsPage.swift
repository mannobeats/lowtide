import LowtideKit
import SwiftUI

/// Extensions → Menu bar widgets: the menu bar itself, larger than life.
/// Drag a widget to move it, click one to change how it looks, add more
/// from the shelf below. Everything shown is live.
struct WidgetsPage: View {
    @Environment(\.palette) private var palette
    private var store = WidgetsStore.shared
    private var model = SystemModel.shared
    @State private var barDark: Bool?
    @State private var selection: String?

    var body: some View {
        // Read each second through the model, so the previews are live.
        let readings = WidgetReadings(samples: model.samples, detail: model.detail)
        PageScaffold(maxWidth: 820) {
            PageHero(title, detail: "CPU, memory, network and more, always in view. Click them for the details.", art: "widgets") {
                if store.enabled {
                    Button("Turn Off") { store.setEnabled(false) }.buttonStyle(.secondary)
                } else {
                    Button("Turn On") { store.setEnabled(true) }.buttonStyle(.primary)
                }
            }
        } content: {
            MenuBarStage(readings: readings, dark: Binding(get: { barDark ?? palette.dark }, set: { barDark = $0 }), selection: $selection)
            if let widget = store.widgets.first(where: { $0.id == selection }) ?? store.widgets.first {
                Inspector(widget: widget, readings: readings, selection: $selection)
            }
            Shelf(readings: readings, loaded: readings.hardwareKnown) { selection = $0 }
        }
        .systemFeed("page.widgets")
    }

    private var title: String {
        guard store.enabled else { return "Menu bar widgets are off" }
        return store.widgets.isEmpty ? "No widgets in the menu bar" : "\(LowtideFormat.count(store.widgets.count, "widget")) in the menu bar"
    }
}

/// The top of a desktop, with the widgets where they sit in the menu bar.
private struct MenuBarStage: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    private var store = WidgetsStore.shared
    let readings: WidgetReadings
    @Binding var dark: Bool
    @Binding var selection: String?
    @State private var dragged: String?

    init(readings: WidgetReadings, dark: Binding<Bool>, selection: Binding<String?>) {
        self.readings = readings
        _dark = dark
        _selection = selection
    }

    private static let zoom: CGFloat = 1.5
    private static let gap = WidgetLayout.gap * MenuBarStage.zoom

    var body: some View {
        VStack(spacing: 0) {
            desktop
            HStack(spacing: Space.md) {
                Text("Color").font(.ui(.sm)).foregroundStyle(palette.ink2.color)
                Segmented(Binding(get: { store.color }, set: { store.color = $0 }), WidgetColor.allCases.map { ($0, $0.label) })
                    .help(store.color.hint)
                Spacer(minLength: Space.md)
                Segmented($dark, [(true, "Dark bar"), (false, "Light bar")])
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 52)
        }
        .card(radius: Radius.xl)
    }

    private var desktop: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.lg) {
                HStack(spacing: Space.lg) {
                    Image(systemName: "apple.logo")
                    Text("Finder").fontWeight(.semibold)
                    Text("File")
                    Text("Edit")
                }
                .font(.ui(.lg)).lineLimit(1).fixedSize()
                .layoutPriority(-1)
                .frame(minWidth: 0, alignment: .leading)
                .clipped()
                .accessibilityHidden(true)
                Spacer(minLength: 0)
                strip
                Image(nsImage: Logo.menuBar).scaleEffect(Self.zoom)
                    .help("Lowtide's own icon")
                Text(Date.now, style: .time).font(.ui(.lg)).monospacedDigit().lineLimit(1).fixedSize()
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 40)
            .background(.bar)
            .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 1) }
            Spacer(minLength: 0)
            Text(store.widgets.isEmpty ? "Add a widget below" : "Click a widget to change it, drag it to move it")
                .font(.ui(.xs)).foregroundStyle(.secondary)
                .padding(.bottom, Space.md)
        }
        .foregroundStyle(.primary)
        .frame(height: 132)
        .background(LinearGradient(colors: [palette.hueTint(hue + 30).mixed(with: dark ? palette.terminal : palette.bg, dark ? 0.20 : 0.30).color,
                                            palette.hueTint(hue - 60).mixed(with: dark ? palette.terminal : palette.bg, dark ? 0.32 : 0.42).color],
                                   startPoint: .topTrailing, endPoint: .bottomLeading))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: Radius.xl, topTrailingRadius: Radius.xl, style: .continuous))
        .environment(\.colorScheme, dark ? .dark : .light)
    }

    private var strip: some View {
        HStack(spacing: 0) {
            ForEach(Array(store.widgets.enumerated()), id: \.element.id) { index, widget in
                let bitmap = WidgetDrawing.bitmap(widget, color: widget.color ?? store.color, readings: readings, dark: dark, scale: 3)
                Button { selection = widget.id } label: {
                    Group {
                        if let bitmap {
                            WidgetGlyph(bitmap: bitmap, zoom: Self.zoom)
                        } else {
                            Image(systemName: "slash.circle").font(.ui(.lg)).help("This Mac has no \(widget.metric.label.lowercased())")
                        }
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, Self.gap / 2)
                    .frame(height: 34)
                    .background((selected == widget.id ? palette.brand.opacity(0.28) : palette.brand.opacity(0)).color,
                                in: .rect(cornerRadius: Radius.sm, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .opacity(dragged == widget.id ? 0.4 : 1)
                .onDrag {
                    dragged = widget.id
                    selection = widget.id
                    return NSItemProvider(object: widget.id as NSString)
                }
                .onDrop(of: [.plainText], delegate: Reorder(target: widget.id, index: index, dragged: $dragged))
                .contextMenu {
                    Button("Move Left") { store.move(widget.id, to: index - 1) }.disabled(index == 0)
                    Button("Move Right") { store.move(widget.id, to: index + 1) }.disabled(index == store.widgets.count - 1)
                    Divider()
                    Button("Remove", role: .destructive) { store.remove(widget.id) }
                }
                .accessibilityLabel(widget.metric.label)
                .accessibilityAddTraits(selected == widget.id ? .isSelected : [])
                .accessibilityAction(named: "Move Left") { store.move(widget.id, to: index - 1) }
                .accessibilityAction(named: "Move Right") { store.move(widget.id, to: index + 1) }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The widgets in the menu bar")
    }

    private var selected: String? {
        store.widgets.contains { $0.id == selection } ? selection : store.widgets.first?.id
    }

    /// Moves the dragged widget into place as it passes over others.
    private struct Reorder: DropDelegate {
        let target: String
        let index: Int
        @Binding var dragged: String?

        func dropEntered(info: DropInfo) {
            guard let dragged, dragged != target else { return }
            withAnimation(Motion.spring) { WidgetsStore.shared.move(dragged, to: index) }
        }

        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

        func performDrop(info: DropInfo) -> Bool {
            dragged = nil
            return true
        }
    }
}

/// One widget: each way it can look, drawn live, its color and its place.
private struct Inspector: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store = WidgetsStore.shared
    let widget: WidgetSpec
    let readings: WidgetReadings
    @Binding var selection: String?

    init(widget: WidgetSpec, readings: WidgetReadings, selection: Binding<String?>) {
        self.widget = widget
        self.readings = readings
        _selection = selection
    }

    private var index: Int { store.widgets.firstIndex { $0.id == widget.id } ?? 0 }

    var body: some View {
        Pane(widget.metric.label) {
            HStack(spacing: Space.xs) {
                IconButton("chevron.left", help: "Move left") { move(-1) }.disabled(index == 0)
                IconButton("chevron.right", help: "Move right") { move(1) }.disabled(index >= store.widgets.count - 1)
                IconButton("trash", help: "Remove \(widget.metric.label)") {
                    withAnimation(Motion.spring(reduceMotion)) {
                        let next = store.widgets.indices.contains(index + 1) ? store.widgets[index + 1].id : nil
                        store.remove(widget.id)
                        selection = next
                    }
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(spacing: Space.sm) {
                    ForEach(widget.metric.styles, id: \.self) { style in
                        StyleTile(spec: WidgetSpec(id: widget.id, metric: widget.metric, style: style), style: style,
                                  color: widget.color ?? store.color, readings: readings, on: widget.style == style) {
                            store.setStyle(widget.id, style)
                        }
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: Space.md) {
                    Text("Its color").font(.ui(.sm)).foregroundStyle(palette.ink2.color)
                    Segmented(Binding(get: { widget.color }, set: { store.setColor(widget.id, $0) }),
                              [(WidgetColor?.none, "Like the rest")] + WidgetColor.allCases.map { (WidgetColor?.some($0), $0.label) })
                }
            }
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.lg)
        }
    }

    private func move(_ by: Int) {
        withAnimation(Motion.spring(reduceMotion)) {
            selection = widget.id
            store.move(widget.id, to: index + by)
        }
    }
}

private struct StyleTile: View {
    @Environment(\.palette) private var palette
    let spec: WidgetSpec
    let style: WidgetStyle
    let color: WidgetColor
    let readings: WidgetReadings
    let on: Bool
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            VStack(spacing: Space.sm) {
                WidgetGlyph(bitmap: WidgetDrawing.bitmap(spec, color: color, readings: readings, dark: palette.dark, scale: 3), zoom: 1.4)
                    .foregroundStyle(palette.ink.color)
                    .frame(height: 28)
                Text(style.label).font(.ui(.xs)).foregroundStyle((on ? palette.ink : palette.ink3).color)
            }
            .padding(.vertical, 10)
            .frame(minWidth: 84, maxWidth: 124)
            .background((on ? palette.selectedBrand : hovering ? palette.hover : palette.fill.opacity(0.6)).color,
                        in: .rect(cornerRadius: Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(on ? palette.brand.color : .clear, lineWidth: 1.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityLabel(style.label)
    }
}

/// Everything that can be added, each showing what it would say now.
private struct Shelf: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store = WidgetsStore.shared
    let readings: WidgetReadings
    let loaded: Bool
    let added: (String) -> Void

    init(readings: WidgetReadings, loaded: Bool, added: @escaping (String) -> Void) {
        self.readings = readings
        self.loaded = loaded
        self.added = added
    }

    var body: some View {
        // Once read, a metric this Mac lacks (no battery, no fans) drops out.
        let items = WidgetMetric.allCases.compactMap { metric -> (WidgetMetric, WidgetBitmap?)? in
            let spec = WidgetSpec(id: "shelf-\(metric.rawValue)", metric: metric, style: metric.styles[0])
            let bitmap = WidgetDrawing.bitmap(spec, color: store.color, readings: readings, dark: palette.dark)
            return loaded && bitmap == nil ? nil : (metric, bitmap)
        }
        VStack(alignment: .leading, spacing: Space.sm) {
            GroupHeading("Add")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Space.sm)], spacing: Space.sm) {
                ForEach(items, id: \.0) { metric, bitmap in
                    ShelfTile(metric: metric, bitmap: bitmap, shown: store.widgets.contains { $0.metric == metric }) {
                        withAnimation(Motion.spring(reduceMotion)) { store.add(metric) }
                        if let id = store.widgets.last?.id { added(id) }
                    }
                }
            }
        }
    }
}

private struct ShelfTile: View {
    @Environment(\.palette) private var palette
    let metric: WidgetMetric
    let bitmap: WidgetBitmap?
    let shown: Bool
    let add: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: add) {
            VStack(alignment: .leading, spacing: Space.md) {
                WidgetGlyph(bitmap: bitmap).foregroundStyle(palette.ink.color).frame(height: 20, alignment: .leading)
                HStack {
                    Text(metric.label).font(.ui(.sm)).foregroundStyle(palette.ink.color).lineLimit(1)
                    Spacer()
                    Image(systemName: shown && !hovering ? "checkmark" : "plus").font(.ui(.xs, .medium))
                        .foregroundStyle((hovering ? palette.brand : palette.ink3).color)
                }
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.card)
        .onHover { hovering = $0 }
        .help(shown ? "Add another" : "Add \(metric.label)")
        .accessibilityLabel(shown ? "Add another \(metric.label) widget" : "Add \(metric.label)")
    }
}
