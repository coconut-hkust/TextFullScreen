import Foundation

// The commands the command-line tool (and its MCP server) sends to the Mac app, and the app's
// answers. Compiled into the app on every platform and into the command-line tool, so both sides
// read and write exactly the same shapes.

// MARK: - Transport

/// How a command travels from the command-line tool to the app and back.
///
/// The tool listens on a free port of this Mac's own address (127.0.0.1), then opens
/// `textfullscreen://agent?v=1&id=<uuid>&port=<port>&token=<token>&cmd=<base64url JSON>`.
/// The app checks the token, carries the command out, and connects to that port to hand over its
/// answer as JSON.
///
/// The first time, the tool has no token. It opens the same link with `pair=<six digits>` in
/// place of the token and command; the app asks the person, showing the digits the tool printed,
/// and sends the token only if they choose Allow. The answers can't be left as files in the app's
/// container: macOS keeps other programs, even the app's own tool run from Terminal, out of it.
nonisolated enum AgentProtocol {
    /// Bumped when a change would confuse an older app or tool.
    static let version = 1
    static let scheme = "textfullscreen"
    /// The link host agent commands use: textfullscreen://agent
    static let host = "agent"
    static let appBundleID = "fatpiggy121.TextFullScreen"
    /// How many random bytes make a token (written as twice as many hex digits).
    static let tokenByteCount = 32

    /// The link that carries `command` to the app.
    static func url(id: UUID, port: UInt16, token: String, command: AgentCommand) throws -> URL {
        let json = try JSONEncoder().encode(command)
        return try url(id: id, port: port, [
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "cmd", value: base64URLEncoded(json)),
        ])
    }

    /// The link that asks the app for its token. `code` is shown on both sides.
    static func pairingURL(id: UUID, port: UInt16, code: String) throws -> URL {
        try url(id: id, port: port, [URLQueryItem(name: "pair", value: code)])
    }

    private static func url(id: UUID, port: UInt16, _ items: [URLQueryItem]) throws -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [
            URLQueryItem(name: "v", value: String(version)),
            URLQueryItem(name: "id", value: id.uuidString),
            URLQueryItem(name: "port", value: String(port)),
        ] + items
        guard let url = components.url else { throw AgentError("The command couldn't be put into a link.") }
        return url
    }

    /// A command or pairing link, read back.
    struct Request: Sendable {
        var version: Int
        var id: UUID
        /// The port on 127.0.0.1 the tool waits for the answer on.
        var port: UInt16
        var token: String?
        var pairingCode: String?
        /// Nil if it's missing or from a newer tool.
        var command: AgentCommand?
    }

    /// True for a six-digit code, so a link can't put words of its own into the app's question.
    static func isPairingCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func isToken(_ token: String) -> Bool {
        token.utf8.count == tokenByteCount * 2 && token.allSatisfy(\.isHexDigit)
    }

    /// True for any textfullscreen://agent link, valid or not, so it's never treated as an ordinary link.
    static func isAgentURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && (url.host() ?? "").lowercased() == host
    }

    static func request(from url: URL) -> Request? {
        guard isAgentURL(url),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let version = value("v").flatMap(Int.init),
              let id = value("id").flatMap(UUID.init(uuidString:)),
              let port = value("port").flatMap(UInt16.init), port >= 1024 else { return nil }
        let command = value("cmd").flatMap(base64URLDecoded).flatMap { try? JSONDecoder().decode(AgentCommand.self, from: $0) }
        return Request(version: version, id: id, port: port, token: value("token"), pairingCode: value("pair"), command: command)
    }

    /// Compares two tokens in constant time, so how long it takes gives nothing away.
    static func tokensMatch(_ a: String, _ b: String) -> Bool {
        let left = Array(a.utf8), right = Array(b.utf8)
        var difference = UInt8(truncatingIfNeeded: left.count ^ right.count)
        for index in 0..<max(left.count, right.count) {
            let x = index < left.count ? left[index] : 0
            let y = index < right.count ? right[index] : 0
            difference |= x ^ y
        }
        return difference == 0 && !left.isEmpty
    }

    static func base64URLEncoded(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecoded(_ string: String) -> Data? {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

/// A problem with a command, in words to show the person.
nonisolated struct AgentError: Error, CustomStringConvertible, Sendable {
    var description: String
    init(_ description: String) { self.description = description }
}

// MARK: - Commands

/// One thing for the app to do.
nonisolated struct AgentCommand: Codable, Sendable {
    nonisolated enum Action: String, Codable, Sendable, CaseIterable {
        /// Show `text` full screen, with the text box put away.
        case show
        /// Clear the text box and show it, ready to type.
        case write
        /// Show the text shown last.
        case last
        /// Put the text box away, leaving the text as it is.
        case hide
        /// Empty the text box.
        case clear
        /// Answer with the current text and settings.
        case status
        /// Change settings (`style`).
        case style
        /// List the saved settings slots.
        case listSlots
        /// Load slot `slot`.
        case loadSlot
        /// Save the current settings into slot `slot`, with the text if `includeText`.
        case saveSlot
        /// Make a picture of what's shown, in `format`.
        case export
    }

    var action: Action
    var text: String? = nil
    var style: AgentStyle? = nil
    /// Show: also make the window full screen (true) or leave full screen (false).
    var windowFullScreen: Bool? = nil
    var slot: Int? = nil
    var includeText: Bool? = nil
    var format: AgentExportFormat? = nil
    /// Export: how big the picture is. Not used for SVG.
    var size: AgentExportSize? = nil
    /// Export, GIF and MP4 only: pictures a second.
    var frameRate: AgentExportFrameRate? = nil
    /// Export, MP4 only: how it's compressed.
    var codec: AgentVideoCodec? = nil
}

/// The formats Export can make.
nonisolated enum AgentExportFormat: String, Codable, Sendable, CaseIterable {
    case gif, mp4, png, jpeg, svg

    /// True for the formats that show movement, which moving text needs and still text can't have.
    var isMoving: Bool { self == .gif || self == .mp4 }

    /// The format a file's name asks for ("jpg" too), or nil if it isn't one of these.
    init?(name: String) {
        let name = name.lowercased()
        self.init(rawValue: name == "jpg" ? "jpeg" : name)
    }

    /// The ending a file of this format gets.
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
}

/// How big an exported picture is, as in Settings ▸ Advanced ▸ Export.
nonisolated enum AgentExportSize: String, Codable, Sendable, CaseIterable {
    case small, medium, large
    /// What full screen fills, pixel for pixel: on a Mac with a notch, the area below it.
    case screen
    case twoK = "2k", fourK = "4k"

    static var list: String { allCases.map(\.rawValue).joined(separator: ", ") }
}

/// How an exported MP4 is compressed.
nonisolated enum AgentVideoCodec: String, Codable, Sendable, CaseIterable {
    case h265, h264

    /// The codec by any of its usual names, such as "hevc" or "H.264".
    init?(name: String) {
        switch name.lowercased().replacingOccurrences(of: ".", with: "") {
        case "h265", "hevc": self = .h265
        case "h264", "avc": self = .h264
        default: return nil
        }
    }
}

/// How many pictures a second an exported GIF (up to 50) or MP4 shows, as in Settings ▸ Advanced ▸ Export.
nonisolated enum AgentExportFrameRate: Int, Codable, Sendable, CaseIterable {
    case fps10 = 10, fps15 = 15, fps24 = 24, fps30 = 30, fps50 = 50, fps60 = 60, fps100 = 100, fps120 = 120

    static var list: String { allCases.map { "\($0.rawValue)" }.joined(separator: ", ") }
}

/// Settings to change. Every field is optional: only those given are changed. Names and values
/// match the app's own settings (see DisplaySettings.swift and TextEffects.swift).
nonisolated struct AgentStyle: Codable, Sendable, Equatable {
    /// One of `AgentStyle.systemFonts`, or the name of an installed font family.
    var font: String? = nil
    var weight: Weight? = nil
    /// Text color, "#RRGGBB".
    var color: String? = nil
    var gradient: Bool? = nil
    /// The gradient's colors, "#RRGGBB" each, in order.
    var gradientColors: [String]? = nil
    var gradientStyle: GradientStyle? = nil
    var gradientDirection: GradientDirection? = nil
    /// The page behind the text: "#RRGGBB" for a plain color wallpaper, or "none" for the plain page.
    var background: String? = nil
    /// The most of the screen still text may fill, in percent (80...100).
    var maxSize: Int? = nil
    var moving: Bool? = nil
    var motion: Motion? = nil
    var direction: Direction? = nil
    /// Moving speed, 0.25...4; 1 is normal.
    var speed: Double? = nil
    var look: Look? = nil
    var blink: Blink? = nil
    var animation: Animation? = nil
    /// The glow or shadow color, "#RRGGBB", or "auto" to suit the text.
    var effectColor: String? = nil
    /// How strong the look is, 0...1.
    var effectStrength: Double? = nil
    /// Speed of blinking and animations, 0.25...4; 1 is normal.
    var effectSpeed: Double? = nil
    var appearance: Appearance? = nil
    var sharpEmoji: Bool? = nil

    var isEmpty: Bool { self == AgentStyle() }

    /// Apple's system typefaces, by the names the app stores them under.
    static let systemFonts = ["sfPro", "sfProRounded", "newYork", "sfMono"]
    static let maxSizeRange = 80...100
    static let speedRange = 0.25...4.0
    static let strengthRange = 0.0...1.0

    nonisolated enum Weight: String, Codable, Sendable, CaseIterable { case regular, medium, semibold, bold, heavy, black }
    nonisolated enum GradientStyle: String, Codable, Sendable, CaseIterable { case whole, perCharacter, perWord }
    nonisolated enum GradientDirection: String, Codable, Sendable, CaseIterable { case blend, horizontal, vertical, diagonal }
    nonisolated enum Motion: String, Codable, Sendable, CaseIterable { case pan, rise }
    /// Pan moves left or right; rise moves up or down.
    nonisolated enum Direction: String, Codable, Sendable, CaseIterable { case left, right, up, down }
    nonisolated enum Look: String, Codable, Sendable, CaseIterable { case none, glow, neon, shadow, shadowText }
    nonisolated enum Blink: String, Codable, Sendable, CaseIterable { case none, blink, flash }
    nonisolated enum Animation: String, Codable, Sendable, CaseIterable { case none, pulse, wave, bounce, shake, reflection, rainbowTrail }
    nonisolated enum Appearance: String, Codable, Sendable, CaseIterable { case auto, light, dark }

    /// True for "#RRGGBB" or "RRGGBB".
    static func isHexColor(_ value: String) -> Bool {
        var digits = value.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        return digits.count == 6 && UInt32(digits, radix: 16) != nil
    }

    /// Checks values the types alone can't: colors, ranges. Returns the first problem found.
    func validationError() -> String? {
        if let color, !Self.isHexColor(color) { return "Color must be #RRGGBB, not \"\(color)\"." }
        if let colors = gradientColors {
            if colors.isEmpty { return "Gradient colors need at least one color." }
            if let bad = colors.first(where: { !Self.isHexColor($0) }) { return "Gradient colors must be #RRGGBB, not \"\(bad)\"." }
        }
        if let background, background.lowercased() != "none", !Self.isHexColor(background) {
            return "Background must be #RRGGBB or none, not \"\(background)\"."
        }
        if let effectColor, effectColor.lowercased() != "auto", !Self.isHexColor(effectColor) {
            return "Effect color must be #RRGGBB or auto, not \"\(effectColor)\"."
        }
        if let maxSize, !Self.maxSizeRange.contains(maxSize) { return "Maximum size must be 80 to 100 (percent)." }
        if let speed, !Self.speedRange.contains(speed) { return "Speed must be 0.25 to 4." }
        if let effectSpeed, !Self.speedRange.contains(effectSpeed) { return "Effect speed must be 0.25 to 4." }
        if let effectStrength, !Self.strengthRange.contains(effectStrength) { return "Effect strength must be 0 to 1." }
        if let font, font.trimmingCharacters(in: .whitespaces).isEmpty { return "Font can't be empty." }
        return nil
    }
}

// MARK: - Answers

/// The app's answer to one command.
nonisolated struct AgentResponse: Codable, Sendable {
    var id: String
    var ok: Bool
    /// What went wrong, when `ok` is false.
    var error: String? = nil
    /// A short note on what was done.
    var message: String? = nil
    var status: AgentStatus? = nil
    var slots: [AgentSlot]? = nil
    /// Export: the finished file.
    var exportData: Data? = nil
    /// Export: the format it was made in, as the app picks one when the command names none.
    var format: AgentExportFormat? = nil
    /// Pairing: the token to send with commands from now on.
    var token: String? = nil
}

/// What the app shows now.
nonisolated struct AgentStatus: Codable, Sendable {
    /// The text in the text box.
    var text: String
    /// True while the text box is shown.
    var isTextBoxShown: Bool
    /// True while text is shown big with the text box put away.
    var isShowingText: Bool
    /// True while the main window is in macOS full screen.
    var isWindowFullScreen: Bool
    var version: String
    var build: String
    /// The main settings, as they are now.
    var style: AgentStyle
}

/// One saved settings slot.
nonisolated struct AgentSlot: Codable, Sendable {
    var number: Int
    var isEmpty: Bool
    /// e.g. "SF Pro · Black · 100% · 3 colors"
    var summary: String
    /// True if the slot kept its text, which loading puts in the text box.
    var hasText: Bool
}
