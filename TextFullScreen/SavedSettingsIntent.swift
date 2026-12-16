import AppIntents

/// A saved-settings slot, for Load Saved Settings. Raw values are kept in saved shortcuts, so
/// never change them; add a case here if DisplaySettings.slotCount grows.
enum SavedSettingsSlot: String, AppEnum {
    case slot1 = "1"
    case slot2 = "2"
    case slot3 = "3"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Saved Settings"
    static let caseDisplayRepresentations: [SavedSettingsSlot: DisplayRepresentation] = [
        .slot1: DisplayRepresentation(title: "Slot 1", synonyms: ["First Slot", "Settings 1"]),
        .slot2: DisplayRepresentation(title: "Slot 2", synonyms: ["Second Slot", "Settings 2"]),
        .slot3: DisplayRepresentation(title: "Slot 3", synonyms: ["Third Slot", "Settings 3"]),
    ]

    /// The slot's number, as DisplaySettings counts them.
    var number: Int { Int(rawValue) ?? 1 }
}

/// Opens the app with the settings saved in a slot, as if its card were tapped in the sidebar.
struct LoadSavedSettingsIntent: AppIntent {
    static let title: LocalizedStringResource = "Load Saved Settings"
    static let description = IntentDescription(
        "Opens TextFullScreen with the look saved in a slot, and its text if it kept one.",
        searchKeywords: ["Text Full Screen", "Slot", "Preset", "Style"]
    )

    /// Always open the app: the new look is shown in its window.
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Slot", requestValueDialog: "Which saved settings?")
    var slot: SavedSettingsSlot

    static var parameterSummary: some ParameterSummary {
        Summary("Load \(\.$slot)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let settings = DisplaySettings()
        guard settings.saved(inSlot: slot.number) != nil else {
            throw EmptySlotError(slot: slot.number)
        }
        settings.load(fromSlot: slot.number)
        return .result()
    }
}

/// Load Saved Settings was asked for a slot with nothing saved in it.
struct EmptySlotError: Error, CustomLocalizedStringResourceConvertible {
    let slot: Int

    var localizedStringResource: LocalizedStringResource {
        "Nothing is saved in slot \(slot) yet."
    }
}
