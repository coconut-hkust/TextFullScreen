import SwiftUI

// MARK: - The sidebar

/// A panel down the right side of the main window that shows the default settings and each saved
/// slot as a still picture of its saved text (or the current text). Tapping a card loads it. Moving text
/// or a flowing gradient is shown with an arrow across the picture, and the effects and animations
/// (which a still can't show) with symbols at the bottom middle.
struct SavedSettingsSidebar: View {
    /// The text shown in the pictures: what's typed now, or a sample.
    var text: String
    /// The size of the main screen, so each picture is laid out like the real thing.
    var screenSize: CGSize
    /// True while the sidebar is sliding in or out: its list stays put until it has settled.
    var isMoving = false
    var onClose: () -> Void

    private var settings = DisplaySettings()
    @Environment(\.colorScheme) private var colorScheme
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @State private var isConfirmingDefaults = false
    /// The slot waiting for an answer to "save the text too?".
    @State private var slotToSave: Int?

    init(text: String, screenSize: CGSize, isMoving: Bool = false, onClose: @escaping () -> Void) {
        self.text = text
        self.screenSize = screenSize
        self.isMoving = isMoving
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Saved Settings")
                    .font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Hide Saved Settings")
                .accessibilityLabel("Hide Saved Settings")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)

            ScrollView {
                VStack(spacing: 16) {
                    SavedSettingsCard(
                        title: "Default Settings",
                        saved: .defaults,
                        text: previewText,
                        screenSize: previewScreenSize,
                        background: nil, // The defaults turn the wallpaper off
                        onLoad: { isConfirmingDefaults = true }
                    )
                    .confirmationDialog("Load the default settings?", isPresented: $isConfirmingDefaults) {
                        Button("Load Defaults", role: .destructive) {
                            withAnimation { settings.loadDefaults() }
                            onClose()
                        }
                    } message: {
                        Text("Every setting goes back to how the app first starts: the font, color, gradient, size, moving, effects, animations and appearance, and the wallpaper is turned off. All saved colors and the last text shown are removed. Your saved slots, added photos and saved wallpaper colors are kept.")
                    }

                    ForEach(shownSlots, id: \.self) { slot in
                        if let saved = settings.saved(inSlot: slot) {
                            let wallpaper = settings.wallpaper(of: saved)
                            SavedSettingsCard(
                                title: "Slot \(slot)",
                                saved: saved,
                                text: previewText,
                                screenSize: previewScreenSize,
                                background: background(for: wallpaper),
                                wallpaperIsMissing: wallpaper.isMissing,
                                onLoad: { load(slot) }
                            )
                            .contextMenu {
                                Button("Load", systemImage: "arrow.down.circle") { load(slot) }
                                Button("Override Current Settings", systemImage: "square.and.arrow.down") {
                                    slotToSave = SaveSlotPrompt.request(slot, settings: settings)
                                }
                                Button("Clear", systemImage: "trash", role: .destructive) {
                                    settings.clear(slot: slot)
                                }
                            }
                        } else {
                            EmptySlotCard(slot: slot, aspect: previewScreenSize) {
                                slotToSave = SaveSlotPrompt.request(slot, settings: settings)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
            // Scrolling up and down while it's still coming in (or going out) doesn't move the list
            .scrollDisabled(isMoving)

        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .saveSlotPrompt($slotToSave)
        .background(
            ZStack {
                VisualEffectBlur(material: .popover, blendingMode: .withinWindow)
                (colorScheme == .dark ? Color.black : Color.white).opacity(0.2)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.3), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.15), radius: 15, x: 0, y: 10)
    }

    /// Loads a slot, then slides the sidebar away so the new look shows in full.
    private func load(_ slot: Int) {
        withAnimation { settings.load(fromSlot: slot) }
        onClose()
    }

    private var width: CGFloat {
        Self.width(forScreen: previewScreenSize, isCompact: isCompactScreen)
    }

    /// True on a phone-sized screen: compact in width or height, such as an iPhone, or iPhone Duo
    /// folded shut. iPad and iPhone Duo opened are regular both ways. Never on the Mac.
    private var isCompactScreen: Bool {
        #if os(macOS)
        false
        #else
        horizontalSizeClass == .compact || verticalSizeClass == .compact
        #endif
    }

    /// About a fifth of the screen's width, kept within sizes that leave the cards readable.
    /// A phone-sized screen (compact width or height, such as an iPhone, or iPhone Duo folded)
    /// gets a narrow 190 points; a bigger one (iPad, or iPhone Duo opened) the fifth.
    static func width(forScreen screen: CGSize, isCompact: Bool) -> CGFloat {
        #if os(iOS)
        if isCompact { return 190 }
        #endif
        let screenWidth = screen.width > 10 ? screen.width : 1280
        return min(max(screenWidth * 0.2, 240), 440)
    }

    /// The saved slots, and the first empty one to save into next. Slot 2 shows once slot 1 is
    /// saved, and slot 3 once slot 2 is.
    private var shownSlots: [Int] {
        let firstEmpty = (1...DisplaySettings.slotCount).first { settings.saved(inSlot: $0) == nil }
        return (1...DisplaySettings.slotCount).filter { settings.saved(inSlot: $0) != nil || $0 == firstEmpty }
    }

    private var previewText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Hello" : trimmed
    }

    private var previewScreenSize: CGSize {
        screenSize.width > 10 && screenSize.height > 10 ? screenSize : CGSize(width: 1280, height: 800)
    }

    /// What a slot's picture shows behind the text: the wallpaper it was saved with, never
    /// today's. The camera shows as a plain page.
    private func background(for wallpaper: DisplaySettings.SlotWallpaper) -> WallpaperBackground? {
        switch wallpaper {
        case .none, .missing: nil
        case .background(let background): background.isCamera ? nil : background
        }
    }
}

// MARK: - A card

/// One saved set of settings: its still picture, with the motion and effect marks, and its name.
/// Clicking or tapping anywhere on it loads the settings, and the saved text if the slot kept one.
private struct SavedSettingsCard: View {
    var title: String
    var saved: SavedSettings
    /// The text showing now, drawn when the slot has no text of its own.
    var text: String
    var screenSize: CGSize
    var background: WallpaperBackground?
    /// The slot's photo or saved color was removed: a warning shows on the picture.
    var wallpaperIsMissing = false
    var onLoad: () -> Void

    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        let shownText = saved.hasText ? (saved.text ?? text) : text
        let preview = saved.preview(text: shownText, systemScheme: systemScheme, onPlainBackground: background == nil)
        Button(action: onLoad) {
            VStack(alignment: .leading, spacing: 6) {
                SavedSettingsPicture(preview: preview, screenSize: screenSize, background: background)
                    .overlay(alignment: .topLeading) {
                        if wallpaperIsMissing { MissingWallpaperBadge().padding(6) }
                    }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if saved.hasText, let savedText = saved.text {
                        Text("\u{201C}\(savedText.replacingOccurrences(of: "\n", with: " "))\u{201D}")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Text(saved.summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .help(saved.hasText ? "Load \(title) and its text" : "Load \(title)")
        .accessibilityLabel("Load \(title)")
        .accessibilityValue(saved.summary)
    }
}

/// Shown on a slot whose photo or saved wallpaper color was removed after the slot was saved.
struct MissingWallpaperBadge: View {
    var body: some View {
        Label("Wallpaper removed", systemImage: "exclamationmark.triangle.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.orange, in: Capsule())
            .help("This slot's wallpaper was removed. Loading it turns the wallpaper off.")
    }
}

/// Shrinks a card a little while it's pressed.
private struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The still picture: the scene drawn at the screen's full size, then scaled down to the card, so
/// sizes, glows and shadows look the same as on the screen.
private struct SavedSettingsPicture: View {
    var preview: SavedSettingsPreview
    var screenSize: CGSize
    var background: WallpaperBackground?

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / screenSize.width
            ZStack {
                Group {
                    if let background {
                        WallpaperBackgroundView(background: background, thumbnail: true) { page }
                    } else {
                        page
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()

                SceneView(scene: preview.scene, timing: .fixed(SceneFrame()))
                    .frame(width: screenSize.width, height: screenSize.height)
                    .scaleEffect(scale)
                    .frame(width: proxy.size.width, height: proxy.size.height)

                Color.clear // (keeps the ZStack at the picture's size)

                if let motion = preview.motion {
                    MotionArrow(motion: motion)
                        .padding(proxy.size.width * 0.08)
                }

                if !preview.effectSymbols.isEmpty {
                    VStack {
                        Spacer()
                        EffectBadges(symbols: preview.effectSymbols)
                            .padding(.bottom, 6)
                    }
                }
            }
        }
        .aspectRatio(max(screenSize.width / screenSize.height, Self.tallestAspect), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.35)))
        .environment(\.colorScheme, preview.scheme)
    }

    private var page: Color {
        preview.scene.pageIsDark ? .black : .white
    }

    /// An upright phone screen is cut to this shape (width over height), so the cards aren't too tall.
    /// The middle of the screen, where the text is, is kept.
    static let tallestAspect: CGFloat = 0.8
}

/// An empty slot: a dashed outline with a button to save the current settings into it.
private struct EmptySlotCard: View {
    var slot: Int
    var aspect: CGSize
    var onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .aspectRatio(max(aspect.width / aspect.height, SavedSettingsPicture.tallestAspect), contentMode: .fit)
                .overlay {
                    Button("Save Current", systemImage: "square.and.arrow.down", action: onSave)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Save the current settings in slot \(slot)")
                }
            VStack(alignment: .leading, spacing: 1) {
                Text("Slot \(slot)")
                    .font(.subheadline.weight(.semibold))
                Text("Empty")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Motion arrow and effect badges

/// What moves in a saved setting: the text itself, or the gradient flowing through still text.
enum PreviewMotion: Equatable {
    case text(ScrollDirection)
    case gradient(ScrollDirection, colors: [TextColor])

    var direction: ScrollDirection {
        switch self {
        case .text(let direction), .gradient(let direction, _): direction
        }
    }
}

/// A long arrow across the picture, pointing the way things move. Moving text gets a solid white
/// arrow; a flowing gradient gets a dashed arrow painted in the gradient's own colors.
private struct MotionArrow: View {
    var motion: PreviewMotion

    var body: some View {
        GeometryReader { proxy in
            let path = arrowPath(in: CGRect(origin: .zero, size: proxy.size))
            let lineWidth = max(3, min(proxy.size.width, proxy.size.height) * 0.045)
            ZStack {
                // A dark outline under the arrow, so it shows on any page or wallpaper
                path.stroke(.black.opacity(0.55), style: StrokeStyle(lineWidth: lineWidth + 3, lineCap: .round, lineJoin: .round, dash: dash(lineWidth)))
                switch motion {
                case .text:
                    path.stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                case .gradient(_, let colors):
                    path.stroke(gradient(colors), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash(lineWidth)))
                }
            }
            .overlay(alignment: badgeAlignment) {
                Image(systemName: motionSymbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .shadow(color: .black.opacity(0.25), radius: 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A dashed line for a flowing gradient, so it reads differently from moving text.
    private func dash(_ lineWidth: CGFloat) -> [CGFloat] {
        if case .gradient = motion { return [lineWidth * 1.6, lineWidth * 1.4] }
        return []
    }

    private var motionSymbol: String {
        switch motion {
        case .text: "textformat"
        case .gradient: "paintpalette.fill"
        }
    }

    /// The small badge sits at the tail of the arrow.
    private var badgeAlignment: Alignment {
        switch motion.direction {
        case .left: .topTrailing
        case .right: .topLeading
        case .up: .bottomTrailing
        case .down: .topTrailing
        }
    }

    private func gradient(_ colors: [TextColor]) -> LinearGradient {
        let shown = colors.isEmpty ? [TextColor.white] : colors
        let (start, end): (UnitPoint, UnitPoint) = motion.direction.isHorizontal ? (.leading, .trailing) : (.top, .bottom)
        return LinearGradient(colors: shown.map(\.color), startPoint: start, endPoint: end)
    }

    /// A straight shaft through the middle with an open arrowhead at the leading end, leaving
    /// room at the tail for the badge.
    private func arrowPath(in rect: CGRect) -> Path {
        let horizontal = motion.direction.isHorizontal
        let length = horizontal ? rect.width : rect.height
        let head = min(length * 0.14, (horizontal ? rect.height : rect.width) * 0.3)
        let inset = 14.0
        let from: CGPoint, to: CGPoint
        // Near the top edge, or near the right edge, clear of the text in the middle and of the
        // effect symbols at the bottom middle
        let row = rect.minY + head
        let column = rect.maxX - head
        let bottom = rect.maxY - rect.height * 0.12
        switch motion.direction {
        case .left:
            from = CGPoint(x: rect.maxX - inset, y: row); to = CGPoint(x: rect.minX, y: row)
        case .right:
            from = CGPoint(x: rect.minX + inset, y: row); to = CGPoint(x: rect.maxX, y: row)
        case .up:
            from = CGPoint(x: column, y: bottom - inset); to = CGPoint(x: column, y: rect.minY)
        case .down:
            from = CGPoint(x: column, y: rect.minY + inset); to = CGPoint(x: column, y: bottom)
        }
        let dx = to.x - from.x, dy = to.y - from.y
        let len = max(hypot(dx, dy), 1)
        let ux = dx / len, uy = dy / len
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        // The two sides of the arrowhead, at 35° either side of the shaft
        // (the backward direction, turned each way)
        for side in [-1.0, 1.0] {
            let angle = side * .pi * 35 / 180
            let rx = -ux * cos(angle) + uy * sin(angle)
            let ry = -ux * sin(angle) - uy * cos(angle)
            path.move(to: to)
            path.addLine(to: CGPoint(x: to.x + rx * head, y: to.y + ry * head))
        }
        return path
    }
}

/// The effects and animations as symbols in a small capsule at the bottom middle of the picture.
private struct EffectBadges: View {
    var symbols: [EffectSymbol]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(symbols, id: \.self) { item in
                Image(systemName: item.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .help(item.name)
                    .accessibilityLabel(item.name)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.25)))
    }
}

struct EffectSymbol: Hashable {
    var symbol: String
    var name: String
}

// MARK: - Building a picture from saved settings

/// Everything a card draws: a still scene, the light or dark page it sits on, and the marks for
/// what a still picture can't show.
struct SavedSettingsPreview {
    var scene: TextScene
    var scheme: ColorScheme
    var motion: PreviewMotion?
    var effectSymbols: [EffectSymbol]
}

extension SavedSettings {
    /// True when the slot kept the text that was showing when it was saved.
    var hasText: Bool { !(text ?? "").isEmpty }

    /// The settings the app first starts with, as Load Defaults sets them.
    static var defaults: SavedSettings {
        SavedSettings(
            font: TextFont.standard.rawValue, weight: TextWeight.black.rawValue, color: TextColor.black.rawValue,
            fillPercent: 100, scrollEnabled: false, motion: ScrollMotion.pan.rawValue,
            panDirection: PanDirection.rightToLeft.rawValue, riseDirection: RiseDirection.bottomToTop.rawValue,
            scrollSpeed: 1, scrollTextSize: 1, separateScrollSize: false, panKeepsRows: false,
            scrollMover: ScrollMover.text.rawValue, colorSlots: nil, gradientEnabled: false,
            appScheme: AppScheme.auto.rawValue, sharpEmoji: true, effects: TextEffects.none
        )
    }

    /// The way the text (or gradient) travels, as `DisplaySettings.scrollDirection` works it out.
    var scrollDirection: ScrollDirection {
        switch ScrollMotion(rawValue: motion) ?? .pan {
        case .pan: PanDirection(rawValue: panDirection) == .leftToRight ? .right : .left
        case .rise: RiseDirection(rawValue: riseDirection) == .topToBottom ? .down : .up
        }
    }

    /// The text's gradient, as `DisplaySettings.gradient` makes it, or nil while gradients are off.
    var textGradient: TextGradient? {
        guard gradientEnabled == true else { return nil }
        let colors = DisplaySettings.gradientColors(from: gradientColors ?? "")
        let pad: ColorPadState
        if let stored = ColorPadState.decode(gradientPad ?? ""), stored.colors.map(\.rawValue) == colors.map(\.rawValue) {
            pad = stored
        } else {
            pad = ColorPadState(colors: colors)
        }
        guard !pad.colors.isEmpty else { return nil }
        return TextGradient(
            colors: pad.colors,
            style: gradientStyle.flatMap(GradientStyle.init(rawValue:)) ?? .whole,
            anchor: gradientAnchor.flatMap(GradientAnchor.init(rawValue:)) ?? .screen,
            direction: gradientDirection.flatMap(GradientDirection.init(rawValue:)) ?? .blend,
            repeats: gradientRepeats ?? false,
            shadesBetween: gradientShadesBetween ?? 3,
            opacity: gradientOpacity ?? GradientOpacity.standard,
            texture: gradientTexture.flatMap(GradientTexture.init(rawValue:)) ?? .grain,
            textureAmount: gradientTextureAmount ?? 0,
            usesCustomColors: !pad.customColors.isEmpty
        )
    }

    /// A still picture of `text` with these settings. Moving text is drawn fitted, in the middle,
    /// with an arrow for the way it moves; a flowing gradient is drawn where it starts, with an arrow
    /// in its colors. Blinking is left out of the picture (it could catch the text switched off) and
    /// shown as a symbol instead, like the animations.
    func preview(text: String, systemScheme: ColorScheme, onPlainBackground: Bool) -> SavedSettingsPreview {
        let scheme = AppScheme(rawValue: appScheme ?? "")?.colorScheme ?? systemScheme
        let isDark = scheme == .dark

        var textColor = TextColor(rawValue: color) ?? .black
        if onPlainBackground {
            if isDark, textColor.rawValue == TextColor.black.rawValue { textColor = .white }
            if !isDark, textColor.rawValue == TextColor.white.rawValue { textColor = .black }
        }

        let gradient = textGradient
        let direction = scrollDirection
        let gradientMoves = scrollEnabled && ScrollMover(rawValue: scrollMover ?? "") == .gradient && gradient != nil
        let sizeInUse = (separateScrollSize ?? true) ? scrollTextSize : Double(fillPercent) / 100

        let mode: SceneMode
        let motion: PreviewMotion?
        if gradientMoves, let gradient {
            mode = .flowing(direction: direction, speed: scrollSpeed, fill: sizeInUse)
            motion = .gradient(direction, colors: gradient.colors)
        } else if scrollEnabled {
            mode = .fitted(fill: 0.85)
            motion = .text(direction)
        } else {
            mode = .fitted(fill: Double(fillPercent) / 100)
            motion = nil
        }

        var stillEffects = effects ?? .none
        stillEffects.blink = .none

        let scene = TextScene(
            text: text,
            font: TextFont(rawValue: font) ?? .standard,
            weight: TextWeight(rawValue: weight) ?? .black,
            color: textColor, gradient: gradient, sharpEmoji: sharpEmoji ?? true,
            mode: mode, effects: stillEffects, pageIsDark: isDark
        )
        return SavedSettingsPreview(scene: scene, scheme: scheme, motion: motion, effectSymbols: effectSymbols)
    }

    /// A symbol for each look, blink and animation in use.
    var effectSymbols: [EffectSymbol] {
        guard let effects else { return [] }
        var symbols: [EffectSymbol] = []
        switch effects.look {
        case .none: break
        case .glow: symbols.append(.init(symbol: "sun.max.fill", name: "Glow"))
        case .neon: symbols.append(.init(symbol: "lightbulb.max.fill", name: "Neon"))
        case .shadow: symbols.append(.init(symbol: "shadow", name: "Shadow"))
        case .shadowText: symbols.append(.init(symbol: "square.3.layers.3d.down.right", name: "Shadow Text"))
        }
        switch effects.blink {
        case .none: break
        case .blink: symbols.append(.init(symbol: "eye.slash", name: "Blink"))
        case .flash: symbols.append(.init(symbol: "bolt.fill", name: "Flash"))
        }
        switch effects.animation {
        case .none: break
        case .pulse: symbols.append(.init(symbol: "heart.fill", name: "Pulse"))
        case .wave: symbols.append(.init(symbol: "water.waves", name: "Wave"))
        case .bounce: symbols.append(.init(symbol: "arrow.up.and.down", name: "Bounce"))
        case .shake: symbols.append(.init(symbol: "waveform.path", name: "Shake"))
        case .reflection: symbols.append(.init(symbol: "drop.halffull", name: "Reflection"))
        case .rainbowTrail: symbols.append(.init(symbol: "rainbow", name: "Rainbow Trail"))
        }
        return symbols
    }
}

// MARK: - Opening and closing

#if os(macOS)
/// Follows a two-finger sideways swipe on the trackpad over one window, like Notification
/// Center: `onChange` reports how far the fingers have moved (negative to the left) all the way
/// through, and `onEnd` the distance and where a flick was heading when they lift.
@MainActor
final class TrackpadSwipeWatcher {
    private var monitor: Any?
    private var travel: CGFloat = 0
    /// Decided by the first movement: true for sideways, false for up and down (ignored, so
    /// scrolling the sidebar's list never moves it).
    private var isSideways: Bool?
    /// Points per second, from the latest movements.
    private var velocity: CGFloat = 0
    private var lastTime: TimeInterval = 0

    func start(window: @escaping () -> NSWindow?,
               onChange: @escaping (CGFloat) -> Void,
               onEnd: @escaping (_ travel: CGFloat, _ predicted: CGFloat) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === window(), event.hasPreciseScrollingDeltas,
                  !event.phase.isEmpty else { return event }
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                travel = 0
                isSideways = nil
                velocity = 0
                lastTime = event.timestamp
            }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                if isSideways == true {
                    // Where a flick would carry it, as with a touch
                    onEnd(travel, travel + velocity * 0.2)
                }
                isSideways = nil
                return event
            }
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            if isSideways == nil, dx != 0 || dy != 0 {
                isSideways = abs(dx) > abs(dy)
            }
            guard isSideways == true else { return event }
            // Which way the fingers moved, whichever way the scrolling direction is set
            let move = event.isDirectionInvertedFromDevice ? dx : -dx
            travel += move
            let elapsed = event.timestamp - lastTime
            if elapsed > 0 { velocity = velocity * 0.5 + (move / elapsed) * 0.5 }
            lastTime = event.timestamp
            onChange(travel)
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
#endif

// MARK: - Saving with or without the text

/// Asks, when the current settings are saved into a slot, whether the text showing goes in too.
/// Used by the sidebar and the Saved Settings page.
enum SaveSlotPrompt {
    /// Saves straight away when there's no text to ask about. Otherwise returns the slot, for
    /// `saveSlotPrompt` to ask about.
    @MainActor
    static func request(_ slot: Int, settings: DisplaySettings) -> Int? {
        let text = AppRouter.shared.currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            withAnimation { settings.save(toSlot: slot, includingText: false) }
            return nil
        }
        return slot
    }
}

private struct SaveSlotPromptModifier: ViewModifier {
    @Binding var slot: Int?
    private var settings = DisplaySettings()

    init(slot: Binding<Int?>) {
        _slot = slot
    }

    func body(content: Content) -> some View {
        content.alert(
            "Save the text too?",
            isPresented: Binding(get: { slot != nil }, set: { if !$0 { slot = nil } }),
            presenting: slot
        ) { slot in
            Button("Settings and Text") {
                withAnimation { settings.save(toSlot: slot, includingText: true) }
            }
            .keyboardShortcut(.defaultAction)
            Button("Settings Only") {
                withAnimation { settings.save(toSlot: slot, includingText: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { slot in
            Text("Slot \(slot) can keep \u{201C}\(Self.shortText)\u{201D} with the settings. Loading the slot then brings the text back as well.")
        }
    }

    private static var shortText: String {
        let text = AppRouter.shared.currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        return text.count > 40 ? String(text.prefix(40)) + "\u{2026}" : text
    }
}

extension View {
    /// Shows the "save the text too?" question while `slot` is set. See `SaveSlotPrompt`.
    func saveSlotPrompt(_ slot: Binding<Int?>) -> some View {
        modifier(SaveSlotPromptModifier(slot: slot))
    }
}

extension DisplaySettings.SlotWallpaper {
    var isMissing: Bool {
        if case .missing = self { return true }
        return false
    }
}
