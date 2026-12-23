#if os(macOS)
import AppKit

/// Takes every textfullscreen:// link itself, before SwiftUI sees it.
///
/// SwiftUI answers a link by choosing a window for it, and a `WindowGroup` opens a new window each
/// time, so a burst of commands from the command-line tool filled the screen with windows. macOS
/// delivers links as "get URL" Apple events, and there's one handler per app: this replaces the
/// one that leads to SwiftUI, so a link can't open a window by itself. `MacLinks` opens one only
/// when there's none.
final class MacLinksAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before the event with the link that opened the app, if one did, is handled
        takeLinks()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Again, in case something put its own handler back while launching
        takeLinks()
        MacLinks.isLaunched = true
    }

    private func takeLinks() {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(getURL(_:replyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func getURL(_ event: NSAppleEventDescriptor, replyEvent: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: text) else { return }
        MacLinks.open(url)
    }
}

/// Carries out links one at a time, in the main window that's already open.
@MainActor
enum MacLinks {
    /// Set once the app has finished launching.
    static var isLaunched = false

    static func open(_ url: URL) {
        #if DEBUG
        if DebugSettingsLink.apply(url) { return }
        #endif
        if AgentBridge.handle(url) { return }
        guard let action = AppRouter.action(for: url) else { return }
        enqueue { _ = await perform(action) }
    }

    // MARK: One at a time

    private static var lastInLine: Task<Void, Never>?

    /// Runs `work` after everything asked for before it, so links in quick succession don't
    /// replace each other's `pending` action, or each find no window and open one.
    @discardableResult
    static func enqueue(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = lastInLine
        let task = Task {
            await previous?.value
            await work()
        }
        lastInLine = task
        return task
    }

    /// Has the main window carry out `action`, opening a window first if there's none. Returns
    /// once it has, or false if there was no window to do it.
    static func perform(_ action: AppRouter.Action) async -> Bool {
        guard await openWindowIfNeeded() else { return false }
        AppRouter.shared.pending = action
        return await settle()
    }

    /// Waits until the main window has carried out what it was asked, so an answer never comes
    /// before the change shows.
    static func settle() async -> Bool {
        if AppRouter.shared.pending != nil {
            guard await wait(seconds: 3, until: { AppRouter.shared.pending == nil }) else {
                // Not left waiting for whichever window opens next
                AppRouter.shared.pending = nil
                return false
            }
            try? await Task.sleep(for: .milliseconds(50)) // for the window to report what it shows now
        }
        return true
    }

    // MARK: The main window

    /// The open main window, on any desktop or in the Dock (not Settings, not a panel).
    static var mainWindow: NSWindow? {
        let windows = NSApplication.shared.windows.filter { window in
            window.canBecomeMain && !(window is NSPanel)
                && !(window.identifier?.rawValue.localizedCaseInsensitiveContains("settings") ?? false)
        }
        return windows.first(where: \.isVisible) ?? windows.first(where: \.isMiniaturized)
    }

    /// Makes sure there's a window to show text in. Only when none is open or in the Dock is one
    /// opened, and then the way clicking the app's Dock icon does, which also never adds one while
    /// another is open.
    private static func openWindowIfNeeded() async -> Bool {
        _ = await wait(seconds: 10) { isLaunched }
        let app = NSApplication.shared
        if app.isHidden { app.unhide(nil) }
        // While launching or unhiding, the app's own window is on its way
        if !(await wait(seconds: 1) { mainWindow != nil }) {
            reopen()
            guard await wait(seconds: 3, until: { mainWindow != nil }) else { return false }
        }
        if let window = mainWindow, window.isMiniaturized { window.deminiaturize(nil) }
        return true
    }

    /// Sends this app the event a click on its Dock icon sends.
    private static func reopen() {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: .currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        _ = try? event.sendEvent(options: .noReply, timeout: 1)
    }

    /// Checks `condition` until it's true, or returns false after `seconds`.
    static func wait(seconds: TimeInterval, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
