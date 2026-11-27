import AppIntents

// These intents are compiled into both the app and the TextFullScreenWidgets extension.
// The extension needs them so its Lock Screen and Control Center controls can name them as
// their action; the app needs them so that, because each one opens the app, the system runs
// perform() inside the app, where it can reach AppRouter. The extension builds with the
// WIDGET_EXTENSION condition, which leaves out the app-only AppRouter calls.

/// Opens the app with the text box showing and the keyboard up, ready to type something new.
struct WriteTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Write Text"
    static let description = IntentDescription("Opens TextFullScreen ready to type.")

    /// Always open the app: there is nothing to do without its window.
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        AppRouter.shared.pending = .write
        #endif
        return .result()
    }
}

/// Opens the app showing the given text full screen. With no text it acts like Write Text,
/// so a Show Text control that was added without a message still does something useful.
struct ShowTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Text"
    static let description = IntentDescription("Opens TextFullScreen showing your text full screen.")

    /// Always open the app: the text is shown in its window.
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Text", requestValueDialog: "What should it show?")
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$text) full screen")
    }

    init() {}

    /// Used by the Show Text control, which already knows the message.
    init(text: String) {
        self.text = text
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        AppRouter.shared.pending = trimmed.isEmpty ? .write : .show(text)
        #endif
        return .result()
    }
}

/// Opens the app showing the text it showed last, full screen.
struct ShowLastTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Last Text"
    static let description = IntentDescription("Opens TextFullScreen showing the last text again.")

    /// Always open the app: the text is shown in its window.
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        AppRouter.shared.pending = .lastText
        #endif
        return .result()
    }
}
