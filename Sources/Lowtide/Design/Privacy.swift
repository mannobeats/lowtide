import LowtideKit
import SwiftUI

/// Privacy Mode, in one place. Two tools, and every shared component already
/// uses the first, so a page only has to think about what is special:
///
/// - `text.masked`: text that may carry an address, a hostname, the account
///   or this Mac's name. Only those pieces are masked; the rest stays readable.
/// - `.privacyBlur()`: content that is personal as a whole (a file's name, a
///   command, a transcript, a clipboard entry).
///
/// Both read `AppModel.shared.privacy` while the view draws, so everything on
/// screen changes together, panels and popovers included.
enum PrivacyMask {
    /// Names that identify this Mac and its owner, read once at launch.
    private(set) static var terms: [String] = []
    private static var cache: [String: String] = [:]

    static func launch() {
        Task {
            // Read first: names added meanwhile stay.
            let found = await PrivacyText.identityTerms()
            terms = Array(Set(terms + found))
            cache = [:]
        }
    }

    /// More names to hide: saved servers, the Wi-Fi network.
    static func add(_ names: [String]) {
        let merged = Set(terms).union(names.filter { $0.count >= 3 })
        guard merged.count != terms.count else { return }
        terms = Array(merged)
        cache = [:]
    }

    static func mask(_ text: String) -> String {
        if let hit = cache[text] { return hit }
        let masked = PrivacyText.redact(text, terms: terms)
        // Live text (rates, clocks) would grow this for as long as it's on.
        if cache.count > 4000 { cache = [:] }
        cache[text] = masked
        return masked
    }
}

extension String {
    /// This text as it may be shown now: as it is, or with whatever
    /// identifies this Mac, its owner or its network masked.
    var masked: String { AppModel.shared.privacy ? PrivacyMask.mask(self) : self }
}

extension EnvironmentValues {
    @Entry var privacy: Bool = false
}

private struct PrivacyBlur: ViewModifier {
    func body(content: Content) -> some View {
        let on = AppModel.shared.privacy
        content
            .blur(radius: on ? 6 : 0, opaque: false)
            .accessibilityHidden(on)
            .animation(Motion.base, value: on)
    }
}

extension View {
    /// Blurs content that is personal as a whole while Privacy Mode is on.
    func privacyBlur() -> some View { modifier(PrivacyBlur()) }
    /// The same, for a view that already read the environment's value.
    func privacyBlur(_ on: Bool) -> some View { privacyBlur() }
}

/// A hostname, address or name, hidden as a whole in Privacy Mode.
struct Sensitive: View {
    let text: String
    var font: Font = .mono(.xs)
    var body: some View {
        Text(AppModel.shared.privacy ? String(repeating: "•", count: min(max(text.count, 4), 14)) : text)
            .font(font)
            .textSelection(.enabled)
    }
}
