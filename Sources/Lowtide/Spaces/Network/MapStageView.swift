import AppKit
import LowtideKit
import QuartzCore

/// The map as Core Animation layers: the dotted world a bitmap, an arc per
/// link, a dot per place, packets as animations the window server plays.
/// The app only works when the traffic, the camera or the pointer changes,
/// never per frame, so a map left open costs next to nothing.
///
/// The pointer works the Mac way: hover names a place, a click locks on,
/// drag and two fingers pan, pinch or the wheel zoom around the pointer,
/// double-click zooms in (⌥ out).
final class MapStageView: NSView {
    static let maxZoom = 12.0
    private static let flight = 0.55
    /// Packets drawn at once, however busy the network is.
    private static let maxPackets = 220
    /// The map draws itself in once per launch, not on every visit.
    private static var introPlayed = false

    weak var remote: MapRemote?
    var onPick: ((MapScene.Node?) -> Void)?

    private var content: MapContent?
    private var camera = MapCamera(x: 0, y: 0, zoom: 1)
    /// Set while the person pans or zooms by hand; a new lock clears it.
    private var manual: MapCamera?
    private var hovered: String?

    private let root = CALayer()
    private let field = CALayer()
    /// Fades the land out under the summary and the controls at the top.
    private let veil = CAGradientLayer()
    private let arcs = CALayer()
    private let packets = CALayer()
    private let places = CALayer()
    private let labels = CALayer()

    private var fieldKey = ""
    /// Lit countries on the current field, by code ("!" when flagged).
    private var lights: [String: CALayer] = [:]
    private var fieldCamera = MapCamera(x: 0, y: 0, zoom: 1)
    private var arcLayers: [String: CAShapeLayer] = [:]
    private var placeMarks: [String: PlaceMark] = [:]
    private var labelLayers: [String: CATextLayer] = [:]
    private var packetLayers: [String: (key: String, layer: CALayer)] = [:]
    private var packetCamera = MapCamera(x: 0, y: 0, zoom: 1)
    private var settling: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(root)
        // View coordinates throughout: y grows downward.
        for part in [field, arcs, packets, places, labels] {
            part.anchorPoint = .zero
            root.addSublayer(part)
        }
        veil.colors = [0.12, 0.12, 1].map { CGColor(gray: 0, alpha: $0) }
        field.mask = veil
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let content else { return }
        fieldKey = ""
        labelLayers.values.forEach { $0.removeFromSuperlayer() }
        labelLayers = [:]
        packetLayers.values.forEach { $0.layer.removeFromSuperlayer() }
        packetLayers = [:]
        draw(content, moving: false)
    }

    private var scale: Double { Double(window?.backingScaleFactor ?? 2) }

    // MARK: What to show

    func show(_ next: MapContent) {
        let last = content
        guard next != last, next.size.width > 0, next.size.height > 0 else { return }
        content = next
        let resized = last?.size != next.size
        if resized || last?.target != next.target { manual = nil }
        let first = last == nil
        let goal = manual ?? rest(next, current: first || resized ? nil : camera)
        move(to: goal, animated: !first && !resized && !next.still)
        if first, !Self.introPlayed, !next.still {
            Self.introPlayed = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.7
            field.add(fade, forKey: "intro")
        }
    }

    /// The camera at rest: framed on the lock, on what's connected, or whole.
    private func rest(_ content: MapContent, current: MapCamera?) -> MapCamera {
        let size = content.size, scene = content.scene
        guard let hit = MapFocus(scene, content.target) else {
            return remote?.whole == true ? MapCamera(x: size.width / 2, y: size.height / 2, zoom: 1)
                : scene.frame(size: size, current: current)
        }
        let points = scene.nodes.filter { hit.nodes.contains($0.id) }.map(\.point)
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return scene.frame(size: size, current: current) }
        let pad = 90.0, room = size.width - content.inset
        let zoom = min(3, max(1, min(room / (maxX - minX + pad * 2), size.height / (maxY - minY + pad * 2))))
        // Shifted so the target sits in the part of the map left uncovered.
        return MapCamera(x: (minX + maxX) / 2 + content.inset / 2 / zoom, y: (minY + maxY) / 2, zoom: zoom)
    }

    /// Back to the camera's own place (the fit button).
    func settle() {
        guard let content else { return }
        manual = nil
        move(to: rest(content, current: nil), animated: !content.still)
    }

    private func move(to next: MapCamera, animated: Bool) {
        let moving = next != camera && animated
        camera = next
        if let content { draw(content, moving: moving) }
        if remote?.zoom != camera.zoom { Task { remote?.zoom = camera.zoom } }
    }

    // MARK: Drawing

    private func draw(_ content: MapContent, moving: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!moving)
        CATransaction.setAnimationDuration(Self.flight)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.3, 0, 0.1, 1))
        root.frame = CGRect(origin: .zero, size: content.size)
        veil.frame = root.bounds
        veil.locations = [0, NSNumber(value: 44 / content.size.height), NSNumber(value: min(1, 104 / content.size.height))]
        let target = content.target ?? hovered.flatMap { id in content.scene.nodes.first { $0.id == id } }.map(LiveMapView.target)
        let focus = MapFocus(content.scene, target)
        drawField(content, moving: moving)
        drawArcs(content, focus: focus, moving: moving)
        drawPlaces(content, focus: focus)
        drawLabels(content, focus: focus)
        CATransaction.commit()
        drawPackets(content, focus: focus, moving: moving)
    }

    /// The dotted world for this camera, countries with traffic lit. While
    /// the camera moves the last bitmap is stretched along and the new one
    /// fades in over it.
    private func drawField(_ content: MapContent, moving: Bool) {
        let key = "\(content.size)|\(camera)|\(content.palette.ink4)|\(content.palette.brand)"
        if key != fieldKey, let image = MapField.land(size: content.size, camera: camera, palette: content.palette, scale: scale) {
            fieldKey = key
            lay(image, content, moving: moving)
        }
        light(content)
    }

    /// Lights the countries with traffic, the busier the brighter. Each is
    /// its own small layer, so traffic coming and going only fades it.
    private func light(_ content: MapContent) {
        guard let land = field.sublayers?.last else { return }
        var heat: [String: Double] = [:]
        for node in content.scene.nodes where node.active || node.flagged {
            let glow = node.flagged ? 0.8 : node.rate > 1_000_000 ? 0.85 : node.rate > 20_000 ? 0.62 : 0.42
            for code in node.countries {
                let id = node.flagged ? "!" + code : code
                heat[id] = max(heat[id] ?? 0, glow)
            }
        }
        for (id, glow) in heat where lights[id] == nil {
            let flagged = id.hasPrefix("!")
            let tone = flagged ? content.palette.bad : content.palette.brand
            // Out of view it stays an empty layer, so it isn't looked for again.
            let layer = CALayer()
            if let (image, frame) = MapField.country(flagged ? String(id.dropFirst()) : id, size: content.size, camera: camera, tone: tone, scale: scale) {
                layer.contents = image
                layer.frame = frame
            }
            layer.opacity = Float(glow)
            land.addSublayer(layer)
            lights[id] = layer
        }
        CATransaction.begin()
        CATransaction.setDisableActions(content.still)
        for (id, layer) in lights {
            let glow = Float(heat[id] ?? 0)
            if layer.opacity != glow { layer.opacity = glow }
        }
        CATransaction.commit()
    }

    private func lay(_ image: CGImage, _ content: MapContent, moving: Bool) {
        lights = [:]
        let next = CALayer()
        next.contents = image
        next.contentsScale = scale
        next.frame = CGRect(origin: .zero, size: content.size)
        let old = field.sublayers ?? []
        if moving, let last = old.last {
            // Both travel the same path, one fading into the other.
            let from = Self.shift(from: camera, to: fieldCamera), to = Self.shift(from: fieldCamera, to: camera)
            last.setAffineTransform(to)
            last.opacity = 0
            let travel = CABasicAnimation(keyPath: "transform")
            travel.fromValue = CATransform3DMakeAffineTransform(from)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            next.add(travel, forKey: "travel")
            next.add(fade, forKey: "fade")
            field.addSublayer(next)
            let leaving = old
            Task {
                try? await Task.sleep(for: .seconds(Self.flight))
                leaving.forEach { $0.removeFromSuperlayer() }
            }
        } else {
            old.forEach { $0.removeFromSuperlayer() }
            field.addSublayer(next)
        }
        fieldCamera = camera
    }

    /// Moves something drawn for one camera to where another would put it
    /// (about the view's center).
    private static func shift(from a: MapCamera, to b: MapCamera) -> CGAffineTransform {
        let s = b.zoom / a.zoom
        return CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: (a.x - b.x) * b.zoom, ty: (a.y - b.y) * b.zoom)
    }

    private func path(_ link: MapScene.Link, reversed: Bool = false) -> CGPath {
        let size = content?.size ?? .zero, s = link.segment
        let ends = [s.p0, s.p1].map { camera.screen($0, size) }
        let path = CGMutablePath()
        path.move(to: ends[reversed ? 1 : 0])
        path.addQuadCurve(to: ends[reversed ? 0 : 1], control: camera.screen(s.c, size))
        return path
    }

    private func drawArcs(_ content: MapContent, focus: MapFocus?, moving: Bool) {
        let palette = content.palette
        var seen: Set<String> = []
        for link in content.scene.links {
            seen.insert(link.id)
            let lit = focus?.links.contains(link.id) ?? false
            let tone = link.flagged ? palette.bad : lit || link.active ? palette.brand : palette.ink4
            let alpha = focus == nil ? (link.active || link.flagged ? 0.55 : 0.22) : lit ? 0.95 : 0.07
            let new = arcLayers[link.id] == nil
            let arc = arcLayers[link.id] ?? CAShapeLayer()
            let next = path(link)
            if new {
                arc.fillColor = nil
                arc.lineCap = .round
                arcs.addSublayer(arc)
                arcLayers[link.id] = arc
                if !content.still {
                    // A new connection draws itself from this Mac out.
                    let grow = CABasicAnimation(keyPath: "strokeEnd")
                    grow.fromValue = 0
                    grow.duration = 0.8
                    grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    arc.add(grow, forKey: "grow")
                }
            } else if moving {
                let travel = CABasicAnimation(keyPath: "path")
                travel.fromValue = arc.path
                arc.add(travel, forKey: "travel")
            }
            arc.path = next
            arc.strokeColor = tone.opacity(alpha).nsColor.cgColor
            arc.lineWidth = link.active ? 1.4 : 1
        }
        for (id, arc) in arcLayers where !seen.contains(id) {
            arc.removeFromSuperlayer()
            arcLayers[id] = nil
        }
    }

    /// Places grow a little when zooming in, not as fast as the map.
    private func radius(_ node: MapScene.Node) -> Double { node.r * pow(camera.zoom, 0.35) }

    private func drawPlaces(_ content: MapContent, focus: MapFocus?) {
        let palette = content.palette
        let locked: Set<String> = switch content.target {
        case .app(let name): Set(content.scene.nodes.filter { $0.kind != .home && $0.apps.contains(name) }.map(\.id))
        case .some(let target): [target.nodeID]
        case nil: []
        }
        var seen: Set<String> = []
        for node in content.scene.nodes {
            seen.insert(node.id)
            let place = placeMarks[node.id] ?? PlaceMark()
            if placeMarks[node.id] == nil {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                place.layer.position = camera.screen(node.point, content.size)
                CATransaction.commit()
                places.addSublayer(place.layer)
                placeMarks[node.id] = place
            }
            let dim = focus != nil && !(focus?.nodes.contains(node.id) ?? false)
            place.layer.position = camera.screen(node.point, content.size)
            place.layer.opacity = dim ? 0.2 : 1
            place.style(node, radius: node.kind == .home ? 4.5 : radius(node), locked: locked.contains(node.id), still: content.still, palette: palette)
        }
        for (id, place) in placeMarks where !seen.contains(id) {
            place.layer.removeFromSuperlayer()
            placeMarks[id] = nil
        }
    }

    /// Names beside the places. A label that would overlap one already drawn
    /// is left out; the one under the pointer always shows.
    private func drawLabels(_ content: MapContent, focus: MapFocus?) {
        let scene = content.scene, palette = content.palette
        func rank(_ node: MapScene.Node) -> Int {
            if node.id == hovered { return 0 }
            if focus?.nodes.contains(node.id) == true { return node.kind == .home ? 2 : 1 }
            if node.kind == .home { return 3 }
            return node.kind == .nearby ? 4 : 5 + (node.active ? 0 : 1)
        }
        let order = scene.nodes.filter { node in
            if node.id == hovered { return true }
            if let focus { return focus.nodes.contains(node.id) }
            return node.pinned || camera.zoom >= 1.6
        }.sorted { (rank($0), -$0.r) < (rank($1), -$1.r) }
        var taken: [CGRect] = []
        var seen: Set<String> = []
        for node in order {
            let lit = focus?.nodes.contains(node.id) ?? false
            let at = camera.screen(node.point, content.size)
            let strong = !node.isCountry || node.id == hovered || lit
            let text = NSMutableAttributedString(string: node.label, attributes: [
                .font: NSFont.systemFont(ofSize: strong ? 12 : 11, weight: strong ? .medium : .regular),
                .foregroundColor: (node.flagged ? palette.bad : strong ? palette.ink : palette.ink2).nsColor,
            ])
            if !node.sub.isEmpty, node.id == hovered || lit || node.kind == .nearby {
                text.append(NSAttributedString(string: "\n" + node.sub, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: palette.ink3.nsColor,
                ]))
            }
            let fit = text.boundingRect(with: CGSize(width: 360, height: 60), options: [.usesLineFragmentOrigin])
            let box = CGSize(width: ceil(fit.width) + 10, height: ceil(fit.height) + 2)
            let gap = (node.kind == .home ? 14 : radius(node)) + 3
            // On the side away from this Mac, where no arcs run, else the
            // other; a label with no room is left out.
            let right = CGRect(x: at.x + gap, y: at.y - box.height / 2, width: box.width, height: box.height)
            let left = CGRect(x: at.x - gap - box.width, y: at.y - box.height / 2, width: box.width, height: box.height)
            let free = { (box: CGRect) in !taken.contains { $0.insetBy(dx: -4, dy: -1).intersects(box) } }
            if node.id != hovered, !free(right), !free(left) { continue }
            let away = left.minX > 4 && (right.maxX > content.size.width - 4 || node.kind != .home && node.point.x < scene.home.x)
            let spot = away ? (free(left) || !free(right) ? left : right) : !free(right) && free(left) ? left : right
            taken.append(spot)
            seen.insert(node.id)
            let new = labelLayers[node.id] == nil
            let label = labelLayers[node.id] ?? CATextLayer()
            if new {
                label.contentsScale = scale
                label.anchorPoint = .zero
                label.cornerRadius = Radius.sm
                label.alignmentMode = .center
                labels.addSublayer(label)
                labelLayers[node.id] = label
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if (label.string as? NSAttributedString) != text { label.string = text }
            label.bounds = CGRect(origin: .zero, size: box)
            // The map's own color behind it, so it reads over arcs and dots.
            label.backgroundColor = palette.surface.opacity(0.72).nsColor.cgColor
            if new { label.position = spot.origin }
            CATransaction.commit()
            label.position = spot.origin
        }
        for (id, label) in labelLayers where !seen.contains(id) {
            label.removeFromSuperlayer()
            labelLayers[id] = nil
        }
    }

    // MARK: Packets

    /// Each link's packets: as many in flight as its traffic earns, played by
    /// the window server until something about the link changes.
    private func drawPackets(_ content: MapContent, focus: MapFocus?, moving: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        packets.frame = CGRect(origin: .zero, size: content.size)
        packets.setAffineTransform(.identity)
        guard !content.still else {
            packetLayers.values.forEach { $0.layer.removeFromSuperlayer() }
            packetLayers = [:]
            return
        }
        packetCamera = camera
        var seen: Set<String> = []
        var room = Self.maxPackets
        for link in content.scene.links.sorted(by: { $0.rateIn + $0.rateOut > $1.rateIn + $1.rateOut }) {
            for out in [true, false] {
                let id = "\(link.id)|\(out)"
                let rate = MapScene.emission(rate: out ? link.rateOut : link.rateIn, packets: link.packets, capturing: content.capturing)
                // Steps of a half, so ordinary jitter keeps the same packets flying.
                let step = (log2(rate) * 2).rounded() / 2
                let dim = focus != nil && !(focus?.links.contains(link.id) ?? false)
                let tone = link.flagged && out ? content.palette.bad : out ? content.palette.brand : content.palette.ok
                let key = "\(step)|\(dim)|\(tone)|\(camera)|\(link.segment)"
                let count = min(max(1, Int((pow(2, step) * link.travel).rounded(.up))), 16, max(room, 0))
                room -= count
                seen.insert(id)
                if packetLayers[id]?.key == key { continue }
                packetLayers[id]?.layer.removeFromSuperlayer()
                guard count > 0, let image = MapField.packet(tone, scale: scale) else {
                    packetLayers[id] = nil
                    continue
                }
                let layer = stream(path(link, reversed: !out), count: count, period: Double(count) / pow(2, step), travel: link.travel, image: image)
                layer.opacity = dim ? 0.1 : 1
                if moving {
                    // The old ones are gone while the camera flies; these come in as it lands.
                    let wait = CAKeyframeAnimation(keyPath: "opacity")
                    wait.values = [0, 0, layer.opacity]
                    wait.keyTimes = [0, 0.7, 1]
                    wait.duration = Self.flight + 0.25
                    layer.add(wait, forKey: "arrive")
                }
                packets.addSublayer(layer)
                packetLayers[id] = (key, layer)
            }
        }
        for (id, entry) in packetLayers where !seen.contains(id) {
            entry.layer.removeFromSuperlayer()
            packetLayers[id] = nil
        }
    }

    private func stream(_ path: CGPath, count: Int, period: Double, travel: Double, image: CGImage) -> CALayer {
        let group = CALayer()
        for index in 0..<count {
            let dot = CALayer()
            dot.contents = image
            dot.contentsScale = scale
            dot.bounds = CGRect(x: 0, y: 0, width: Double(image.width) / scale, height: Double(image.height) / scale)
            dot.opacity = 0
            let fly = CAKeyframeAnimation(keyPath: "position")
            fly.path = path
            fly.calculationMode = .paced
            fly.rotationMode = .rotateAuto
            fly.duration = travel
            let glow = CAKeyframeAnimation(keyPath: "opacity")
            glow.values = [0, 1, 1, 0]
            glow.keyTimes = [0, 0.08, 0.92, 1]
            glow.duration = travel
            let trip = CAAnimationGroup()
            trip.animations = [fly, glow]
            trip.duration = max(period, travel)
            trip.repeatCount = .infinity
            // Spread over the period, not quite evenly: real packets aren't a drum.
            trip.timeOffset = (Double(index) + Double.random(in: 0..<0.7)) / Double(count) * trip.duration
            trip.isRemovedOnCompletion = false
            trip.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            dot.add(trip, forKey: "fly")
            group.addSublayer(dot)
        }
        return group
    }

    // MARK: Pan and zoom

    private func clamp(_ camera: MapCamera) -> MapCamera {
        let size = content?.size ?? .zero
        return MapCamera(x: min(max(camera.x, 0), size.width), y: min(max(camera.y, 0), size.height), zoom: min(max(camera.zoom, 1), Self.maxZoom))
    }

    func zoom(by factor: Double) {
        guard let content, let goal = zoomed(by: factor, at: CGPoint(x: content.size.width / 2, y: content.size.height / 2)) else { return }
        manual = goal
        move(to: goal, animated: !content.still)
    }

    /// The camera `factor` closer, keeping the point under `at` where it is.
    private func zoomed(by factor: Double, at: CGPoint) -> MapCamera? {
        guard let size = content?.size else { return nil }
        let zoom = min(max(camera.zoom * factor, 1), Self.maxZoom)
        let under = camera.map(at, size)
        return clamp(MapCamera(x: under.x - (at.x - size.width / 2) / zoom, y: under.y - (at.y - size.height / 2) / zoom, zoom: zoom))
    }

    /// Follows the hand: everything already drawn moves along at once, and is
    /// drawn again for its new place when the hand rests.
    private func follow(_ next: MapCamera?) {
        guard let content, let next, next != camera else { return }
        manual = next
        camera = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        field.sublayers?.last?.setAffineTransform(Self.shift(from: fieldCamera, to: camera))
        let target = content.target ?? hovered.flatMap { id in content.scene.nodes.first { $0.id == id } }.map(LiveMapView.target)
        let focus = MapFocus(content.scene, target)
        drawArcs(content, focus: focus, moving: false)
        drawPlaces(content, focus: focus)
        drawLabels(content, focus: focus)
        packets.setAffineTransform(Self.shift(from: packetCamera, to: camera))
        CATransaction.commit()
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self, let content = self.content else { return }
            self.draw(content, moving: false)
            if self.remote?.zoom != self.camera.zoom { self.remote?.zoom = self.camera.zoom }
        }
    }

    // MARK: Pointer

    private var down: CGPoint?
    private var dragged = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    /// The place under a view point.
    private func pick(_ point: CGPoint) -> MapScene.Node? {
        guard let content else { return nil }
        var best: MapScene.Node?
        var distance = 14.0
        for node in content.scene.nodes {
            let at = camera.screen(node.point, content.size)
            let d = hypot(at.x - point.x, at.y - point.y) - radius(node)
            if d < distance { (best, distance) = (node, d) }
        }
        return best
    }

    private func hover(_ point: CGPoint?) {
        let node = point.flatMap(pick)
        (node != nil ? NSCursor.pointingHand : .openHand).set()
        guard node?.id != hovered else { return }
        hovered = node?.id
        remote?.hovered = node?.id
        if let content { draw(content, moving: false) }
    }

    override func mouseMoved(with event: NSEvent) { hover(point(event)) }

    override func mouseExited(with event: NSEvent) {
        hover(nil)
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        down = point(event)
        dragged = false
        if event.clickCount == 2 { follow(zoomed(by: event.modifierFlags.contains(.option) ? 0.5 : 2, at: point(event))) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = down else { return }
        let now = point(event)
        if !dragged, hypot(now.x - start.x, now.y - start.y) < 4 { return }
        dragged = true
        NSCursor.closedHand.set()
        pan(event.deltaX, event.deltaY)
    }

    override func mouseUp(with event: NSEvent) {
        if !dragged, event.clickCount < 2 { onPick?(pick(point(event))) }
        down = nil
        dragged = false
        hover(point(event))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            pan(event.scrollingDeltaX, event.scrollingDeltaY)
        } else {
            follow(zoomed(by: exp(event.scrollingDeltaY * 0.08), at: point(event)))
        }
    }

    override func magnify(with event: NSEvent) { follow(zoomed(by: 1 + event.magnification, at: point(event))) }

    private func pan(_ dx: Double, _ dy: Double) {
        follow(clamp(MapCamera(x: camera.x - dx / camera.zoom, y: camera.y - dy / camera.zoom, zoom: camera.zoom)))
    }
}

/// One place on the map: a dot with a soft light, a breathing ring around
/// this Mac, a wave spreading from a flagged one, a ring when locked on.
private final class PlaceMark {
    let layer = CALayer()
    private let dot = CALayer()
    private let ring = CALayer()
    private let lock = CALayer()
    private var key = ""

    init() {
        for part in [ring, lock, dot] { layer.addSublayer(part) }
        lock.opacity = 0
        ring.opacity = 0
    }

    private static func circle(_ layer: CALayer, _ r: Double) {
        layer.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
        layer.cornerRadius = r
    }

    func style(_ node: MapScene.Node, radius: Double, locked: Bool, still: Bool, palette: Palette) {
        let next = "\(node.kind)|\(radius)|\(node.active)|\(node.flagged)|\(locked)|\(still)|\(palette.brand)|\(palette.bg)"
        guard next != key else { return }
        key = next
        let tone = node.flagged ? palette.bad : node.kind == .home || node.active ? palette.brand : palette.ink3
        Self.circle(dot, radius)
        dot.backgroundColor = (node.kind == .nearby ? palette.bg : tone).nsColor.cgColor
        dot.borderColor = tone.nsColor.cgColor
        dot.borderWidth = node.kind == .nearby ? 1.5 : 0
        dot.shadowColor = tone.nsColor.cgColor
        dot.shadowOffset = .zero
        dot.shadowRadius = 6
        dot.shadowOpacity = node.active || node.flagged || node.kind == .home ? 0.8 : 0

        ring.borderColor = tone.nsColor.cgColor
        ring.borderWidth = 1
        ring.removeAllAnimations()
        if node.kind == .home {
            // This Mac, breathing: alive, not alarmed.
            Self.circle(ring, 13)
            ring.opacity = 0.8
            if !still { pulse("transform.scale", 0.92, 1.08, 2.8, back: true) }
        } else if node.flagged {
            Self.circle(ring, radius + 4)
            ring.opacity = still ? 0.8 : 0
            if !still {
                pulse("transform.scale", 1, 2.6, 1.8, back: false)
                pulse("opacity", 0.9, 0, 1.8, back: false)
            }
        } else {
            ring.opacity = 0
        }
        Self.circle(lock, (node.kind == .home ? 14 : radius) + 7)
        lock.borderColor = tone.nsColor.cgColor
        lock.borderWidth = 1.5
        if locked, lock.opacity == 0, !still {
            // Settles onto the place from outside.
            let settle = CABasicAnimation(keyPath: "transform.scale")
            settle.fromValue = 2.2
            settle.duration = 0.4
            settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
            lock.add(settle, forKey: "settle")
        }
        lock.opacity = locked ? 1 : 0
    }

    private func pulse(_ path: String, _ from: Double, _ to: Double, _ seconds: Double, back: Bool) {
        let beat = CABasicAnimation(keyPath: path)
        beat.fromValue = from
        beat.toValue = to
        beat.duration = seconds
        beat.autoreverses = back
        beat.repeatCount = .infinity
        beat.isRemovedOnCompletion = false
        beat.timingFunction = CAMediaTimingFunction(name: back ? .easeInEaseOut : .easeOut)
        beat.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        ring.add(beat, forKey: path)
    }
}

/// The map's bitmaps: the dotted world as one camera sees it, and a packet.
private enum MapField {
    private static func bitmap(_ size: CGSize, scale: Double) -> CGContext? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: Double(height))
        context.scaleBy(x: scale, y: -scale)
        return context
    }

    /// The dots of `cells` this camera sees, and the box around them.
    private static func dots(_ cells: [GeoPoint], size: CGSize, camera: MapCamera) -> (path: CGPath, box: CGRect) {
        let projection = WorldProjection(size: size), view = CGRect(origin: .zero, size: size)
        // Dots open up as the map comes closer, slower than the map itself.
        let dot = max(1.2, WorldData.shared.step * projection.scale * 0.5) * pow(camera.zoom, 0.72)
        let path = CGMutablePath()
        var box = CGRect.null
        for cell in cells {
            let p = camera.screen(projection.project(cell), size)
            let square = CGRect(x: p.x - dot / 2, y: p.y - dot / 2, width: dot, height: dot)
            guard view.intersects(square) else { continue }
            path.addRoundedRect(in: square, cornerWidth: dot * 0.22, cornerHeight: dot * 0.22)
            box = box.union(square)
        }
        return (path, box)
    }

    static func land(size: CGSize, camera: MapCamera, palette: Palette, scale: Double) -> CGImage? {
        guard let context = bitmap(size, scale: scale) else { return nil }
        grid(context, WorldProjection(size: size), camera, size, palette)
        context.addPath(dots(WorldData.shared.landCells, size: size, camera: camera).path)
        context.setFillColor(palette.ink4.opacity(palette.dark ? 0.5 : 0.42).nsColor.cgColor)
        context.fillPath()
        return context.makeImage()
    }

    /// One country's dots in `tone`, and where they go. Nil out of view.
    static func country(_ code: String, size: CGSize, camera: MapCamera, tone: ColorValue, scale: Double) -> (CGImage, CGRect)? {
        let (path, box) = dots(WorldData.shared.cells(of: code), size: size, camera: camera)
        guard !box.isNull else { return nil }
        let frame = box.integral
        guard let context = bitmap(frame.size, scale: scale) else { return nil }
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.addPath(path)
        context.setFillColor(tone.nsColor.cgColor)
        context.fillPath()
        return context.makeImage().map { ($0, frame) }
    }

    /// Meridians and parallels, fading out toward the map's ends so it has
    /// no box around it.
    private static func grid(_ context: CGContext, _ projection: WorldProjection, _ camera: MapCamera, _ size: CGSize, _ palette: Palette) {
        func line(_ a: GeoPoint, _ b: GeoPoint, _ tone: ColorValue, dash: [CGFloat] = []) {
            let start = camera.screen(projection.project(a), size), end = camera.screen(projection.project(b), size)
            let clear = tone.opacity(0).nsColor.cgColor, solid = tone.nsColor.cgColor
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.displayP3), colors: [clear, solid, solid, clear] as CFArray,
                                            locations: [0, 0.22, 0.78, 1]) else { return }
            context.saveGState()
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: dash)
            context.move(to: start)
            context.addLine(to: end)
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(gradient, start: start, end: end, options: [])
            context.restoreGState()
        }
        for lon in stride(from: -150.0, through: 150, by: 30) {
            line(GeoPoint(lat: projection.latMax, lon: lon), GeoPoint(lat: projection.latMin, lon: lon), palette.line)
        }
        for lat in [-30.0, 0, 30, 60] {
            line(GeoPoint(lat: lat, lon: -180), GeoPoint(lat: lat, lon: 180), lat == 0 ? palette.lineStrong : palette.line, dash: lat == 0 ? [3, 5] : [])
        }
    }

    private static var packets: [String: CGImage] = [:]

    /// A packet: a bright head with a short tail behind it, pointing right.
    static func packet(_ tone: ColorValue, scale: Double) -> CGImage? {
        let key = "\(tone)|\(scale)"
        if let hit = packets[key] { return hit }
        let size = CGSize(width: 16, height: 4)
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: space, colors: [tone.opacity(0).nsColor.cgColor, tone.opacity(0.9).nsColor.cgColor] as CFArray,
                                        locations: [0, 1]) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.saveGState()
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 1.3, width: 14, height: 1.4), cornerWidth: 0.7, cornerHeight: 0.7, transform: nil))
        context.clip()
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 14, y: 0), options: [])
        context.restoreGState()
        context.setFillColor(tone.nsColor.cgColor)
        context.fillEllipse(in: CGRect(x: 12, y: 0.4, width: 3.2, height: 3.2))
        let image = context.makeImage()
        packets[key] = image
        return image
    }
}
