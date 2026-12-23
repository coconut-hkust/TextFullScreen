import AppKit
import Foundation

/// Sends commands to the TextFullScreen Mac app and waits for its answers (see `AgentProtocol`).
struct AppClient {
    /// How long to wait for an answer, in seconds.
    var timeout: TimeInterval = 10

    /// The app this tool belongs to: the one whose Contents/Helpers it sits in (following the
    /// /usr/local/bin link), or else whichever copy macOS knows by the bundle identifier.
    static var appURL: URL? {
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let helpers = executable.deletingLastPathComponent()
            let contents = helpers.deletingLastPathComponent()
            let app = contents.deletingLastPathComponent()
            if helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents", app.pathExtension == "app" {
                return app
            }
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: AgentProtocol.appBundleID)
    }

    /// The app's version, read from the app this tool sits in.
    static var appVersion: String? {
        guard let app = appURL, let info = Bundle(url: app)?.infoDictionary else { return nil }
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    // MARK: Token

    /// The tool's own copy of the app's token. (The app's is in its container, which macOS keeps
    /// other programs out of.)
    static var tokenURL: URL {
        URL.applicationSupportDirectory.appending(path: "textfullscreen-cli/token", directoryHint: .notDirectory)
    }

    /// Read afresh for each command, so a running MCP server picks up `textfullscreen pair`.
    static var token: String? {
        guard let text = try? String(contentsOf: tokenURL, encoding: .utf8), AgentProtocol.isToken(text) else { return nil }
        return text
    }

    private static func save(token: String) throws {
        let files = FileManager.default
        try files.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try? files.removeItem(at: tokenURL)
        guard files.createFile(atPath: tokenURL.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw AgentError("The token couldn't be saved to \(tokenURL.path).")
        }
    }

    /// How long the person has to answer the app's question.
    static let pairingTimeout: TimeInterval = 60

    /// Asks the app for its token; the app asks the person first.
    @discardableResult
    func pair() async throws -> String {
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        FileHandle.standardError.write(Data("textfullscreen: Choose Allow in TextFullScreen if it shows the code \(code).\n".utf8))
        let response = try await exchange(timeout: Self.pairingTimeout, activates: true) { id, port in
            try AgentProtocol.pairingURL(id: id, port: port, code: code)
        }
        guard let response else {
            throw AgentError("TextFullScreen wasn't allowed to be controlled: nobody chose Allow within \(Int(Self.pairingTimeout)) seconds. Check that Allow command-line control is on in TextFullScreen ▸ Settings ▸ Advanced, then try again.")
        }
        guard response.ok, let token = response.token, AgentProtocol.isToken(token) else {
            throw AgentError(response.error ?? "TextFullScreen's answer couldn't be read.")
        }
        try Self.save(token: token)
        return token
    }

    // MARK: Commands

    /// Sends `command`, opening the app if it isn't running, and returns its answer. Asks to be
    /// allowed first if it hasn't been yet.
    func send(_ command: AgentCommand) async throws -> AgentResponse {
        let token = if let saved = Self.token { saved } else { try await pair() }
        let activates = [.show, .write, .last].contains(command.action)
        let response = try await exchange(timeout: timeout, activates: activates) { id, port in
            try AgentProtocol.url(id: id, port: port, token: token, command: command)
        }
        guard let response else {
            throw AgentError("TextFullScreen didn't answer within \(timeout.formatted()) seconds. If its token was reset, run `textfullscreen pair` to allow this tool again.")
        }
        return response
    }

    /// Opens a link in the app and waits for the answer to it, or nil if none came in time.
    private func exchange(timeout: TimeInterval, activates: Bool,
                          link: (UUID, UInt16) throws -> URL) async throws -> AgentResponse? {
        guard let app = Self.appURL else {
            throw AgentError("TextFullScreen isn't installed. Put TextFullScreen.app in Applications.")
        }
        let listener = try ReplyListener()
        let id = UUID()
        let url = try link(id, listener.port)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
        } catch {
            throw AgentError("TextFullScreen couldn't be opened: \(error.localizedDescription)")
        }
        return await listener.response(to: id, timeout: timeout)
    }
}

/// Waits for the app's answer on a free port of 127.0.0.1, which other computers can't reach.
nonisolated final class ReplyListener: Sendable {
    let port: UInt16
    private let socketDescriptor: Int32
    /// More than any export needs.
    private static let longestAnswer = 512 * 1024 * 1024

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw AgentError("Couldn't open a port for the answer.") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0 // any free one
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isReady = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 4) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard isReady else {
            close(descriptor)
            throw AgentError("Couldn't open a port for the answer.")
        }
        socketDescriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { close(socketDescriptor) }

    /// The answer with this id, or nil after `timeout` seconds. Anything else that connects is
    /// passed over.
    func response(to id: UUID, timeout: TimeInterval) async -> AgentResponse? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let deadline = Date().addingTimeInterval(timeout)
                while Self.waitToRead(self.socketDescriptor, until: deadline) {
                    let connection = accept(self.socketDescriptor, nil, nil)
                    guard connection >= 0 else { continue }
                    // A stray connection that says nothing mustn't use up the whole wait
                    let data = Self.readAll(connection, until: deadline)
                    close(connection)
                    if let response = try? JSONDecoder().decode(AgentResponse.self, from: data), response.id == id.uuidString {
                        continuation.resume(returning: response)
                        return
                    }
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private static func waitToRead(_ descriptor: Int32, until deadline: Date) -> Bool {
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return false }
            var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let result = poll(&poller, 1, Int32(min(left * 1000, 60_000).rounded(.up)))
            if result > 0 { return true }
            if result < 0, errno != EINTR { return false }
        }
    }

    private static func readAll(_ descriptor: Int32, until deadline: Date) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count < longestAnswer, waitToRead(descriptor, until: min(deadline, Date().addingTimeInterval(2))) {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }
}
