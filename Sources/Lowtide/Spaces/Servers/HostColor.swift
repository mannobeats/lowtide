import LowtideKit
import SwiftUI

/// A host's own color: a hue of the theme, kept as `hue:245`, so it fits
/// every theme. Hosts from before may hold a CSS color; those still work.
enum HostColor {
    static let hues: [(hue: Double, name: String)] = [(195, "Teal"), (245, "Blue"), (290, "Violet"), (330, "Pink"),
                                                       (25, "Red"), (65, "Amber"), (145, "Green")]

    static func color(_ stored: String?, _ palette: Palette) -> ColorValue? {
        guard let stored, !stored.isEmpty else { return nil }
        if stored.hasPrefix("hue:"), let hue = Double(stored.dropFirst(4)) { return palette.place(hue) }
        return ColorValue.parse(stored)
    }
}

/// A small server glyph in the host's color, with a light when connected.
struct HostDot: View {
    @Environment(\.palette) private var palette
    let host: RemoteHost

    var body: some View {
        NavIcon("hosts", filled: true, size: 15)
            .foregroundStyle((HostColor.color(host.color, palette) ?? palette.ink3).color)
            .overlay(alignment: .bottomTrailing) {
                if RemoteStore.shared.isConnected(host) {
                    Circle().fill(palette.ok.color).frame(width: 6, height: 6).offset(x: 3, y: 2)
                }
            }
    }
}
