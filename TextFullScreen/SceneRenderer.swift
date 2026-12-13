import SwiftUI

/// Where the scene is in time for one frame.
nonisolated struct SceneFrame: Hashable, Sendable {
    /// Seconds of the effects' clock (already sped up or slowed by the effect speed).
    var effectTime: Double = 0
    /// Seconds travelled at normal speed (already multiplied by the moving speed). Moves moving
    /// text and flows a flowing gradient.
    var motionTime: Double = 0
}

/// Draws a scene's text, with its colors, gradient, effects and animations, into a SwiftUI
/// graphics context. Glyphs are drawn as SwiftUI text at the places Core Text laid them out, so
/// emoji, fallback fonts and colors all work, and blurs and shadows run on the graphics card.
struct SceneRenderer {
    let scene: TextScene
    let layout: SceneLayout
    let frame: SceneFrame
    /// The size the scene is laid out for. With joined devices it's the whole banner.
    let canvasSize: CGSize
    /// The part of the canvas this screen shows, in canvas points. Nil shows all of it.
    var visibleRect: CGRect? = nil

    /// Base speed of moving text in font sizes (ems) per second. Panning is faster because only a
    /// few giant letters fit on screen at once.
    static func emsPerSecond(_ direction: ScrollDirection) -> Double { direction.isHorizontal ? 2 : 1 }

    private var em: CGFloat { layout.fontSize }
    private var effects: TextEffects { scene.effects }
    private var t: Double { frame.effectTime }

    // MARK: Drawing

    func draw(in context: inout GraphicsContext) {
        let origin = blockOrigin
        let visible = (visibleRect ?? CGRect(origin: .zero, size: canvasSize)).insetBy(dx: -em * 0.8, dy: -em * 0.8)
        let colors = characterColors

        // Pulse and shake move the whole text, around its middle
        var ctx = context
        let center = inkCenter(origin)
        if let transform = wholeTextTransform {
            ctx.translateBy(x: center.x, y: center.y)
            ctx.concatenate(transform)
            ctx.translateBy(x: -center.x, y: -center.y)
        }

        let pass = TextPass(renderer: self, origin: origin, visible: visible, colors: colors)

        if effects.blink == .flash, flashIsOn {
            drawFlash(&ctx, pass: pass)
            return
        }

        let alpha = blinkAlpha * (scene.gradient?.alpha ?? 1)
        guard alpha > 0.001 else { return }
        if alpha < 0.999 {
            ctx.drawLayer { layer in
                layer.opacity = alpha
                drawComposite(&layer, pass: pass)
            }
        } else {
            drawComposite(&ctx, pass: pass)
        }
    }

    /// Everything but blinking: the trail, the look's layers, the letters and the reflection.
    private func drawComposite(_ ctx: inout GraphicsContext, pass: TextPass) {
        drawTextWithLook(&ctx, pass: pass)
        if effects.animation == .reflection {
            drawReflection(&ctx, pass: pass)
        }
    }

    private func drawTextWithLook(_ ctx: inout GraphicsContext, pass: TextPass) {
        if effects.animation == .rainbowTrail { drawTrail(&ctx, pass: pass) }
        drawLookBelow(&ctx, pass: pass)
        // Neon's whitened tube already is the letters
        if effects.look != .neon { pass.drawNatural(&ctx) }
    }

    // MARK: Looks

    private func drawLookBelow(_ ctx: inout GraphicsContext, pass: TextPass) {
        let strength = min(max(effects.strength, 0), 1)
        switch effects.look {
        case .none:
            break

        case .glow:
            let radius = em * (0.03 + 0.12 * strength)
            let color = glowColor
            for (scale, opacity) in [(1.0, 0.85), (0.35, 0.9)] {
                ctx.drawLayer { layer in
                    layer.addFilter(.blur(radius: min(radius * scale, 160)))
                    layer.opacity = opacity
                    if let color { pass.drawSilhouette(&layer, color: color) } else { pass.drawNatural(&layer) }
                }
            }

        case .neon:
            let radius = em * (0.08 + 0.22 * strength)
            let tube = neonColor
            for (scale, opacity) in [(1.0, 0.75), (0.4, 0.95), (0.12, 1.0)] {
                ctx.drawLayer { layer in
                    layer.addFilter(.blur(radius: min(radius * scale, 180)))
                    layer.opacity = opacity
                    if let tube { pass.drawSilhouette(&layer, color: tube) } else { pass.drawNatural(&layer) }
                }
            }

        case .shadow:
            let distance = em * (0.025 + 0.06 * strength)
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: min(em * (0.03 + 0.07 * strength), 120)))
                layer.translateBy(x: distance, y: distance * 1.3)
                pass.drawSilhouette(&layer, color: shadowColor)
            }

        case .shadowText:
            let depth = em * (0.03 + 0.07 * strength)
            let steps = max(2, Int((depth / max(em * 0.012, 0.5)).rounded()))
            ctx.drawLayer { layer in
                for step in stride(from: steps, through: 1, by: -1) {
                    let d = depth * CGFloat(step) / CGFloat(steps)
                    var copy = layer
                    copy.translateBy(x: d, y: d)
                    pass.drawSilhouette(&copy, color: hardShadowColor)
                }
            }
        }

        if effects.look == .neon {
            // The tube itself: the letters washed toward white, so they look lit from inside
            ctx.drawLayer { layer in
                layer.addFilter(.colorMatrix(Self.toward(white: 0.55)))
                pass.drawNatural(&layer)
            }
        }
    }

    /// The color glow uses, or nil to glow in the letters' own colors. Dark plain text would glow
    /// dark, like a smudge, so it glows warm gold instead.
    private var glowColor: TextColor? {
        if let color = effects.color { return color }
        if scene.gradient != nil { return nil }
        return scene.color.luminance < 0.2 ? TextColor(hex: "#FFC83D") : nil
    }

    /// The color neon glows in, or nil to glow in the letters' own colors.
    private var neonColor: TextColor? {
        if let color = effects.color { return color }
        if scene.gradient != nil { return nil }
        return scene.color.luminance < 0.2 ? TextColor(hex: "#FF2D95") : nil
    }

    private var shadowColor: TextColor {
        if let color = effects.color { return color }
        return scene.pageIsDark ? TextColor(red: 1, green: 1, blue: 1, opacity: 0.35) : TextColor(red: 0, green: 0, blue: 0, opacity: 0.45)
    }

    private var hardShadowColor: TextColor {
        if let color = effects.color { return color }
        let base = scene.gradient?.colors.first ?? scene.color
        return base.luminance < 0.4 ? base.mixed(with: .white, by: 0.6) : base.mixed(with: .black, by: 0.55)
    }

    // MARK: Blink and flash

    /// How visible blinking text is: fully on most of the time, off briefly, with soft edges.
    private var blinkAlpha: Double {
        guard effects.blink == .blink else { return 1 }
        let phase = fraction(t / 1.0)
        // On for 60%, then a quick fade out, off, and a quick fade in
        switch phase {
        case ..<0.6: return 1
        case ..<0.66: return 1 - (phase - 0.6) / 0.06
        case ..<0.94: return 0
        default: return (phase - 0.94) / 0.06
        }
    }

    /// Flashes swap twice a second at normal speed, and never more than three times a second,
    /// which is the safe limit for people sensitive to flashing light.
    private var flashIsOn: Bool {
        let flashesPerSecond = min(2 * effects.speed, 3) / max(effects.speed, 0.01)
        return fraction(t * flashesPerSecond / 2) >= 0.5
    }

    /// The screen filled with the text's color, with the letters cut out so the background shows through.
    private func drawFlash(_ ctx: inout GraphicsContext, pass: TextPass) {
        let rect = visibleRect ?? CGRect(origin: .zero, size: canvasSize)
        ctx.drawLayer { layer in
            if let gradient = scene.gradient, gradient.style == .whole {
                pass.fillGradient(&layer, gradient, in: CGRect(origin: .zero, size: canvasSize))
            } else {
                layer.fill(Path(rect.insetBy(dx: -2, dy: -2)), with: .color((scene.gradient?.colors.first ?? scene.color).color))
            }
            layer.blendMode = .destinationOut
            pass.drawGlyphs(&layer, shading: .color(.black), colors: nil)
        }
    }

    // MARK: Whole-text motion

    /// Pulse grows and shrinks the text; shake jiggles it. Nil when neither is on.
    private var wholeTextTransform: CGAffineTransform? {
        switch effects.animation {
        case .pulse:
            let beat = (1 - cos(2 * .pi * fraction(t / 1.2))) / 2
            let scale = 1 - 0.1 * beat
            return CGAffineTransform(scaleX: scale, y: scale)
        case .shake:
            let amount = Double(em) * 0.03
            let dx = amount * (sin(t * 31) + 0.6 * sin(t * 53 + 1)) / 1.6
            let dy = amount * (sin(t * 29 + 2) + 0.6 * sin(t * 47)) / 1.6
            let angle = 0.02 * sin(t * 41)
            return CGAffineTransform(translationX: dx, y: dy).rotated(by: angle)
        default:
            return nil
        }
    }

    /// How far each letter is lifted (negative is up) for wave and bounce. Nil when letters stay put.
    var letterLift: ((SceneCluster) -> CGFloat)? {
        switch effects.animation {
        case .wave:
            let amplitude = em * 0.07
            return { cluster in amplitude * CGFloat(sin(2 * .pi * t / 1.6 - Double(cluster.piece) * 0.55)) }
        case .bounce:
            let height = em * 0.16
            return { cluster in
                let phase = fraction(t / 0.9 - Double(cluster.piece) * 0.09)
                // A hop for the first 60% of each beat, then resting on the line
                guard phase < 0.6 else { return 0 }
                return -height * CGFloat(sin(.pi * phase / 0.6))
            }
        default:
            return nil
        }
    }

    // MARK: Rainbow trail

    /// Each word in its own color (the gradient's if one is on, otherwise the rainbow).
    private func wordColor(_ word: Int) -> TextColor {
        let count = max(layout.wordCount, 1)
        if let gradient = scene.gradient { return gradient.color(ofPiece: word % count, count: count) }
        return TextColor(hue: Double(word % count) / Double(max(count, 2)) * 0.83, saturation: 0.9, brightness: 0.95)
    }

    /// Copies of each word behind it, shading from its color to the next word's. Behind means
    /// away from the way the text moves; still text trails down to the right, and the trail
    /// stretches and shrinks.
    private func drawTrail(_ ctx: inout GraphicsContext, pass: TextPass) {
        let steps = 6
        var direction: CGVector
        var spacing = em * 0.05
        switch scene.mode {
        case .moving(let way, _, _, _):
            switch way {
            // Behind the words and a little to the side, so the copies stack up beside the
            // letters instead of running into the next ones
            case .left: direction = CGVector(dx: 0.8, dy: 0.6)
            case .right: direction = CGVector(dx: -0.8, dy: 0.6)
            case .up: direction = CGVector(dx: 0.6, dy: 0.8)
            case .down: direction = CGVector(dx: 0.6, dy: -0.8)
            }
            spacing = em * 0.03
        default:
            direction = CGVector(dx: 0.6, dy: 0.8)
            spacing *= 0.6 + 0.4 * CGFloat((1 - cos(2 * .pi * fraction(t / 1.6))) / 2)
        }
        for step in stride(from: steps, through: 1, by: -1) {
            let share = Double(step) / Double(steps)
            var copy = ctx
            copy.opacity = 1 - 0.7 * share
            copy.translateBy(x: direction.dx * spacing * CGFloat(step), y: direction.dy * spacing * CGFloat(step))
            pass.drawGlyphs(&copy, shading: .color(.black), colors: nil) { cluster in
                wordColor(cluster.word).mixed(with: wordColor(cluster.word + 1), by: share)
            }
        }
    }

    // MARK: Reflection

    /// The text mirrored below itself, fading out and rippling like water: the reflection is
    /// cut into thin bands, each pushed sideways by a wave that drifts along with time.
    private func drawReflection(_ ctx: inout GraphicsContext, pass: TextPass) {
        let floor = pass.origin.y + layout.inkBounds.maxY + em * 0.04
        let fadeHeight = layout.inkBounds.height * 0.75
        let bands = 36
        let bandHeight = fadeHeight / CGFloat(bands)
        let amplitude = em * 0.018
        ctx.drawLayer { layer in
            layer.opacity = 0.4
            // Fade out with distance below the floor
            layer.clipToLayer { mask in
                mask.fill(Path(CGRect(x: -canvasSize.width, y: floor, width: canvasSize.width * 3, height: fadeHeight)),
                          with: .linearGradient(Gradient(colors: [.black, .clear]),
                                                startPoint: CGPoint(x: 0, y: floor), endPoint: CGPoint(x: 0, y: floor + fadeHeight)))
            }
            for band in 0..<bands {
                let top = floor + CGFloat(band) * bandHeight
                let depth = (CGFloat(band) + 0.5) / CGFloat(bands)
                var strip = layer
                strip.clip(to: Path(CGRect(x: -canvasSize.width, y: top - 1, width: canvasSize.width * 3, height: bandHeight + 2)))
                strip.translateBy(x: amplitude * depth * CGFloat(sin(Double(band) * 0.32 - t * 2.4)), y: 0)
                strip.translateBy(x: 0, y: floor)
                strip.scaleBy(x: 1, y: -1)
                strip.translateBy(x: 0, y: -floor)
                drawTextWithLook(&strip, pass: pass)
            }
        }
    }

    // MARK: Placing the block

    /// Where block space's origin goes on the canvas this frame.
    var blockOrigin: CGPoint {
        let ink = layout.inkBounds, block = layout.blockBounds
        let size = canvasSize
        switch scene.mode {
        case .fitted, .flowing:
            var y = size.height / 2 - ink.midY
            if effects.animation == .reflection {
                // The text and its reflection together are centred
                y -= (ink.height * 0.55 + em * 0.04) / 2
            }
            return CGPoint(x: size.width / 2 - ink.midX, y: y)
        case .moving(let direction, _, _, _):
            let travel = travelled
            var y = size.height / 2 - block.midY
            if effects.animation == .reflection { y -= (block.height * 0.45) / 2 }
            switch direction {
            case .left: return CGPoint(x: size.width - travel - block.minX, y: y)
            case .right: return CGPoint(x: travel - block.maxX, y: y)
            case .up: return CGPoint(x: size.width / 2, y: size.height - travel - block.minY)
            case .down: return CGPoint(x: size.width / 2, y: travel - block.maxY)
            }
        }
    }

    /// How far moving text has gone across, in points, wrapping round when it's fully off screen.
    var travelled: CGFloat {
        guard case .moving(let direction, _, _, _) = scene.mode else { return 0 }
        let loop = loopLength
        guard loop > 0 else { return 0 }
        let distance = CGFloat(frame.motionTime * Self.emsPerSecond(direction)) * em
        return distance - (distance / loop).rounded(.down) * loop
    }

    /// The distance moving text travels before starting over: the screen plus the text itself.
    var loopLength: CGFloat {
        guard case .moving(let direction, _, _, _) = scene.mode else { return 0 }
        return direction.isHorizontal
            ? canvasSize.width + layout.blockBounds.width
            : canvasSize.height + layout.blockBounds.height
    }

    /// How long one trip across takes, in seconds at normal speed.
    var loopSeconds: Double {
        guard case .moving(let direction, _, _, _) = scene.mode, em > 0 else { return 0 }
        return Double(loopLength / em) / Self.emsPerSecond(direction)
    }

    private func inkCenter(_ origin: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + layout.inkBounds.midX, y: origin.y + layout.inkBounds.midY)
    }

    // MARK: Colors

    /// A color for each character of the displayed text, or nil when the plain color (or a
    /// whole-text gradient) paints it. A flowing gradient moves its colors along.
    private var characterColors: [TextColor?]? {
        guard let gradient = flowingGradient, gradient.style != .whole else { return nil }
        return gradient.characterColors(for: layout.displayText)
    }

    /// The gradient as it is this frame: flowing along when the text stays still and the gradient moves.
    var flowingGradient: TextGradient? {
        guard var gradient = scene.gradient else { return nil }
        if case .flowing(let direction, _, _) = scene.mode {
            gradient.flowDirection = direction
            gradient.flow = frame.motionTime
        }
        return gradient
    }

    // MARK: Color matrices

    /// Paints everything one color, keeping only its shape (and its own transparency).
    static func silhouette(_ color: TextColor) -> ColorMatrix {
        var m = ColorMatrix()
        m.r1 = 0; m.r2 = 0; m.r3 = 0; m.r4 = 0; m.r5 = Float(color.red)
        m.g1 = 0; m.g2 = 0; m.g3 = 0; m.g4 = 0; m.g5 = Float(color.green)
        m.b1 = 0; m.b2 = 0; m.b3 = 0; m.b4 = 0; m.b5 = Float(color.blue)
        m.a4 = Float(color.opacity)
        return m
    }

    /// Mixes every color part of the way to white.
    static func toward(white amount: Double) -> ColorMatrix {
        let keep = Float(1 - amount), add = Float(amount)
        var m = ColorMatrix()
        m.r1 = keep; m.r5 = add
        m.g2 = keep; m.g5 = add
        m.b3 = keep; m.b5 = add
        return m
    }
}

/// Keeps the part after the decimal point, 0..<1, for repeating cycles.
nonisolated func fraction(_ value: Double) -> Double {
    value - value.rounded(.down)
}

// MARK: - One drawing of the letters

/// Draws the letters once, at the frame's position, in their natural colors or as one color.
private struct TextPass {
    let renderer: SceneRenderer
    let origin: CGPoint
    let visible: CGRect
    let colors: [TextColor?]?

    private var scene: TextScene { renderer.scene }
    private var layout: SceneLayout { renderer.layout }

    /// The letters as they normally look: the plain color, a color for each character or word,
    /// or a gradient over them, with the texture on top.
    func drawNatural(_ ctx: inout GraphicsContext) {
        guard let gradient = renderer.flowingGradient, renderer.scene.effects.animation != .rainbowTrail else {
            if renderer.scene.effects.animation == .rainbowTrail {
                drawGlyphs(&ctx, shading: .color(.black), colors: nil) { cluster in
                    renderer.wordColorForTrail(cluster.word)
                }
            } else {
                drawGlyphs(&ctx, shading: .color(scene.color.color), colors: nil)
            }
            return
        }
        let area = gradientArea(gradient)
        ctx.drawLayer { layer in
            if gradient.style == .whole {
                drawGlyphs(&layer, shading: .color(.black), colors: nil)
                layer.blendMode = .sourceIn
                fillGradient(&layer, gradient, in: area)
            } else {
                drawGlyphs(&layer, shading: .color(scene.color.color), colors: colors)
            }
            if gradient.textureOpacity > 0, let image = gradient.texture.image {
                layer.blendMode = .sourceAtop
                layer.opacity = gradient.textureOpacity
                let tile = gradient.texture.tileSize
                layer.fill(Path(area.insetBy(dx: -tile, dy: -tile)),
                           with: .tiledImage(Image(decorative: image, scale: CGFloat(image.width) / tile),
                                             origin: area.origin, scale: 1))
            }
        }
    }

    /// The letters (emoji too) filled with one color.
    func drawSilhouette(_ ctx: inout GraphicsContext, color: TextColor) {
        ctx.drawLayer { layer in
            layer.addFilter(.colorMatrix(SceneRenderer.silhouette(color)))
            drawGlyphs(&layer, shading: .color(.black), colors: nil)
        }
    }

    /// Where a whole-text gradient is spread: the whole screen, or just the text.
    private func gradientArea(_ gradient: TextGradient) -> CGRect {
        if gradient.anchor == .screen || gradient.style != .whole {
            return CGRect(origin: .zero, size: renderer.canvasSize)
        }
        let box = scene.mode.isMoving ? layout.blockBounds : layout.inkBounds
        return box.offsetBy(dx: origin.x, dy: origin.y)
    }

    /// Fills `rect` with a whole-text gradient's layers (or its flowing loop).
    func fillGradient(_ ctx: inout GraphicsContext, _ gradient: TextGradient, in rect: CGRect) {
        func point(_ unit: UnitPoint) -> CGPoint {
            CGPoint(x: rect.minX + unit.x * rect.width, y: rect.minY + unit.y * rect.height)
        }
        if let flow = gradient.flowDirection {
            // The loop through every color, three tiles end to end, slid along by how far it has flowed
            let stops = gradient.loopingStops
            let horizontal = flow.isHorizontal
            let length = horizontal ? rect.width : rect.height
            let towardStart = flow == .left || flow == .up
            let shift = CGFloat(gradient.flowFraction) * length * (towardStart ? -1 : 1)
            var tiled: [Gradient.Stop] = []
            for tile in 0..<3 {
                for stop in stops {
                    tiled.append(.init(color: stop.color.color, location: (Double(tile) + stop.location) / 3))
                }
            }
            let start = (horizontal ? rect.minX : rect.minY) - length + shift
            let startPoint = horizontal ? CGPoint(x: start, y: rect.minY) : CGPoint(x: rect.minX, y: start)
            let endPoint = horizontal ? CGPoint(x: start + 3 * length, y: rect.minY) : CGPoint(x: rect.minX, y: start + 3 * length)
            ctx.fill(Path(rect), with: .linearGradient(Gradient(stops: tiled), startPoint: startPoint, endPoint: endPoint))
            return
        }
        for (index, layer) in gradient.layers.enumerated() {
            var copy = ctx
            if index > 0 { copy.blendMode = ctx.blendMode == .sourceIn ? .sourceAtop : ctx.blendMode }
            copy.fill(Path(rect), with: .linearGradient(
                Gradient(stops: layer.stops.map { .init(color: $0.color.color, location: $0.location) }),
                startPoint: point(layer.start), endPoint: point(layer.end),
                options: [] ))
        }
    }

    /// Draws every visible letter. `colors` gives characters their own colors; the rest take
    /// `shading`. `clusterColor`, when set, draws each letter on its own in that color.
    func drawGlyphs(_ ctx: inout GraphicsContext, shading: GraphicsContext.Shading, colors: [TextColor?]?,
                    clusterColor: ((SceneCluster) -> TextColor)? = nil) {
        let lift = renderer.letterLift
        for line in layout.lines {
            let lineOrigin = CGPoint(x: origin.x + line.origin.x, y: origin.y + line.origin.y)
            // Skip rows that are off screen
            let em = layout.fontSize
            guard lineOrigin.y + em > visible.minY, lineOrigin.y - em < visible.maxY else { continue }

            if lift != nil || clusterColor != nil {
                for cluster in line.clusters {
                    let x = lineOrigin.x + cluster.x
                    guard x + cluster.width > visible.minX, x < visible.maxX else { continue }
                    var text = Text(verbatim: cluster.string).font(cluster.font)
                    if let colors, cluster.character < colors.count, let color = colors[cluster.character] {
                        text = text.foregroundColor(color.color)
                    }
                    var resolved = ctx.resolve(text)
                    resolved.shading = clusterColor.map { .color($0(cluster).color) } ?? shading
                    let dy = lift?(cluster) ?? 0
                    draw(resolved, at: CGPoint(x: x, y: lineOrigin.y + dy), in: &ctx)
                }
            } else {
                for run in line.runs {
                    let x = lineOrigin.x + run.x
                    guard x + run.width > visible.minX, x < visible.maxX else { continue }
                    var resolved = ctx.resolve(text(for: run, colors: colors))
                    resolved.shading = shading
                    draw(resolved, at: CGPoint(x: x, y: lineOrigin.y), in: &ctx)
                }
            }
        }
    }

    private func text(for run: SceneRun, colors: [TextColor?]?) -> Text {
        guard let colors else { return Text(verbatim: run.string).font(run.font) }
        var attributed = AttributedString(run.string)
        var index = attributed.startIndex
        var offset = run.characters.lowerBound
        while index < attributed.endIndex {
            let next = attributed.characters.index(after: index)
            if offset < colors.count, let color = colors[offset] {
                attributed[index..<next].foregroundColor = color.color
            }
            index = next
            offset += 1
        }
        return Text(attributed).font(run.font)
    }

    /// Draws text with its baseline starting at `baseline`.
    private func draw(_ resolved: GraphicsContext.ResolvedText, at baseline: CGPoint, in ctx: inout GraphicsContext) {
        let ascent = resolved.firstBaseline(in: CGSize(width: 1_000_000, height: 1_000_000))
        ctx.draw(resolved, at: CGPoint(x: baseline.x, y: baseline.y - ascent), anchor: .topLeading)
    }
}

extension SceneRenderer {
    /// The rainbow trail's color for a word, for the letters on top of the trail.
    fileprivate func wordColorForTrail(_ word: Int) -> TextColor {
        let count = max(layout.wordCount, 1)
        if let gradient = scene.gradient { return gradient.color(ofPiece: word % count, count: count) }
        return TextColor(hue: Double(word % count) / Double(max(count, 2)) * 0.83, saturation: 0.9, brightness: 0.95)
    }
}

extension TextColor {
    /// How light the color looks, 0 (black) to 1 (white).
    nonisolated var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
}
