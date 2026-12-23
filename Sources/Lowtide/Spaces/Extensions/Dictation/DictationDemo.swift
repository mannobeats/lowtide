import LowtideKit
import SwiftUI

/// The overlay as it looks in use, speaking a sentence to itself: what
/// Dictation is, without a paragraph about it. The real overlay, driven by
/// a script instead of a voice; still under Reduce Motion.
struct DictationDemo: View {
    /// Speaks while true; otherwise holds the moment before the words land.
    var playing = true
    var height: CGFloat = 216
    /// Clipped and edged as a card of its own; false inside another.
    var framed = true
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var model = HUDModel()
    @State private var typed = ""
    private let voice = LevelFeed()

    private static let sentences = [
        ("Let’s move the launch to Thursday and tell everyone today", "Mail"),
        ("Remind me to call the studio about the new monitors", "Reminders"),
        ("The second verse needs more space before the drums come in", "Notes"),
    ]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: framed ? Radius.lg : 0, style: .continuous)
        ZStack(alignment: .bottom) {
            page
            TimelineView(.animation(paused: !model.animating)) { context in
                HUDStack(frame: model.frame(at: context.date, level: voice.value, reduced: reduced),
                         palette: palette.dark ? .dark : .light, personal: false) { _ in }
            }
        }
        .frame(height: height)
        .background { StageLight(hue: hue) }
        .clipShape(shape)
        .overlay { if framed { shape.strokeBorder(palette.edge) } }
        .task(id: WindowVisibility.shared.mainVisible && playing) {
            if WindowVisibility.shared.mainVisible, playing, !reduced { await play() } else { await hold() }
        }
        .accessibilityElement()
        .accessibilityLabel("Dictation listening, showing the words, then typing them")
    }

    /// Where the words go: a line of text with its caret.
    private var page: some View {
        HStack(spacing: 1) {
            Text(typed).font(.ui(.base)).foregroundStyle(palette.ink.color)
            RoundedRectangle(cornerRadius: 1).fill(palette.brand.color).frame(width: 2, height: 18)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.xxl)
        .padding(.top, Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func play() async {
        func wait(_ seconds: Double) async -> Bool { (try? await Task.sleep(for: .seconds(seconds))) != nil }
        for turn in 0... {
            let (sentence, app) = Self.sentences[turn % Self.sentences.count]
            guard await wait(turn == 0 ? 0.5 : 1.2) else { return }
            typed = ""
            model.hear("")
            show(VoiceState(phase: .recording))
            let words = sentence.split(separator: " ")
            for (index, word) in words.enumerated() {
                // Each word swells and falls, as a voice does.
                for step in 0..<7 {
                    voice.value = 0.34 + 0.5 * sin(Double(step + 1) / 8 * .pi) * (0.7 + Double(word.count % 4) * 0.1)
                    guard await wait(0.034) else { return }
                }
                if index % 2 == 1 || index == words.count - 1 { model.hear(words.prefix(index + 1).joined(separator: " ")) }
            }
            voice.value = 0
            guard await wait(0.5) else { return }
            show(VoiceState(phase: .transcribing))
            guard await wait(0.7) else { return }
            typed = sentence + "."
            show(VoiceState(phase: .done, method: "paste", app: app))
            guard await wait(1.7) else { return }
            show(.idle)
            guard await wait(0.9) else { return }
            model.reset()
        }
    }

    /// One still frame: listening, with the words above it.
    private func hold() async {
        typed = ""
        voice.value = 0.55
        model.hear(Self.sentences[0].0)
        show(VoiceState(phase: .recording))
        guard (try? await Task.sleep(for: .seconds(0.8))) != nil else { return }
        model.animating = false
    }

    private func show(_ state: VoiceState) {
        model.apply(state)
        _ = model.room(on: 640)
    }
}

/// The light behind a demo: the space's hue from the top left, a neighbor
/// from the other corner.
struct StageLight: View {
    @Environment(\.palette) private var palette
    let hue: Double

    var body: some View {
        LinearGradient(colors: [palette.hueTint(hue).opacity(palette.dark ? 0.2 : 0.16).color,
                                palette.hueTint(hue + 40).opacity(palette.dark ? 0.07 : 0.06).color],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
