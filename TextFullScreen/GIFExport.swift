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

    /// A finished GIF.
    struct Result: Identifiable {
        let id = UUID()
        let data: Data
        let name: String
    }

    /// Makes the GIF. `screen` is the shape it's drawn at (the window or screen, in points);
    /// `progress` is told how far along it is, 0...1. Returns nil if cancelled or it failed.
    static func make(scene: TextScene, background: WallpaperBackground?, pageColor: Color, screen: CGSize,
                     size: GIFSize, progress: @escaping (Double) -> Void) async -> Result? {
        guard screen.width > 0, screen.height > 0 else { return nil }
        let scale = size.pixels / max(screen.width, screen.height)
        let canvas = CGSize(width: (screen.width * scale).rounded(), height: (screen.height * scale).rounded())

        let (duration, effectPeriodScale) = timing(for: scene, canvas: canvas)
        let frameCount = max(1, Int((duration * framesPerSecond).rounded()))

        // A camera wallpaper can't be drawn off screen, so its latest frame is used, still
        let stillBackground: CGImage? = {
            #if os(iOS) || os(macOS)
            if case .camera = background { return MirrorCamera.shared.snapshot() }
            #endif
            return nil
        }()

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
            let content = ZStack {
                if let stillBackground {
                    CroppedImage(image: stillBackground, crop: WallpaperCrop())
                } else if let background, !(background.isCamera) {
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
            guard let image = renderer.cgImage else { return nil }
            CGImageDestinationAddImage(destination, image, frameProperties)
            progress(Double(index + 1) / Double(frameCount))
            await Task.yield()
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        let words = scene.text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).prefix(4).joined(separator: " ")
        let safe = words.filter { !"/:\\?%*|\"<>".contains($0) }
        return Result(data: data as Data, name: safe.isEmpty ? "TextFullScreen" : String(safe.prefix(40)))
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
/// A GIF for the Mac's save panel.
struct GIFDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.gif]
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#elseif os(iOS)
/// The share sheet for a GIF file, so Save Image keeps it animated in Photos.
@MainActor
func presentGIFShareSheet(_ result: GIFMaker.Result, onDone: @escaping () -> Void) {
    // Earlier versions left each GIF loose in the temporary folder; clear any still there
    let temporary = FileManager.default.temporaryDirectory
    for leftover in (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
    where leftover.pathExtension.lowercased() == "gif" || leftover.lastPathComponent.hasPrefix("GIF-") {
        try? FileManager.default.removeItem(at: leftover)
    }
    // In a folder of its own, so the file keeps its name (the text it shows) without clashing
    let folder = temporary.appending(path: "GIF-" + UUID().uuidString)
    let url = folder.appending(path: result.name + ".gif")
    // The GIF shows the person's text, and maybe a Mirror camera picture, so it's deleted as soon
    // as the share sheet is done with it rather than left in the app's temporary folder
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
