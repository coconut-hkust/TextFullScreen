import SwiftUI
import CoreText

/// Where a scene's clock comes from.
enum SceneTiming {
    /// This screen's own clock, counted up frame by frame.
    case live
    /// One set moment, for a still picture or a GIF frame.
    case fixed(SceneFrame)
    /// A clock shared with other devices: gives the frame for a moment on this device's clock.
    case shared((Date) -> SceneFrame)
}

/// The part of a bigger canvas this screen shows, for joined devices.
struct SceneViewport: Equatable {
    /// The whole canvas, in this screen's points.
    var canvasSize: CGSize
    /// Where this screen's top-left corner is on the canvas, in this screen's points.
    var origin: CGPoint
}

/// Shows a scene, filling the space it's given: lays the text out once for each size and text,
/// and redraws it every frame while anything moves.
struct SceneView: View {
    let scene: TextScene
    var timing: SceneTiming = .live
    var viewport: SceneViewport? = nil

    @Environment(\.fontResolutionContext) private var fontContext
    @State private var cache = SceneLayoutCache()
    @State private var clock = LiveClock()

    var body: some View {
        Group {
            if scene.isAnimated, case .fixed = timing {
                canvas(date: nil)
            } else if scene.isAnimated {
                TimelineView(.animation) { timeline in
                    canvas(date: timeline.date)
                }
            } else {
                canvas(date: nil)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: scene.text))
    }

    private func canvas(date: Date?) -> some View {
        Canvas { context, size in
            let canvasSize = viewport?.canvasSize ?? size
            let key = SceneLayoutKey(scene: scene, size: canvasSize)
            guard let layout = cache.layout(for: key, makeFont: makeFont) else { return }
            let frame = frame(at: date, layout: layout, canvasSize: canvasSize)
            var renderer = SceneRenderer(scene: scene, layout: layout, frame: frame, canvasSize: canvasSize)
            var ctx = context
            if let viewport {
                renderer.visibleRect = CGRect(origin: viewport.origin, size: size)
                ctx.translateBy(x: -viewport.origin.x, y: -viewport.origin.y)
            }
            renderer.draw(in: &ctx)
        }
    }

    private func frame(at date: Date?, layout: SceneLayout, canvasSize: CGSize) -> SceneFrame {
        switch timing {
        case .fixed(let frame): return frame
        case .shared(let frameAt): return frameAt(date ?? Date())
        case .live:
            guard let date else { return SceneFrame() }
            return clock.tick(date, motionSpeed: scene.motionSpeed, effectSpeed: scene.effects.speed)
        }
    }

    private func makeFont(_ size: CGFloat) -> CTFont {
        scene.font.font(size: size, weight: scene.weight).resolve(in: fontContext).ctFont
    }
}

extension TextScene {
    /// The moving or flowing speed multiplier, 0 for still text.
    var motionSpeed: Double {
        switch mode {
        case .fitted: 0
        case .moving(_, let speed, _, _), .flowing(_, let speed, _): speed
        }
    }
}

/// Keeps the last layout, so it's only worked out again when the text, font or size changes.
final class SceneLayoutCache {
    private var key: SceneLayoutKey?
    private var layout: SceneLayout?

    func layout(for key: SceneLayoutKey, makeFont: (CGFloat) -> CTFont) -> SceneLayout? {
        if key == self.key { return layout }
        self.key = key
        layout = SceneLayout.make(key, makeFont: makeFont)
        return layout
    }
}

/// Adds up time frame by frame, at the chosen speeds. Because the clocks build up from the
/// speed of each frame, changing a speed never makes the text jump, and after the window was
/// hidden or stalled the text carries on smoothly instead of leaping ahead.
final class LiveClock {
    private var motion: Double = 0
    private var effect: Double = 0
    private var lastFrame: Date?

    func tick(_ date: Date, motionSpeed: Double, effectSpeed: Double) -> SceneFrame {
        if let lastFrame {
            let elapsed = min(max(date.timeIntervalSince(lastFrame), 0), 1.0 / 15)
            motion += motionSpeed * elapsed
            effect += effectSpeed * elapsed
        }
        lastFrame = date
        return SceneFrame(effectTime: effect, motionTime: motion)
    }
}
