import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// How big an exported GIF, MP4, PNG or JPEG is.
nonisolated enum GIFSize: String, CaseIterable, Identifiable, Sendable {
    case small, medium, large
    /// What a full-screen app or video fills, pixel for pixel (see `ExportCanvas.fullScreen`).
    case screen
    case twoK = "2k", fourK = "4k"

    static let standard = GIFSize.screen

    var id: Self { self }

    /// The long side, in pixels. Nil for the screen, whose own size is used.
    var pixels: CGFloat? {
        switch self {
        case .small: 480
        case .medium: 720
        case .large: 1080
        case .screen: nil
        case .twoK: 2560
        case .fourK: 3840
        }
    }

    /// The name with its size, e.g. "Medium (720 px)".
    @MainActor var displayName: String {
        let name = switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .screen: "Full Screen"
        case .twoK: "2K"
        case .fourK: "4K"
        }
        if let pixels { return "\(name) (\(Int(pixels)) px)" }
        let (size, scale) = ExportCanvas.fullScreen
        return "\(name) (\(Int((size.width * scale).rounded())) × \(Int((size.height * scale).rounded())) px)"
    }

    /// True for sizes that make a GIF big and slow.
    var isBig: Bool { self == .screen || self == .twoK || self == .fourK }
}

/// The area an export is drawn on: its layout size in points, and its pixels per point.
nonisolated struct ExportCanvas {
    let points: CGSize
    let scale: CGFloat
    var width: Int { max(1, Int((points.width * scale).rounded())) }
    var height: Int { max(1, Int((points.height * scale).rounded())) }

    /// The shape of `area` (the window or screen, in points), `size` on its long side; or, for
    /// Full Screen, all that full screen fills. Above Large the layout stays as big as Large's with more
    /// pixels to a point, so glows and shadows look the same. `isEven` keeps both sides an even
    /// number of pixels, as video needs.
    @MainActor init?(area: CGSize, size: GIFSize, isEven: Bool = false) {
        let step: CGFloat = isEven ? 2 : 1
        func whole(_ pixels: CGFloat) -> CGFloat { max(step, (pixels / step).rounded() * step) }
        guard let pixels = size.pixels else {
            let (screen, scale) = Self.fullScreen
            self.scale = scale
            points = CGSize(width: whole(screen.width * scale) / scale, height: whole(screen.height * scale) / scale)
            return
        }
        guard area.width > 0, area.height > 0 else { return nil }
        let long = max(area.width, area.height)
        scale = max(1, pixels / 1080)
        points = CGSize(width: whole(area.width * pixels / long) / scale, height: whole(area.height * pixels / long) / scale)
    }
}

extension ExportCanvas {
    /// The area full screen fills, in points, and its pixels per point. On a Mac with a notch,
    /// full-screen apps and videos stay below the menu bar's strip, so a picture as tall as the
    /// whole screen would be shrunk to fit, with black bars at its sides.
    @MainActor static var fullScreen: (CGSize, CGFloat) {
        let (size, scale) = ExportedWallpaper.screen
        #if os(macOS)
        if let screen = NSApp.keyWindow?.screen ?? NSScreen.main, screen.safeAreaInsets.top > 0 {
            // The strip is the menu bar's, a point taller than the notch. An automatically hidden
            // menu bar leaves no gap on the desktop, so its own height is asked for too.
            let gap = screen.frame.maxY - screen.visibleFrame.maxY
            let strip = max(screen.safeAreaInsets.top, gap, NSApp.mainMenu?.menuBarHeight ?? 0)
            return (CGSize(width: size.width, height: size.height - strip), scale)
        }
        #endif
        return (size, scale)
    }
}

/// How many pictures a second an exported GIF or MP4 shows.
nonisolated enum ExportFrameRate: Int, CaseIterable, Identifiable, Sendable {
    case fps10 = 10, fps15 = 15, fps24 = 24, fps30 = 30, fps50 = 50, fps60 = 60, fps100 = 100, fps120 = 120

    /// What a GIF has unless another rate is picked: the most it can show.
    static let gifStandard = ExportFrameRate.fps50
    /// What an MP4 has unless another rate is picked: the most this device's screen can show, such
    /// as 60 on an iPhone 16e and 120 on an iPhone 16 Pro. In between, the next rate down.
    @MainActor static var videoStandard: ExportFrameRate {
        #if os(macOS)
        let fastest = (NSApp.keyWindow?.screen ?? NSScreen.main)?.maximumFramesPerSecond ?? 60
        #elseif os(iOS)
        let fastest = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first?.maximumFramesPerSecond ?? 60
        #else
        let fastest = 60
        #endif
        return videoRates.last { $0.rawValue <= fastest } ?? .fps60
    }
    /// 50 is the most GIFs can show: they time pictures in hundredths of a second, and viewers
    /// slow down anything shorter than two.
    static let gifRates = allCases.filter { $0.rawValue <= 50 }
    static let videoRates = allCases.filter { $0.rawValue >= 24 }

    var id: Self { self }
    var displayName: String { "\(rawValue) fps" }

    /// When picture `index` of a GIF appears, in hundredths of a second. Rounding each time, rather
    /// than each picture's length, keeps the average exact: 30 fps runs 3, 4, 3, 3, 4, 3…
    func hundredths(at index: Int) -> Int { Int((Double(index) * 100 / Double(rawValue)).rounded()) }
}

/// A scene ready to be drawn over time, for a GIF or a video that loops without a jump: one full
/// trip across for moving text, or whole cycles of the effects.
@MainActor
struct SceneReel {
    let scene: TextScene
    let background: WallpaperBackground?
    let pageColor: Color
    let canvas: ExportCanvas
    /// How long it runs.
    let seconds: Double
    /// How much the effects' clock is stretched so whole cycles fit.
    private let effectScale: Double
    private let backdrop: (image: CGImage, crop: WallpaperCrop)?

    init(scene: TextScene, background: WallpaperBackground?, pageColor: Color, canvas: ExportCanvas) async {
        self.scene = scene
        self.background = background
        self.pageColor = pageColor
        self.canvas = canvas
        (seconds, effectScale) = GIFMaker.timing(for: scene, canvas: canvas.points)
        backdrop = await GIFMaker.backdrop(for: background)
    }

    /// The picture part of the way through, 0..<1.
    func picture(at part: Double) -> CGImage? {
        let time = part * seconds
        let frame = SceneFrame(effectTime: time * scene.effects.speed * effectScale, motionTime: time * scene.motionSpeed)
        return GIFMaker.renderFrame(scene: scene, frame: frame, background: background, backdrop: backdrop,
                                    pageColor: pageColor, canvas: canvas)
    }
}

/// Draws the current text, with its background, effects and movement, as an animated GIF that
/// loops without a jump: one full trip across for moving text, or whole cycles of the effects.
@MainActor
enum GIFMaker {
    /// Long trips are cut short here, to keep the file a sensible size.
    static let longestSeconds = 20.0

    /// A finished export: a GIF, a video (see `VideoMaker`) or a still picture (see `StillImageMaker`).
    struct Result: Identifiable {
        let id = UUID()
        let data: Data
        /// The file's name, without its extension.
        let name: String
        var type: UTType = .gif

        /// The file's extension, e.g. "gif".
        var fileExtension: String { type.preferredFilenameExtension ?? "gif" }
    }

    /// Makes the GIF. `screen` is the shape it's drawn at (the window or screen, in points);
    /// `progress` is told how far along it is, 0...1. Returns nil if cancelled or it failed.
    static func make(scene: TextScene, background: WallpaperBackground?, pageColor: Color, screen: CGSize,
                     size: GIFSize, frameRate: ExportFrameRate, progress: @escaping (Double) -> Void) async -> Result? {
        guard let canvas = ExportCanvas(area: screen, size: size) else { return nil }
        let reel = await SceneReel(scene: scene, background: background, pageColor: pageColor, canvas: canvas)
        let frameCount = max(1, Int((reel.seconds * Double(frameRate.rawValue)).rounded()))
        // The movement is fitted to the time the pictures really take, so the loop has no jump
        let loopHundredths = Double(max(1, frameRate.hundredths(at: frameCount)))

        var writer = GIFWriter(width: canvas.width, height: canvas.height)
        // Pictures being compressed, in order; a few at a time, as each waits uncompressed
        var compressing: [Task<Data?, Never>] = []
        let atOnce = min(max(ProcessInfo.processInfo.activeProcessorCount - 1, 1), size.isBig ? 4 : 8)
        defer { compressing.forEach { $0.cancel() } }
        var finished = 0
        func finishOne() async -> Bool {
            guard let picture = await compressing.removeFirst().value else { return false }
            writer.append(picture)
            finished += 1
            progress(Double(finished) / Double(frameCount))
            return true
        }

        for index in 0..<frameCount {
            let start = frameRate.hundredths(at: index)
            let hundredths = frameCount > 1 ? frameRate.hundredths(at: index + 1) - start : 0
            if Task.isCancelled { return nil }
            // Each drawing is let go before long, as a 4K one takes 30 MB or more
            guard let picture = autoreleasepool(invoking: { reel.picture(at: Double(start) / loopHundredths) }) else { return nil }
            compressing.append(Task.detached(priority: .userInitiated) {
                Task.isCancelled ? nil : autoreleasepool { GIFWriter.picture(picture, hundredths: hundredths) }
            })
            if compressing.count >= atOnce {
                guard await finishOne() else { return nil }
            }
            await Task.yield()
        }
        while !compressing.isEmpty {
            if Task.isCancelled { return nil }
            guard await finishOne() else { return nil }
        }
        return Result(data: writer.finish(), name: fileName(for: scene))
    }

    // MARK: Shared with still pictures

    /// A photo or camera wallpaper as a picture, ready to draw. Off screen nothing can wait for a
    /// photo to load, and a camera can't run, so the photo is read first and the camera's latest
    /// frame is used, still. Nil for other backgrounds, or if there's no picture.
    static func backdrop(for background: WallpaperBackground?) async -> (image: CGImage, crop: WallpaperCrop)? {
        switch background {
        case .photo(let wallpaper):
            let id = wallpaper.id
            let image = await Task.detached(priority: .userInitiated) {
                WallpaperFiles.loadImage(id: id, thumbnail: false)
            }.value
            return image.map { ($0, wallpaper.crop) }
        case .camera:
            #if os(iOS) || os(macOS)
            return MirrorCamera.shared.snapshot().map { ($0, WallpaperCrop()) }
            #else
            return nil
            #endif
        default:
            return nil
        }
    }

    /// Draws one frame of the scene over its background.
    static func renderFrame(scene: TextScene, frame: SceneFrame, background: WallpaperBackground?,
                            backdrop: (image: CGImage, crop: WallpaperCrop)?, pageColor: Color, canvas: ExportCanvas) -> CGImage? {
        let content = ZStack {
            if let backdrop {
                CroppedImage(image: backdrop.image, crop: backdrop.crop)
            } else if let background, !background.isCamera, !background.isPhoto {
                WallpaperBackgroundView(background: background) { pageColor }
            } else {
                pageColor
            }
            SceneView(scene: scene, timing: .fixed(frame))
        }
        .frame(width: canvas.points.width, height: canvas.points.height)
        .environment(\.colorScheme, scene.pageIsDark ? .dark : .light)

        let renderer = ImageRenderer(content: content)
        renderer.scale = canvas.scale
        renderer.isOpaque = true
        return renderer.cgImage
    }

    /// A file name from the first few words of the text, without characters files can't have.
    static func fileName(for scene: TextScene) -> String {
        let words = scene.text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).prefix(4).joined(separator: " ")
        let safe = words.filter { !"/:\\?%*|\"<>".contains($0) }
        return safe.isEmpty ? "TextFullScreen" : String(safe.prefix(40))
    }

    /// How long the GIF or video runs, and how much the effects' clock is stretched so whole cycles fit.
    static func timing(for scene: TextScene, canvas: CGSize) -> (seconds: Double, effectScale: Double) {
        var seconds: Double
        switch scene.mode {
        case .moving:
            // One trip across, worked out from the layout
            let key = SceneLayoutKey(scene: scene, size: canvas)
            let context = EnvironmentValues().fontResolutionContext
            let layout = SceneLayout.make(key) { scene.font.font(size: $0, weight: scene.weight).resolve(in: context).ctFont }
            if let layout {
                let renderer = SceneRenderer(scene: scene, layout: layout, frame: SceneFrame(), canvasSize: canvas)
                seconds = renderer.loopSeconds / max(scene.motionSpeed, 0.01)
            } else {
                seconds = 3
            }
        case .flowing(_, let speed, _):
            seconds = TextGradient.secondsPerLoop / max(speed, 0.01)
        case .fitted:
            seconds = scene.effects.isAnimated ? 0 : 0
        }

        let period = effectPeriod(scene.effects) / max(scene.effects.speed, 0.01)
        if seconds == 0 {
            // Still text: a few seconds of the effect, or a single picture
            guard period > 0 else { return (1 / Double(ExportFrameRate.gifStandard.rawValue), 1) }
            seconds = period * max(1, (3 / period).rounded())
        }
        seconds = min(seconds, longestSeconds)
        guard period > 0 else { return (seconds, 1) }
        // Stretch the effect a little so a whole number of cycles fills the GIF
        let cycles = max(1, (seconds / period).rounded())
        return (seconds, (cycles * period) / seconds)
    }

    /// One cycle of the blink and animation, in seconds at normal speed; 0 when nothing repeats.
    private static func effectPeriod(_ effects: TextEffects) -> Double {
        var periods: [Double] = []
        switch effects.blink {
        case .none: break
        case .blink: periods.append(1)
        case .flash: periods.append(1)
        }
        switch effects.animation {
        case .none: break
        case .pulse: periods.append(1.2)
        case .wave, .rainbowTrail: periods.append(1.6)
        case .bounce: periods.append(0.9)
        case .shake: periods.append(2 * .pi) // Its jiggle repeats slowly; any length looks fine
        case .reflection: periods.append(2 * .pi / 2.4)
        }
        return periods.max() ?? 0
    }
}

extension WallpaperBackground {
    var isCamera: Bool {
        if case .camera = self { return true }
        return false
    }
}

// MARK: - Saving

#if os(macOS)
/// An exported GIF, video or still picture for the Mac's save panel.
struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.gif, .mpeg4Movie, .png, .jpeg, .svg]
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#elseif os(iOS)
/// The share sheet for an exported file, so Save Image keeps a GIF animated in Photos and a
/// picture keeps its format.
@MainActor
func presentExportShareSheet(_ result: GIFMaker.Result, onDone: @escaping () -> Void) {
    // Earlier versions left each GIF loose in the temporary folder; clear any still there
    let temporary = FileManager.default.temporaryDirectory
    for leftover in (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
    where leftover.pathExtension.lowercased() == "gif" || leftover.lastPathComponent.hasPrefix("GIF-")
        || leftover.lastPathComponent.hasPrefix("Export-") {
        try? FileManager.default.removeItem(at: leftover)
    }
    // In a folder of its own, so the file keeps its name (the text it shows) without clashing
    let folder = temporary.appending(path: "Export-" + UUID().uuidString)
    let url = folder.appending(path: result.name + "." + result.fileExtension)
    // The file shows the person's text, and maybe a photo or Mirror camera picture, so it's deleted
    // as soon as the share sheet is done with it rather than left in the app's temporary folder
    let cleanUp = { try? FileManager.default.removeItem(at: folder) }
    guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
          (try? result.data.write(to: url, options: [.atomic, .completeFileProtection])) != nil else {
        cleanUp(); onDone(); return
    }
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard var top = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController else {
        cleanUp(); onDone(); return
    }
    while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
    let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    controller.completionWithItemsHandler = { _, _, _, _ in
        cleanUp()
        onDone()
    }
    if let popover = controller.popoverPresentationController {
        popover.sourceView = top.view
        popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
    }
    top.present(controller, animated: true)
}
#endif
