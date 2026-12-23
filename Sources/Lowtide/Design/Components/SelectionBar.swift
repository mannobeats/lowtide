import SwiftUI

/// The floating bar under a multiple selection: how many (and `status`, e.g.
/// their size or what a running action is doing), what can be done with
/// them, and clear. A measured bar runs along its bottom edge while
/// `working`. Hidden while nothing is selected.
struct SelectionBar<Actions: View>: View {
    @Environment(\.palette) private var palette
    let count: Int
    let noun: String
    var plural: String?
    var status: String?
    var progress: Double?
    var working = false
    let clear: () -> Void
    @ViewBuilder var actions: Actions

    init(count: Int, noun: String, plural: String? = nil, status: String? = nil, progress: Double? = nil, working: Bool = false,
         clear: @escaping () -> Void, @ViewBuilder actions: () -> Actions) {
        self.count = count
        self.noun = noun
        self.plural = plural
        self.status = status
        self.progress = progress
        self.working = working
        self.clear = clear
        self.actions = actions()
    }

    var body: some View {
        if count > 0 {
            // One line where it fits. In a narrow column the actions get a
            // row of their own and share its width, so none is ever cut.
            ViewThatFits(in: .horizontal) {
                oneRow
                twoRows
            }
            .frame(maxWidth: 620)
            .overlay(alignment: .bottom) {
                if working {
                    Meter(value: progress ?? 0.04, height: 2).padding(.horizontal, Space.xl).padding(.bottom, 1)
                }
            }
            .overlaySurface(radius: Radius.xl)
            .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottom)))
        }
    }

    private var oneRow: some View {
        HStack(spacing: Space.md) {
            summary
            Spacer(minLength: Space.sm)
            HStack(spacing: Space.sm) { actions }.fixedSize()
            clearButton
        }
        .padding(.leading, Space.xl)
        .padding(.trailing, Space.sm)
        .frame(height: 48)
    }

    private var twoRows: some View {
        VStack(spacing: Space.sm) {
            HStack(spacing: Space.md) {
                summary
                Spacer(minLength: 0)
                clearButton
            }
            .padding(.leading, Space.sm)
            HStack(spacing: Space.sm) { actions }
                .environment(\.buttonsFillWidth, true)
        }
        .padding(.leading, Space.md)
        .padding(.trailing, Space.md)
        .padding(.top, 6)
        .padding(.bottom, Space.md)
    }

    private var summary: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text("\(LowtideFormat.count(count, noun, plural)) selected")
                .font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                .contentTransition(.numericText())
                .animation(Motion.base, value: count)
            if let status {
                Text(status.masked).font(.ui(.xs)).foregroundStyle(palette.ink3.color).truncationMode(.middle)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    private var clearButton: some View {
        IconButton("xmark", help: "Clear the selection (Esc)", action: clear)
            .keyboardShortcut(.cancelAction)
            .disabled(working)
    }
}

/// Buttons stretch to share their row (a selection bar in a narrow column).
extension EnvironmentValues {
    @Entry var buttonsFillWidth = false
}
