import Foundation

// What the iPhone sends to the Apple Watch: the look of the text, worked out to plain values, and
// sometimes a text to show right away. Compiled into the app (every platform) and the watch app,
// so it uses Foundation only and knows nothing about the app's settings.

/// A color as sRGB components, 0...1.
nonisolated struct WatchColor: Codable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var opacity: Double = 1

    static let black = WatchColor(red: 0, green: 0, blue: 0)
    static let white = WatchColor(red: 1, green: 1, blue: 1)

    /// This color moved `amount` (0...1) of the way to `other`.
    func mixed(with other: WatchColor, by amount: Double) -> WatchColor {
        let t = min(max(amount, 0), 1)
        return WatchColor(red: red + (other.red - red) * t, green: green + (other.green - green) * t,
                          blue: blue + (other.blue - blue) * t, opacity: opacity + (other.opacity - opacity) * t)
    }

    /// How bright the color looks, 0 for black and 1 for white.
    var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
}

/// One straight gradient between two points given as shares of the area (0,0 is the top left).
/// A gradient is drawn as one or more of these, each over the last.
nonisolated struct WatchGradientLayer: Codable, Hashable, Sendable {
    nonisolated struct Stop: Codable, Hashable, Sendable {
        var color: WatchColor
        var location: Double
    }

    var stops: [Stop]
    var startX: Double
    var startY: Double
    var endX: Double
    var endY: Double
}

/// How the text is painted with more than one color.
nonisolated struct WatchTextGradient: Codable, Hashable, Sendable {
    nonisolated enum Style: String, Codable, Sendable {
        /// One gradient over all the letters.
        case whole
        /// Each character in its own color along the gradient.
        case perCharacter
        /// Each word in its own color along the gradient.
        case perWord
    }

    var style: Style
    /// The chosen colors, for coloring each character or word.
    var colors: [WatchColor]
    /// Whole text: the layers to paint, in order.
    var layers: [WatchGradientLayer]
    /// Whole text: true when the gradient spreads over just the letters, false over the whole screen.
    var followsText: Bool
    /// Per character or word: true when the colors cycle round instead of spreading once.
    var repeats: Bool
    /// When repeating: how many in-between shades sit between one chosen color and the next.
    var shadesBetween: Int
    /// How opaque the gradient text is drawn, 0...1.
    var alpha: Double

    /// The color of piece `index` (a character or word) out of `count` pieces.
    func color(ofPiece index: Int, count: Int) -> WatchColor {
        guard let first = colors.first else { return .white }
        guard colors.count > 1 else { return first }
        if repeats {
            let position = Double(index) / Double(max(shadesBetween, 0) + 1)
            let segment = Int(position.rounded(.down))
            return colors[segment % colors.count].mixed(with: colors[(segment + 1) % colors.count],
                                                        by: position - position.rounded(.down))
        }
        let t = count <= 1 ? 0 : Double(index) / Double(count - 1)
        let scaled = t * Double(colors.count - 1)
        let segment = min(Int(scaled.rounded(.down)), colors.count - 2)
        return colors[segment].mixed(with: colors[segment + 1], by: scaled - Double(segment))
    }
}

/// A glow or shadow around the letters.
nonisolated struct WatchTextEffect: Codable, Hashable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        case glow, neon, shadow
    }

    var kind: Kind
    var color: WatchColor
    /// How strong it is, 0...1.
    var strength: Double
}

/// Everything about how the text looks, worked out on the iPhone.
nonisolated struct WatchLook: Codable, Hashable, Sendable {
    nonisolated enum FontDesign: String, Codable, Sendable {
        case `default`, rounded, serif, monospaced
    }

    nonisolated enum Weight: String, Codable, Sendable, CaseIterable {
        case regular, medium, semibold, bold, heavy, black
    }

    nonisolated enum Direction: String, Codable, Sendable {
        case left, right, up, down

        var isHorizontal: Bool { self == .left || self == .right }
    }

    /// The system typeface's design, used when `fontFamily` is nil or not on the watch.
    var fontDesign: FontDesign = .default
    /// An installed font family chosen on the iPhone, or nil for the system typeface.
    var fontFamily: String? = nil
    var weight: Weight = .black
    var textColor: WatchColor = .white
    /// Paints the text instead of `textColor` when set.
    var gradient: WatchTextGradient? = nil
    /// The page behind the text.
    var backgroundColor: WatchColor = .black
    /// A gradient page behind the text instead of `backgroundColor`, when set.
    var backgroundGradient: [WatchGradientLayer]? = nil
    /// The share of the screen the text may fill at most, 0...1.
    var fill: Double = 1
    /// True when the text moves across the screen.
    var moves: Bool = false
    var direction: Direction = .left
    /// Moving sideways: true keeps each row on its own line, false joins the rows into one line.
    var keepsRows: Bool = false
    /// Multiplier on the normal moving speed; 1 is normal.
    var speed: Double = 1
    var effect: WatchTextEffect? = nil
    /// True when the text disappears and comes back about once a second.
    var blinks: Bool = false

    static let standard = WatchLook()
    static let speedRange = 0.25...4.0
    static let fillRange = 0.2...1.0
}

/// One message from the iPhone: always the look, and a text when one was sent with Send to Watch.
nonisolated struct WatchPayload: Codable, Hashable, Sendable {
    var look: WatchLook
    /// The text to show full screen right away, or nil when only the look changed.
    var text: String? = nil
    var sentAt = Date()

    /// The key the encoded payload is kept under in a WatchConnectivity dictionary.
    static let key = "payload"

    /// The payload as a WatchConnectivity message, application context or user info.
    var message: [String: Any] {
        guard let data = try? JSONEncoder().encode(self) else { return [:] }
        return [Self.key: data]
    }

    /// Reads a payload from a WatchConnectivity dictionary, or nil if it holds none.
    init?(message: [String: Any]) {
        guard let data = message[Self.key] as? Data,
              let payload = try? JSONDecoder().decode(WatchPayload.self, from: data) else { return nil }
        self = payload
    }

    init(look: WatchLook, text: String? = nil, sentAt: Date = Date()) {
        self.look = look
        self.text = text
        self.sentAt = sentAt
    }
}
