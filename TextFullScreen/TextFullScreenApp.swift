import SwiftUI

@main
struct TextFullScreenApp: App {
    #if os(iOS)
    /// Picks up Home Screen quick actions (touch and hold the app icon).
    @UIApplicationDelegateAdaptor(QuickActionsAppDelegate.self) private var quickActionsDelegate
    #endif

    init() {
        #if os(iOS) && canImport(WatchConnectivity)
        // Keeps the Apple Watch app's look in step with the settings here
        WatchSync.shared.activate()
        #endif
    }

    #if os(macOS)
    /// Takes textfullscreen:// links, so they don't each open a window.
    @NSApplicationDelegateAdaptor(MacLinksAppDelegate.self) private var macLinksDelegate
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                // textfullscreen:// links, including the one the widget opens
                .onOpenURL { url in
                    // A .tfsettings file from Files, Finder or AirDrop
                    if SettingsFileInbox.shared.open(url) { return }
                    #if os(macOS)
                    MacLinks.open(url) // only for a link that got past MacLinksAppDelegate
                    #else
                    #if DEBUG
                    if DebugSettingsLink.apply(url) { return }
                    #endif
                    if let action = AppRouter.action(for: url) { AppRouter.shared.pending = action }
                    #endif
                }
                .settingsFileInbox()
                #if os(macOS)
                // And such a link goes to an open window, rather than opening a new one
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onAppear {
                    // Optional: Set window to transparent or specific style if needed
                    // For standard app, default is fine.
                }
                #endif
        }
        #if os(macOS)
        .windowStyle(HiddenTitleBarWindowStyle()) // Modern frameless look
        .commands {
            // ⌘, opens the settings inside the window when it's full screen
            CommandGroup(replacing: .appSettings) { SettingsMenuItem() }

            // App menu ▸ About TextFullScreen, with a Get Support link under the version
            CommandGroup(replacing: .appInfo) {
                Button("About TextFullScreen") { showAboutPanel() }
            }

            // Help ▸ Get Support opens the app's GitHub page; Send Feedback opens the feedback form
            CommandGroup(replacing: .help) {
                Link("Get Support", destination: supportURL)
                Link("Send Feedback", destination: feedbackURL)
            }
        }
        #endif

        #if os(macOS)
        // App menu ▸ Settings… (⌘,): font and scrolling options
        Settings {
            SettingsView()
        }
        .defaultSize(width: 460, height: 620)
        .windowResizability(.contentSize) // Fixed width; height between the view's minimum and maximum
        #endif
    }
}

/// Where people get help with the app: its GitHub page.
let supportURL = URL(string: "https://github.com/coconut-hkust/TextFullScreen")!

/// The app's licence text on GitHub.
let licenseURL = URL(string: "https://github.com/coconut-hkust/TextFullScreen/blob/main/LICENSE.md")!
/// Credits and licences for the bundled Twemoji emoji font.
let emojiCreditsURL = URL(string: "https://github.com/coconut-hkust/TextFullScreen/blob/main/THIRD_PARTY_NOTICES.md")!

/// The developer's GitHub profile.
let developerURL = URL(string: "https://github.com/coconut-hkust")!

/// Where people send ideas and problems: the TextFullScreen Feedback Google Form.
let feedbackURL = URL(string: "https://docs.google.com/forms/d/e/1FAIpQLSedmBLQH6dR3TXbgIk9d6yJqk8UNzXldvfZYBfv9NcqmSQ2CA/viewform")!

#if os(macOS)
import AppKit

/// The standard About window, with a centred Get Support link to GitHub under the version.
@MainActor
private func showAboutPanel() {
    let centred = NSMutableParagraphStyle()
    centred.alignment = .center
    let credits = NSAttributedString(string: "Get Support", attributes: [
        .link: supportURL,
        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
        .paragraphStyle: centred,
    ])
    NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
    NSApplication.shared.activate()
}
#endif

#if DEBUG
/// Testing only, never in a release build: textfullscreen://debug-set?textLook=string:glow&scrollEnabled=bool:true
/// writes settings, so features can be tried on a device without tapping through Settings.
/// textfullscreen://debug-set?remove=textLook,textBlink deletes keys. Optional `text=` shows text afterwards.
enum DebugSettingsLink {
    @MainActor
    static func apply(_ url: URL) -> Bool {
        guard url.scheme == "textfullscreen", url.host() == "debug-set",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        let defaults = UserDefaults.standard
        var shown: String?
        for item in items {
            let value = item.value ?? ""
            switch item.name {
            case "text": shown = value
            case "remove": value.split(separator: ",").forEach { defaults.removeObject(forKey: String($0)) }
            default:
                let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                switch parts[0] {
                case "bool": defaults.set(parts[1] == "true", forKey: item.name)
                case "int": defaults.set(Int(parts[1]) ?? 0, forKey: item.name)
                case "double": defaults.set(Double(parts[1]) ?? 0, forKey: item.name)
                default: defaults.set(parts[1], forKey: item.name)
                }
            }
        }
        if let shown { AppRouter.shared.pending = .show(shown) }
        return true
    }
}
#endif
