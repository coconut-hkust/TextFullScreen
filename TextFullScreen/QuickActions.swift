#if os(iOS)
import UIKit

/// The Home Screen quick actions: touch and hold the app icon to get Write Text and
/// Show Last Text. They are set from code, not Info.plist, so Show Last Text can show
/// the start of the last text as its subtitle.
enum QuickActions {
    /// The quick action types. They only need to be unique within the app.
    private static let writeType = "fatpiggy121.TextFullScreen.write"
    private static let lastTextType = "fatpiggy121.TextFullScreen.lastText"

    /// How much of the last text the subtitle shows before cutting it off.
    private static let subtitleLength = 30

    /// Rebuilds the quick actions so Show Last Text's subtitle matches the current last text.
    static func refresh() {
        let write = UIApplicationShortcutItem(
            type: writeType,
            localizedTitle: String(localized: "Write Text"),
            localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(systemImageName: "character.cursor.ibeam")
        )
        let last = UIApplicationShortcutItem(
            type: lastTextType,
            localizedTitle: String(localized: "Show Last Text"),
            localizedSubtitle: lastTextSubtitle(),
            icon: UIApplicationShortcutIcon(systemImageName: "clock.arrow.circlepath")
        )
        UIApplication.shared.shortcutItems = [write, last]
    }

    /// The first line of the last text, cut to a short length, or nil when there is none yet.
    private static func lastTextSubtitle() -> String? {
        let text = UserDefaults.standard.string(forKey: AppRouter.lastTextKey) ?? ""
        let firstLine = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline)
            .first.map(String.init) ?? ""
        guard !firstLine.isEmpty else { return nil }
        guard firstLine.count > subtitleLength else { return firstLine }
        return String(firstLine.prefix(subtitleLength)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Passes a chosen quick action to the main window. Returns false for one it doesn't know.
    @discardableResult
    static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        switch item.type {
        case writeType: AppRouter.shared.pending = .write
        case lastTextType: AppRouter.shared.pending = .lastText
        default: return false
        }
        return true
    }
}

/// Lets the app see quick actions. A quick action that launches the app arrives in the
/// connection options here; one chosen while the app is running goes to the scene delegate.
final class QuickActionsAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let item = options.shortcutItem {
            QuickActions.handle(item)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = QuickActionsSceneDelegate.self
        return configuration
    }
}

/// Handles quick actions chosen while the app is already running, and keeps the quick
/// actions up to date as the app comes and goes. SwiftUI still runs the window itself.
final class QuickActionsSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(QuickActions.handle(shortcutItem))
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        QuickActions.refresh()
    }

    /// Refreshes again on the way out, so the subtitle shows text typed during this visit.
    func sceneWillResignActive(_ scene: UIScene) {
        QuickActions.refresh()
    }
}
#endif
