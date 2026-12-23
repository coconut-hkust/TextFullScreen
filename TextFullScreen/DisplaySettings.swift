import SwiftUI
import CoreText

// MARK: - Stored Settings

/// The user's display preferences, saved in UserDefaults.
///
/// Add one to any view with `private var settings = DisplaySettings()`. Every copy reads and
/// writes the same stored values, so the Settings window and the main window stay in sync.
struct DisplaySettings: nonisolated DynamicProperty {
    @AppStorage("textFont") var font: TextFont = .standard
    @AppStorage("textWeight") var weight: TextWeight = .black
    @AppStorage("textColor") var color: TextColor = .black
    /// On: emoji are drawn with Twemoji, a vector emoji font, so they stay sharp however big they
    /// get. Off: Apple's emoji, which are pictures that blur when stretched to full screen.
    @AppStorage("sharpEmoji") var sharpEmoji = true
    /// The color pad's saved-color squares, in order; nil is an empty square. Stored separated by ";".
    @AppStorage("colorSlots") private var colorSlotsRaw = ""
    /// Colors saved by an earlier version, which kept a plain list. Moved into the squares on first use.
    @AppStorage("savedColors") private var oldSavedColorsRaw = ""

    nonisolated static let colorSlotCount = 40

    var colorSlots: [TextColor?] {
        get {
            Self.colorSlots(from: colorSlotsRaw.isEmpty ? oldSavedColorsRaw : colorSlotsRaw)
        }
        nonmutating set {
            colorSlotsRaw = Self.rawValue(of: newValue)
            oldSavedColorsRaw = ""
        }
    }

    nonisolated static func colorSlots(from raw: String) -> [TextColor?] {
        var slots: [TextColor?] = raw.isEmpty
            ? []
            : raw.split(separator: ";", omittingEmptySubsequences: false).map { TextColor(rawValue: String($0)) }
        slots += Array(repeating: nil, count: max(0, colorSlotCount - slots.count))
        return Array(slots.prefix(colorSlotCount))
    }

    nonisolated static func rawValue(of slots: [TextColor?]) -> String {
        slots.prefix(colorSlotCount).map { $0?.rawValue ?? "" }.joined(separator: ";")
    }

    /// Off: the text shrinks until all of it fits on screen (the original behavior).
    /// On: the text keeps a large size and moves across the screen.
    @AppStorage("scrollEnabled") var scrollEnabled = false
    /// While scrolling is off: how much of the screen the text may fill at most, in percent.
    @AppStorage("fillPercent") var fillPercent = 100
    @AppStorage("scrollMotion") var motion: ScrollMotion = .pan
    @AppStorage("panDirection") var panDirection: PanDirection = .rightToLeft
    @AppStorage("riseDirection") var riseDirection: RiseDirection = .bottomToTop
    /// Multiplier on the base scrolling speed; 1 is normal.
    @AppStorage("scrollSpeed") var scrollSpeed = 1.0
    /// Fraction of the largest text size that fits on screen while scrolling; 1 is the largest.
    @AppStorage("scrollTextSize") var scrollTextSize = 1.0
    /// Off: scrolling text uses the same Maximum size as fitted text. On: it has its own (`scrollTextSize`).
    @AppStorage("separateScrollSize") var separateScrollSize = false
    /// Pan: On keeps each row on its own line, all panning together. Off joins the rows into one line.
    @AppStorage("panKeepsRows") var panKeepsRows = false
    /// While scrolling with a gradient: whether the text moves, or the text stays still and the
    /// gradient flows through it.
    @AppStorage("scrollMover") var scrollMover: ScrollMover = .text

    // MARK: Gradient

    /// On: the text is painted with the gradient below instead of the single text color.
    @AppStorage("gradientEnabled") var gradientEnabled = false
    @AppStorage("gradientStyle") var gradientStyle: GradientStyle = .whole
    @AppStorage("gradientAnchor") var gradientAnchor: GradientAnchor = .screen
    @AppStorage("gradientDirection") var gradientDirection: GradientDirection = .blend
    @AppStorage("gradientRepeats") var gradientRepeats = false
    @AppStorage("gradientShadesBetween") var gradientShadesBetween = 3
    /// The gradient's colors in order, stored like `colorSlots`. Empty means the default colors;
    /// "none" means every color was removed from the pad.
    @AppStorage("gradientColors") private var gradientColorsRaw = ""

    var gradientColors: [TextColor] {
        get { Self.gradientColors(from: gradientColorsRaw) }
        nonmutating set {
            gradientColorsRaw = newValue.isEmpty ? "none" : newValue.map(\.rawValue).joined(separator: ";")
        }
    }

    nonisolated static func gradientColors(from raw: String) -> [TextColor] {
        if raw == "none" { return [] }
        let colors = raw.split(separator: ";").compactMap { TextColor(rawValue: String($0)) }
        return colors.isEmpty ? TextGradient.defaultColors : colors
    }

    /// The color pad's dots, stored as JSON next to the colors they make.
    @AppStorage("gradientPad") private var gradientPadRaw = ""
    /// The pad's wave slider, 0...1.
    @AppStorage("gradientOpacity") var gradientOpacity = GradientOpacity.standard
    @AppStorage("gradientTexture") var gradientTexture: GradientTexture = .grain
    /// The texture dial, 0...1 in sixteenths. 0 shows no texture.
    @AppStorage("gradientTextureAmount") var gradientTextureAmount = 0.0
    /// The appearance buttons at the top of the pad.
    @AppStorage("appScheme") var appScheme: AppScheme = .auto
    /// On: Settings shows the notes that explain each feature, under its section. Not part of
    /// the saved slots; Load Defaults turns it off again.
    @AppStorage("showsDescriptions") var showsDescriptions = false

    /// The color pad. Writing it also writes the gradient's colors. When the stored colors were
    /// changed another way (an older version, a saved slot), the pad is rebuilt from them.
    var gradientPad: ColorPadState {
        get {
            let colors = gradientColors
            if let pad = ColorPadState.decode(gradientPadRaw), pad.colors.map(\.rawValue) == colors.map(\.rawValue) {
                return pad
            }
            return ColorPadState(colors: colors)
        }
        nonmutating set {
            gradientPadRaw = newValue.json
            gradientColors = newValue.colors
        }
    }

    /// True when the text stays still and its gradient flows through it instead.
    var gradientMoves: Bool {
        scrollEnabled && scrollMover == .gradient && gradient != nil
    }

    /// The gradient to paint the text with, or nil while gradients are off.
    var gradient: TextGradient? {
        let pad = gradientPad
        let colors = pad.colors
        guard gradientEnabled, !colors.isEmpty else { return nil }
        return TextGradient(
            colors: colors, style: gradientStyle, anchor: gradientAnchor,
            direction: gradientDirection, repeats: gradientRepeats, shadesBetween: gradientShadesBetween,
            opacity: gradientOpacity, texture: gradientTexture, textureAmount: gradientTextureAmount,
            usesCustomColors: !pad.customColors.isEmpty
        )
    }

    // MARK: Effects and animations

    @AppStorage("textLook") var textLook: TextLook = .none
    @AppStorage("textBlink") var textBlink: TextBlink = .none
    @AppStorage("textAnimation") var textAnimation: TextAnimation = .none
    /// The glow or shadow color, or empty to pick one that suits the text.
    @AppStorage("effectColor") private var effectColorRaw = ""
    @AppStorage("effectStrength") var effectStrength = 0.5
    @AppStorage("effectSpeed") var effectSpeed = 1.0

    var effectColor: TextColor? {
        get { TextColor(rawValue: effectColorRaw) }
        nonmutating set { effectColorRaw = newValue?.rawValue ?? "" }
    }

    var effects: TextEffects {
        TextEffects(look: textLook, blink: textBlink, animation: textAnimation, color: effectColor,
                    strength: effectStrength, speed: effectSpeed)
    }

    /// True when the text shown changes from frame to frame: it moves, its gradient flows, or it
    /// blinks or is animated. The same as `TextScene.isAnimated`, for when nothing is typed.
    var isAnimated: Bool { scrollEnabled || gradientMoves || effects.isAnimated }

    // MARK: Dropped text

    /// On: Markdown dropped onto the main window (a .md file, or text that reads as Markdown) is
    /// shown as plain text, without its # * _ ` > and other formatting symbols.
    @AppStorage("dropConvertsMarkdown") var dropConvertsMarkdown = true

    // MARK: Wallpaper

    /// On: the chosen photo is shown behind the text instead of the plain (or glass) background.
    @AppStorage("wallpaperEnabled") var wallpaperEnabled = false
    /// The added photos and how each is cropped, newest first, stored as JSON. The pictures
    /// themselves are files, see `WallpaperFiles`.
    @AppStorage("wallpapers") private var wallpapersRaw = ""
    /// The chosen photo's id, or empty.
    @AppStorage("wallpaperID") var wallpaperID = ""

    var wallpapers: [Wallpaper] {
        get { (try? JSONDecoder().decode([Wallpaper].self, from: Data(wallpapersRaw.utf8))) ?? [] }
        nonmutating set {
            wallpapersRaw = (try? JSONEncoder().encode(newValue)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    /// A plain color wallpaper, chosen with the color pad.
    @AppStorage("wallpaperColor") var wallpaperColor: TextColor = .white
    /// A gradient wallpaper, chosen with the gradient pad: its dots as JSON, then the wave, texture
    /// and direction, as for the text's gradient.
    @AppStorage("wallpaperGradientPad") private var wallpaperGradientPadRaw = ""
    @AppStorage("wallpaperGradientOpacity") var wallpaperGradientOpacity = GradientOpacity.standard
    @AppStorage("wallpaperGradientTexture") var wallpaperGradientTexture: GradientTexture = .none
    @AppStorage("wallpaperGradientTextureAmount") var wallpaperGradientTextureAmount = 0.0
    @AppStorage("wallpaperGradientDirection") var wallpaperGradientDirection: GradientDirection = .blend

    var wallpaperGradientPad: ColorPadState {
        get { ColorPadState.decode(wallpaperGradientPadRaw) ?? .standard }
        nonmutating set { wallpaperGradientPadRaw = newValue.json }
    }

    /// The gradient wallpaper as it's drawn, or nil while its pad has no colors.
    var wallpaperGradient: TextGradient? {
        Self.wallpaperGradient(pad: wallpaperGradientPad, opacity: wallpaperGradientOpacity,
                               texture: wallpaperGradientTexture, textureAmount: wallpaperGradientTextureAmount,
                               direction: wallpaperGradientDirection)
    }

    static func wallpaperGradient(pad: ColorPadState, opacity: Double, texture: GradientTexture,
                                  textureAmount: Double, direction: GradientDirection) -> TextGradient? {
        guard !pad.colors.isEmpty else { return nil }
        return TextGradient(
            colors: pad.colors, style: .whole, anchor: .screen, direction: direction,
            repeats: false, shadesBetween: 0, opacity: opacity,
            texture: texture, textureAmount: textureAmount,
            usesCustomColors: !pad.customColors.isEmpty
        )
    }

    /// Colors and gradients saved with Save Color or Save Gradient, newest first, stored as JSON.
    @AppStorage("wallpaperFills") private var wallpaperFillsRaw = ""

    var wallpaperFills: [WallpaperFill] {
        get { (try? JSONDecoder().decode([WallpaperFill].self, from: Data(wallpaperFillsRaw.utf8))) ?? [] }
        nonmutating set {
            wallpaperFillsRaw = (try? JSONEncoder().encode(newValue)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    /// The Color or Gradient tile's current settings, as they'd be saved.
    var currentFill: WallpaperFill? { fill(forTile: wallpaperID) }

    /// The Color tile's (`WallpaperBackground.colorID`) or Gradient tile's settings, as they'd be saved.
    func fill(forTile id: String) -> WallpaperFill? {
        switch id {
        case WallpaperBackground.colorID:
            return WallpaperFill(color: wallpaperColor.rawValue)
        case WallpaperBackground.gradientID:
            return WallpaperFill(
                gradientPad: wallpaperGradientPad.json, opacity: wallpaperGradientOpacity,
                texture: wallpaperGradientTexture.rawValue, textureAmount: wallpaperGradientTextureAmount,
                direction: wallpaperGradientDirection.rawValue
            )
        default:
            return nil
        }
    }

    /// The chosen photo, whether or not the wallpaper is switched on.
    var selectedWallpaper: Wallpaper? {
        wallpapers.first { $0.id.uuidString == wallpaperID }
    }

    /// What to show behind the text, or nil for the plain background.
    var activeBackground: WallpaperBackground? {
        guard wallpaperEnabled else { return nil }
        switch wallpaperID {
        case WallpaperBackground.colorID: return .color(wallpaperColor)
        case WallpaperBackground.gradientID: return wallpaperGradient.map(WallpaperBackground.gradient)
        case WallpaperBackground.cameraID: return .camera
        default:
            if let fill = wallpaperFills.first(where: { $0.id.uuidString == wallpaperID }) { return fill.background }
            return selectedWallpaper.map(WallpaperBackground.photo)
        }
    }

    /// The text color as it's drawn in `scheme`. On the plain background, text the same color as
    /// the page would vanish, so the default black shows as white in Dark Mode (on the black page),
    /// and white shows as black in Light Mode. Over a wallpaper the chosen color is kept as it is.
    func textColor(in scheme: ColorScheme, onPlainBackground: Bool) -> TextColor {
        guard onPlainBackground else { return color }
        switch scheme {
        case .dark where color.rawValue == TextColor.black.rawValue: return .white
        case .light where color.rawValue == TextColor.white.rawValue: return .black
        default: return color
        }
    }

    /// The size scrolling text is drawn at, as a fraction of the largest that fits.
    var scrollSizeInUse: Double {
        separateScrollSize ? scrollTextSize : Double(fillPercent) / 100
    }

    static let fillPercentRange = 80...100
    static let scrollSpeedRange = 0.25...4.0
    static let scrollTextSizeRange = 0.2...1.0

    /// The way the text travels, combining the motion with that motion's direction.
    var scrollDirection: ScrollDirection {
        switch motion {
        case .pan: panDirection == .rightToLeft ? .left : .right
        case .rise: riseDirection == .bottomToTop ? .up : .down
        }
    }

    // MARK: Saved slots

    static let slotCount = 3

    /// The settings saved in a slot (numbered from 1), or nil if it's empty.
    func saved(inSlot slot: Int) -> SavedSettings? {
        guard let json = slotJSON(slot) else { return nil }
        return try? JSONDecoder().decode(SavedSettings.self, from: Data(json.utf8))
    }

    /// Saves the current settings into a slot, replacing what was there, and with `includingText`
    /// the text showing now. The wallpaper is kept by its id, so moving photos about doesn't matter.
    func save(toSlot slot: Int, includingText: Bool) {
        let text = AppRouter.shared.currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = SavedSettings(
            font: font.rawValue, weight: weight.rawValue, color: color.rawValue,
            fillPercent: fillPercent, scrollEnabled: scrollEnabled, motion: motion.rawValue,
            panDirection: panDirection.rawValue, riseDirection: riseDirection.rawValue,
            scrollSpeed: scrollSpeed, scrollTextSize: scrollTextSize,
            separateScrollSize: separateScrollSize, panKeepsRows: panKeepsRows,
            scrollMover: scrollMover.rawValue,
            colorSlots: Self.rawValue(of: colorSlots),
            gradientEnabled: gradientEnabled, gradientStyle: gradientStyle.rawValue,
            gradientAnchor: gradientAnchor.rawValue, gradientDirection: gradientDirection.rawValue,
            gradientRepeats: gradientRepeats, gradientShadesBetween: gradientShadesBetween,
            gradientColors: gradientColorsRaw,
            gradientPad: gradientPadRaw, gradientOpacity: gradientOpacity, gradientTexture: gradientTexture.rawValue,
            gradientTextureAmount: gradientTextureAmount, appScheme: appScheme.rawValue,
            sharpEmoji: sharpEmoji, effects: effects,
            text: includingText && !text.isEmpty ? text : nil,
            wallpaperEnabled: wallpaperEnabled, wallpaperID: wallpaperID,
            wallpaperColor: wallpaperColor.rawValue, wallpaperGradientPad: wallpaperGradientPadRaw,
            wallpaperGradientOpacity: wallpaperGradientOpacity,
            wallpaperGradientTexture: wallpaperGradientTexture.rawValue,
            wallpaperGradientTextureAmount: wallpaperGradientTextureAmount,
            wallpaperGradientDirection: wallpaperGradientDirection.rawValue,
            // A photo's crop can be changed later, so the slot keeps its own copy
            wallpaperCrop: wallpapers.first { $0.id.uuidString == wallpaperID }?.crop
        )
        guard let data = try? JSONEncoder().encode(current) else { return }
        setSlotJSON(String(decoding: data, as: UTF8.self), slot)
    }

    /// Makes the settings in a slot the current ones, and puts its text in the text box if it kept
    /// one. Anything the slot can't restore is left as it is.
    func load(fromSlot slot: Int) {
        guard let saved = saved(inSlot: slot) else { return }
        if let text = saved.text, !text.isEmpty { AppRouter.shared.pending = .replaceText(text) }
        if let value = TextFont(rawValue: saved.font) { font = value }
        if let value = TextWeight(rawValue: saved.weight) { weight = value }
        if let value = TextColor(rawValue: saved.color) { color = value }
        fillPercent = min(max(saved.fillPercent, Self.fillPercentRange.lowerBound), Self.fillPercentRange.upperBound)
        scrollEnabled = saved.scrollEnabled
        if let value = ScrollMotion(rawValue: saved.motion) { motion = value }
        if let value = PanDirection(rawValue: saved.panDirection) { panDirection = value }
        if let value = RiseDirection(rawValue: saved.riseDirection) { riseDirection = value }
        scrollSpeed = saved.scrollSpeed
        scrollTextSize = saved.scrollTextSize
        // Slots saved before this choice existed kept the two sizes apart
        separateScrollSize = saved.separateScrollSize ?? true
        panKeepsRows = saved.panKeepsRows ?? false
        scrollMover = saved.scrollMover.flatMap(ScrollMover.init(rawValue:)) ?? .text
        // Slots saved before colors were included leave the saved colors as they are
        if let raw = saved.colorSlots { colorSlots = Self.colorSlots(from: raw) }
        // Slots saved before gradients existed had none
        gradientEnabled = saved.gradientEnabled ?? false
        if let value = saved.gradientStyle.flatMap(GradientStyle.init(rawValue:)) { gradientStyle = value }
        if let value = saved.gradientAnchor.flatMap(GradientAnchor.init(rawValue:)) { gradientAnchor = value }
        if let value = saved.gradientDirection.flatMap(GradientDirection.init(rawValue:)) { gradientDirection = value }
        if let value = saved.gradientRepeats { gradientRepeats = value }
        if let value = saved.gradientShadesBetween { gradientShadesBetween = value }
        if let value = saved.gradientColors { gradientColorsRaw = value }
        if let value = saved.gradientPad { gradientPadRaw = value }
        if let value = saved.gradientOpacity { gradientOpacity = value }
        if let value = saved.gradientTexture.flatMap(GradientTexture.init(rawValue:)) { gradientTexture = value }
        if let value = saved.gradientTextureAmount { gradientTextureAmount = value }
        if let value = saved.appScheme.flatMap(AppScheme.init(rawValue:)) { appScheme = value }
        // Slots saved before this choice existed get sharp emoji, the default
        sharpEmoji = saved.sharpEmoji ?? true
        // Slots saved before effects existed have none
        setEffects(saved.effects ?? .none)
        loadWallpaper(from: saved, slot: slot)
    }

    /// The wallpaper part of loading a slot, exactly as it was saved. Slots saved before the
    /// wallpaper was kept had none, so they load with it off. If the slot's photo or saved color
    /// has been removed since, the wallpaper is turned off and a notice says why.
    private func loadWallpaper(from saved: SavedSettings, slot: Int) {
        guard let enabled = saved.wallpaperEnabled else {
            wallpaperEnabled = false
            return
        }
        if let value = saved.wallpaperColor.flatMap(TextColor.init(rawValue:)) { wallpaperColor = value }
        if let value = saved.wallpaperGradientPad { wallpaperGradientPadRaw = value }
        if let value = saved.wallpaperGradientOpacity { wallpaperGradientOpacity = value }
        if let value = saved.wallpaperGradientTexture.flatMap(GradientTexture.init(rawValue:)) { wallpaperGradientTexture = value }
        if let value = saved.wallpaperGradientTextureAmount { wallpaperGradientTextureAmount = value }
        if let value = saved.wallpaperGradientDirection.flatMap(GradientDirection.init(rawValue:)) { wallpaperGradientDirection = value }
        if case .missing = wallpaper(of: saved) {
            wallpaperEnabled = false
            wallpaperID = ""
            AppRouter.shared.notice = "Slot \(slot)'s wallpaper was removed, so the wallpaper is off."
            return
        }
        let id = saved.wallpaperID ?? ""
        // The photo's crop as it was when the slot was saved
        if let crop = saved.wallpaperCrop, let index = wallpapers.firstIndex(where: { $0.id.uuidString == id }),
           wallpapers[index].crop != crop {
            var list = wallpapers
            list[index].crop = crop
            wallpapers = list
        }
        wallpaperID = id
        wallpaperEnabled = enabled
    }

    /// What a slot shows behind the text.
    enum SlotWallpaper {
        /// No wallpaper: the plain page.
        case none
        case background(WallpaperBackground)
        /// The slot's photo or saved color or gradient has been removed since.
        case missing
    }

    func wallpaper(of saved: SavedSettings) -> SlotWallpaper {
        // Slots saved before the wallpaper was kept had none
        guard let enabled = saved.wallpaperEnabled else { return .none }
        let id = saved.wallpaperID ?? ""
        // A missing photo counts even while the wallpaper is off, as turning it on would find nothing
        let isPhotoOrFill = UUID(uuidString: id) != nil
        if isPhotoOrFill, !wallpapers.contains(where: { $0.id.uuidString == id }),
           !wallpaperFills.contains(where: { $0.id.uuidString == id }) {
            return .missing
        }
        guard enabled else { return .none }
        switch id {
        case WallpaperBackground.colorID:
            return .background(.color(saved.wallpaperColor.flatMap(TextColor.init(rawValue:)) ?? .white))
        case WallpaperBackground.gradientID:
            let gradient = Self.wallpaperGradient(
                pad: saved.wallpaperGradientPad.flatMap(ColorPadState.decode) ?? .standard,
                opacity: saved.wallpaperGradientOpacity ?? GradientOpacity.standard,
                texture: saved.wallpaperGradientTexture.flatMap(GradientTexture.init(rawValue:)) ?? .none,
                textureAmount: saved.wallpaperGradientTextureAmount ?? 0,
                direction: saved.wallpaperGradientDirection.flatMap(GradientDirection.init(rawValue:)) ?? .blend
            )
            return gradient.map { .background(.gradient($0)) } ?? .none
        case WallpaperBackground.cameraID:
            return .background(.camera)
        default:
            if let fill = wallpaperFills.first(where: { $0.id.uuidString == id }) {
                return fill.background.map(SlotWallpaper.background) ?? .none
            }
            if var photo = wallpapers.first(where: { $0.id.uuidString == id }) {
                // Framed as it was saved, even if the photo has been cropped differently since
                if let crop = saved.wallpaperCrop { photo.crop = crop }
                return .background(.photo(photo))
            }
            return .none
        }
    }

    /// The slots whose wallpaper is the photo or saved color or gradient with this id.
    func slots(usingWallpaper id: UUID) -> [Int] {
        (1...Self.slotCount).filter { saved(inSlot: $0)?.wallpaperID == id.uuidString }
    }

    private func setEffects(_ value: TextEffects) {
        textLook = value.look
        textBlink = value.blink
        textAnimation = value.animation
        effectColor = value.color
        effectStrength = min(max(value.strength, 0), 1)
        effectSpeed = min(max(value.speed, TextEffects.speedRange.lowerBound), TextEffects.speedRange.upperBound)
    }

    /// Puts every setting back to how the app first starts, and removes all saved colors. The
    /// wallpaper is switched off and its color, gradient and camera go back to how they start.
    /// What the person made is kept: the saved-settings slots, the added photos and the saved
    /// wallpaper colors and gradients. Values match the declarations above.
    func loadDefaults() {
        font = .standard
        weight = .black
        color = .black
        colorSlots = Array(repeating: nil, count: Self.colorSlotCount)
        scrollEnabled = false
        fillPercent = 100
        motion = .pan
        panDirection = .rightToLeft
        riseDirection = .bottomToTop
        scrollSpeed = 1
        scrollTextSize = 1
        separateScrollSize = false
        panKeepsRows = false
        scrollMover = .text
        gradientEnabled = false
        gradientStyle = .whole
        gradientAnchor = .screen
        gradientDirection = .blend
        gradientRepeats = false
        gradientShadesBetween = 3
        gradientColorsRaw = ""
        gradientPadRaw = ""
        gradientOpacity = GradientOpacity.standard
        gradientTexture = .grain
        gradientTextureAmount = 0
        appScheme = .auto
        sharpEmoji = true
        dropConvertsMarkdown = true
        showsDescriptions = false
        setEffects(.none)

        // Wallpaper: off, with nothing chosen, and the Color and Gradient tiles as they start
        wallpaperEnabled = false
        wallpaperID = ""
        wallpaperColor = .white
        wallpaperGradientPadRaw = ""
        wallpaperGradientOpacity = GradientOpacity.standard
        wallpaperGradientTexture = .none
        wallpaperGradientTextureAmount = 0
        wallpaperGradientDirection = .blend
        #if os(iOS) || os(macOS)
        MirrorCamera.shared.position = .front
        MirrorCamera.shared.zoom = 1
        #endif

        // Choices kept by single pages: Export's options, and the color pad's tab and slider kind
        for key in ["exportFormat", "movingExportFormat", "gifSize", "gifFrameRate", "videoFrameRate", "videoCodec",
                    "colorPadTab", "colorPadSliderMode"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // And the texts shown, kept for Show Last Text and offered in Spotlight and Siri
        AppRouter.forgetLastText()
        Task { await RecentTexts.clear() }
    }

    func clear(slot: Int) {
        setSlotJSON(nil, slot)
    }

    // Each slot holds its settings as JSON. Kept in AppStorage so views update when a slot changes.
    @AppStorage("savedSettings1") private var slot1: String?
    @AppStorage("savedSettings2") private var slot2: String?
    @AppStorage("savedSettings3") private var slot3: String?

    private func slotJSON(_ slot: Int) -> String? {
        switch slot {
        case 1: slot1
        case 2: slot2
        default: slot3
        }
    }

    private func setSlotJSON(_ json: String?, _ slot: Int) {
        switch slot {
        case 1: slot1 = json
        case 2: slot2 = json
        default: slot3 = json
        }
    }
}

/// A snapshot of every display setting, as kept in a saved slot.
nonisolated struct SavedSettings: Codable, Sendable {
    var font: String
    var weight: String
    var color: String
    var fillPercent: Int
    var scrollEnabled: Bool
    var motion: String
    var panDirection: String
    var riseDirection: String
    var scrollSpeed: Double
    var scrollTextSize: Double
    /// Nil in slots saved before this choice existed.
    var separateScrollSize: Bool?
    /// Nil in slots saved before this choice existed.
    var panKeepsRows: Bool?
    /// Nil in slots saved before this choice existed.
    var scrollMover: String?
    /// The saved colors, in the same form as `DisplaySettings.colorSlots`. Nil in slots saved
    /// before colors were included.
    var colorSlots: String?
    // Gradient settings; all nil in slots saved before gradients existed.
    var gradientEnabled: Bool?
    var gradientStyle: String?
    var gradientAnchor: String?
    var gradientDirection: String?
    var gradientRepeats: Bool?
    var gradientShadesBetween: Int?
    var gradientColors: String?
    var gradientPad: String?
    var gradientOpacity: Double?
    var gradientTexture: String?
    var gradientTextureAmount: Double?
    var appScheme: String?
    /// Nil in slots saved before this choice existed.
    var sharpEmoji: Bool?
    /// Nil in slots saved before effects existed.
    var effects: TextEffects?
    /// The text showing when the slot was saved. Nil in slots saved before text was kept, or
    /// with nothing typed.
    var text: String? = nil
    // The wallpaper, as in `DisplaySettings`; all nil in slots saved before it was kept.
    // A photo or saved color is kept by its id.
    var wallpaperEnabled: Bool? = nil
    var wallpaperID: String? = nil
    var wallpaperColor: String? = nil
    var wallpaperGradientPad: String? = nil
    var wallpaperGradientOpacity: Double? = nil
    var wallpaperGradientTexture: String? = nil
    var wallpaperGradientTextureAmount: Double? = nil
    var wallpaperGradientDirection: String? = nil
    /// The photo's crop and zoom when the slot was saved.
    var wallpaperCrop: WallpaperCrop? = nil

    /// How many saved colors the slot holds, if it holds them.
    var savedColorCount: Int? {
        colorSlots.map { DisplaySettings.colorSlots(from: $0).compactMap { $0 }.count }
    }

    /// A short description for the slot's row, e.g. "SF Pro · Black · 100% · 3 colors".
    var summary: String {
        let fontName = TextFont(rawValue: font)?.displayName ?? "Font"
        let weightName = TextWeight(rawValue: weight)?.displayName ?? ""
        let layout = scrollEnabled
            ? (ScrollMotion(rawValue: motion)?.displayName ?? "Moving")
            : "\(fillPercent)%"
        let colors = savedColorCount.map { $0 == 0 ? "" : $0 == 1 ? "1 color" : "\($0) colors" } ?? ""
        let gradient = gradientEnabled == true
            ? (GradientStyle(rawValue: gradientStyle ?? "")?.displayName ?? "Gradient") + " gradient"
            : ""
        let look = effects.map { [$0.look == .none ? "" : $0.look.displayName,
                                  $0.blink == .none ? "" : $0.blink.displayName,
                                  $0.animation == .none ? "" : $0.animation.displayName] } ?? []
        return ([fontName, weightName, layout, gradient] + look + [colors]).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// MARK: - Color

/// The color of the big text, stored as sRGB components.
nonisolated struct TextColor: Hashable, Sendable, RawRepresentable {
    var red: Double
    var green: Double
    var blue: Double
    var opacity: Double = 1

    static let black = TextColor(red: 0, green: 0, blue: 0)
    static let white = TextColor(red: 1, green: 1, blue: 1)

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity) }

    init(red: Double, green: Double, blue: Double, opacity: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    init(_ color: Color) {
        let resolved = color.resolve(in: EnvironmentValues())
        self.init(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue), opacity: Double(resolved.opacity))
    }

    // MARK: Hue, saturation and brightness (all 0...1)

    init(hue: Double, saturation: Double, brightness: Double) {
        let h = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let s = min(max(saturation, 0), 1), v = min(max(brightness, 0), 1)
        let i = Int(h.rounded(.down)) % 6
        let f = h - h.rounded(.down)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: self.init(red: v, green: t, blue: p)
        case 1: self.init(red: q, green: v, blue: p)
        case 2: self.init(red: p, green: v, blue: t)
        case 3: self.init(red: p, green: q, blue: v)
        case 4: self.init(red: t, green: p, blue: v)
        default: self.init(red: v, green: p, blue: q)
        }
    }

    var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let maxC = max(red, green, blue), minC = min(red, green, blue), delta = maxC - minC
        var hue = 0.0
        if delta > 0 {
            if maxC == red { hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxC == green { hue = (blue - red) / delta + 2 }
            else { hue = (red - green) / delta + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, maxC == 0 ? 0 : delta / maxC, maxC)
    }

    // MARK: Hex

    /// Reads "#RRGGBB" or "RRGGBB".
    init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// e.g. "#FF8000"
    var hex: String {
        let byte = { (v: Double) in Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// e.g. "0.000,0.478,1.000,1.000"
    init?(rawValue: String) {
        let parts = rawValue.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        self.init(red: parts[0], green: parts[1], blue: parts[2], opacity: parts[3])
    }

    var rawValue: String {
        [red, green, blue, opacity].map { String(format: "%.3f", min(max($0, 0), 1)) }.joined(separator: ",")
    }
}

// MARK: - Font

/// Apple's own system typefaces.
nonisolated enum SystemTypeface: String, CaseIterable, Identifiable, Sendable {
    case sfPro, sfProRounded, newYork, sfMono

    var id: Self { self }

    var displayName: String {
        switch self {
        case .sfPro: "SF Pro (Default)"
        case .sfProRounded: "SF Pro Rounded"
        case .newYork: "New York"
        case .sfMono: "SF Mono"
        }
    }

    var design: Font.Design {
        switch self {
        case .sfPro: .default
        case .sfProRounded: .rounded
        case .newYork: .serif
        case .sfMono: .monospaced
        }
    }
}

/// The typeface the big text is drawn in: one of Apple's system typefaces or any installed font family.
nonisolated enum TextFont: Hashable, Sendable, RawRepresentable, Codable {
    case system(SystemTypeface)
    case family(String)

    /// SF Pro, the font the app has always used.
    static let standard = TextFont.system(.sfPro)

    init?(rawValue: String) {
        if rawValue.hasPrefix("system:") {
            guard let typeface = SystemTypeface(rawValue: String(rawValue.dropFirst("system:".count))) else { return nil }
            self = .system(typeface)
        } else if rawValue.hasPrefix("family:") {
            self = .family(String(rawValue.dropFirst("family:".count)))
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case .system(let typeface): "system:\(typeface.rawValue)"
        case .family(let name): "family:\(name)"
        }
    }

    var displayName: String {
        switch self {
        case .system(let typeface): typeface.displayName
        case .family(let name): name
        }
    }

    /// A font at exactly `size` points. For an installed family, SwiftUI picks the family's face
    /// closest to `weight`, e.g. Times New Roman has no Black face, so Black gives its Bold.
    func font(size: CGFloat, weight: TextWeight) -> Font {
        switch self {
        case .system(let typeface):
            .system(size: size, weight: weight.fontWeight, design: typeface.design)
        case .family(let name):
            .custom(name, fixedSize: size).weight(weight.fontWeight)
        }
    }
}

nonisolated enum TextWeight: String, CaseIterable, Identifiable, Sendable, Codable {
    case regular, medium, semibold, bold, heavy, black

    var id: Self { self }

    var displayName: String { rawValue.capitalized }

    var fontWeight: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
    }
}

/// Font families installed on this device.
nonisolated enum FontLibrary {
    /// Every visible font family, sorted for display.
    static let allFamilies: [String] = {
        let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        return names.filter { !$0.hasPrefix(".") }
    }()

    /// Well-known families that ship with macOS, iPadOS and iOS, limited to those installed here.
    static let classicFamilies: [String] = {
        let installed = Set(allFamilies)
        return [
            "Times New Roman", "Helvetica Neue", "Arial", "Avenir Next", "Futura", "Gill Sans",
            "Optima", "Georgia", "Baskerville", "Didot", "Palatino", "American Typewriter",
            "Courier New", "Marker Felt", "Chalkboard SE", "Noteworthy",
        ].filter(installed.contains)
    }()
}

// MARK: - Scrolling

/// Pan moves the text sideways on a single line; rise moves it vertically, like film credits.
nonisolated enum ScrollMotion: String, CaseIterable, Identifiable, Sendable {
    case pan, rise

    var id: Self { self }

    var displayName: String {
        switch self {
        case .pan: "Pan"
        case .rise: "Rise"
        }
    }
}

nonisolated enum PanDirection: String, CaseIterable, Identifiable, Sendable {
    case rightToLeft, leftToRight

    var id: Self { self }

    var displayName: String {
        switch self {
        case .rightToLeft: "← Right to Left"
        case .leftToRight: "→ Left to Right"
        }
    }
}

nonisolated enum RiseDirection: String, CaseIterable, Identifiable, Sendable {
    case bottomToTop, topToBottom

    var id: Self { self }

    var displayName: String {
        switch self {
        case .bottomToTop: "↑ Bottom to Top"
        case .topToBottom: "↓ Top to Bottom"
        }
    }
}

/// While scrolling with a gradient: what moves across the screen.
nonisolated enum ScrollMover: String, CaseIterable, Identifiable, Sendable {
    /// The text travels across the screen (the original behavior).
    case text
    /// The text stays still, filling the screen, and the gradient flows through the letters.
    case gradient

    var id: Self { self }

    var displayName: String {
        switch self {
        case .text: "Text"
        case .gradient: "Gradient"
        }
    }
}

/// The way scrolling text travels across the screen.
nonisolated enum ScrollDirection: String, Hashable, Sendable, Codable {
    case left, right, up, down

    var isHorizontal: Bool { self == .left || self == .right }
}
