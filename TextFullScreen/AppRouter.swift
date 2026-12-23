import Foundation
import Observation
import CoreGraphics

/// Asks the main window to do something when the app is opened from outside: a Siri or Shortcuts
/// action, a Home Screen quick action, a Lock Screen or Control Center control, a widget, or a
/// textfullscreen:// link. The main window watches `pending`, carries it out and sets it back to nil.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    enum Action: Equatable {
        /// Show the text box with the keyboard up, ready to type something new.
        case write
        /// Show this text full screen, with the text box put away.
        case show(String)
        /// Text from a textfullscreen://show link, which any web page or app can open: it's shown
        /// only once the person says so, as it would replace what's on screen (and, while hosting
        /// Join Devices, on every joined device).
        case showFromLink(String)
        /// Show the text that was shown last, full screen.
        case lastText
        /// Put this text in the text box, leaving the text box shown or hidden as it is
        /// (loading a saved slot that kept its text).
        case replaceText(String)
        /// Put the text box away, leaving the text as it is (the command-line tool's `hide`).
        case hideTextBox
    }

    var pending: Action?

    /// What the main window shows now, and its size in points, for Export as GIF in Settings.
    var currentScene: TextScene?
    var displaySize: CGSize = .zero
    /// The text in the main window's text box, kept with the settings when a slot is saved.
    var currentText = ""
    /// Whether the main window's text box is shown, for the command-line tool's `status`.
    var isTextBoxShown = true
    /// A short message the main window shows for a few seconds, e.g. that a slot's wallpaper is gone.
    var notice: String?

    /// The UserDefaults key the last shown text is kept under, for `lastText`.
    nonisolated static let lastTextKey = "lastText"

    /// Forgets the last shown text, as when the text box is cleared or the defaults are loaded,
    /// so it's no longer kept on the device or shown under Show Last Text.
    static func forgetLastText() {
        UserDefaults.standard.removeObject(forKey: lastTextKey)
        #if os(iOS)
        QuickActions.refresh()
        #endif
    }

    /// Reads a textfullscreen:// link: textfullscreen://write, textfullscreen://last, or
    /// textfullscreen://show?text=Hello.
    nonisolated static func action(for url: URL) -> Action? {
        guard url.scheme?.lowercased() == "textfullscreen" else { return nil }
        switch (url.host() ?? "").lowercased() {
        case "write", "new", "": return .write
        case "last": return .lastText
        case "show":
            let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "text" }?.value ?? ""
            return text.isEmpty ? .write : .showFromLink(text)
        default: return nil
        }
    }
}
