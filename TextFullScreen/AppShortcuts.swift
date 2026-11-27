import AppIntents

/// The ready-made shortcuts the system offers without any setup: in Spotlight, Siri, the
/// Shortcuts app (which can add them to the Home Screen) and the Action button.
/// The intents themselves live in Shared/LaunchIntents.swift, because the widget
/// extension's controls run them too.
struct TextFullScreenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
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
            intent: ShowTextIntent(),
            phrases: [
                "Show text in \(.applicationName)",
                "Show something in \(.applicationName)",
            ],
            shortTitle: "Show Text",
            systemImageName: "text.bubble"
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
    }
}
