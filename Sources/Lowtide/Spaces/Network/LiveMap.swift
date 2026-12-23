import AppKit
import LowtideKit
import SwiftUI

/// Nodes and links a focus touches (both ways: an app's servers, a
/// server's apps), plus this Mac.
struct MapFocus {
    var links: Set<String>
    var nodes: Set<String>

    init?(_ scene: MapScene, _ target: MapTarget?) {
        guard let target else { return nil }
        links = []
        nodes = [MapScene.homeID]
        for link in scene.links {
            let hit = if case .app(let name) = target { link.app == name } else { link.to == target.nodeID }
            if hit {
                links.insert(link.id)
                nodes.insert(link.to)
            }
        }
        if case .app = target {} else { nodes.insert(target.nodeID) }
    }
}

/// The Live page's world map: arcs from this Mac to the countries its
/// servers are in (and the nearby edge beside it), those countries lit,
/// packets flying as often as real traffic flows, and a camera that frames
/// what is connected or what's locked on.
struct LiveMapView: View {
    @Environment(\.palette) private var palette
    @Environment(\.privacy) private var privacy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let edges: [NetEdge]
    let flagged: Set<String>
    let home: HomeLocation
    let capturing: Bool
    /// Width covered on the right by a floating dossier.
    var inset: Double = 0
    @Binding var target: MapTarget?
    @State private var remote = MapRemote()

    var body: some View {
        GeometryReader { geo in
            let scene = MapScene.world(size: geo.size, edges: edges, flagged: flagged, home: home, hidden: privacy)
            MapStage(content: MapContent(scene: scene, size: geo.size, target: target, inset: inset, capturing: capturing,
                                         still: reduceMotion, palette: palette),
                     remote: remote) { node in target = node.map(Self.target) }
                .help(remote.hovered.flatMap { id in scene.nodes.first { $0.id == id } }.map(hint) ?? "")
                .overlay(alignment: .bottomLeading) { zoomControls.padding(Space.md) }
                .overlay(alignment: .bottomTrailing) {
                    Link("DB-IP", destination: URL(string: "https://db-ip.com")!)
                        .font(.ui(.xxs)).foregroundStyle(palette.ink4.color).padding(Space.md)
                        .help("IP Geolocation by DB-IP (CC BY 4.0), looked up on this Mac")
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("World map of connections")
                .accessibilityChildren {
                    ForEach(scene.nodes) { node in
                        Button("Show \(node.label)") { target = Self.target(node) }
                    }
                }
        }
    }

    static func target(_ node: MapScene.Node) -> MapTarget {
        switch node.kind {
        case .home: .home
        case .nearby: .nearby
        case .country(let code): .country(code)
        }
    }

    private func hint(_ node: MapScene.Node) -> String {
        let owners = node.owners.prefix(3).joined(separator: ", ")
        return switch node.kind {
        case .home: "This Mac"
        case .nearby: "Servers close by: \(owners)"
        case .country: "\(node.label): \(owners)"
        }
    }

    /// The city search sits in the home dossier: keys go to it, not the map.
    private var typing: Bool { target == .home }

    private var zoomControls: some View {
        HStack(spacing: 0) {
            IconButton("minus", help: "Zoom out (−)") { remote.zoom(by: 1 / 1.6) }
                .keyboardShortcut(typing ? nil : KeyboardShortcut("-", modifiers: []))
                .disabled(remote.zoom <= 1.01)
            IconButton("plus", help: "Zoom in (+)") { remote.zoom(by: 1.6) }
                .keyboardShortcut(typing ? nil : KeyboardShortcut("=", modifiers: []))
                .disabled(remote.zoom >= MapStageView.maxZoom - 0.01)
            Rectangle().fill(palette.line.color).frame(width: 1, height: 16).padding(.horizontal, 2)
            IconButton(remote.whole ? "scope" : "globe", help: remote.whole ? "Fit to connections (0)" : "Whole world (0)") { remote.toggleWhole() }
                .keyboardShortcut(typing ? nil : KeyboardShortcut("0", modifiers: []))
        }
        .padding(2)
        .flatSurface(radius: Radius.md)
    }
}

/// What the SwiftUI side knows about the map view, and how its buttons
/// reach it.
@Observable
final class MapRemote {
    var hovered: String?
    var zoom = 1.0
    /// The whole world is shown instead of what's connected.
    private(set) var whole = false
    @ObservationIgnored weak var view: MapStageView?

    func zoom(by factor: Double) { view?.zoom(by: factor) }
    func toggleWhole() {
        whole.toggle()
        view?.settle()
    }
}

/// Everything one drawing of the map depends on.
struct MapContent: Equatable {
    var scene: MapScene
    var size: CGSize
    var target: MapTarget?
    var inset: Double
    var capturing: Bool
    /// Reduce Motion: no packets, no pulses, no flights.
    var still: Bool
    var palette: Palette
}

private struct MapStage: NSViewRepresentable {
    let content: MapContent
    let remote: MapRemote
    let onPick: (MapScene.Node?) -> Void

    func makeNSView(context: Context) -> MapStageView {
        let view = MapStageView()
        remote.view = view
        view.remote = remote
        return view
    }

    func updateNSView(_ view: MapStageView, context: Context) {
        view.onPick = onPick
        view.show(content)
    }
}

extension MapScene.Node {
    var isCountry: Bool { if case .country = kind { true } else { false } }
}
