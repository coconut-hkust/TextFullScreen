import SwiftUI

/// The text filling the watch's screen, still or moving, in the look from the iPhone. Turn the
/// Digital Crown to change the size (still text) or the speed (moving text); tap to go back.
struct WatchFullScreenView: View {
    let text: String
    private var store = WatchStore.shared

    /// Where the Digital Crown is: the speed of moving text, or the size of still text.
    @State private var crown: Double
    @FocusState private var isCrownFocused: Bool
    @State private var cache = WatchLayoutCache()
    @State private var clock = WatchMotionClock()
    /// A short label for what the crown just changed, e.g. "Size 80%"; fades after a moment.
    @State private var crownHint: String?

    init(text: String) {
        self.text = text
        _crown = State(initialValue: Self.crownValue(for: WatchStore.shared.look))
    }

    private static func crownValue(for look: WatchLook) -> Double {
        look.moves ? look.speed : look.fill
    }

    private var look: WatchLook { store.look }

    var body: some View {
        // The navigation stack is only here so its bar, with the clock in it, can be hidden
        NavigationStack {
            screen
                .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var screen: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                background
                Group {
                    if look.moves || look.blinks {
                        TimelineView(.animation) { timeline in
                            textCanvas(size: size, date: timeline.date)
                        }
                    } else {
                        textCanvas(size: size, date: nil)
                    }
                }
                .modifier(WatchEffectModifier(effect: look.effect, screenHeight: size.height))

                if let crownHint {
                    VStack {
                        Spacer()
                        Text(crownHint)
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 4)
                    }
                    .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .persistentSystemOverlays(.hidden)
        .contentShape(Rectangle())
        .onTapGesture { store.shown = nil }
        .focusable()
        .focused($isCrownFocused)
        .digitalCrownRotation(
            $crown,
            from: look.moves ? WatchLook.speedRange.lowerBound : WatchLook.fillRange.lowerBound,
            through: look.moves ? WatchLook.speedRange.upperBound : WatchLook.fillRange.upperBound,
            by: look.moves ? 0.25 : 0.05,
            sensitivity: .low,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onAppear { isCrownFocused = true }
        // A new look from the iPhone
        .onChange(of: look) { _, look in crown = Self.crownValue(for: look) }
        .onChange(of: crown) { _, value in crownTurned(to: value) }
        .task(id: crownHint) {
            guard crownHint != nil else { return }
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation { crownHint = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Tap to go back. Turn the Digital Crown to change the \(look.moves ? "speed" : "size").")
    }

    @ViewBuilder
    private var background: some View {
        if let layers = look.backgroundGradient, !layers.isEmpty {
            ZStack {
                look.backgroundColor.color
                ForEach(layers.indices, id: \.self) { layers[$0].swiftUI }
            }
        } else {
            look.backgroundColor.color
        }
    }

    private func textCanvas(size: CGSize, date: Date?) -> some View {
        let frame = date.map { clock.tick($0, speed: look.moves ? look.speed : 0) } ?? WatchMotionClock.Frame()
        return Canvas { context, canvasSize in
            draw(in: &context, size: canvasSize, frame: frame)
        }
        .opacity(blinkOpacity(at: frame.time))
        .opacity(look.gradient?.alpha ?? 1)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, frame: WatchMotionClock.Frame) {
        let fill = min(max(look.fill, WatchLook.fillRange.lowerBound), 1)
        let limit: CGSize
        var cornerRadius: CGFloat = 0
        var text = text
        if look.moves {
            // Moving text keeps a large size: as tall as the screen allows when it moves across,
            // as wide when it moves up or down
            limit = look.direction.isHorizontal
                ? CGSize(width: .infinity, height: size.height * fill)
                : CGSize(width: size.width * fill, height: .infinity)
            if look.direction.isHorizontal && !look.keepsRows {
                text = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            }
        } else {
            limit = CGSize(width: size.width * fill, height: size.height * fill)
            // About a quarter of the width on every Apple Watch this app runs on
            cornerRadius = limit.width * 0.25
        }
        guard let layout = cache.layout(text: text, look: look, limit: limit, cornerRadius: cornerRadius) else { return }
        let ink = layout.inkBounds.size
        var origin = CGPoint(x: (size.width - ink.width) / 2, y: (size.height - ink.height) / 2)

        if look.moves {
            // Two letter heights a second across, one up or down, like the iPhone; wrapping round
            // once the text is fully off screen
            let horizontal = look.direction.isHorizontal
            let loop = horizontal ? size.width + ink.width : size.height + ink.height
            let distance = CGFloat(frame.motion) * layout.fontSize * (horizontal ? 2 : 1)
            let travelled = loop > 0 ? distance - (distance / loop).rounded(.down) * loop : 0
            switch look.direction {
            case .left: origin.x = size.width - travelled
            case .right: origin.x = travelled - ink.width
            case .up: origin.y = size.height - travelled
            case .down: origin.y = travelled - ink.height
            }
        }

        context.withCGContext { cg in
            layout.draw(in: cg, inkOrigin: origin, canvasSize: size, look: look)
        }
    }

    /// Blinking text is on for most of each second, with a quick fade out and in.
    private func blinkOpacity(at time: Double) -> Double {
        guard look.blinks else { return 1 }
        let phase = time - time.rounded(.down)
        switch phase {
        case ..<0.6: return 1
        case ..<0.7: return 1 - (phase - 0.6) / 0.1
        case ..<0.9: return 0
        default: return (phase - 0.9) / 0.1
        }
    }

    /// Takes on the crown's value. Differences smaller than half a click are the crown settling on
    /// its nearest step, not someone turning it.
    private func crownTurned(to value: Double) {
        if look.moves {
            let speed = min(max(value, WatchLook.speedRange.lowerBound), WatchLook.speedRange.upperBound)
            guard abs(speed - look.speed) > 0.13 else { return }
            store.look.speed = speed
            crownHint = "Speed \(speed.formatted(.number.precision(.fractionLength(0...2))))×"
        } else {
            let fill = min(max(value, WatchLook.fillRange.lowerBound), WatchLook.fillRange.upperBound)
            guard abs(fill - look.fill) > 0.026 else { return }
            store.look.fill = fill
            crownHint = "Size \(Int((fill * 100).rounded()))%"
        }
    }
}

/// Adds up time frame by frame at the chosen speed, so turning the crown never makes moving text jump.
final class WatchMotionClock {
    struct Frame {
        /// Seconds since the text appeared, for blinking.
        var time: Double = 0
        /// Seconds of movement at normal speed.
        var motion: Double = 0
    }

    private var frame = Frame()
    private var lastDate: Date?

    func tick(_ date: Date, speed: Double) -> Frame {
        if let lastDate {
            let elapsed = min(max(date.timeIntervalSince(lastDate), 0), 1.0 / 15)
            frame.time += elapsed
            frame.motion += elapsed * speed
        }
        lastDate = date
        return frame
    }
}

/// A glow, neon light or drop shadow around the letters.
private struct WatchEffectModifier: ViewModifier {
    let effect: WatchTextEffect?
    let screenHeight: CGFloat

    func body(content: Content) -> some View {
        if let effect {
            let strength = min(max(effect.strength, 0), 1)
            let color = effect.color.color
            switch effect.kind {
            case .glow:
                let radius = screenHeight * (0.015 + 0.05 * strength)
                content
                    .shadow(color: color.opacity(0.9), radius: radius * 0.35)
                    .shadow(color: color.opacity(0.85), radius: radius)
            case .neon:
                let radius = screenHeight * (0.03 + 0.08 * strength)
                content
                    .brightness(0.15)
                    .shadow(color: color, radius: radius * 0.12)
                    .shadow(color: color.opacity(0.95), radius: radius * 0.4)
                    .shadow(color: color.opacity(0.75), radius: radius)
            case .shadow:
                let distance = screenHeight * (0.01 + 0.025 * strength)
                content
                    .shadow(color: color, radius: screenHeight * (0.01 + 0.03 * strength), x: distance, y: distance * 1.3)
            }
        } else {
            content
        }
    }
}
