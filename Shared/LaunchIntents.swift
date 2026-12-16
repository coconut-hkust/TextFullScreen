import AppIntents

// These intents are compiled into both the app and the TextFullScreenWidgets extension.
// The extension needs them so its Lock Screen and Control Center controls can name them as
// their action; the app needs them so that, because each one opens the app, the system runs
// perform() inside the app, where it can reach AppRouter. The extension builds with the
// WIDGET_EXTENSION condition, which leaves out the app-only AppRouter calls.

/// Opens the app with the text box showing and the keyboard up, ready to type something new.
struct WriteTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Write Text"
    static let description = IntentDescription(
        "Opens TextFullScreen ready to type.",
        searchKeywords: ["Text Full Screen", "New Text", "Type"]
    )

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
///
/// This is the action Spotlight offers when someone types "Show Text" or the app's name: on Mac
/// the text can be typed right in Spotlight, and on iPhone and iPad Spotlight asks for it.
struct ShowTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Text"
    static let description = IntentDescription(
        "Shows your text as big as the screen allows.",
        searchKeywords: ["Text Full Screen", "Full Screen Text", "Big Text", "Banner", "Sign", "Display"]
    )

    /// Offered in Spotlight and the Shortcuts app.
    static let isDiscoverable = true

    /// Always open the app: the text is shown in its window.
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Text", requestValueDialog: "What should it show?")
    var text: String

    /// Whether the text moves across the screen or stays still. Left as set in the app unless
    /// chosen, so shortcuts made before this option existed behave as they did.
    @Parameter(title: "Motion", default: .asSet)
    var motion: TextMotionOption

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$text) full screen") {
            \.$motion
        }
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
        if let moving = motion.isMoving { DisplaySettings().scrollEnabled = moving }
        AppRouter.shared.pending = trimmed.isEmpty ? .write : .show(text)
        RecentTexts.record(trimmed)
        #endif
        return .result()
    }
}

/// How Show Text moves the text. Raw values are kept in saved shortcuts, so never change them.
enum TextMotionOption: String, AppEnum {
    /// Whatever Moving Text is set to in the app.
    case asSet
    /// The text shrinks to fit the screen and stays still.
    case still
    /// The text keeps a large size and moves across the screen.
    case moving

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Motion"
    static let caseDisplayRepresentations: [TextMotionOption: DisplayRepresentation] = [
        .asSet: "As Set in the App",
        .still: DisplayRepresentation(title: "Still", synonyms: ["Fitted", "Not Moving"]),
        .moving: DisplayRepresentation(title: "Moving", synonyms: ["Scrolling", "Marquee"]),
    ]

    /// The Moving Text setting to switch to, or nil to leave it as it is.
    var isMoving: Bool? {
        switch self {
        case .asSet: nil
        case .still: false
        case .moving: true
        }
    }
}

/// Opens the app showing the text it showed last, full screen.
struct ShowLastTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Last Text"
    static let description = IntentDescription(
        "Opens TextFullScreen showing the last text again.",
        searchKeywords: ["Text Full Screen", "Previous Text", "Again"]
    )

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
