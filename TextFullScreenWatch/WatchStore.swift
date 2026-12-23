import SwiftUI
import WatchConnectivity

/// The watch app's state: the look sent from the iPhone, the recent texts, and the text on show.
/// The look and recent texts are kept on the watch, so the app works without the iPhone nearby.
@MainActor
@Observable
final class WatchStore {
    static let shared = WatchStore()

    /// How the text looks, as last sent from the iPhone (or changed with the Digital Crown).
    var look: WatchLook {
        didSet { save(look, forKey: Self.lookKey) }
    }
    /// Texts shown before, newest first.
    private(set) var recents: [String] {
        didSet { UserDefaults.standard.set(recents, forKey: Self.recentsKey) }
    }
    /// The text shown full screen, or nil while editing.
    var shown: String?

    /// When the look was sent, so an older one arriving late doesn't replace a newer one.
    private var lookDate: Date {
        didSet { UserDefaults.standard.set(lookDate, forKey: Self.lookDateKey) }
    }

    static let recentLimit = 8
    /// A few emoji to show with one tap.
    static let quickEmoji = ["❤️", "👍", "😂", "🎉", "👋", "🙏", "🔥", "✅"]

    private static let lookKey = "watchLook"
    private static let lookDateKey = "watchLookDate"
    private static let recentsKey = "recentTexts"

    private init() {
        let defaults = UserDefaults.standard
        look = defaults.data(forKey: Self.lookKey)
            .flatMap { try? JSONDecoder().decode(WatchLook.self, from: $0) } ?? .standard
        lookDate = defaults.object(forKey: Self.lookDateKey) as? Date ?? .distantPast
        recents = defaults.stringArray(forKey: Self.recentsKey) ?? []
    }

    /// Shows `text` full screen and keeps it at the top of the recent texts.
    func show(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recents.removeAll { $0 == trimmed }
        recents.insert(trimmed, at: 0)
        if recents.count > Self.recentLimit { recents.removeLast(recents.count - Self.recentLimit) }
        shown = trimmed
    }

    func removeRecents(at offsets: IndexSet) {
        recents.remove(atOffsets: offsets)
    }

    /// Takes in what the iPhone sent: the look always, and a text to show straight away.
    func receive(_ payload: WatchPayload) {
        // The same look is handed over at every launch; only a newer one replaces crown changes
        if payload.sentAt > lookDate {
            look = payload.look
            lookDate = payload.sentAt
        }
        if let text = payload.text { show(text) }
    }

    private func save(_ look: WatchLook, forKey key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(look), forKey: key)
    }
}

/// Receives the look and texts the iPhone sends.
final class WatchSessionReceiver: NSObject, WCSessionDelegate {
    static let shared = WatchSessionReceiver()

    /// Starts listening to the iPhone. Safe to call more than once.
    func activate() {
        guard WCSession.isSupported(), WCSession.default.delegate == nil else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        // The latest look, sent while the app was closed
        deliver(session.receivedApplicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        deliver(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        deliver(applicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        deliver(userInfo)
    }

    private nonisolated func deliver(_ message: [String: Any]) {
        guard let payload = WatchPayload(message: message) else { return }
        Task { @MainActor in WatchStore.shared.receive(payload) }
    }
}
