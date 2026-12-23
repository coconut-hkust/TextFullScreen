import SwiftUI
import UniformTypeIdentifiers
import CoreTransferable

// MARK: - The file type

extension UTType {
    /// A TextFullScreen settings file (.tfsettings): pretty JSON, declared in TextFullScreen-Info.plist.
    nonisolated static let textFullScreenSettings = UTType(exportedAs: "fatpiggy121.TextFullScreen.settings", conformingTo: .json)
}

// MARK: - The file

/// The look of the app, saved to a .tfsettings file to move it to another device (through iCloud
/// Drive, which needs no iCloud entitlement) or to share it with someone else (AirDrop, Messages, Mail).
///
/// It holds the General, effect and wallpaper settings, the saved colors, the saved wallpaper
/// colors and gradients, and the three saved slots. Optionally the slots' text and the added
/// wallpaper photos. Never anything private or tied to this device: no Join Devices passwords,
/// banner or device names, camera choices, or the last text shown.
///
/// Everything read from a file is checked: unknown keys are skipped, values are clamped to the
/// ranges the app allows, and anything that can't be read is left out. Nothing in a file is run or followed.
nonisolated struct SettingsFile: Sendable {
    /// The settings under their UserDefaults keys, already checked.
    var look: [String: SettingValue] = [:]
    /// The color pad's saved-color squares, as stored under "colorSlots", or nil if the file has none.
    var savedColors: String?
    /// Colors and gradients saved as wallpaper tiles.
    var fills: [WallpaperFill] = []
    /// Slots 1 to 3; nil for an empty slot.
    var slots: [SavedSettings?] = Array(repeating: nil, count: SettingsFile.slotCount)
    /// Added wallpaper photos, only when the file was saved with them.
    var photos: [Photo] = []
    /// The file's name without its extension, e.g. "Andy's Settings". Not stored in the file.
    var name = "Settings"

    /// A wallpaper photo carried in the file: its picture (HEIC or PNG, as kept by the app) and crop.
    struct Photo: Codable, Sendable {
        var id: UUID
        var crop: WallpaperCrop
        var image: Data
    }

    static let fileExtension = "tfsettings"
    static let kind = "TextFullScreen Settings"
    static let formatVersion = 1
    /// The largest settings file that's read in.
    static let maxFileBytes = 20 * 1024 * 1024
    /// Photos are added to a file until they'd take more than this, leaving room for base64.
    static let maxPhotoBytes = 12 * 1024 * 1024
    static let maxPhotos = 30
    static let maxFills = 200
    static let maxSlotText = 20_000

    // The same as `DisplaySettings`' (which belong to the main actor), for reading files off it.
    static let slotCount = 3
    static let fillPercentRange = 80...100
    static let scrollSpeedRange = 0.25...4.0
    static let scrollTextSizeRange = 0.2...1.0

    /// The slots that hold settings, numbered from 1.
    var filledSlots: [Int] { slots.indices.filter { slots[$0] != nil }.map { $0 + 1 } }
    var savedColorCount: Int { savedColors.map { DisplaySettings.colorSlots(from: $0).compactMap { $0 }.count } ?? 0 }
}

/// One stored setting's value.
nonisolated enum SettingValue: Codable, Sendable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .int(value) }
        else if let value = try? container.decode(Double.self) { self = .double(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }

    var number: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        default: nil
        }
    }
}

// MARK: - Which settings, and their checks

nonisolated extension SettingsFile {
    /// What a setting holds and which values are allowed.
    enum Kind: Sendable {
        case bool
        case int(ClosedRange<Int>)
        case double(ClosedRange<Double>)
        /// A string, given back in its stored form, or nil when it isn't one the app understands.
        case text(@Sendable (String) -> String?)
    }

    /// Every setting the file carries, by its UserDefaults key (see `DisplaySettings`). Saved
    /// colors, slots and wallpapers are kept separately. Device-specific and private settings are
    /// deliberately missing.
    static let lookKeys: [String: Kind] = [
        "textFont": .text { TextFont(rawValue: $0)?.rawValue.limited(200) },
        "textWeight": .text { TextWeight(rawValue: $0)?.rawValue },
        "textColor": .text(cleanColor),
        "sharpEmoji": .bool,
        "scrollEnabled": .bool,
        "fillPercent": .int(SettingsFile.fillPercentRange),
        "scrollMotion": .text { ScrollMotion(rawValue: $0)?.rawValue },
        "panDirection": .text { PanDirection(rawValue: $0)?.rawValue },
        "riseDirection": .text { RiseDirection(rawValue: $0)?.rawValue },
        "scrollSpeed": .double(SettingsFile.scrollSpeedRange),
        "scrollTextSize": .double(SettingsFile.scrollTextSizeRange),
        "separateScrollSize": .bool,
        "panKeepsRows": .bool,
        "scrollMover": .text { ScrollMover(rawValue: $0)?.rawValue },
        "gradientEnabled": .bool,
        "gradientStyle": .text { GradientStyle(rawValue: $0)?.rawValue },
        "gradientAnchor": .text { GradientAnchor(rawValue: $0)?.rawValue },
        "gradientDirection": .text { GradientDirection(rawValue: $0)?.rawValue },
        "gradientRepeats": .bool,
        "gradientShadesBetween": .int(TextGradient.shadesBetweenRange),
        "gradientColors": .text(cleanGradientColors),
        "gradientPad": .text(cleanPadOrEmpty),
        "gradientOpacity": .double(GradientOpacity.range),
        "gradientTexture": .text { GradientTexture(rawValue: $0)?.rawValue },
        "gradientTextureAmount": .double(0...1),
        "appScheme": .text { AppScheme(rawValue: $0)?.rawValue },
        "textLook": .text { TextLook(rawValue: $0)?.rawValue },
        "textBlink": .text { TextBlink(rawValue: $0)?.rawValue },
        "textAnimation": .text { TextAnimation(rawValue: $0)?.rawValue },
        "effectColor": .text { $0.isEmpty ? "" : cleanColor($0) },
        "effectStrength": .double(0...1),
        "effectSpeed": .double(TextEffects.speedRange),
        "wallpaperEnabled": .bool,
        "wallpaperID": .text(cleanWallpaperID),
        "wallpaperColor": .text(cleanColor),
        "wallpaperGradientPad": .text(cleanPadOrEmpty),
        "wallpaperGradientOpacity": .double(GradientOpacity.range),
        "wallpaperGradientTexture": .text { GradientTexture(rawValue: $0)?.rawValue },
        "wallpaperGradientTextureAmount": .double(0...1),
        "wallpaperGradientDirection": .text { GradientDirection(rawValue: $0)?.rawValue },
    ]

    /// The value in its allowed form, or nil when it can't be used.
    static func checked(_ value: SettingValue, as kind: Kind) -> SettingValue? {
        switch (kind, value) {
        case (.bool, .bool): return value
        case (.int(let range), _):
            guard let number = value.number, number.isFinite else { return nil }
            // Clamped before converting: a huge number doesn't fit in an Int, and would crash
            return .int(Int(min(max(number.rounded(), Double(range.lowerBound)), Double(range.upperBound))))
        case (.double(let range), _):
            guard let number = value.number, number.isFinite else { return nil }
            return .double(min(max(number, range.lowerBound), range.upperBound))
        case (.text(let check), .string(let string)):
            return check(string).map(SettingValue.string)
        default:
            return nil
        }
    }

    /// A color's stored form ("r,g,b,a", each 0...1), or nil.
    static func cleanColor(_ raw: String) -> String? {
        guard raw.count < 100, let color = TextColor(rawValue: raw),
              [color.red, color.green, color.blue, color.opacity].allSatisfy(\.isFinite) else { return nil }
        return color.rawValue
    }

    /// The saved-color squares, stored separated by ";", with unreadable colors left as empty squares.
    static func cleanColorSlots(_ raw: String) -> String {
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false).prefix(DisplaySettings.colorSlotCount)
        let clean = parts.map { cleanColor(String($0)) ?? "" }.joined(separator: ";")
        // Always every square, as the app stores them
        return DisplaySettings.rawValue(of: DisplaySettings.colorSlots(from: clean))
    }

    /// The gradient's colors: "" for the default colors, "none" for none, or colors separated by ";".
    static func cleanGradientColors(_ raw: String) -> String? {
        if raw.isEmpty || raw == "none" { return raw }
        let colors = raw.split(separator: ";").prefix(64).compactMap { cleanColor(String($0)) }
        return colors.isEmpty ? nil : colors.joined(separator: ";")
    }

    static func cleanPadOrEmpty(_ raw: String) -> String? {
        raw.isEmpty ? "" : cleanPad(raw)
    }

    /// The color pad's dots as JSON, with every number in range and the harmony matching the dots.
    static func cleanPad(_ raw: String) -> String? {
        guard raw.utf8.count < 20_000, var pad = ColorPadState.decode(raw) else { return nil }
        pad.hue = pad.hue.isFinite ? (pad.hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) : 210
        pad.distance = pad.distance.isFinite ? min(max(pad.distance, 0), 1) : 0.5
        pad.lightness = pad.lightness.isFinite ? min(max(pad.lightness, 0), 1) : 0.5
        pad.count = min(max(pad.count, 0), ColorPadState.maxDots)
        if pad.harmony.offsets.count + 1 != pad.count {
            pad.harmony = ColorHarmony.options(for: pad.count).first ?? .floating
        }
        pad.exactColors = pad.exactColors.map { $0.prefix(ColorPadState.maxDots).compactMap(cleanColor) }
        pad.customColors = pad.customColors.prefix(64).compactMap(cleanColor)
        return pad.json
    }

    /// "" (nothing chosen), the color or gradient tile, or a photo's or saved fill's id. Never the
    /// camera: a file must not turn on someone's camera.
    static func cleanWallpaperID(_ raw: String) -> String? {
        switch raw {
        case "", "color", "gradient": raw // `WallpaperBackground.colorID` and `.gradientID`
        default: UUID(uuidString: raw)?.uuidString
        }
    }

    static func cleanDouble(_ value: Double?, _ range: ClosedRange<Double>) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    static func cleanCrop(_ crop: WallpaperCrop) -> WallpaperCrop {
        WallpaperCrop(
            centerX: cleanDouble(crop.centerX, 0...1) ?? 0.5,
            centerY: cleanDouble(crop.centerY, 0...1) ?? 0.5,
            zoom: cleanDouble(crop.zoom, WallpaperCrop.zoomRange) ?? 1
        )
    }

    /// A saved wallpaper color or gradient, or nil when it's neither.
    static func cleanFill(_ fill: WallpaperFill) -> WallpaperFill? {
        var clean = WallpaperFill(id: fill.id)
        if let color = fill.color.flatMap(cleanColor) {
            clean.color = color
        } else if let pad = fill.gradientPad.flatMap(cleanPad) {
            clean.gradientPad = pad
            clean.opacity = cleanDouble(fill.opacity, GradientOpacity.range)
            clean.texture = fill.texture.flatMap(GradientTexture.init(rawValue:))?.rawValue
            clean.textureAmount = cleanDouble(fill.textureAmount, 0...1)
            clean.direction = fill.direction.flatMap(GradientDirection.init(rawValue:))?.rawValue
        } else {
            return nil
        }
        return clean
    }

    /// A slot with every value in range. Values the app can't read are dropped, so loading the
    /// slot leaves those settings as they are. Its text is kept only with `keepingText`.
    static func cleanSlot(_ slot: SavedSettings, keepingText: Bool) -> SavedSettings {
        var s = slot
        s.font = TextFont(rawValue: s.font)?.rawValue.limited(200) ?? TextFont.standard.rawValue
        s.weight = TextWeight(rawValue: s.weight)?.rawValue ?? TextWeight.black.rawValue
        s.color = cleanColor(s.color) ?? TextColor.black.rawValue
        s.fillPercent = min(max(s.fillPercent, SettingsFile.fillPercentRange.lowerBound), SettingsFile.fillPercentRange.upperBound)
        s.motion = ScrollMotion(rawValue: s.motion)?.rawValue ?? ScrollMotion.pan.rawValue
        s.panDirection = PanDirection(rawValue: s.panDirection)?.rawValue ?? PanDirection.rightToLeft.rawValue
        s.riseDirection = RiseDirection(rawValue: s.riseDirection)?.rawValue ?? RiseDirection.bottomToTop.rawValue
        s.scrollSpeed = cleanDouble(s.scrollSpeed, SettingsFile.scrollSpeedRange) ?? 1
        s.scrollTextSize = cleanDouble(s.scrollTextSize, SettingsFile.scrollTextSizeRange) ?? 1
        s.scrollMover = s.scrollMover.flatMap(ScrollMover.init(rawValue:))?.rawValue
        s.colorSlots = s.colorSlots.map(cleanColorSlots)
        s.gradientStyle = s.gradientStyle.flatMap(GradientStyle.init(rawValue:))?.rawValue
        s.gradientAnchor = s.gradientAnchor.flatMap(GradientAnchor.init(rawValue:))?.rawValue
        s.gradientDirection = s.gradientDirection.flatMap(GradientDirection.init(rawValue:))?.rawValue
        s.gradientShadesBetween = s.gradientShadesBetween.map {
            min(max($0, TextGradient.shadesBetweenRange.lowerBound), TextGradient.shadesBetweenRange.upperBound)
        }
        s.gradientColors = s.gradientColors.flatMap(cleanGradientColors)
        s.gradientPad = s.gradientPad.flatMap(cleanPadOrEmpty)
        s.gradientOpacity = cleanDouble(s.gradientOpacity, GradientOpacity.range)
        s.gradientTexture = s.gradientTexture.flatMap(GradientTexture.init(rawValue:))?.rawValue
        s.gradientTextureAmount = cleanDouble(s.gradientTextureAmount, 0...1)
        s.appScheme = s.appScheme.flatMap(AppScheme.init(rawValue:))?.rawValue
        if var effects = s.effects {
            effects.color = effects.color.flatMap { cleanColor($0.rawValue) }.flatMap(TextColor.init(rawValue:))
            effects.strength = cleanDouble(effects.strength, 0...1) ?? 0.5
            effects.speed = cleanDouble(effects.speed, TextEffects.speedRange) ?? 1
            s.effects = effects
        }
        s.text = keepingText ? s.text.map { String($0.prefix(maxSlotText)) } : nil
        s.wallpaperID = s.wallpaperID.flatMap(cleanWallpaperID)
        // Nothing usable chosen (Mirror mode's camera, say): the wallpaper is off
        if s.wallpaperEnabled != nil, (s.wallpaperID ?? "").isEmpty { s.wallpaperEnabled = false }
        s.wallpaperColor = s.wallpaperColor.flatMap(cleanColor)
        s.wallpaperGradientPad = s.wallpaperGradientPad.flatMap(cleanPadOrEmpty)
        s.wallpaperGradientOpacity = cleanDouble(s.wallpaperGradientOpacity, GradientOpacity.range)
        s.wallpaperGradientTexture = s.wallpaperGradientTexture.flatMap(GradientTexture.init(rawValue:))?.rawValue
        s.wallpaperGradientTextureAmount = cleanDouble(s.wallpaperGradientTextureAmount, 0...1)
        s.wallpaperGradientDirection = s.wallpaperGradientDirection.flatMap(GradientDirection.init(rawValue:))?.rawValue
        s.wallpaperCrop = s.wallpaperCrop.map(cleanCrop)
        return s
    }
}

private extension String {
    nonisolated func limited(_ count: Int) -> String? { self.count <= count ? self : nil }
}

// MARK: - Making a file from this device's settings

nonisolated extension SettingsFile {
    /// The settings stored in `defaults` now. Slot text is left out unless `includingText`; the
    /// wallpaper photos are added (the chosen one first) only with `includingPhotos`.
    static func current(from defaults: UserDefaults = .standard, includingText: Bool, includingPhotos: Bool) -> SettingsFile {
        var file = SettingsFile()
        for (key, kind) in lookKeys where defaults.object(forKey: key) != nil {
            let value: SettingValue? = switch kind {
            case .bool: .bool(defaults.bool(forKey: key))
            case .int: .int(defaults.integer(forKey: key))
            case .double: .double(defaults.double(forKey: key))
            case .text: defaults.string(forKey: key).map(SettingValue.string)
            }
            if let value, let checked = checked(value, as: kind) { file.look[key] = checked }
        }

        let colors = defaults.string(forKey: "colorSlots") ?? ""
        let oldColors = defaults.string(forKey: "savedColors") ?? ""
        file.savedColors = cleanColorSlots(colors.isEmpty ? oldColors : colors)

        let fills = (try? JSONDecoder().decode([WallpaperFill].self, from: Data((defaults.string(forKey: "wallpaperFills") ?? "").utf8))) ?? []
        file.fills = fills.compactMap(cleanFill)

        file.slots = (1...SettingsFile.slotCount).map { slot in
            guard let json = defaults.string(forKey: "savedSettings\(slot)"),
                  let saved = try? JSONDecoder().decode(SavedSettings.self, from: Data(json.utf8)) else { return nil }
            return cleanSlot(saved, keepingText: includingText)
        }

        if includingPhotos {
            var photos = (try? JSONDecoder().decode([Wallpaper].self, from: Data((defaults.string(forKey: "wallpapers") ?? "").utf8))) ?? []
            // The chosen photo first, then those the slots use, so they make it in if space runs out
            let wanted = [defaults.string(forKey: "wallpaperID")] + file.slots.map { $0?.wallpaperID }
            let rank = { (photo: Wallpaper) in wanted.firstIndex(of: photo.id.uuidString) ?? wanted.count }
            photos = photos.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
            var total = 0
            for photo in photos.prefix(maxPhotos) {
                guard let data = try? Data(contentsOf: WallpaperFiles.url(for: photo.id, thumbnail: false)),
                      total + data.count <= maxPhotoBytes else { continue }
                total += data.count
                file.photos.append(Photo(id: photo.id, crop: cleanCrop(photo.crop), image: data))
            }
        }
        return file
    }

    /// The file's contents: pretty, sorted JSON.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Wire(self))
    }
}

// MARK: - Reading a file

/// Why a settings file couldn't be opened, in words for the alert.
nonisolated enum SettingsFileError: LocalizedError {
    case tooBig, notSettings, newerVersion, unreadable

    var errorDescription: String? {
        switch self {
        case .tooBig: "This file is too big to be a TextFullScreen settings file."
        case .notSettings: "This file isn't a TextFullScreen settings file, or it's damaged."
        case .newerVersion: "This file was saved by a newer version of TextFullScreen. Update the app to open it."
        case .unreadable: "The file couldn't be read. If it's in iCloud Drive, wait for it to download and try again."
        }
    }
}

nonisolated extension SettingsFile {
    /// Reads and checks a settings file. Files AirDropped or opened from another app on iPhone and
    /// iPad are copied into the app's Inbox first; that copy is removed once read.
    static func read(from url: URL) throws -> SettingsFile {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isScoped { url.stopAccessingSecurityScopedResource() }
            if isInInbox(url) { try? FileManager.default.removeItem(at: url) }
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxFileBytes else { throw SettingsFileError.tooBig }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw SettingsFileError.unreadable }
        var file = try decode(data)
        file.name = String(url.deletingPathExtension().lastPathComponent.prefix(80))
        return file
    }

    /// True for a copy the system put in this app's Documents/Inbox folder (iPhone and iPad only).
    private static func isInInbox(_ url: URL) -> Bool {
        #if !os(macOS)
        let inbox = URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory)
            .resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(inbox)
        #else
        return false
        #endif
    }

    static func decode(_ data: Data) throws -> SettingsFile {
        guard data.count <= maxFileBytes else { throw SettingsFileError.tooBig }
        let wire: Wire
        do { wire = try JSONDecoder().decode(Wire.self, from: data) } catch { throw SettingsFileError.notSettings }
        guard wire.kind == kind else { throw SettingsFileError.notSettings }
        guard wire.formatVersion <= formatVersion else { throw SettingsFileError.newerVersion }
        return wire.checked()
    }

    /// The JSON as written: every part but `kind` and `formatVersion` may be missing, and each
    /// item that can't be read is skipped rather than failing the whole file.
    struct Wire: Codable {
        var kind: String
        var formatVersion: Int
        /// The app and version that saved it, for people reading the file. Ignored when read.
        var app: String?
        var settings: [String: Lossy<SettingValue>]?
        var savedColors: [String?]?
        var savedWallpapers: [Lossy<WallpaperFill>]?
        var slots: [Lossy<SavedSettings>]?
        var photos: [Lossy<Photo>]?

        init(_ file: SettingsFile) {
            kind = SettingsFile.kind
            formatVersion = SettingsFile.formatVersion
            let info = Bundle.main.infoDictionary
            app = "TextFullScreen \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
            settings = file.look.mapValues { Lossy(value: $0) }
            savedColors = file.savedColors.map { raw in
                DisplaySettings.colorSlots(from: raw).map { $0?.rawValue }
            }
            savedWallpapers = file.fills.map { Lossy(value: $0) }
            slots = file.slots.map { Lossy(value: $0) }
            photos = file.photos.isEmpty ? nil : file.photos.map { Lossy(value: $0) }
        }

        func checked() -> SettingsFile {
            var file = SettingsFile()
            for (key, value) in settings ?? [:] {
                guard let kind = SettingsFile.lookKeys[key], let value = value.value,
                      let checked = SettingsFile.checked(value, as: kind) else { continue }
                file.look[key] = checked
            }
            file.savedColors = savedColors.map { colors in
                SettingsFile.cleanColorSlots(colors.map { $0 ?? "" }.joined(separator: ";"))
            }
            file.fills = (savedWallpapers ?? []).prefix(SettingsFile.maxFills).compactMap { $0.value.flatMap(SettingsFile.cleanFill) }
            let slots = (slots ?? []).prefix(SettingsFile.slotCount).map { $0.value.map { SettingsFile.cleanSlot($0, keepingText: true) } }
            file.slots = slots + Array(repeating: nil, count: SettingsFile.slotCount - slots.count)
            file.photos = (photos ?? []).prefix(SettingsFile.maxPhotos).compactMap { item in
                guard var photo = item.value, photo.image.count <= SettingsFile.maxPhotoBytes else { return nil }
                photo.crop = SettingsFile.cleanCrop(photo.crop)
                return photo
            }
            return file
        }
    }
}

/// A value that's nil when it can't be decoded, so one bad item doesn't spoil a whole list.
nonisolated struct Lossy<Value: Codable & Sendable>: Codable, Sendable {
    var value: Value?

    init(value: Value?) { self.value = value }

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value { try container.encode(value) } else { try container.encodeNil() }
    }
}

// MARK: - Using a file

extension SettingsFile {
    /// What to take from a file.
    enum Choice { case all, slotsOnly }

    /// Makes the file's settings this device's. `.all` replaces the settings, the saved colors and
    /// the slots the file fills; `.slotsOnly` just those slots. Either way the file's saved
    /// wallpaper colors, gradients and photos are added to those here, never replacing any.
    /// Returns how many of the file's photos couldn't be added.
    @discardableResult
    func apply(_ choice: Choice, to defaults: UserDefaults = .standard) async -> Int {
        // Photos first, off the main thread: each picture is decoded and written again by the app,
        // so only an image that really reads as one is kept
        let existing = Self.decoded([Wallpaper].self, defaults.string(forKey: "wallpapers"))
        let newPhotos = photos.filter { photo in !existing.contains { $0.id == photo.id } }
        let added: [Wallpaper] = await Task.detached(priority: .userInitiated) {
            newPhotos.compactMap { photo in
                guard let image = WallpaperFiles.makeImage(from: photo.image),
                      WallpaperFiles.save(image, id: photo.id) else { return nil }
                return Wallpaper(id: photo.id, crop: photo.crop)
            }
        }.value
        let wallpapers = added + existing
        if !added.isEmpty { Self.store(wallpapers, "wallpapers", in: defaults) }

        // Saved wallpaper colors and gradients: new ones go first. One that looks the same as one
        // here is used under the id it has here.
        var fills = Self.decoded([WallpaperFill].self, defaults.string(forKey: "wallpaperFills"))
        var renamed: [String: String] = [:]
        var newFills: [WallpaperFill] = []
        for fill in self.fills {
            if let same = (fills + newFills).first(where: { $0.id == fill.id || $0.sameLook(as: fill) }) {
                if same.id != fill.id { renamed[fill.id.uuidString] = same.id.uuidString }
            } else {
                newFills.append(fill)
            }
        }
        if !newFills.isEmpty {
            fills = newFills + fills
            Self.store(fills, "wallpaperFills", in: defaults)
        }
        let known = Set(wallpapers.map(\.id.uuidString) + fills.map(\.id.uuidString))

        for (index, slot) in slots.enumerated() {
            guard var slot else { continue }
            if let id = slot.wallpaperID, let other = renamed[id] { slot.wallpaperID = other }
            if let data = try? JSONEncoder().encode(slot) {
                defaults.set(String(decoding: data, as: UTF8.self), forKey: "savedSettings\(index + 1)")
            }
        }
        guard choice == .all else { return newPhotos.count - added.count }

        if let savedColors {
            defaults.set(savedColors, forKey: "colorSlots")
            defaults.removeObject(forKey: "savedColors")
        }
        var look = self.look
        // Nothing usable chosen (Mirror mode's camera, say): the wallpaper is off
        if look["wallpaperID"] == nil || look["wallpaperID"] == .string("") { look["wallpaperEnabled"] = nil }
        if case .string(let id)? = look["wallpaperID"] {
            let id = renamed[id] ?? id
            look["wallpaperID"] = .string(id)
            // A photo or saved color that didn't come along: the wallpaper goes off
            if UUID(uuidString: id) != nil, !known.contains(id) {
                look["wallpaperID"] = .string("")
                look["wallpaperEnabled"] = .bool(false)
            }
        }
        // A setting missing from the file was at its default there, so it goes back to its default here
        for key in Self.lookKeys.keys {
            switch look[key] {
            case .bool(let value)?: defaults.set(value, forKey: key)
            case .int(let value)?: defaults.set(value, forKey: key)
            case .double(let value)?: defaults.set(value, forKey: key)
            case .string(let value)?: defaults.set(value, forKey: key)
            case nil: defaults.removeObject(forKey: key)
            }
        }
        return newPhotos.count - added.count
    }

    nonisolated private static func decoded<T: Decodable>(_ type: [T].Type, _ json: String?) -> [T] {
        (try? JSONDecoder().decode(type, from: Data((json ?? "").utf8))) ?? []
    }

    private static func store<T: Encodable>(_ value: T, _ key: String, in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(String(decoding: data, as: UTF8.self), forKey: key) }
    }

    /// "Replace your settings and slots 1 and 3 with the ones in “Andy's Settings”?"
    var confirmationTitle: String {
        let slots = filledSlots
        let what = slots.isEmpty ? "your settings" : "your settings and \(Self.slotList(slots))"
        return "Replace \(what) with the ones in “\(name)”?"
    }

    /// What else is in the file, and what's kept.
    var confirmationMessage: String {
        var parts: [String] = []
        let colors = savedColorCount
        if colors > 0 { parts.append(colors == 1 ? "1 saved color" : "\(colors) saved colors") }
        if !fills.isEmpty { parts.append(fills.count == 1 ? "1 wallpaper color or gradient" : "\(fills.count) wallpaper colors and gradients") }
        if !photos.isEmpty { parts.append(photos.count == 1 ? "1 wallpaper photo" : "\(photos.count) wallpaper photos") }
        let has = parts.isEmpty ? "" : "It also has \(Self.list(parts)). "
        return has + "Wallpapers are added to yours. Only Saved Slots keeps your current settings and saved colors."
    }

    /// "slot 2" or "slots 1, 2 and 3".
    static func slotList(_ slots: [Int]) -> String {
        (slots.count == 1 ? "slot " : "slots ") + list(slots.map(String.init))
    }

    nonisolated static func list(_ items: [String]) -> String {
        items.count > 1 ? items.dropLast().joined(separator: ", ") + " and " + items.last! : items.first ?? ""
    }
}

// MARK: - Saving and sharing

/// The settings file for the save panel (Mac) or Save to Files (iPhone, iPad).
nonisolated struct SettingsFileDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.textFullScreenSettings]
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// The settings as a file to share with AirDrop, Messages or Mail. It's made when shared, so it
/// has the settings as they are then.
nonisolated struct SharedSettingsFile: Transferable {
    var includesText: Bool
    var includesPhotos: Bool

    static let fileName = "TextFullScreen Settings"

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .textFullScreenSettings) { item in
            let data = try SettingsFile.current(includingText: item.includesText, includingPhotos: item.includesPhotos).encoded()
            let folder = FileManager.default.temporaryDirectory.appending(path: "SharedSettings-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "\(fileName).\(SettingsFile.fileExtension)")
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

// MARK: - Opening a file from outside the app

/// A settings file opened from Files, Finder or AirDrop, waiting for the person to say what to do with it.
@MainActor
@Observable
final class SettingsFileInbox {
    static let shared = SettingsFileInbox()

    var pending: SettingsFile?
    var error: String?
    /// The views that can ask about a file, in the order they appeared. Only the last one asks, so
    /// two windows don't both ask, and on iPhone and iPad an open settings sheet asks instead of
    /// the window hidden under it.
    var hosts: [UUID] = []

    /// Takes a settings file opened from outside the app. Returns false for any other link.
    func open(_ url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == SettingsFile.fileExtension else { return false }
        Task {
            do {
                pending = try await Task.detached(priority: .userInitiated) { try SettingsFile.read(from: url) }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
        return true
    }
}

/// "Replace your settings…?" for a file that's been read, then the change itself.
private struct SettingsFileConfirmation: ViewModifier {
    @Binding var file: SettingsFile?
    @Binding var error: String?

    func body(content: Content) -> some View {
        content
            .alert(file?.confirmationTitle ?? "", isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } }), presenting: file) { file in
                Button("Replace All", role: .destructive) { use(file, .all) }
                if !file.filledSlots.isEmpty {
                    Button("Only Saved Slots") { use(file, .slotsOnly) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { file in
                Text(file.confirmationMessage)
            }
            .alert("Couldn't Open the Settings File", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
    }

    private func use(_ file: SettingsFile, _ choice: SettingsFile.Choice) {
        Task {
            let missed = await file.apply(choice)
            if missed > 0 {
                AppRouter.shared.notice = missed == 1 ? "1 wallpaper photo couldn't be added." : "\(missed) wallpaper photos couldn't be added."
            }
        }
    }
}

extension View {
    /// Asks what to do with a settings file opened from Files, Finder or AirDrop (`SettingsFileInbox`).
    func settingsFileInbox() -> some View {
        modifier(SettingsFileInboxPrompt())
    }
}

private struct SettingsFileInboxPrompt: ViewModifier {
    @State private var id = UUID()
    @State private var file: SettingsFile?
    @State private var error: String?
    private var inbox: SettingsFileInbox { .shared }

    /// True when there's something to show and this is the view to show it.
    private var isWanted: Bool {
        inbox.hosts.last == id && (inbox.pending != nil || inbox.error != nil)
    }

    func body(content: Content) -> some View {
        content
            .modifier(SettingsFileConfirmation(file: $file, error: $error))
            .onAppear { inbox.hosts.append(id) }
            .onDisappear { inbox.hosts.removeAll { $0 == id } }
            .onChange(of: isWanted) { _, isWanted in
                guard isWanted else { return }
                file = inbox.pending
                error = inbox.error
                inbox.pending = nil
                inbox.error = nil
            }
            #if os(macOS)
            // A file opened in Finder goes to the window that's open, not to a new one
            .handlesExternalEvents(preferring: [".\(SettingsFile.fileExtension)"], allowing: ["*"])
            #endif
    }
}

// MARK: - Settings section

/// Save Settings File…, Share Settings… and Open Settings File…, on the Saved Settings page.
struct ShareSettingsSection: View {
    /// On: slots that kept their text keep it in the file.
    @AppStorage("settingsFileIncludesText") private var includesText = false
    /// On: the added wallpaper photos go in the file too (up to about 12 MB of them).
    @AppStorage("settingsFileIncludesPhotos") private var includesPhotos = false
    @State private var document: SettingsFileDocument?
    @State private var isImporting = false
    @State private var file: SettingsFile?
    @State private var error: String?

    var body: some View {
        Section {
            Toggle("Include saved text", isOn: $includesText)
            Toggle("Include wallpaper photos", isOn: $includesPhotos)

            Button("Save Settings File…", systemImage: "square.and.arrow.down", action: save)
            ShareLink(
                item: SharedSettingsFile(includesText: includesText, includesPhotos: includesPhotos),
                preview: SharePreview(SharedSettingsFile.fileName, image: Image(systemName: "slider.horizontal.3"))
            ) {
                Label("Share Settings…", systemImage: "square.and.arrow.up")
            }
            Button("Open Settings File…", systemImage: "folder") { isImporting = true }
        } header: {
            Text("Share Settings")
        } footer: {
            Text("Save to iCloud Drive to use on your other devices, or AirDrop it to a friend. Join Devices passwords and device names are never included.")
        }
        .fileExporter(
            isPresented: Binding(get: { document != nil }, set: { if !$0 { document = nil } }),
            document: document,
            contentType: .textFullScreenSettings,
            defaultFilename: SharedSettingsFile.fileName
        ) { result in
            if case .failure(let failure) = result { error = failure.localizedDescription }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.textFullScreenSettings, .json]) { result in
            switch result {
            case .success(let url): open(url)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .modifier(SettingsFileConfirmation(file: $file, error: $error))
    }

    private func save() {
        let text = includesText, photos = includesPhotos
        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try SettingsFile.current(includingText: text, includingPhotos: photos).encoded()
                }.value
                document = SettingsFileDocument(data: data)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func open(_ url: URL) {
        Task {
            do {
                file = try await Task.detached(priority: .userInitiated) { try SettingsFile.read(from: url) }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
