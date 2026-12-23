import Foundation

/// A Model Context Protocol server over standard input and output: one JSON-RPC 2.0 message per
/// line. Only protocol messages go to standard output; notes go to standard error.
enum MCPServer {
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let latestVersion = "2025-06-18"

    /// One tool: its name, description, extra input properties, and how its arguments become a command.
    struct Tool {
        var name: String
        var title: String
        var description: String
        var properties: [String: Any] = [:]
        var required: [String] = []
        var includesStyle = false
        var readOnly = false
        /// Replaces or clears something that can't be brought back from here.
        var destructive = false
        var makeInvocation: ([String: Any]) throws -> Invocation
    }

    static let tools: [Tool] = [
        Tool(name: "show_text", title: "Show text full screen",
             description: "Shows text on the Mac as big as the screen allows, with the text box put away. Optional style settings are applied first. Replaces whatever is shown.",
             properties: [
                "text": ["type": "string", "minLength": 1, "description": "The text to show. Emoji and several lines are fine."],
                "windowFullScreen": ["type": "boolean", "description": "Also put the app's window into macOS full screen (true) or take it out (false)."],
             ],
             required: ["text"], includesStyle: true) { args in
            guard let text = args["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw UsageError("text is required.")
            }
            var command = AgentCommand(action: .show, text: text)
            let style = try styleArguments(args)
            command.style = style.isEmpty ? nil : style
            command.windowFullScreen = args["windowFullScreen"] as? Bool
            return Invocation(command: command)
        },
        Tool(name: "open_text_box", title: "Open the text box",
             description: "Clears the text box and shows it, ready for the person to type.") { _ in
            Invocation(command: AgentCommand(action: .write))
        },
        Tool(name: "show_last_text", title: "Show the last text",
             description: "Shows the text that was shown last, full screen.") { _ in
            Invocation(command: AgentCommand(action: .last))
        },
        Tool(name: "hide_text_box", title: "Hide the text box",
             description: "Puts the text box away so only the big text shows, leaving the text as it is.") { _ in
            Invocation(command: AgentCommand(action: .hide))
        },
        Tool(name: "clear_text", title: "Clear the text",
             description: "Empties the text box, so nothing is shown. This also forgets the last text.",
             destructive: true) { _ in
            Invocation(command: AgentCommand(action: .clear))
        },
        Tool(name: "get_status", title: "Get status",
             description: "Returns JSON: the current text, whether it's shown full screen, whether the window is in full screen, the app version, and the main style settings (same names as set_style).",
             readOnly: true) { _ in
            Invocation(command: AgentCommand(action: .status))
        },
        Tool(name: "set_style", title: "Change settings",
             description: "Changes how the text looks: font, weight, color, gradient, background, maximum size, moving text, effects and animations. Only the settings given change. Settings stay changed for the person afterwards.",
             includesStyle: true) { args in
            let style = try styleArguments(args)
            guard !style.isEmpty else { throw UsageError("Give at least one setting to change.") }
            return Invocation(command: AgentCommand(action: .style, style: style))
        },
        Tool(name: "list_slots", title: "List saved slots",
             description: "Lists the saved settings slots (1-3), with a summary of each and whether it kept its text.",
             readOnly: true) { _ in
            Invocation(command: AgentCommand(action: .listSlots))
        },
        Tool(name: "load_slot", title: "Load a saved slot",
             description: "Makes a saved slot's settings the current ones, and puts its text in the text box if it kept one.",
             properties: ["slot": ["type": "integer", "minimum": 1, "maximum": 3, "description": "The slot number, 1-3."]],
             required: ["slot"]) { args in
            Invocation(command: AgentCommand(action: .loadSlot, slot: try slotArgument(args)))
        },
        Tool(name: "save_slot", title: "Save to a slot",
             description: "Saves the current settings into a slot (1-3), replacing what was there.",
             properties: [
                "slot": ["type": "integer", "minimum": 1, "maximum": 3, "description": "The slot number, 1-3."],
                "includeText": ["type": "boolean", "description": "Keep the current text in the slot too. Default false."],
             ],
             required: ["slot"], destructive: true) { args in
            Invocation(command: AgentCommand(action: .saveSlot, slot: try slotArgument(args),
                                             includeText: args["includeText"] as? Bool ?? false))
        },
        Tool(name: "export_image", title: "Export a picture",
             description: "Saves what's shown now, with its background, effects and movement, at the given path on this Mac. Text that moves, blinks or is animated can only be saved as a GIF or MP4; still text only as PNG, JPEG or SVG (real vector shapes). Returns the saved path.",
             properties: [
                "path": ["type": "string", "minLength": 1, "description": "Absolute path of the file to write, e.g. /Users/me/Desktop/hello.png. An existing file is replaced."],
                "format": ["type": "string", "enum": AgentExportFormat.allCases.map(\.rawValue), "description": "The picture format. Default: from the path's ending, or if it has none, gif for moving or animated text and png for still text."],
                "size": ["type": "string", "enum": AgentExportSize.allCases.map(\.rawValue), "description": "Long side: small 480 px, medium 720 px, large 1080 px, 2k 2560 px, 4k 3840 px; or screen, the exact pixels full screen fills, below the notch if there is one (the default). A long GIF above large can be very big. Not used for svg, which has no fixed size."],
                "fps": ["type": "integer", "enum": AgentExportFrameRate.allCases.map(\.rawValue), "description": "GIF and MP4 only: pictures a second. Default 50 for GIF, and the fastest the screen can show for MP4. 60, 100 and 120 are for MP4 only."],
                "codec": ["type": "string", "enum": AgentVideoCodec.allCases.map(\.rawValue), "description": "MP4 only: h265 (default, smaller) or h264 (plays on more devices)."],
             ],
             required: ["path"], destructive: true) { args in
            guard let path = args["path"] as? String, !path.isEmpty else { throw UsageError("path is required.") }
            guard path.hasPrefix("/") || path.hasPrefix("~") else { throw UsageError("path must be absolute.") }
            let format = try exportFormat(named: args["format"] as? String, output: path)
            var size: AgentExportSize?
            if let name = args["size"] as? String {
                guard let value = AgentExportSize(rawValue: name) else { throw UsageError("size must be one of \(AgentExportSize.list).") }
                size = value
            }
            var frameRate: AgentExportFrameRate?
            if let fps = args["fps"] {
                guard let value = (fps as? Int).flatMap(AgentExportFrameRate.init) else {
                    throw UsageError("fps must be one of \(AgentExportFrameRate.list).")
                }
                frameRate = value
            }
            var codec: AgentVideoCodec?
            if let name = args["codec"] {
                guard let value = (name as? String).flatMap(AgentVideoCodec.init(name:)) else { throw UsageError("codec must be h265 or h264.") }
                codec = value
            }
            return Invocation(command: AgentCommand(action: .export, format: format, size: size, frameRate: frameRate,
                                                    codec: codec),
                              output: (path as NSString).expandingTildeInPath)
        },
    ]

    private static func slotArgument(_ args: [String: Any]) throws -> Int {
        guard let slot = args["slot"] as? Int, (1...3).contains(slot) else { throw UsageError("slot must be 1, 2 or 3.") }
        return slot
    }

    /// The style settings in a tool's arguments, checked like the command line's options.
    private static func styleArguments(_ args: [String: Any]) throws -> AgentStyle {
        var parsed: [String: Any] = [:]
        for option in StyleOption.all {
            guard let value = args[option.key] else { continue }
            switch option.parse(StyleOption.text(fromJSON: value)) {
            case .success(let value): parsed[option.key] = value
            case .failure(let error):
                // Name the property, not the command-line flag
                throw UsageError(error.description.replacingOccurrences(of: "--\(option.flag)", with: option.key))
            }
        }
        return try StyleOption.style(from: parsed)
    }

    static func toolList() -> [[String: Any]] {
        tools.map { tool in
            var properties = tool.properties
            if tool.includesStyle {
                for option in StyleOption.all { properties[option.key] = option.schema }
            }
            var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
            if !tool.required.isEmpty { schema["required"] = tool.required }
            return [
                "name": tool.name,
                "title": tool.title,
                "description": tool.description,
                "inputSchema": schema,
                "annotations": ["readOnlyHint": tool.readOnly, "destructiveHint": tool.destructive, "openWorldHint": false],
            ]
        }
    }

    // MARK: Running

    static func run() async {
        log("textfullscreen MCP server ready")
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
                send(error: -32700, message: "Parse error", id: NSNull())
                continue
            }
            // Batches were dropped from MCP, but answering each is harmless
            if let batch = object as? [[String: Any]] {
                for message in batch { await handle(message) }
            } else if let message = object as? [String: Any] {
                await handle(message)
            } else {
                send(error: -32600, message: "Invalid Request", id: NSNull())
            }
        }
    }

    private static func handle(_ message: [String: Any]) async {
        let id = message["id"]
        guard let method = message["method"] as? String else {
            // A response to something we never asked, or nonsense: nothing to answer
            if id != nil, message["result"] == nil, message["error"] == nil {
                send(error: -32600, message: "Invalid Request", id: id ?? NSNull())
            }
            return
        }
        let params = message["params"] as? [String: Any] ?? [:]
        // Notifications get no answer
        guard let id else {
            if method != "notifications/initialized", method != "notifications/cancelled" { log("Ignored notification \(method)") }
            return
        }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? latestVersion
            send(result: [
                "protocolVersion": supportedVersions.contains(asked) ? asked : latestVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "textfullscreen", "title": "TextFullScreen", "version": toolVersion],
                "instructions": "Controls the TextFullScreen Mac app, which shows text as big as the screen allows. Use show_text to put text on screen, get_status to see what's shown and the settings, set_style to change the look.",
            ], id: id)
        case "ping":
            send(result: [:], id: id)
        case "tools/list":
            send(result: ["tools": toolList()], id: id)
        case "tools/call":
            guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
                send(error: -32602, message: "Unknown tool: \(params["name"] ?? "")", id: id)
                return
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let outcome: Outcome
            do {
                outcome = await Runner.run(try tool.makeInvocation(arguments), timeout: nil)
            } catch {
                outcome = .failure("\(error)")
            }
            // Status and slots are most useful to an agent as JSON
            let text = tool.readOnly || !outcome.ok ? Runner.jsonText(outcome.json) : outcome.text
            send(result: ["content": [["type": "text", "text": text]], "isError": !outcome.ok], id: id)
        default:
            send(error: -32601, message: "Method not found: \(method)", id: id)
        }
    }

    private static func send(result: [String: Any], id: Any) {
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func send(error code: Int, message: String, id: Any) {
        write(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private static func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
