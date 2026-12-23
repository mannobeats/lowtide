import LowtideKit
import SwiftUI

/// What dictating has been worth: the typing it saved, and the month.
struct DictationSummary: View {
    @Environment(\.palette) private var palette
    let stats: DictationStats

    var body: some View {
        let today = DictationStats.today()
        let all = stats.total()
        VStack(alignment: .leading, spacing: Space.xl) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xxl) {
                figure(spokenDuration(stats.saved), "saved over typing")
                    .help("Against typing at \(Int(DictationStats.typingWPM)) words a minute")
                figure(all.words.formatted(), all.words == 1 ? "word" : "words")
                figure(stats.pace.formatted(), "words a minute")
                Spacer(minLength: 0)
                figure(stats.total(from: today).words.formatted(), "today")
            }
            Strip(days: stats.strip(today: today)).privacyBlur()
        }
        .padding(Space.xl)
        .card()
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title(.xl)).monospacedDigit().foregroundStyle(palette.ink.color).contentTransition(.numericText())
                .privacyBlur()
            Text(label).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// Extensions › Dictation › the details of the counts, never the words.
struct DictationStatsSection: View {
    @Environment(\.palette) private var palette
    private var dictation = Dictation.shared

    var body: some View {
        let stats = dictation.stats
        let apps = stats.topApps()
        if let most = apps.first?.count, most > 0 {
            HStack(alignment: .top, spacing: Space.md) {
                Pane("Dictated into") {
                    VStack(spacing: Space.sm) {
                        ForEach(apps, id: \.app) { item in
                            HStack(spacing: Space.md) {
                                Text(item.app).font(.ui(.xs)).foregroundStyle(palette.ink2.color).lineLimit(1)
                                    .frame(width: 112, alignment: .leading)
                                    .privacyBlur()
                                Meter(value: Double(item.count) / Double(most))
                                Text(item.count.formatted()).font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color)
                                    .frame(width: 36, alignment: .trailing)
                                    .privacyBlur()
                            }
                        }
                    }
                    .padding(.horizontal, Space.lg)
                    .padding(.bottom, Space.lg)
                }
                if !stats.speeds.isEmpty {
                    Pane("Speed") {
                        VStack(spacing: Space.sm) {
                            ForEach(stats.speeds, id: \.model) { speed in
                                HStack(spacing: Space.md) {
                                    Text(VoiceModelInfo.named(speed.model)?.name ?? (speed.model.isEmpty ? "Unknown" : speed.model))
                                        .foregroundStyle(palette.ink2.color).lineLimit(1)
                                    Spacer(minLength: Space.md)
                                    Text("\(speed.ratio.formatted(.number.precision(.fractionLength(0...1))))× real time")
                                        .monospacedDigit().foregroundStyle(palette.ink3.color)
                                }
                                .font(.ui(.xs))
                            }
                        }
                        .padding(.horizontal, Space.lg)
                        .padding(.bottom, Space.lg)
                    }
                    .frame(maxWidth: 280)
                }
            }
        }
    }
}

/// Words a day for the last month, today at the right.
private struct Strip: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let days: [(day: Int, words: Int)]

    var body: some View {
        let most = max(1, days.map(\.words).max() ?? 1)
        VStack(spacing: Space.xs) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(days, id: \.day) { day in
                    let ratio = Double(day.words) / Double(most)
                    RoundedRectangle(cornerRadius: 2)
                        .fill((day.words > 0 ? palette.place(hue) : palette.lineStrong).color)
                        .frame(height: day.words > 0 ? max(4, 48 * ratio) : 2)
                        .frame(maxWidth: .infinity)
                        .help("\(Self.label(day.day)): \(LowtideFormat.count(day.words, "word"))")
                }
            }
            .frame(height: 48, alignment: .bottom)
            .accessibilityHidden(true)
            HStack {
                Text(days.first.map { Self.label($0.day) } ?? "")
                Spacer()
                Text("Today")
            }
            .font(.ui(.xxs))
            .foregroundStyle(palette.ink4.color)
        }
    }

    /// A local day (days since 1970) as "14 Nov".
    static func label(_ day: Int) -> String {
        Date(timeIntervalSince1970: Double(day) * 86_400)
            .formatted(Date.FormatStyle(timeZone: TimeZone(identifier: "UTC")!).day().month(.abbreviated))
    }
}
