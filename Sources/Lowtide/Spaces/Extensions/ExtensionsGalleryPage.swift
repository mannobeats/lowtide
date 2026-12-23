import LowtideKit
import SwiftUI

/// Every extension, like a store shelf: each shows itself at work under the
/// pointer. Get one, or open its page. Settings are kept when it's off.
struct ExtensionsGalleryPage: View {
    private var states = ExtensionStates.shared
    @State private var enabler = ExtensionEnabler()

    var body: some View {
        let count = ExtensionEntry.catalog.filter { states.isOn($0.id) }.count
        PageScaffold(maxWidth: 980) {
            PageHero("Extensions for your Mac", detail: count == 0 ? "None on yet" : "\(count) of \(ExtensionEntry.catalog.count) on",
                     art: "extensions")
        } content: {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.lg), GridItem(.flexible(), spacing: Space.lg)], spacing: Space.lg) {
                ForEach(ExtensionEntry.catalog) { entry in
                    ExtensionCard(entry: entry, installed: states.isOn(entry.id)) { enabler.enable(entry.feature) }
                }
            }
        }
        .sheet(item: $enabler.asking) { _ in EnableSheet(enabler: enabler) }
    }
}

private struct ExtensionCard: View {
    @Environment(\.palette) private var palette
    let entry: ExtensionEntry
    let installed: Bool
    let install: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                ExtensionPreview(id: entry.id, playing: hovering)
                    .clipShape(.rect(topLeadingRadius: Radius.lg, topTrailingRadius: Radius.lg, style: .continuous))
                HStack(spacing: Space.md) {
                    HeroArt(entry.art, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.feature.label).font(.ui(.base, .semibold)).foregroundStyle(palette.ink.color).lineLimit(1)
                        Text(entry.tagline).font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 44)
                }
                .padding(Space.lg)
            }
        }
        .buttonStyle(.card)
        .overlay(alignment: .bottomTrailing) {
            Group {
                if installed {
                    Button("Open", action: open).buttonStyle(.lowtide(.secondary, size: .small))
                } else {
                    Button("Get", action: install).buttonStyle(.lowtide(.primary, size: .small))
                }
            }
            .frame(height: 44)
            .padding(Space.lg)
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open", action: open)
            if installed {
                Button("Turn Off") { entry.feature.set(false) }
            } else {
                Button("Turn On", action: install)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(entry.feature.label), \(installed ? "on" : "off")")
    }

    private func open() { AppModel.shared.open(entry.page) }
}
