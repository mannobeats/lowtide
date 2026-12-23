import Foundation

/// What the dictation overlay says when a take ends: the mark the filament
/// draws into, its words, and the action an error offers.
public struct HUDLabel: Equatable, Sendable {
    public enum Glyph: Sendable { case check, alert, flat }

    public var glyph: Glyph
    /// Said quietly (nothing heard).
    public var quiet: Bool
    public var text: String
    public var action: VoiceAction?

    public init(glyph: Glyph, quiet: Bool, text: String, action: VoiceAction?) {
        self.glyph = glyph
        self.quiet = quiet
        self.text = text
        self.action = action
    }

    static let kindMessage: [String: String] = [
        "helper": "Dictation stopped",
        "mic": "No microphone",
        "model-loading": "The model didn’t load",
        "no-focus": "Nowhere to type",
        "no-model": "No speech model",
        "permission": "Needs permission",
        "secure-input": "Keys are blocked",
    ]

    /// The label a finished, empty or failed take ends on; nil while one
    /// is under way.
    public static func of(_ s: VoiceState) -> HUDLabel? {
        switch s.phase {
        case .done:
            let into = s.app.map { " into \($0)" } ?? ""
            let text: String = switch s.method {
            case "accessibility", "typed": "Typed\(into)"
            case "copied": "Copied: press ⌘V"
            case "paste": "Pasted\(into)"
            default: s.message.isEmpty ? "Done" : s.message
            }
            return HUDLabel(glyph: .check, quiet: false, text: text, action: nil)
        case .empty:
            return HUDLabel(glyph: .flat, quiet: true, text: s.message.isEmpty ? "Didn’t catch that" : s.message, action: nil)
        case .error:
            let text = s.message.isEmpty ? (kindMessage[s.kind ?? ""] ?? "Something went wrong") : s.message
            return HUDLabel(glyph: .alert, quiet: false, text: text, action: s.action)
        default:
            return nil
        }
    }
}

/// The overlay's plate, in points: where the glyph's center sits, where the
/// words start, and the room around them. The plate takes the size its words
/// need: a long message wraps and the plate grows taller, so nothing is cut.
public enum HUDPlate {
    public static let glyphX = 17.0
    /// One line; the corners keep half of it when there are more.
    public static let height = 32.0
    public static let labelX = 31.0
    public static let afterAction = 6.0
    public static let afterText = 14.0
    /// Above and below words that take more than one line.
    static let insetY = 9.0
    /// Room on the right for the queue count.
    public static let queue = 22.0
    /// The widest plate; words past it wrap.
    static let widest = 440.0
    /// Kept clear at the screen's sides, and around the plate for its shadow.
    static let margin = 32.0
    /// The panel's bottom edge above the Dock, the plate's above that.
    static let lift = 16.0
    public static let foot = 20.0
    /// Between the words heard so far and the plate.
    public static let gap = 8.0

    /// The room a label (its words and its action's chip) has on a screen.
    public static func labelRoom(screen width: Double) -> Double {
        max(120, min(widest, width - 2 * margin) - labelX - afterText)
    }

    /// The plate's size for a state, or nil to keep it (on the way out).
    public static func size(_ phase: VoicePhase, label: HUDLabel?, labelSize: CGSize, right: Double) -> CGSize? {
        if let label {
            return CGSize(width: labelSize.width + labelX + (label.action == nil ? afterText : afterAction),
                          height: max(height, labelSize.height + 2 * insetY))
        }
        switch phase {
        case .idle: return nil
        case .transcribing: return CGSize(width: 84 + right, height: height)
        // Taller while it listens: the thread needs room to swing.
        default: return CGSize(width: 148 + right, height: 38)
        }
    }

    /// The transparent panel around a plate and the words above it: centered
    /// at the bottom of `screen` (its visible frame), never past its edges.
    public static func panel(plate: CGSize, words: CGSize, on screen: CGRect) -> CGRect {
        let width = min(screen.width, max(plate.width, words.width) + 2 * margin)
        let height = min(screen.height - lift, foot + plate.height + gap + words.height + margin)
        return CGRect(x: (screen.midX - width / 2).rounded(), y: screen.minY + lift,
                      width: width.rounded(.up), height: height.rounded(.up))
    }

    /// Shortest time each phase stays up, so none is a flicker.
    public static func hold(_ phase: VoicePhase) -> Double {
        switch phase {
        case .done: 0.9
        case .empty: 1.4
        case .error: 2.6
        case .transcribing: 0.2
        default: 0
        }
    }

    /// How long to wait before showing `incoming` over `shown`, which has
    /// been up `elapsed` seconds. A new take cuts in at once.
    public static func delay(showing incoming: VoicePhase, over shown: VoicePhase, elapsed: Double) -> Double {
        if incoming == .listening || incoming == .recording { return 0 }
        return max(0, hold(shown) - elapsed)
    }
}

/// Every value the overlay animates, each on its own spring: geometry
/// bounces, the rest fades.
public struct HUDMotion: Sendable {
    public var anchor = HUDSpring(0)
    public var blur = HUDSpring(8)
    public var draw = HUDSpring(0)
    public var label = HUDSpring(0)
    public var labelX = HUDSpring(-6)
    public var opacity = HUDSpring(0)
    public var previewDim = HUDSpring(1)
    public var previewHeight = HUDSpring(36)
    public var previewOpacity = HUDSpring(0)
    public var previewWidth = HUDSpring(120)
    public var previewY = HUDSpring(6)
    public var scale = HUDSpring(0.9)
    public var span = HUDSpring(0)
    public var width = HUDSpring(HUDPlate.height)
    public var height = HUDSpring(HUDPlate.height)
    public var wire = HUDSpring(0)
    public var work = HUDSpring(0)

    public init() {}

    private static var geometry: [WritableKeyPath<HUDMotion, HUDSpring>] { [
        \.anchor, \.draw, \.labelX, \.previewHeight, \.previewWidth, \.previewY, \.scale, \.span, \.width, \.height,
    ] }
    private static var fades: [WritableKeyPath<HUDMotion, HUDSpring>] { [
        \.blur, \.label, \.opacity, \.previewDim, \.previewOpacity, \.wire, \.work,
    ] }

    /// Points every spring at what `phase` looks like. `size` nil keeps the
    /// plate's (on the way out).
    public mutating func aim(_ phase: VoicePhase, labelled: Bool, size: CGSize?, words: Bool) {
        let visible = phase != .idle
        let thread = visible && !labelled
        let working = phase == .transcribing
        func on(_ yes: Bool, _ a: Double, _ b: Double) -> Double { yes ? a : b }
        anchor.target = on(labelled, 1, 0)
        blur.target = on(visible, 0, 3)
        if !labelled { label.target = 0 }
        labelX.target = on(labelled, 0, -6)
        opacity.target = on(visible, 1, 0)
        previewDim.target = on(working, 0.55, 1)
        previewOpacity.target = on(words, 1, 0)
        previewY.target = on(words, 0, 6)
        scale.target = on(visible, 1, 0.92)
        span.target = on(thread, 1, 0)
        wire.target = on(thread, 1, 0)
        work.target = on(working, 1, 0)
        if let size {
            width.target = size.width
            height.target = size.height
        }
        if !labelled { draw.target = 0 }
    }

    /// One frame: the words' capsule follows its measured size (opening at
    /// it), the mark draws in once the thread has gathered to a point, and
    /// every spring steps.
    public mutating func step(_ dt: Double, reduced: Bool, labelled: Bool, previewSize: (Double, Double)) {
        if previewOpacity.x < 0.02 && previewOpacity.target > 0 {
            previewWidth.jump(previewSize.0)
            previewHeight.jump(previewSize.1)
        }
        previewWidth.target = previewSize.0
        previewHeight.target = previewSize.1
        if labelled {
            draw.target = span.x < 0.35 ? 1 : 0
            // The words come once there's room for them, not over the thread
            // or cut by a plate still growing.
            label.target = reduced || (span.x < 0.2 && width.x > width.target * 0.88 && height.x > height.target * 0.88) ? 1 : 0
        }
        for path in Self.geometry {
            if reduced { self[keyPath: path].jump(self[keyPath: path].target) } else { self[keyPath: path].step(.morph, dt) }
        }
        for path in Self.fades {
            self[keyPath: path].step(reduced || path == \.label ? .reduced : .fade, dt)
        }
        if reduced { blur.jump(0) }
    }

    /// Faded out and still: the panel can go.
    public var gone: Bool { opacity.x < 0.01 && opacity.settled(0.01) }
}

/// The words heard so far, broken into lines here so they hold still: a line
/// once full keeps its words, new ones fade in at the end, and a new line
/// slides the others up. Each preview re-reads the take, so earlier words
/// can still be corrected, in place.
public struct HUDWords: Sendable {
    public struct Line: Sendable, Equatable, Identifiable {
        public let id: Int
        /// Already on screen, then what just came.
        public var settled: String
        public var fresh: String
    }

    public static let lineHeight = 18.0
    /// Lines on screen at once.
    public static let rows = 2

    public private(set) var lines: [Line] = []
    /// Grows with the words and never shrinks: a box that breathes with
    /// every correction is hard to read.
    public private(set) var width = 0.0
    /// The newest words fading in, and the lines sliding up (points still to go).
    public var fresh = HUDSpring(1)
    public var scroll = HUDSpring(0)
    private var words: [String] = []
    private var tallest = 0

    public init() {}

    public var isEmpty: Bool { words.isEmpty }
    /// More was said than fits: the top line fades out.
    public var full: Bool { lines.count > Self.rows }
    public var height: Double { Double(max(tallest, 1)) * Self.lineHeight }

    /// The words as they're now heard. `measure` is a word's width.
    public mutating func hear(_ text: String, room: Double, space: Double, measure: (String) -> Double) {
        let heard = Self.joined(words, text)
        guard heard != words else { return }
        let same = zip(words, heard).prefix { $0 == $1 }.count
        // Rewritten from early on, only the end counts as new.
        let settled = same * 2 >= words.count ? same : min(words.count, heard.count)
        let before = lines.count
        words = heard
        lines = []
        var used = 0.0
        for (index, word) in heard.enumerated() {
            let wide = measure(word)
            if lines.isEmpty || used + space + wide > room {
                lines.append(Line(id: lines.count, settled: "", fresh: ""))
                used = wide
            } else {
                used += space + wide
                if index < settled { lines[lines.count - 1].settled += " " } else { lines[lines.count - 1].fresh += " " }
            }
            if index < settled { lines[lines.count - 1].settled += word } else { lines[lines.count - 1].fresh += word }
            width = min(room, max(width, used))
        }
        tallest = max(tallest, min(lines.count, Self.rows))
        if before > 0 { scroll.x += Double(lines.count - before) * Self.lineHeight }
        fresh.x = settled < heard.count ? 0 : 1
        fresh.v = 0
    }

    public mutating func step(_ dt: Double, reduced: Bool) {
        fresh.step(.fade, dt)
        if reduced { scroll.jump(0) } else { scroll.step(.fade, dt) }
    }

    /// A long take previews only its last stretch ("… " in front): it goes on
    /// from where those words are in what's already shown.
    static func joined(_ words: [String], _ text: String) -> [String] {
        let heard = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard heard.first == "…" else { return heard }
        func plain(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
        // The stretch starts mid-word: its first two aren't to be trusted.
        let tail = Array(heard.dropFirst(3)), key = tail.prefix(3).map(plain)
        guard key.count == 3, words.count >= 3 else { return words.isEmpty ? heard : words }
        let shown = words.map(plain)
        for at in stride(from: shown.count - 3, through: 0, by: -1) where shown[at] == key[0] && Array(shown[at..<at + 3]) == key {
            return Array(words[..<at]) + tail
        }
        return heard
    }
}
