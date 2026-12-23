#if os(macOS)
import AppKit
import Network
import Security
import SwiftUI

/// Lets the `textfullscreen` command-line tool (and the MCP server inside it) drive the Mac app.
///
/// The tool sends commands as textfullscreen://agent links (see `AgentProtocol`). Any web page or
/// app can open a textfullscreen:// link, so each command carries a secret token, which the tool
/// gets once the person has allowed it. A link without the right token is ignored without an
/// answer. Commands with the token are carried out straight away, with no "Show this text?"
/// question, and the answer goes back to the port the tool waits on, on this Mac only.
@MainActor
enum AgentBridge {
    /// The UserDefaults key for Settings ▸ Advanced ▸ Allow command-line control. On by default.
    static let enabledKey = "agentControlEnabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// The command-line tool inside the app: TextFullScreen.app/Contents/Helpers/textfullscreen.
    static var toolURL: URL {
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/textfullscreen", directoryHint: .notDirectory)
    }

    // MARK: Token

    /// Application Support/Agent/token in the app's container. A build that isn't sandboxed shares
    /// ~/Library/Application Support with other apps, so it uses a folder named after the app.
    private static var tokenURL: URL {
        var support = URL.applicationSupportDirectory
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil {
            support = support.appending(path: AgentProtocol.appBundleID, directoryHint: .isDirectory)
        }
        return support.appending(path: "Agent/token", directoryHint: .notDirectory)
    }

    /// The current token, or nil if no tool has been allowed yet.
    private static var token: String? {
        guard let text = try? String(contentsOf: tokenURL, encoding: .utf8),
              AgentProtocol.isToken(text) else { return nil }
        return text
    }

    /// Makes a new token, so every tool that has the old one must be allowed again. Returns nil,
    /// with no token left, if it couldn't be saved.
    @discardableResult
    static func resetToken() -> String? {
        let files = FileManager.default
        try? files.removeItem(at: tokenURL)
        var bytes = [UInt8](repeating: 0, count: AgentProtocol.tokenByteCount)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let text = bytes.map { String(format: "%02x", $0) }.joined()
        try? files.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        // Only this account can read it
        guard files.createFile(atPath: tokenURL.path, contents: Data(text.utf8),
                               attributes: [.posixPermissions: 0o600]) else { return nil }
        return text
    }

    // MARK: Receiving commands

    /// Handles a textfullscreen://agent link. Returns true for any such link, carried out or not,
    /// so it's never read as an ordinary link.
    static func handle(_ url: URL) -> Bool {
        guard AgentProtocol.isAgentURL(url) else { return false }
        guard let request = AgentProtocol.request(from: url) else { return true }
        if let code = request.pairingCode {
            // Asked once the link is dealt with and the app is up, as the question waits for an answer
            Task {
                _ = await MacLinks.wait(seconds: 10) { MacLinks.isLaunched }
                pair(request, code: code)
            }
            return true
        }
        // A wrong or missing token gets no answer at all
        guard let sent = request.token, let token, AgentProtocol.tokensMatch(sent, token) else { return true }
        let id = request.id.uuidString
        guard isEnabled else {
            respond(AgentResponse(id: id, ok: false, error: "Command-line control is off. Turn on Allow command-line control in TextFullScreen ▸ Settings ▸ Advanced."), to: request.port)
            return true
        }
        guard request.version == AgentProtocol.version, let command = request.command else {
            respond(AgentResponse(id: id, ok: false, error: "This version of TextFullScreen doesn't understand the command. Update the app and the command-line tool together."), to: request.port)
            return true
        }
        if command.action == .export {
            // Drawn on the side, after what was asked before it, so a long export doesn't hold up
            // the commands that follow
            let ready = MacLinks.enqueue {}
            Task {
                await ready.value
                respond(await export(command, id: id), to: request.port)
            }
        } else {
            MacLinks.enqueue { respond(await perform(command, id: id), to: request.port) }
        }
        return true
    }

    private static var isAskingToPair = false
    /// After Don't Allow, new requests are ignored until then, so a web page can't keep asking.
    private static var pairingPausedUntil = Date.distantPast

    /// Asks whether the tool may control the app, and sends it the token if so.
    private static func pair(_ request: AgentProtocol.Request, code: String) {
        guard isEnabled, !isAskingToPair, Date() > pairingPausedUntil, AgentProtocol.isPairingCode(code) else { return }
        isAskingToPair = true
        defer { isAskingToPair = false }

        let alert = NSAlert()
        alert.messageText = "Let the command-line tool control TextFullScreen?"
        alert.informativeText = "Code \(code)\n\nAllow this only if you just used the textfullscreen command or an AI agent set up with it. If it shows a code, it should be the same one."
        // Don't Allow is the one Return presses, as any web page can bring this up
        alert.addButton(withTitle: "Don't Allow").keyEquivalent = "\r"
        alert.addButton(withTitle: "Allow")
        NSApplication.shared.activate()
        let id = request.id.uuidString
        guard alert.runModal() == .alertSecondButtonReturn else {
            pairingPausedUntil = Date().addingTimeInterval(30)
            respond(AgentResponse(id: id, ok: false, error: "Command-line control wasn't allowed."), to: request.port)
            return
        }
        guard let token = token ?? resetToken() else {
            respond(AgentResponse(id: id, ok: false, error: "TextFullScreen couldn't save its token."), to: request.port)
            return
        }
        respond(AgentResponse(id: id, ok: true, token: token), to: request.port)
    }

    /// Hands the answer to the tool, waiting on `port` of this Mac.
    private static func respond(_ response: AgentResponse, to port: UInt16) {
        guard let data = try? JSONEncoder().encode(response), let port = NWEndpoint.Port(rawValue: port) else { return }
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        connection.stateUpdateHandler = { state in
            // Nobody is listening (the tool gave up): don't keep trying
            switch state {
            case .waiting, .failed: connection.cancel()
            default: break
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
        // The end of the stream tells the tool it has everything
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: Carrying out commands

    private static func perform(_ command: AgentCommand, id: String) async -> AgentResponse {
        func ok(_ message: String) -> AgentResponse { AgentResponse(id: id, ok: true, message: message) }
        func failure(_ error: String) -> AgentResponse { AgentResponse(id: id, ok: false, error: error) }
        let noWindow = "TextFullScreen's window didn't open."

        switch command.action {
        case .show:
            let text = command.text ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return failure("There's no text to show.") }
            if let style = command.style, let error = apply(style) { return failure(error) }
            guard await MacLinks.perform(.show(text)) else { return failure(noWindow) }
            NSApplication.shared.activate()
            if let fullScreen = command.windowFullScreen { setWindowFullScreen(fullScreen) }
            return ok("Showing the text.")
        case .write:
            guard await MacLinks.perform(.write) else { return failure(noWindow) }
            NSApplication.shared.activate()
            return ok("The text box is ready to type in.")
        case .last:
            let last = UserDefaults.standard.string(forKey: AppRouter.lastTextKey) ?? ""
            guard !last.isEmpty else { return failure("There's no last text to show.") }
            guard await MacLinks.perform(.lastText) else { return failure(noWindow) }
            NSApplication.shared.activate()
            return ok("Showing the last text.")
        case .hide:
            guard MacLinks.mainWindow != nil else { return failure("TextFullScreen has no window open.") }
            guard await MacLinks.perform(.hideTextBox) else { return failure(noWindow) }
            return ok("The text box is put away.")
        case .clear:
            guard MacLinks.mainWindow != nil else { return failure("TextFullScreen has no window open.") }
            guard await MacLinks.perform(.replaceText("")) else { return failure(noWindow) }
            return ok("The text box is empty.")
        case .status:
            return AgentResponse(id: id, ok: true, status: status())
        case .style:
            guard let style = command.style, !style.isEmpty else { return failure("No settings were given to change.") }
            if let error = apply(style) { return failure(error) }
            return ok("Settings changed.")
        case .listSlots:
            return AgentResponse(id: id, ok: true, slots: slots())
        case .loadSlot:
            guard let slot = command.slot, (1...DisplaySettings.slotCount).contains(slot) else {
                return failure("Slot must be 1 to \(DisplaySettings.slotCount).")
            }
            guard DisplaySettings().saved(inSlot: slot) != nil else { return failure("Slot \(slot) is empty.") }
            DisplaySettings().load(fromSlot: slot)
            // The slot's text, if it kept one, is left for the window to put in the text box
            if let action = AppRouter.shared.pending {
                AppRouter.shared.pending = nil
                guard await MacLinks.perform(action) else { return failure("Loaded slot \(slot)'s settings, but TextFullScreen's window didn't open for its text.") }
            }
            return ok("Loaded slot \(slot).")
        case .saveSlot:
            guard let slot = command.slot, (1...DisplaySettings.slotCount).contains(slot) else {
                return failure("Slot must be 1 to \(DisplaySettings.slotCount).")
            }
            DisplaySettings().save(toSlot: slot, includingText: command.includeText ?? false)
            return ok("Saved to slot \(slot).")
        case .export:
            return await export(command, id: id)
        }
    }

    private static func export(_ command: AgentCommand, id: String) async -> AgentResponse {
        guard MacLinks.mainWindow != nil, let scene = AppRouter.shared.currentScene else {
            return AgentResponse(id: id, ok: false, error: "Nothing is shown to export. Show some text first.")
        }
        let settings = DisplaySettings()
        let size = command.size.flatMap { GIFSize(rawValue: $0.rawValue) } ?? .standard
        var screen = AppRouter.shared.displaySize
        if screen.width < 1 || screen.height < 1 { screen = CGSize(width: 1280, height: 800) }
        // The same choice as on the Export page: GIF or MP4 for what moves, still pictures for what doesn't
        let format = command.format ?? (scene.isAnimated ? .gif : .png)
        guard format.isMoving == scene.isAnimated else {
            return AgentResponse(id: id, ok: false, error: scene.isAnimated
                ? "The text is moving or animated, so it can only be exported as a GIF or MP4."
                : "The text is still, so it can be exported as PNG, JPEG or SVG, not as a GIF or MP4.")
        }
        let frameRate = command.frameRate.flatMap { ExportFrameRate(rawValue: $0.rawValue) }
            ?? (format == .mp4 ? .videoStandard : .gifStandard)
        guard format != .gif || ExportFrameRate.gifRates.contains(frameRate) else {
            return AgentResponse(id: id, ok: false, error: "GIFs can't show more than 50 pictures a second. Export an MP4 for \(frameRate.rawValue) fps.")
        }
        let pageColor: Color = scene.pageIsDark ? .black : .white
        let result: GIFMaker.Result? = if let still = StillImageFormat(rawValue: format.rawValue) {
            await StillImageMaker.make(scene: scene, background: settings.activeBackground, pageColor: pageColor,
                                       screen: screen, size: size, format: still)
        } else if format == .mp4 {
            await VideoMaker.make(scene: scene, background: settings.activeBackground, pageColor: pageColor, screen: screen,
                                  size: size, frameRate: frameRate,
                                  codec: command.codec.flatMap { VideoCodec(rawValue: $0.rawValue) } ?? .standard) { _ in }
        } else {
            await GIFMaker.make(scene: scene, background: settings.activeBackground, pageColor: pageColor,
                                screen: screen, size: size, frameRate: frameRate) { _ in }
        }
        guard let result else { return AgentResponse(id: id, ok: false, error: "The file couldn't be made.") }
        return AgentResponse(id: id, ok: true, message: "Made the file.", exportData: result.data, format: format)
    }

    // MARK: Window

    private static func setWindowFullScreen(_ fullScreen: Bool) {
        guard let window = MacLinks.mainWindow, window.styleMask.contains(.fullScreen) != fullScreen else { return }
        window.toggleFullScreen(nil)
    }

    // MARK: Status

    private static func status() -> AgentStatus {
        let router = AppRouter.shared
        let window = MacLinks.mainWindow
        let info = Bundle.main.infoDictionary ?? [:]
        let hasText = !router.currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return AgentStatus(
            text: router.currentText,
            isTextBoxShown: router.isTextBoxShown,
            isShowingText: window != nil && hasText && !router.isTextBoxShown,
            isWindowFullScreen: window?.styleMask.contains(.fullScreen) ?? false,
            version: info["CFBundleShortVersionString"] as? String ?? "",
            build: info["CFBundleVersion"] as? String ?? "",
            style: currentStyle()
        )
    }

    /// The settings as they are now, in the command's terms.
    private static func currentStyle() -> AgentStyle {
        let settings = DisplaySettings()
        var style = AgentStyle()
        switch settings.font {
        case .system(let typeface): style.font = typeface.rawValue
        case .family(let name): style.font = name
        }
        style.weight = AgentStyle.Weight(rawValue: settings.weight.rawValue)
        style.color = settings.color.hex
        style.gradient = settings.gradientEnabled
        style.gradientColors = settings.gradientColors.map(\.hex)
        style.gradientStyle = AgentStyle.GradientStyle(rawValue: settings.gradientStyle.rawValue)
        style.gradientDirection = AgentStyle.GradientDirection(rawValue: settings.gradientDirection.rawValue)
        // A plain color wallpaper shows as its color; other wallpapers by their kind
        if !settings.wallpaperEnabled {
            style.background = "none"
        } else {
            switch settings.wallpaperID {
            case WallpaperBackground.colorID: style.background = settings.wallpaperColor.hex
            case WallpaperBackground.gradientID: style.background = "gradient"
            case WallpaperBackground.cameraID: style.background = "camera"
            default: style.background = "wallpaper"
            }
        }
        style.maxSize = settings.fillPercent
        style.moving = settings.scrollEnabled
        style.motion = AgentStyle.Motion(rawValue: settings.motion.rawValue)
        style.direction = AgentStyle.Direction(rawValue: settings.scrollDirection.rawValue)
        style.speed = settings.scrollSpeed
        style.look = AgentStyle.Look(rawValue: settings.textLook.rawValue)
        style.blink = AgentStyle.Blink(rawValue: settings.textBlink.rawValue)
        style.animation = AgentStyle.Animation(rawValue: settings.textAnimation.rawValue)
        style.effectColor = settings.effectColor?.hex ?? "auto"
        style.effectStrength = settings.effectStrength
        style.effectSpeed = settings.effectSpeed
        style.appearance = AgentStyle.Appearance(rawValue: settings.appScheme.rawValue)
        style.sharpEmoji = settings.sharpEmoji
        return style
    }

    private static func slots() -> [AgentSlot] {
        let settings = DisplaySettings()
        return (1...DisplaySettings.slotCount).map { number in
            let saved = settings.saved(inSlot: number)
            return AgentSlot(number: number, isEmpty: saved == nil, summary: saved?.summary ?? "Empty",
                             hasText: !(saved?.text ?? "").isEmpty)
        }
    }

    // MARK: Changing settings

    /// Changes the settings `style` gives. Everything is checked first, so on a problem nothing
    /// changes and the problem is returned.
    private static func apply(_ style: AgentStyle) -> String? {
        if let error = style.validationError() { return error }

        var font: TextFont?
        if let name = style.font?.trimmingCharacters(in: .whitespaces) {
            if let typeface = SystemTypeface(rawValue: name) {
                font = .system(typeface)
            } else if let family = FontLibrary.allFamilies.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                font = .family(family)
            } else {
                return "There's no font called \"\(name)\" on this Mac."
            }
        }
        // Each mapping below can't fail, as the command's choices are the settings' own names
        func mapped<T: RawRepresentable<String>>(_ value: (some RawRepresentable<String>)?, _: T.Type) -> T? {
            value.flatMap { T(rawValue: $0.rawValue) }
        }

        let settings = DisplaySettings()
        if let font { settings.font = font }
        if let value = mapped(style.weight, TextWeight.self) { settings.weight = value }
        if let hex = style.color, let value = TextColor(hex: hex) { settings.color = value }
        if let colors = style.gradientColors {
            settings.gradientPad = ColorPadState(colors: colors.compactMap(TextColor.init(hex:)))
        }
        if let value = style.gradient { settings.gradientEnabled = value }
        if let value = mapped(style.gradientStyle, GradientStyle.self) { settings.gradientStyle = value }
        if let value = mapped(style.gradientDirection, GradientDirection.self) { settings.gradientDirection = value }
        if let background = style.background {
            if background.lowercased() == "none" {
                settings.wallpaperEnabled = false
            } else if let color = TextColor(hex: background) {
                settings.wallpaperColor = color
                settings.wallpaperID = WallpaperBackground.colorID
                settings.wallpaperEnabled = true
            }
        }
        if let value = style.maxSize { settings.fillPercent = value }
        if let value = style.moving { settings.scrollEnabled = value }
        if let value = mapped(style.motion, ScrollMotion.self) { settings.motion = value }
        // A direction also picks the motion it belongs to
        switch style.direction {
        case .left: settings.motion = .pan; settings.panDirection = .rightToLeft
        case .right: settings.motion = .pan; settings.panDirection = .leftToRight
        case .up: settings.motion = .rise; settings.riseDirection = .bottomToTop
        case .down: settings.motion = .rise; settings.riseDirection = .topToBottom
        case nil: break
        }
        if let value = style.speed { settings.scrollSpeed = value }
        if let value = mapped(style.look, TextLook.self) { settings.textLook = value }
        if let value = mapped(style.blink, TextBlink.self) { settings.textBlink = value }
        if let value = mapped(style.animation, TextAnimation.self) { settings.textAnimation = value }
        if let value = style.effectColor {
            settings.effectColor = value.lowercased() == "auto" ? nil : TextColor(hex: value)
        }
        if let value = style.effectStrength { settings.effectStrength = value }
        if let value = style.effectSpeed { settings.effectSpeed = value }
        if let value = mapped(style.appearance, AppScheme.self) { settings.appScheme = value }
        if let value = style.sharpEmoji { settings.sharpEmoji = value }
        return nil
    }
}

// MARK: - Settings

/// Settings ▸ Advanced ▸ Command Line & Agents: turns command-line control on or off, and gives
/// the commands that install the tool and add it to Claude Code as an MCP server.
struct AgentSettingsSection: View {
    @AppStorage(AgentBridge.enabledKey) private var isEnabled = true
    @State private var copied: String?
    @State private var didResetToken = false
    private var settings = DisplaySettings()

    private var toolPath: String { AgentBridge.toolURL.path }
    private var linkCommand: String { "sudo ln -sf \"\(toolPath)\" /usr/local/bin/textfullscreen" }
    private var mcpCommand: String { "claude mcp add textfullscreen -- \"\(toolPath)\" mcp" }

    var body: some View {
        Section {
            Toggle("Allow command-line control", isOn: $isEnabled)

            if isEnabled {
                LabeledContent("Tool") {
                    Text(toolPath)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                copyRow("Install in Terminal", command: linkCommand)
                copyRow("Add to Claude Code", command: mcpCommand)
                Button("Reset Token") {
                    AgentBridge.resetToken()
                    didResetToken = true
                }
                .help("Every tool allowed so far has to ask again")
            }
        } header: {
            Text("Command Line & Agents")
        } footer: {
            if settings.showsDescriptions {
                Text("The textfullscreen command shows text, changes settings, loads slots and exports pictures from Terminal, and its MCP server lets AI agents such as Claude Code do the same. The app asks you the first time a tool wants control. Reset Token makes every tool ask again.")
            }
        }
        .alert("The token was reset.", isPresented: $didResetToken) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("To allow the command-line tool again, run textfullscreen pair in Terminal.")
        }
    }

    private func copyRow(_ title: String, command: String) -> some View {
        LabeledContent(title) {
            Button(copied == command ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = command
            }
            .help(command)
        }
    }
}
#endif
