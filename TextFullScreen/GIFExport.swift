import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// How big an exported GIF is, on its long side.
nonisolated enum GIFSize: String, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    var id: Self { self }

    var pixels: CGFloat {
        switch self {
        case .small: 480
        case .medium: 720
        case .large: 1080
        }
    }

    var displayName: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}

/// Draws the current text, with its background, effects and movement, as an animated GIF that
/// loops without a jump: one full trip across for moving text, or whole cycles of the effects.
@MainActor
enum GIFMaker {
    static let framesPerSecond = 20.0
    /// Long trips are cut short here, to keep the file a sensible size.
    static let longestSeconds = 20.0

    /// A finished export: a GIF, or a still picture (see `StillImageMaker`).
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
                     size: GIFSize, progress: @escaping (Double) -> Void) async -> Result? {
        guard let canvas = canvasSize(screen: screen, size: size) else { return nil }

        let (duration, effectPeriodScale) = timing(for: scene, canvas: canvas)
        let frameCount = max(1, Int((duration * framesPerSecond).rounded()))
        let backdrop = await backdrop(for: background)

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frameCount, nil) else { return nil }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        let delay = frameCount > 1 ? 1 / framesPerSecond : 0
        let frameProperties = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay,
            ],
        ] as CFDictionary

        for index in 0..<frameCount {
            if Task.isCancelled { return nil }
            let seconds = Double(index) / framesPerSecond
            let frame = SceneFrame(effectTime: seconds * scene.effects.speed * effectPeriodScale,
                                   motionTime: seconds * scene.motionSpeed)
            guard let image = renderFrame(scene: scene, frame: frame, background: background, backdrop: backdrop,
                                          pageColor: pageColor, canvas: canvas) else { return nil }
            CGImageDestinationAddImage(destination, image, frameProperties)
            progress(Double(index + 1) / Double(frameCount))
            await Task.yield()
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Result(data: data as Data, name: fileName(for: scene))
    }

    // MARK: Shared with still pictures

    /// The size an export is drawn at, in pixels: the screen's shape, `size` on its long side.
    static func canvasSize(screen: CGSize, size: GIFSize) -> CGSize? {
        guard screen.width > 0, screen.height > 0 else { return nil }
        let scale = size.pixels / max(screen.width, screen.height)
        return CGSize(width: max(1, (screen.width * scale).rounded()), height: max(1, (screen.height * scale).rounded()))
    }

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

    /// Draws one frame of the scene over its background, `canvas` pixels big.
    static func renderFrame(scene: TextScene, frame: SceneFrame, background: WallpaperBackground?,
                            backdrop: (image: CGImage, crop: WallpaperCrop)?, pageColor: Color, canvas: CGSize) -> CGImage? {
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
        .frame(width: canvas.width, height: canvas.height)
        .environment(\.colorScheme, scene.pageIsDark ? .dark : .light)

        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        renderer.isOpaque = true
        return renderer.cgImage
    }

    /// A file name from the first few words of the text, without characters files can't have.
    static func fileName(for scene: TextScene) -> String {
        let words = scene.text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).prefix(4).joined(separator: " ")
        let safe = words.filter { !"/:\\?%*|\"<>".contains($0) }
        return safe.isEmpty ? "TextFullScreen" : String(safe.prefix(40))
    }

    /// How long the GIF runs, and how much the effects' clock is stretched so whole cycles fit.
    private static func timing(for scene: TextScene, canvas: CGSize) -> (seconds: Double, effectScale: Double) {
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
            guard period > 0 else { return (1 / framesPerSecond, 1) }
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
/// An exported GIF or still picture for the Mac's save panel.
struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.gif, .png, .jpeg, .svg]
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
