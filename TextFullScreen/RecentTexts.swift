import AppIntents
import CoreSpotlight

/// The last few texts shown full screen, newest first, kept so Spotlight, Siri and the Shortcuts
/// app can offer them again: typing a past message in Spotlight finds it, and "Show <message> in
/// TextFullScreen" works for each of them.
enum RecentTexts {
    /// The UserDefaults key the list is kept under.
    nonisolated static let key = "recentTexts"
    /// How many texts are kept.
    nonisolated static let limit = 10
    /// Longer texts aren't kept: they're unlikely to be shown again from Spotlight.
    nonisolated static let maxLength = 500

    /// The kept texts, newest first.
    nonisolated static var all: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    /// Puts a text that was just shown at the top of the list and in Spotlight.
    static func record(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxLength else { return }
        var list = all
        guard list.first != text else { return }
        list.removeAll { $0 == text }
        list.insert(text, at: 0)
        let dropped = Array(list.dropFirst(limit))
        UserDefaults.standard.set(Array(list.prefix(limit)), forKey: key)
        Task {
            let index = CSSearchableIndex.default()
            try? await index.indexAppEntities([RecentTextEntity(text: text)])
            if !dropped.isEmpty {
                try? await index.deleteAppEntities(identifiedBy: dropped, ofType: RecentTextEntity.self)
            }
        }
        TextFullScreenShortcuts.updateAppShortcutParameters()
    }

    /// Forgets every kept text, here and in Spotlight.
    static func clear() async {
        UserDefaults.standard.removeObject(forKey: key)
        try? await CSSearchableIndex.default().deleteAppEntities(ofType: RecentTextEntity.self)
        TextFullScreenShortcuts.updateAppShortcutParameters()
    }
}

/// A text to show full screen: one shown before, or one just typed in a Shortcuts or Spotlight
/// field. The text itself is the id, so it means the same thing on every device and saved
/// shortcuts keep working after it drops off the recent list.
struct RecentTextEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Text"
    static let defaultQuery = RecentTextQuery()

    var id: String

    @Property(title: "Text")
    var text: String

    init(text: String) {
        self.id = text
        self.text = text
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(id)",
            subtitle: "Show full screen",
            image: DisplayRepresentation.Image(systemName: "text.bubble")
        )
    }

    /// What Spotlight finds the text by: the text itself, and the app's names.
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.title = id
        attributes.contentDescription = "Show full screen in TextFullScreen"
        attributes.keywords = ["TextFullScreen", "Text Full Screen", "Show Text"]
        return attributes
    }
}

/// Finds texts for Show Recent Text: the recent ones, and whatever is typed in the search field,
/// so a new message can be shown too.
nonisolated struct RecentTextQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [RecentTextEntity] {
        identifiers.map(RecentTextEntity.init(text:))
    }

    func entities(matching string: String) async throws -> [RecentTextEntity] {
        let typed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = RecentTexts.all.filter { $0.localizedStandardContains(typed) }
        let texts = typed.isEmpty || matches.contains(typed) ? matches : [typed] + matches
        return texts.map(RecentTextEntity.init(text:))
    }

    func suggestedEntities() async throws -> [RecentTextEntity] {
        RecentTexts.all.map(RecentTextEntity.init(text:))
    }
}

/// Opens the app showing a recent text full screen. Spotlight runs it when one of the recent
/// texts it found is chosen.
struct OpenRecentTextIntent: OpenIntent {
    static let title: LocalizedStringResource = "Show Recent Text"
    static let description = IntentDescription(
        "Shows a text you showed before, full screen.",
        searchKeywords: ["Text Full Screen", "Previous Text", "History"]
    )

    /// Always open the app: the text is shown in its window.
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Text", requestValueDialog: "Which text should it show?")
    var target: RecentTextEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$target) full screen")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.pending = .show(target.text)
        RecentTexts.record(target.text)
        return .result()
    }
}

/// Forgets the recent texts, so Spotlight and Siri no longer offer them.
struct ClearRecentTextsIntent: AppIntent {
    static let title: LocalizedStringResource = "Clear Recent Texts"
    static let description = IntentDescription(
        "Removes the texts you showed before from Spotlight and Siri suggestions.",
        searchKeywords: ["Text Full Screen", "History", "Privacy"]
    )

    /// Nothing to show: it runs without opening the app.
    static let supportedModes: IntentModes = .background

    func perform() async throws -> some IntentResult & ProvidesDialog {
        await RecentTexts.clear()
        return .result(dialog: "Recent texts cleared.")
    }
}
