import Foundation

/// How the tool ends: 0 done, 1 the command was typed wrong, 2 the app failed or didn't answer.
enum ExitCode: Int32 {
    case ok = 0
    case usage = 1
    case appError = 2
}

/// A mistake in how the command was typed.
struct UsageError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

// MARK: - Reading the command line

/// The command line, split into options and plain words. No third-party parser: the tool's
/// needs are small. Options take `--name value` or `--name=value`; `--` ends the options.
struct Arguments {
    private(set) var words: [String] = []
    private var values: [String: [String]] = [:]
    private var flags: Set<String> = []

    /// `valued` options take a value; `switches` don't. Anything else starting with "-" is a mistake.
    init(_ arguments: [String], valued: Set<String>, switches: Set<String>) throws {
        var index = 0
        var optionsEnded = false
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if optionsEnded || !argument.hasPrefix("-") || argument == "-" {
                words.append(argument)
                continue
            }
            if argument == "--" { optionsEnded = true; continue }
            var name = argument.drop { $0 == "-" }.description
            var inline: String?
            if let equals = name.firstIndex(of: "=") {
                inline = String(name[name.index(after: equals)...])
                name = String(name[..<equals])
            }
            if switches.contains(name) {
                guard inline == nil else { throw UsageError("--\(name) doesn't take a value.") }
                flags.insert(name)
            } else if valued.contains(name) {
                if let inline {
                    values[name, default: []].append(inline)
                } else {
                    guard index < arguments.count else { throw UsageError("--\(name) needs a value.") }
                    values[name, default: []].append(arguments[index])
                    index += 1
                }
            } else if Double(argument) != nil {
                words.append(argument) // a negative number, as plain text
            } else {
                throw UsageError("Unknown option \(argument). See `textfullscreen help`.")
            }
        }
    }

    func has(_ flag: String) -> Bool { flags.contains(flag) }
    func value(_ name: String) -> String? { values[name]?.last }

    /// Every style option given, checked, as an `AgentStyle`.
    func style() throws -> AgentStyle {
        var parsed: [String: Any] = [:]
        for option in StyleOption.all {
            guard let raw = value(option.flag) else { continue }
            switch option.parse(raw) {
            case .success(let value): parsed[option.key] = value
            case .failure(let error): throw UsageError(error.description)
            }
        }
        return try StyleOption.style(from: parsed)
    }

    static var styleFlags: Set<String> { Set(StyleOption.all.map(\.flag)) }
}

/// One command, read from the command line.
struct Invocation {
    var command: AgentCommand
    /// Export: where to put the file.
    var output: String?
}

enum CommandLineReader {
    /// Reads the words after the global options into a command for the app.
    static func invocation(subcommand: String, arguments: [String]) throws -> Invocation {
        switch subcommand {
        case "show":
            let args = try Arguments(arguments, valued: Arguments.styleFlags, switches: ["fullscreen", "no-fullscreen"])
            var text = args.words.joined(separator: " ")
            // No text, or "-": read it from standard input, e.g. `echo Hi | textfullscreen show`
            if text == "-" || (text.isEmpty && isatty(STDIN_FILENO) == 0) {
                text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .newlines)
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw UsageError("Give the text to show, e.g. textfullscreen show \"Hello\".")
            }
            let style = try args.style()
            var command = AgentCommand(action: .show, text: text, style: style.isEmpty ? nil : style)
            if args.has("fullscreen") { command.windowFullScreen = true }
            if args.has("no-fullscreen") { command.windowFullScreen = false }
            return Invocation(command: command)
        case "write", "last", "hide", "clear", "status":
            let args = try Arguments(arguments, valued: [], switches: [])
            guard args.words.isEmpty else { throw UsageError("\(subcommand) takes no arguments.") }
            let action: AgentCommand.Action = switch subcommand {
            case "write": .write
            case "last": .last
            case "hide": .hide
            case "clear": .clear
            default: .status
            }
            return Invocation(command: AgentCommand(action: action))
        case "style", "set":
            let args = try Arguments(arguments, valued: Arguments.styleFlags, switches: [])
            guard args.words.isEmpty else { throw UsageError("style takes only options, e.g. --color \"#FF0000\".") }
            let style = try args.style()
            guard !style.isEmpty else { throw UsageError("Give at least one setting to change. See `textfullscreen help style`.") }
            return Invocation(command: AgentCommand(action: .style, style: style))
        case "slots", "slot":
            let args = try Arguments(arguments, valued: [], switches: ["with-text"])
            switch args.words.first ?? "list" {
            case "list", "ls":
                return Invocation(command: AgentCommand(action: .listSlots))
            case let verb where verb == "load" || verb == "save":
                guard args.words.count == 2, let slot = Int(args.words[1]), (1...3).contains(slot) else {
                    throw UsageError("Usage: textfullscreen slots \(verb) <1-3>")
                }
                return Invocation(command: AgentCommand(action: verb == "load" ? .loadSlot : .saveSlot,
                                                        slot: slot, includeText: args.has("with-text")))
            case let other:
                throw UsageError("Unknown slots command \"\(other)\". Use list, load or save.")
            }
        case "export":
            let args = try Arguments(arguments, valued: ["format", "size", "output", "o", "fps", "codec"], switches: [])
            guard args.words.isEmpty else { throw UsageError("export takes only options, e.g. -o hello.png") }
            let output = args.value("output") ?? args.value("o")
            let format = try exportFormat(named: args.value("format"), output: output)
            var size: AgentExportSize?
            if let name = args.value("size") {
                guard let value = AgentExportSize(rawValue: name.lowercased()) else {
                    throw UsageError("--size must be one of \(AgentExportSize.list).")
                }
                size = value
            }
            var frameRate: AgentExportFrameRate?
            if let name = args.value("fps") {
                guard let value = Int(name).flatMap(AgentExportFrameRate.init) else {
                    throw UsageError("--fps must be one of \(AgentExportFrameRate.list).")
                }
                frameRate = value
            }
            var codec: AgentVideoCodec?
            if let name = args.value("codec") {
                guard let value = AgentVideoCodec(name: name) else { throw UsageError("--codec must be h265 or h264.") }
                codec = value
            }
            return Invocation(command: AgentCommand(action: .export, format: format, size: size, frameRate: frameRate,
                                                    codec: codec), output: output)
        default:
            throw UsageError("Unknown command \"\(subcommand)\". See `textfullscreen help`.")
        }
    }
}

/// The format asked for by name, or else by the file's ending. Nil when neither says, so the app
/// picks: GIF for text that moves or is animated, PNG for still text.
func exportFormat(named name: String?, output: String?) throws -> AgentExportFormat? {
    let ending = output.map { URL(fileURLWithPath: $0).pathExtension } ?? ""
    guard let wanted = name ?? (ending.isEmpty ? nil : ending) else { return nil }
    guard let format = AgentExportFormat(name: wanted) else {
        throw UsageError("Export can make: \(AgentExportFormat.allCases.map(\.rawValue).joined(separator: ", ")) (not \"\(wanted)\").")
    }
    return format
}

// MARK: - Running

/// What a command came to, both for people and as JSON.
struct Outcome {
    var ok: Bool
    var text: String
    var json: [String: Any]
    var exitCode: ExitCode { ok ? .ok : .appError }

    static func failure(_ message: String) -> Outcome {
        Outcome(ok: false, text: message, json: ["ok": false, "error": message])
    }
}

enum Runner {
    /// Sends the command and turns the answer into an `Outcome`. Export also writes the file the
    /// app sent back to `output`.
    static func run(_ invocation: Invocation, timeout: TimeInterval?) async -> Outcome {
        let command = invocation.command
        if let error = command.style?.validationError() { return .failure(error) }
        var client = AppClient()
        // Moving text takes a while to draw, and big pictures longer
        let isSlow = [nil, .screen, .twoK, .fourK].contains(command.size)
        client.timeout = timeout ?? (command.action == .export ? (isSlow ? 900 : 120) : 10)

        let response: AgentResponse
        do {
            response = try await client.send(command)
        } catch {
            return .failure("\(error)")
        }
        var json = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(response))) as? [String: Any] ?? [:]
        json["id"] = nil
        guard response.ok else { return Outcome(ok: false, text: response.error ?? "TextFullScreen couldn't do that.", json: json) }

        switch command.action {
        case .status:
            guard let status = response.status else { return .failure("TextFullScreen sent no status.") }
            return Outcome(ok: true, text: describe(status), json: json)
        case .listSlots:
            let lines = (response.slots ?? []).map { slot in
                "Slot \(slot.number): \(slot.summary)\(slot.hasText ? " (with text)" : "")"
            }
            return Outcome(ok: true, text: lines.joined(separator: "\n"), json: json)
        case .export:
            guard let data = response.exportData else { return .failure("TextFullScreen made no file.") }
            let ext = (response.format ?? command.format ?? .gif).fileExtension
            var destination = URL(fileURLWithPath: invocation.output ?? "TextFullScreen.\(ext)",
                                  relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            if destination.hasDirectoryPath || (try? destination.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                destination = destination.appending(path: "TextFullScreen.\(ext)")
            }
            destination = destination.standardizedFileURL
            do {
                try data.write(to: destination, options: .atomic)
            } catch {
                return .failure("The file couldn't be saved to \(destination.path): \(error.localizedDescription)")
            }
            json["exportData"] = nil
            json["path"] = destination.path
            return Outcome(ok: true, text: "Saved \(destination.path)", json: json)
        default:
            return Outcome(ok: true, text: response.message ?? "Done.", json: json)
        }
    }

    /// The status, for people.
    static func describe(_ status: AgentStatus) -> String {
        var lines = [
            "Text: " + (status.text.isEmpty ? "(empty)" : status.text),
            "Showing full screen: " + (status.isShowingText ? "yes" : "no") + (status.isTextBoxShown ? " (text box shown)" : ""),
            "Window full screen: " + (status.isWindowFullScreen ? "yes" : "no"),
            "Version: \(status.version) (\(status.build))",
            "Style:",
        ]
        if let data = try? JSONEncoder().encode(status.style),
           let style = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for option in StyleOption.all {
                guard let value = style[option.key] else { continue }
                lines.append("  \(option.flag): \(StyleOption.text(fromJSON: value))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// JSON text for `--json` and MCP results.
    static func jsonText(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Help

enum Help {
    static let general = """
    textfullscreen: show text as big as the screen allows, from Terminal or an AI agent.

    Usage: textfullscreen [--json] [--timeout <seconds>] <command> [options]

    Commands:
      show <text> [style options] [--fullscreen | --no-fullscreen]
                          Show text full screen. Use - (or pipe text in) to read standard input.
      write               Clear the text box and show it, ready to type.
      last                Show the text shown last.
      hide                Put the text box away, leaving the text.
      clear               Empty the text box.
      status              The text, whether it's shown, the main settings and the version.
      style [style options]
                          Change settings (also: set). See `textfullscreen help style`.
      slots [list]        List the saved settings slots.
      slots load <1-3>    Load a slot.
      slots save <1-3> [--with-text]
                          Save the current settings into a slot, with the text if asked.
      export [-o <path>] [--size small|medium|large|screen|2k|4k]
             [--format gif|mp4|png|jpeg|svg] [--fps <number>] [--codec h265|h264]
                          Save what's shown: a GIF or MP4 if the text moves or is animated, or
                          else a PNG, JPEG or SVG. The format comes from the path's ending if not given
                          (default ./TextFullScreen.gif for moving text, .png for still text).
                          --size is the pixels full screen fills (screen) if not given.
                          --fps is 10, 15, 24, 30 or 50 (default) for GIF; or 24, 30, 50, 60, 100
                          or 120 for MP4 (default: the fastest the screen can show).
                          --codec is for MP4 (default h265). --size isn't for SVG.
      pair                Ask the app to allow this tool. Done by itself the first time;
                          needed again after Reset Token in Settings.
      mcp                 Run a Model Context Protocol server on standard input and output.
      help [command]      This help, or the style options.
      --version           The tool's and app's version.

    Options:
      --json              Print the answer as JSON.
      --timeout <seconds> How long to wait for the app (default 10, export 120 or more). Both options
                          go before the command; --json may also go at its end.

    Exit status: 0 done, 1 the command was typed wrong, 2 the app failed or didn't answer.
    The Mac app must have Allow command-line control on (Settings ▸ Advanced, on by default).
    The first command makes the app ask you to allow the tool.
    """

    static var style: String {
        "Style options (for show and style):\n" + StyleOption.all.map(\.helpLine).joined(separator: "\n")
    }
}
