import Foundation

/// One setting the `show` and `style` commands (and the matching MCP tools) can change. The one
/// table makes the command-line flags, their help, the MCP input schemas and the checking.
struct StyleOption {
    enum Kind {
        /// One of a fixed list of values.
        case choice([String])
        /// "#RRGGBB".
        case hex
        /// "#RRGGBB" or one of these words.
        case hexOr([String])
        /// A comma-separated list of "#RRGGBB" (an array in MCP).
        case hexList
        case bool
        case int(ClosedRange<Int>)
        case double(ClosedRange<Double>)
        case text
    }

    /// The `AgentStyle` field, also the MCP property name.
    var key: String
    /// The command-line flag, without the dashes.
    var flag: String
    var kind: Kind
    var help: String

    static func choices<T: CaseIterable & RawRepresentable<String>>(_: T.Type) -> Kind {
        .choice(T.allCases.map(\.rawValue))
    }

    static let all: [StyleOption] = [
        StyleOption(key: "font", flag: "font", kind: .text,
                    help: "Typeface: sfPro, sfProRounded, newYork, sfMono, or any installed font family (e.g. \"Avenir Next\")."),
        StyleOption(key: "weight", flag: "weight", kind: choices(AgentStyle.Weight.self), help: "Font weight."),
        StyleOption(key: "color", flag: "color", kind: .hex, help: "Text color, #RRGGBB."),
        StyleOption(key: "gradient", flag: "gradient", kind: .bool, help: "Paint the text with a gradient instead of one color."),
        StyleOption(key: "gradientColors", flag: "gradient-colors", kind: .hexList,
                    help: "The gradient's colors in order, #RRGGBB each."),
        StyleOption(key: "gradientStyle", flag: "gradient-style", kind: choices(AgentStyle.GradientStyle.self),
                    help: "whole: one gradient behind all the text; perCharacter / perWord: one solid color each."),
        StyleOption(key: "gradientDirection", flag: "gradient-direction", kind: choices(AgentStyle.GradientDirection.self),
                    help: "Which way the gradient runs."),
        StyleOption(key: "background", flag: "background", kind: .hexOr(["none"]),
                    help: "Page color behind the text, #RRGGBB (a color wallpaper), or none for the plain page."),
        StyleOption(key: "maxSize", flag: "max-size", kind: .int(AgentStyle.maxSizeRange),
                    help: "The most of the screen still text may fill, in percent (80-100)."),
        StyleOption(key: "moving", flag: "moving", kind: .bool, help: "Move the text across the screen at a large size."),
        StyleOption(key: "motion", flag: "motion", kind: choices(AgentStyle.Motion.self),
                    help: "pan: sideways on one line; rise: upward or downward, like film credits."),
        StyleOption(key: "direction", flag: "direction", kind: choices(AgentStyle.Direction.self),
                    help: "Which way moving text travels; left/right pan, up/down rise."),
        StyleOption(key: "speed", flag: "speed", kind: .double(AgentStyle.speedRange), help: "Moving speed, 0.25-4 (1 is normal)."),
        StyleOption(key: "look", flag: "look", kind: choices(AgentStyle.Look.self), help: "How the letters look."),
        StyleOption(key: "blink", flag: "blink", kind: choices(AgentStyle.Blink.self),
                    help: "blink: on and off; flash: the screen fills with the color and the letters are cut out."),
        StyleOption(key: "animation", flag: "animation", kind: choices(AgentStyle.Animation.self), help: "How the letters move."),
        StyleOption(key: "effectColor", flag: "effect-color", kind: .hexOr(["auto"]),
                    help: "Glow or shadow color, #RRGGBB, or auto to suit the text."),
        StyleOption(key: "effectStrength", flag: "effect-strength", kind: .double(AgentStyle.strengthRange),
                    help: "How strong the look is, 0-1."),
        StyleOption(key: "effectSpeed", flag: "effect-speed", kind: .double(AgentStyle.speedRange),
                    help: "Speed of blinking and animations, 0.25-4 (1 is normal)."),
        StyleOption(key: "appearance", flag: "appearance", kind: choices(AgentStyle.Appearance.self),
                    help: "Light or Dark Mode for the app, or auto to follow the system."),
        StyleOption(key: "sharpEmoji", flag: "sharp-emoji", kind: .bool,
                    help: "Draw emoji with a vector font so they stay sharp at any size."),
    ]

    static func named(flag: String) -> StyleOption? { all.first { $0.flag == flag } }
    static func named(key: String) -> StyleOption? { all.first { $0.key == key } }

    /// The value as it goes into `AgentStyle`'s JSON, or an error to show.
    func parse(_ raw: String) -> Result<Any, AgentError> {
        let value = raw.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .choice(let values):
            // Case and dashes don't matter: shadow-text, shadowtext and shadowText are the same
            let simple = { (s: String) in s.lowercased().filter { $0 != "-" && $0 != "_" && $0 != " " } }
            guard let match = values.first(where: { simple($0) == simple(value) }) else {
                return .failure(AgentError("--\(flag) must be one of: \(values.joined(separator: ", ")) (not \"\(raw)\")."))
            }
            return .success(match)
        case .hex:
            guard AgentStyle.isHexColor(value) else { return .failure(AgentError("--\(flag) must be a #RRGGBB color (not \"\(raw)\").")) }
            return .success(value)
        case .hexOr(let words):
            if let word = words.first(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) { return .success(word) }
            guard AgentStyle.isHexColor(value) else {
                return .failure(AgentError("--\(flag) must be a #RRGGBB color or \(words.joined(separator: " or ")) (not \"\(raw)\")."))
            }
            return .success(value)
        case .hexList:
            let colors = value.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            guard !colors.isEmpty else { return .failure(AgentError("--\(flag) needs at least one #RRGGBB color.")) }
            if let bad = colors.first(where: { !AgentStyle.isHexColor($0) }) {
                return .failure(AgentError("--\(flag): \"\(bad)\" isn't a #RRGGBB color."))
            }
            return .success(colors)
        case .bool:
            switch value.lowercased() {
            case "on", "true", "yes", "1": return .success(true)
            case "off", "false", "no", "0": return .success(false)
            default: return .failure(AgentError("--\(flag) must be on or off (not \"\(raw)\")."))
            }
        case .int(let range):
            guard let number = Int(value), range.contains(number) else {
                return .failure(AgentError("--\(flag) must be a whole number from \(range.lowerBound) to \(range.upperBound) (not \"\(raw)\")."))
            }
            return .success(number)
        case .double(let range):
            guard let number = Double(value), range.contains(number) else {
                return .failure(AgentError("--\(flag) must be a number from \(range.lowerBound.formatted()) to \(range.upperBound.formatted()) (not \"\(raw)\")."))
            }
            return .success(number)
        case .text:
            guard !value.isEmpty else { return .failure(AgentError("--\(flag) can't be empty.")) }
            return .success(value)
        }
    }

    /// A JSON value from MCP, as text `parse` reads.
    static func text(fromJSON value: Any) -> String {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "on" : "off"
        }
        if let list = value as? [Any] { return list.map { "\($0)" }.joined(separator: ",") }
        return "\(value)"
    }

    /// The MCP JSON Schema for this setting.
    var schema: [String: Any] {
        var schema: [String: Any]
        switch kind {
        case .choice(let values): schema = ["type": "string", "enum": values]
        case .hex: schema = ["type": "string", "pattern": "^#?[0-9A-Fa-f]{6}$"]
        case .hexOr(let words): schema = ["type": "string", "pattern": "^(#?[0-9A-Fa-f]{6}|\(words.joined(separator: "|")))$"]
        case .hexList: schema = ["type": "array", "minItems": 1, "items": ["type": "string", "pattern": "^#?[0-9A-Fa-f]{6}$"]]
        case .bool: schema = ["type": "boolean"]
        case .int(let range): schema = ["type": "integer", "minimum": range.lowerBound, "maximum": range.upperBound]
        case .double(let range): schema = ["type": "number", "minimum": range.lowerBound, "maximum": range.upperBound]
        case .text: schema = ["type": "string", "minLength": 1]
        }
        schema["description"] = help
        return schema
    }

    /// A line for `help`, e.g. "  --look <none|glow|…>   How the letters look."
    var helpLine: String {
        let placeholder: String
        switch kind {
        case .choice(let values): placeholder = "<\(values.joined(separator: "|"))>"
        case .hex: placeholder = "<#RRGGBB>"
        case .hexOr(let words): placeholder = "<#RRGGBB|\(words.joined(separator: "|"))>"
        case .hexList: placeholder = "<#RRGGBB,…>"
        case .bool: placeholder = "<on|off>"
        case .int(let range): placeholder = "<\(range.lowerBound)-\(range.upperBound)>"
        case .double(let range): placeholder = "<\(range.lowerBound.formatted())-\(range.upperBound.formatted())>"
        case .text: placeholder = "<name>"
        }
        return "  --\(flag) \(placeholder)\n      \(help)"
    }

    /// Builds an `AgentStyle` from values already checked by `parse`, keyed by `key`.
    static func style(from values: [String: Any]) throws -> AgentStyle {
        let data = try JSONSerialization.data(withJSONObject: values)
        return try JSONDecoder().decode(AgentStyle.self, from: data)
    }
}
