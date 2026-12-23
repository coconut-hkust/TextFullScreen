import Foundation

// textfullscreen: drives the TextFullScreen Mac app from Terminal, and serves MCP for AI agents.
// See docs/CLI.md.

/// The version of the app this tool belongs to, e.g. "1.014 (14)".
let toolVersion = AppClient.appVersion ?? "unknown"

/// Reads the global options, runs the command, prints the result and exits.
func main() async -> ExitCode {
    var arguments = Array(CommandLine.arguments.dropFirst())
    var json = false
    var timeout: TimeInterval?

    // Global options come before the command
    while let first = arguments.first, first.hasPrefix("-") {
        arguments.removeFirst()
        switch first {
        case "--json": json = true
        case "--timeout":
            guard let value = arguments.first.flatMap(Double.init), value > 0 else {
                return usage("--timeout needs a number of seconds.")
            }
            arguments.removeFirst()
            timeout = value
        case "-h", "--help": print(Help.general); return .ok
        case "-v", "--version": print("textfullscreen \(toolVersion)"); return .ok
        default:
            if first.hasPrefix("--timeout="), let value = Double(first.dropFirst("--timeout=".count)), value > 0 {
                timeout = value
            } else {
                return usage("Unknown option \(first). See `textfullscreen help`.")
            }
        }
    }
    // --json may also come last
    if arguments.last == "--json", !arguments.contains("--") {
        arguments.removeLast()
        json = true
    }

    guard let subcommand = arguments.first else { print(Help.general); return .usage }
    let rest = Array(arguments.dropFirst())
    switch subcommand {
    case "help":
        print(rest.first.map { ["style", "set", "show"].contains($0) } == true ? Help.style : Help.general)
        return .ok
    case "version":
        print("textfullscreen \(toolVersion)")
        return .ok
    case "pair":
        do {
            try await AppClient().pair()
            print("Allowed. The textfullscreen command can now control the app.")
            return .ok
        } catch {
            FileHandle.standardError.write(Data("textfullscreen: \(error)\n".utf8))
            return .appError
        }
    case "mcp":
        await MCPServer.run()
        return .ok
    default:
        break
    }

    let invocation: Invocation
    do {
        invocation = try CommandLineReader.invocation(subcommand: subcommand, arguments: rest)
    } catch {
        return usage("\(error)")
    }
    let outcome = await Runner.run(invocation, timeout: timeout)
    if json {
        print(Runner.jsonText(outcome.json))
    } else if outcome.ok {
        print(outcome.text)
    } else {
        FileHandle.standardError.write(Data(("textfullscreen: " + outcome.text + "\n").utf8))
    }
    return outcome.exitCode
}

func usage(_ message: String) -> ExitCode {
    FileHandle.standardError.write(Data(("textfullscreen: " + message + "\n").utf8))
    return .usage
}

exit(await main().rawValue)
