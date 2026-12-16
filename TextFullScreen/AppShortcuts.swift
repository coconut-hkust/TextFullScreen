import AppIntents

/// The ready-made shortcuts the system offers without any setup: in Spotlight, Siri, the
/// Shortcuts app (which can add them to the Home Screen) and the Action button.
/// The intents themselves live in Shared/LaunchIntents.swift, because the widget
/// extension's controls run them too; the ones only the app runs are next to what they use.
///
/// Every phrase names the app. Besides "TextFullScreen", the Info.plist's INAlternativeAppNames
/// let people say or type "Text Full Screen" or "Full Screen Text" for it. Shipped phrases are
/// what people have learned to say: add new ones, don't reword or remove old ones.
struct TextFullScreenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        // First, so it leads the app's actions in Spotlight
        AppShortcut(
            intent: ShowTextIntent(),
            phrases: [
                "Show text in \(.applicationName)",
                "Show something in \(.applicationName)",
                "Show text with \(.applicationName)",
                "Show something full screen with \(.applicationName)",
                "Make text big with \(.applicationName)",
            ],
            shortTitle: "Show Text",
            systemImageName: "text.bubble"
        )
        AppShortcut(
            intent: OpenRecentTextIntent(),
            phrases: [
                "Show \(\.$target) in \(.applicationName)",
                "Show \(\.$target) with \(.applicationName)",
                "Show a recent text in \(.applicationName)",
            ],
            shortTitle: "Show Recent Text",
            systemImageName: "text.bubble.badge.clock"
        )
        AppShortcut(
            intent: WriteTextIntent(),
            phrases: [
                "Write in \(.applicationName)",
                "Write text in \(.applicationName)",
                "New text in \(.applicationName)",
            ],
            shortTitle: "Write Text",
            systemImageName: "character.cursor.ibeam"
        )
        AppShortcut(
            intent: ShowLastTextIntent(),
            phrases: [
                "Show my last text in \(.applicationName)",
                "Show last text in \(.applicationName)",
            ],
            shortTitle: "Show Last Text",
            systemImageName: "clock.arrow.circlepath"
        )
        AppShortcut(
            intent: LoadSavedSettingsIntent(),
            phrases: [
                "Load \(\.$slot) in \(.applicationName)",
                "Load saved settings in \(.applicationName)",
            ],
            shortTitle: "Load Saved Settings",
            systemImageName: "square.stack"
        )
    }
}
