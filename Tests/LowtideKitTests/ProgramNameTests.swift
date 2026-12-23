import Testing
@testable import LowtideKit

@Suite struct ProgramNameTests {
    @Test(arguments: [
        ("com.apple.WebKit.Networking", "WebKit Networking"),
        ("com.apple.geod", "Maps lookups"),
        ("io.tailscale.ipn.macsys.network-extension", "Tailscale"),
        ("io.tailscale.ipn.macsys", "Tailscale Macsys"),
        ("com.docker.backend", "Docker Backend"),
        ("com.docker.docker-agent", "Docker Agent"),
        ("schema-engine-darwin-arm64", "schema-engine"),
        ("tool-aarch64-apple-darwin", "tool"),
        ("mDNSResponder", "DNS and Bonjour"),
    ])
    func identifiersGetNames(raw: String, title: String) {
        #expect(ProgramNames.title(raw) == title)
        #expect(ProgramNames.raw(raw) == raw)
    }

    @Test(arguments: ["Safari", "node", "Google Chrome Helper", "install-mac", "python3.12", "v2.1.0", "next-server (v16.0.3)"])
    func namesStay(name: String) {
        #expect(ProgramNames.title(name) == name)
        #expect(ProgramNames.raw(name) == nil)
    }
}
