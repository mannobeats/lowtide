import Foundation

/// Names people know for programs the kernel knows by an identifier or a
/// build artifact: `com.apple.WebKit.Networking`, `io.tailscale.ipn.macsys`,
/// `schema-engine-darwin-arm64`. Only for showing: everything that keys on a
/// program (the ledger, baselines, filters) keeps its real name.
public enum ProgramNames {
    /// macOS services named after what they do, as their man pages put it.
    static let services: [String: String] = [
        "kernel_task": "Kernel", "apsd": "Push notifications", "mDNSResponder": "DNS and Bonjour", "netbiosd": "NetBIOS names",
        "nsurlsessiond": "Background downloads", "rapportd": "Nearby devices", "timed": "Time sync",
        "trustd": "Certificate checks", "softwareupdated": "Software Update", "cloudd": "iCloud sync",
        "sharingd": "AirDrop and sharing", "syspolicyd": "Gatekeeper", "airportd": "Wi-Fi",
        "configd": "Network settings", "geod": "Maps lookups", "AirPlayXPCHelper": "AirPlay",
    ]

    /// The name to show for a program's raw one.
    public static func title(_ raw: String) -> String {
        if let known = services[raw] { return known }
        let name = withoutPlatform(raw)
        let parts = name.split(separator: ".", omittingEmptySubsequences: true).map(String.init)
        // An identifier: com.vendor.product, all of it one word.
        guard parts.count >= 3, topLevel.contains(parts[0].lowercased()), !name.contains(" ") else { return name }
        let vendor = parts[1], product = Array(parts.dropFirst(2))
        let last = product.last!
        if let known = services[last] { return known }
        if vendor.lowercased() == "apple" { return product.map(words).joined(separator: " ") }
        // Too short, or cut off by the kernel's 32 characters: the vendor says more.
        if last.count < 4 || raw.utf8.count >= 31 { return words(vendor) }
        let tail = words(last)
        return tail.lowercased().hasPrefix(vendor.lowercased()) ? tail : words(vendor) + " " + tail
    }

    /// The raw name, when `title` says something else.
    public static func raw(_ name: String) -> String? { title(name) == name ? nil : name }

    private static let topLevel: Set<String> = ["com", "io", "org", "net", "dev", "app", "co", "me", "ai", "us", "de", "uk", "sh"]

    /// `network-extension` → `Network Extension`; `WebKit` stays.
    private static func words(_ part: String) -> String {
        part.split { $0 == "-" || $0 == "_" }.map { $0.first!.isLowercase ? $0.prefix(1).uppercased() + $0.dropFirst() : String($0) }
            .joined(separator: " ")
    }

    /// Drops `-darwin-arm64` and its kin from a prebuilt binary's name.
    private static func withoutPlatform(_ name: String) -> String {
        var parts = name.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        let platform: Set<String> = ["darwin", "macos", "mac", "osx", "apple", "arm64", "aarch64", "x64", "x86_64", "amd64", "universal"]
        let count = parts.count
        while parts.count > 1, platform.contains(parts.last!.lowercased()) { parts.removeLast() }
        // One word alone may be the product's own ("install-mac").
        return count - parts.count >= 2 ? parts.joined(separator: "-") : name
    }
}
