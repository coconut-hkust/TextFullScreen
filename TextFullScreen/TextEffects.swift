import SwiftUI

// MARK: - Effect options

/// How the letters themselves look: lit up, or with a shadow.
nonisolated enum TextLook: String, CaseIterable, Identifiable, Sendable, Codable {
    case none
    /// A soft halo in the letters' own colors.
    case glow
    /// A bright, almost white core with a strong colored glow, like a neon tube.
    case neon
    /// A soft drop shadow below and to the right.
    case shadow
    /// A solid, stepped shadow, so the letters look cut from a thick block.
    case shadowText

    var id: Self { self }

    var displayName: String {
        switch self {
        case .none: "None"
        case .glow: "Glow"
        case .neon: "Neon"
        case .shadow: "Shadow"
        case .shadowText: "Shadow Text"
        }
    }
}

/// Switching the text on and off.
nonisolated enum TextBlink: String, CaseIterable, Identifiable, Sendable, Codable {
    case none
    /// The text disappears and comes back, about once a second.
    case blink
    /// The screen fills with the text's color and the letters are cut out of it, then it flips back.
    case flash

    var id: Self { self }

    var displayName: String {
        switch self {
        case .none: "Off"
        case .blink: "Blink"
        case .flash: "Flash"
        }
    }
}

/// How the letters move, on top of (or instead of) moving across the screen.
nonisolated enum TextAnimation: String, CaseIterable, Identifiable, Sendable, Codable {
    case none
    /// The text grows and shrinks a little, like a heartbeat.
    case pulse
    /// The letters rise and fall one after another, like a wave.
    case wave
    /// The letters hop up one after another.
    case bounce
    /// The text trembles.
    case shake
    /// A mirror image below the text, rippling like water.
    case reflection
    /// Each word in its own color, with a trail of copies behind it that shades into the next word's color.
    case rainbowTrail

    var id: Self { self }

    var displayName: String {
        switch self {
        case .none: "None"
        case .pulse: "Pulse"
        case .wave: "Wave"
        case .bounce: "Bounce"
        case .shake: "Shake"
        case .reflection: "Reflection"
        case .rainbowTrail: "Rainbow Trail"
        }
    }
}

/// Everything the effects and animations need, read from the settings.
nonisolated struct TextEffects: Hashable, Sendable, Codable {
    var look: TextLook = .none
    var blink: TextBlink = .none
    var animation: TextAnimation = .none
    /// The color of the glow or shadow; nil picks one to suit the text.
    var color: TextColor? = nil
    /// How strong the look is, 0...1.
    var strength: Double = 0.5
    /// Multiplier on the speed of blinking and the animations; 1 is normal.
    var speed: Double = 1

    static let none = TextEffects()
    static let speedRange = 0.25...4.0

    /// True when something changes from frame to frame.
    var isAnimated: Bool { blink != .none || animation != .none }

    /// True when each letter is drawn on its own, to move it on its own.
    var movesLetters: Bool { animation == .wave || animation == .bounce }
}

// MARK: - Codable for stored types

extension TextColor: Codable {
    nonisolated init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let color = TextColor(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a color"))
        }
        self = color
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
