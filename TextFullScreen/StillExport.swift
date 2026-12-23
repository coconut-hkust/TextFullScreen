import SwiftUI
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// A still picture format Export can save.
nonisolated enum StillImageFormat: String, CaseIterable, Identifiable, Sendable {
    case png, jpeg, svg

    var id: Self { self }

    var displayName: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .svg: "SVG"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .svg: "svg"
        }
    }

    var utType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .svg: .svg
        }
    }
}

/// What Export saves: an animated GIF or a video when something moves, or else a still picture.
nonisolated enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case gif, mp4, png, jpeg, svg

    var id: Self { self }

    /// The still picture format, or nil for a GIF or video.
    var still: StillImageFormat? { StillImageFormat(rawValue: rawValue) }
    /// The formats that show movement.
    static let moving = allCases.filter { $0.still == nil }

    var displayName: String {
        switch self {
        case .gif: "GIF"
        case .mp4: "MP4"
        default: still?.displayName ?? ""
        }
    }

    init(_ still: StillImageFormat) {
        switch still {
        case .png: self = .png
        case .jpeg: self = .jpeg
        case .svg: self = .svg
        }
    }
}

/// Draws the current text, with its background and effects, as one still picture.
///
/// Moving text is saved standing still and fitted to the screen, as if it weren't moving, so all
/// of it shows; a flowing gradient is saved as it is before it starts to flow. PNG and JPEG are
/// drawn exactly as the screen draws a frame (the animations as they are at their start). SVG is
/// drawn as shapes: the letters as outlines, colors and gradients as vector fills, glows and
/// shadows as SVG filters. Emoji and photos are kept as pictures inside it, and animations are
/// left out.
@MainActor
enum StillImageMaker {
    static let jpegQuality = 0.9

    /// Makes the picture. `screen` is the shape it's drawn at (the window or screen, in points).
    /// `size` is for PNG and JPEG: an SVG can be shown at any size, so its photos and emoji are
    /// always kept as big as Large. Returns nil if it failed.
    static func make(scene: TextScene, background: WallpaperBackground?, pageColor: Color, screen: CGSize,
                     size: GIFSize, format: StillImageFormat) async -> GIFMaker.Result? {
        guard let canvas = ExportCanvas(area: screen, size: format == .svg ? .large : size) else { return nil }
        let backdrop = await GIFMaker.backdrop(for: background)
        let still = stillScene(scene, keepsAnimations: format != .svg)
        let data: Data?
        switch format {
        case .png, .jpeg:
            guard let image = GIFMaker.renderFrame(scene: still, frame: SceneFrame(), background: background,
                                                   backdrop: backdrop, pageColor: pageColor, canvas: canvas) else { return nil }
            data = encode(image, as: format)
        case .svg:
            let writer = SVGSceneWriter(scene: still, background: background, backdrop: backdrop,
                                        pageColor: TextColor(pageColor), canvas: canvas.points)
            data = writer.document().data(using: .utf8)
        }
        guard let data else { return nil }
        return GIFMaker.Result(data: data, name: GIFMaker.fileName(for: scene), type: format.utType)
    }

    /// The scene standing still: moving text fitted to the screen, a flowing gradient not yet
    /// flowing, and (unless `keepsAnimations`) no animation or blinking.
    static func stillScene(_ scene: TextScene, keepsAnimations: Bool) -> TextScene {
        var still = scene
        switch scene.mode {
        case .fitted:
            break
        case .moving:
            let range = DisplaySettings.fillPercentRange
            let percent = UserDefaults.standard.object(forKey: "fillPercent") as? Int ?? range.upperBound
            still.mode = .fitted(fill: Double(min(max(percent, range.lowerBound), range.upperBound)) / 100)
        case .flowing(_, _, let fill):
            still.mode = .fitted(fill: fill)
        }
        if !keepsAnimations {
            still.effects.animation = .none
            still.effects.blink = .none
        }
        return still
    }

    private static func encode(_ image: CGImage, as format: StillImageFormat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: jpegQuality] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

// MARK: - SVG

/// Writes a still scene as an SVG document, laid out exactly as the app lays it out.
///
/// Letters are glyph outlines from Core Text. Color emoji have no usable outline, so each run of
/// them is a PNG picture at its place. A whole-text gradient is painted through a mask of the
/// letters, so emoji take the gradient too, as they do on screen.
@MainActor
struct SVGSceneWriter {
    let scene: TextScene
    let background: WallpaperBackground?
    let backdrop: (image: CGImage, crop: WallpaperCrop)?
    let pageColor: TextColor
    let canvas: CGSize

    /// SwiftUI's blur radius as an SVG standard deviation.
    private static let blurToDeviation: CGFloat = 1

    private final class Builder {
        var defs: [String] = []
        var body: [String] = []
        private var counter = 0
        func id(_ prefix: String) -> String {
            counter += 1
            return "\(prefix)\(counter)"
        }
    }

    /// One drawn piece of the letters: an outline in a color, or a run of emoji as pictures.
    private enum Piece {
        case outline(d: String, color: TextColor)
        case emoji(rect: CGRect, color: String, silhouette: String?)
    }

    func document() -> String {
        let b = Builder()
        let width = num(canvas.width), height = num(canvas.height)
        drawBackground(b)
        drawText(b)

        var svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" version="1.1" \
        width="\(width)" height="\(height)" viewBox="0 0 \(width) \(height)">
        <title>\(escape(scene.text))</title>

        """
        if !b.defs.isEmpty {
            svg += "<defs>\n" + b.defs.joined(separator: "\n") + "\n</defs>\n"
        }
        svg += b.body.joined(separator: "\n") + "\n</svg>\n"
        return svg
    }

    // MARK: Background

    private var canvasRect: CGRect { CGRect(origin: .zero, size: canvas) }

    private func drawBackground(_ b: Builder) {
        b.body.append("<rect width=\"\(num(canvas.width))\" height=\"\(num(canvas.height))\" \(paint(pageColor, "fill"))/>")
        if let backdrop {
            if let jpeg = croppedPhoto(backdrop.image, crop: backdrop.crop) {
                b.body.append(image(CGRect(origin: .zero, size: canvas), data: jpeg, type: "jpeg"))
            }
            return
        }
        switch background {
        case .color(let color):
            b.body.append("<rect width=\"\(num(canvas.width))\" height=\"\(num(canvas.height))\" \(paint(color, "fill"))/>")
        case .gradient(let gradient):
            var group = ["<g\(opacityAttribute(gradient.alpha))>"]
            group += gradientRects(b, gradient, in: canvasRect, mask: nil)
            if let texture = textureRect(b, gradient, area: canvasRect, mask: nil) { group.append(texture) }
            group.append("</g>")
            b.body.append(group.joined(separator: "\n"))
        default:
            break
        }
    }

    /// The part of a photo the crop shows, drawn the size of the canvas, as JPEG.
    private func croppedPhoto(_ photo: CGImage, crop: WallpaperCrop) -> Data? {
        let width = Int(canvas.width), height = Int(canvas.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let layout = CroppedLayout(imagePixels: CGSize(width: photo.width, height: photo.height), area: canvas, crop: crop)
        context.interpolationQuality = .high
        // Core Graphics' y runs upward
        context.draw(photo, in: CGRect(x: layout.center.x - layout.imageSize.width / 2,
                                       y: canvas.height - layout.center.y - layout.imageSize.height / 2,
                                       width: layout.imageSize.width, height: layout.imageSize.height))
        guard let image = context.makeImage() else { return nil }
        return encoded(image, type: .jpeg)
    }

    // MARK: Text

    private func drawText(_ b: Builder) {
        let context = EnvironmentValues().fontResolutionContext
        let makeFont: (CGFloat) -> CTFont = { scene.font.font(size: $0, weight: scene.weight).resolve(in: context).ctFont }
        guard let layout = SceneLayout.make(SceneLayoutKey(scene: scene, size: canvas), makeFont: makeFont) else { return }
        let renderer = SceneRenderer(scene: scene, layout: layout, frame: SceneFrame(), canvasSize: canvas)
        let origin = renderer.blockOrigin
        let gradient = scene.gradient
        let isWhole = gradient?.style == .whole
        let textureOpacity = gradient?.textureOpacity ?? 0
        let needsMask = isWhole || textureOpacity > 0
        let colors = gradient?.characterColors(for: layout.displayText)

        let pieces = textPieces(layout: layout, font: makeFont(layout.fontSize), origin: origin,
                                colors: colors, silhouettes: needsMask)
        guard !pieces.isEmpty else { return }

        // The letters' shape, white, for painting a gradient or texture through
        let maskID = b.id("textMask")
        if needsMask {
            var mask = ["<mask id=\"\(maskID)\" maskUnits=\"userSpaceOnUse\" \(wideRegion)>"]
            mask.append("<path fill=\"#FFFFFF\" d=\"\(pieces.compactMap { if case .outline(let d, _) = $0 { d } else { nil } }.joined(separator: " "))\"/>")
            for case .emoji(let rect, _, let silhouette?) in pieces {
                mask.append(image(rect, base64: silhouette, type: "png"))
            }
            mask.append("</mask>")
            b.defs.append(mask.joined(separator: "\n"))
        }

        // The letters as they normally look
        let textID = b.id("text")
        var text = ["<g id=\"\(textID)\">"]
        if let gradient, isWhole {
            let area = gradient.anchor == .screen ? canvasRect : layout.inkBounds.offsetBy(dx: origin.x, dy: origin.y)
            text += gradientRects(b, gradient, in: area, mask: maskID)
        } else {
            for piece in pieces {
                switch piece {
                case .outline(let d, let color): text.append("<path \(paint(color, "fill")) d=\"\(d)\"/>")
                case .emoji(let rect, let color, _): text.append(image(rect, base64: color, type: "png"))
                }
            }
        }
        if let gradient, let texture = textureRect(b, gradient,
                                                   area: isWhole && gradient.anchor == .text
                                                       ? layout.inkBounds.offsetBy(dx: origin.x, dy: origin.y) : canvasRect,
                                                   mask: maskID) {
            text.append(texture)
        }
        text.append("</g>")
        b.defs.append(text.joined(separator: "\n"))

        // The look's layers below the letters, then the letters. As on screen, a see-through
        // gradient fades each layer on its own, so a shadow shows through the letters
        let alpha = gradient?.alpha ?? 1
        var layers: [String] = []
        let em = layout.fontSize
        let strength = CGFloat(min(max(scene.effects.strength, 0), 1))
        var drawsLetters = true
        switch scene.effects.look {
        case .none:
            break
        case .glow:
            let radius = em * (0.03 + 0.12 * strength)
            for (scale, opacity) in [(1.0, 0.85), (0.35, 0.9)] {
                let filter = self.filter(b, color: renderer.glowColor, blur: min(radius * scale, 160))
                layers.append(use(textID, filter: filter, opacity: opacity * alpha))
            }
        case .neon:
            let radius = em * (0.08 + 0.22 * strength)
            for (scale, opacity) in [(1.0, 0.75), (0.4, 0.95), (0.12, 1.0)] {
                let filter = self.filter(b, color: renderer.neonColor, blur: min(radius * scale, 180))
                layers.append(use(textID, filter: filter, opacity: opacity * alpha))
            }
            // The tube itself: the letters washed toward white, so they look lit from inside
            let tube = b.id("tube")
            b.defs.append("""
            <filter id="\(tube)" filterUnits="userSpaceOnUse" \(wideRegion) color-interpolation-filters="sRGB">
            <feColorMatrix type="matrix" values="0.45 0 0 0 0.55 0 0.45 0 0 0.55 0 0 0.45 0 0.55 0 0 0 1 0"/>
            </filter>
            """)
            layers.append(use(textID, filter: tube, opacity: alpha))
            drawsLetters = false
        case .shadow:
            let distance = em * (0.025 + 0.06 * strength)
            let filter = self.filter(b, color: renderer.shadowColor, blur: min(em * (0.03 + 0.07 * strength), 120))
            layers.append(use(textID, filter: filter, opacity: alpha, translate: CGSize(width: distance, height: distance * 1.3)))
        case .shadowText:
            let depth = em * (0.03 + 0.07 * strength)
            let steps = max(2, Int((depth / max(em * 0.012, 0.5)).rounded()))
            let filter = self.filter(b, color: renderer.hardShadowColor, blur: nil)
            layers.append("<g\(opacityAttribute(alpha))>")
            for step in stride(from: steps, through: 1, by: -1) {
                let d = depth * CGFloat(step) / CGFloat(steps)
                layers.append(use(textID, filter: filter, translate: CGSize(width: d, height: d)))
            }
            layers.append("</g>")
        }
        if drawsLetters { layers.append(use(textID, opacity: alpha)) }

        b.body += layers
    }

    /// Every glyph of the layout, as outlines in their colors and emoji pictures, at their places
    /// on the canvas. Each row is laid out again with Core Text exactly as `SceneLayout` does.
    private func textPieces(layout: SceneLayout, font: CTFont, origin: CGPoint, colors: [TextColor?]?,
                            silhouettes: Bool) -> [Piece] {
        let characters = Array(layout.displayText)
        var pieces: [Piece] = []
        for line in layout.lines {
            guard let lower = line.runs.map(\.characters.lowerBound).min(),
                  let upper = line.runs.map(\.characters.upperBound).max(), upper > lower else { continue }
            let row = String(characters[lower..<upper])
            let attributed = NSMutableAttributedString(string: row, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ])
            if scene.sharpEmoji { SharpEmoji.apply(to: attributed, size: CTFontGetSize(font)) }
            let ctLine = CTLineCreateWithAttributedString(attributed)
            let baseline = CGPoint(x: origin.x + line.origin.x, y: origin.y + line.origin.y)
            let utf16Starts = utf16CharacterIndexes(of: row)

            for case let run as CTRun in CTLineGetGlyphRuns(ctLine) as NSArray {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                let runFont = Self.font(of: run) ?? font
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                var indexes = [CFIndex](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
                CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indexes)

                if Self.isColorFont(runFont) {
                    if let picture = emojiPictures(run: run, font: runFont, glyphs: glyphs, positions: positions,
                                                   baseline: baseline, silhouette: silhouettes) {
                        pieces.append(picture)
                    }
                    continue
                }
                for index in 0..<count {
                    var transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                                      tx: baseline.x + positions[index].x, ty: baseline.y - positions[index].y)
                    guard let path = CTFontCreatePathForGlyph(runFont, glyphs[index], &transform), !path.isEmpty else { continue }
                    let character = lower + (utf16Starts[indexes[index]] ?? 0)
                    var color = scene.color
                    if let colors, character < colors.count, let own = colors[character] { color = own }
                    let d = pathData(path)
                    // Glyphs in a row with the same color share one path
                    if case .outline(let previous, let previousColor)? = pieces.last, previousColor == color {
                        pieces[pieces.count - 1] = .outline(d: previous + " " + d, color: color)
                    } else {
                        pieces.append(.outline(d: d, color: color))
                    }
                }
            }
        }
        return pieces
    }

    /// A run of color emoji drawn as a PNG (and, for masks, a white silhouette of it).
    private func emojiPictures(run: CTRun, font: CTFont, glyphs: [CGGlyph], positions: [CGPoint],
                               baseline: CGPoint, silhouette: Bool) -> Piece? {
        let size = CTFontGetSize(font)
        let pad = size * 0.25
        let runWidth = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
        // In Core Text's space: x from the line's start, y upward from the baseline
        let box = CGRect(x: (positions.map(\.x).min() ?? 0) - pad, y: -CTFontGetDescent(font) - pad,
                         width: runWidth + 2 * pad, height: CTFontGetAscent(font) + CTFontGetDescent(font) + 2 * pad)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = min(2, 1536 / max(box.width, box.height))

        func draw(white: Bool) -> String? {
            let width = Int((box.width * scale).rounded(.up)), height = Int((box.height * scale).rounded(.up))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, context)
            if white {
                context.setBlendMode(.sourceIn)
                context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                context.fill(box)
            }
            return context.makeImage().flatMap { encoded($0, type: .png) }?.base64EncodedString()
        }

        guard let color = draw(white: false) else { return nil }
        let rect = CGRect(x: baseline.x + box.minX, y: baseline.y - box.maxY, width: box.width, height: box.height)
        return .emoji(rect: rect, color: color, silhouette: silhouette ? draw(white: true) : nil)
    }

    private static func font(of run: CTRun) -> CTFont? {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let value = attributes[kCTFontAttributeName as String],
              CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() else { return nil }
        return (value as! CTFont)
    }

    /// Apple Color Emoji and Twemoji: fonts whose glyphs are pictures or colored layers.
    private static func isColorFont(_ font: CTFont) -> Bool {
        CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
            || CTFontCopyPostScriptName(font) as String == "TwemojiMozilla"
    }

    /// For each UTF-16 offset where a character starts, which character it is.
    private func utf16CharacterIndexes(of string: String) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var location = 0
        for (index, character) in string.enumerated() {
            for unit in 0..<character.utf16.count { result[location + unit] = index }
            location += character.utf16.count
        }
        return result
    }

    // MARK: Gradients and textures

    /// A gradient's layers, each a rectangle over `rect` painted over the last, through `mask`.
    private func gradientRects(_ b: Builder, _ gradient: TextGradient, in rect: CGRect, mask: String?) -> [String] {
        func point(_ unit: UnitPoint) -> CGPoint {
            CGPoint(x: rect.minX + unit.x * rect.width, y: rect.minY + unit.y * rect.height)
        }
        var rects: [String] = []
        for layer in gradient.layers {
            let id = b.id("gradient")
            let start = point(layer.start), end = point(layer.end)
            var definition = ["<linearGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(num(start.x))\" y1=\"\(num(start.y))\" x2=\"\(num(end.x))\" y2=\"\(num(end.y))\">"]
            for stop in layer.stops {
                definition.append("<stop offset=\"\(num(CGFloat(stop.location)))\" \(paint(stop.color, "stop-color"))/>")
            }
            definition.append("</linearGradient>")
            b.defs.append(definition.joined(separator: "\n"))
            rects.append("<rect \(rectAttributes(rect)) fill=\"url(#\(id))\"\(maskAttribute(mask))/>")
        }
        return rects
    }

    /// The texture tiled over `area`, at the strength set on the dial, or nil when there's none.
    private func textureRect(_ b: Builder, _ gradient: TextGradient, area: CGRect, mask: String?) -> String? {
        guard gradient.textureOpacity > 0, let tile = gradient.texture.image,
              let png = encoded(tile, type: .png)?.base64EncodedString() else { return nil }
        let id = b.id("texture")
        let side = num(gradient.texture.tileSize)
        let rendering = gradient.texture.isPixelated ? " style=\"image-rendering:pixelated\"" : ""
        b.defs.append("""
        <pattern id="\(id)" patternUnits="userSpaceOnUse" x="\(num(area.minX))" y="\(num(area.minY))" width="\(side)" height="\(side)">
        <image width="\(side)" height="\(side)" preserveAspectRatio="none"\(rendering) href="data:image/png;base64,\(png)" xlink:href="data:image/png;base64,\(png)"/>
        </pattern>
        """)
        let cover = area.insetBy(dx: -gradient.texture.tileSize, dy: -gradient.texture.tileSize)
        return "<rect \(rectAttributes(cover)) fill=\"url(#\(id))\"\(opacityAttribute(gradient.textureOpacity))\(maskAttribute(mask))/>"
    }

    // MARK: Effects

    /// A filter that paints the letters one color (when `color` is set) and blurs them (when
    /// `blur`, a SwiftUI blur radius, is set). Nil `color` keeps the letters' own colors.
    private func filter(_ b: Builder, color: TextColor?, blur: CGFloat?) -> String {
        let id = b.id("effect")
        var steps: [String] = []
        var input = "SourceGraphic"
        if let color {
            // The same matrix as `SceneRenderer.silhouette`: one color, keeping only the shape
            let c = { (value: Double) in num(CGFloat(min(max(value, 0), 1)), digits: 3) }
            steps.append("<feColorMatrix in=\"SourceGraphic\" type=\"matrix\" values=\"0 0 0 0 \(c(color.red)) "
                         + "0 0 0 0 \(c(color.green)) 0 0 0 0 \(c(color.blue)) 0 0 0 \(c(color.opacity)) 0\" result=\"shape\"/>")
            input = "shape"
        }
        if let blur {
            steps.append("<feGaussianBlur in=\"\(input)\" stdDeviation=\"\(num(blur * Self.blurToDeviation))\"/>")
        } else if color == nil {
            steps.append("<feOffset in=\"SourceGraphic\" dx=\"0\" dy=\"0\"/>")
        }
        b.defs.append("<filter id=\"\(id)\" filterUnits=\"userSpaceOnUse\" \(wideRegion) color-interpolation-filters=\"sRGB\">\n"
                      + steps.joined(separator: "\n") + "\n</filter>")
        return id
    }

    private func use(_ id: String, filter: String? = nil, opacity: Double = 1, translate: CGSize? = nil) -> String {
        var attributes = "href=\"#\(id)\" xlink:href=\"#\(id)\""
        if let translate { attributes += " transform=\"translate(\(num(translate.width)) \(num(translate.height)))\"" }
        if let filter { attributes += " filter=\"url(#\(filter))\"" }
        return "<use \(attributes)\(opacityAttribute(opacity))/>"
    }

    // MARK: Writing

    /// A filter or mask region well past the canvas, so blurs and shadows aren't cut off.
    private var wideRegion: String {
        "x=\"\(num(-canvas.width))\" y=\"\(num(-canvas.height))\" width=\"\(num(canvas.width * 3))\" height=\"\(num(canvas.height * 3))\""
    }

    private func rectAttributes(_ rect: CGRect) -> String {
        "x=\"\(num(rect.minX))\" y=\"\(num(rect.minY))\" width=\"\(num(rect.width))\" height=\"\(num(rect.height))\""
    }

    private func maskAttribute(_ mask: String?) -> String {
        mask.map { " mask=\"url(#\($0))\"" } ?? ""
    }

    private func opacityAttribute(_ opacity: Double) -> String {
        opacity < 0.999 ? " opacity=\"\(num(CGFloat(max(opacity, 0)), digits: 3))\"" : ""
    }

    /// A color as an SVG paint attribute, e.g. `fill="#FF0000"`, with its opacity when it has one.
    private func paint(_ color: TextColor, _ attribute: String) -> String {
        let opacityName = attribute == "fill" ? "fill-opacity" : attribute.replacingOccurrences(of: "color", with: "opacity")
        let opacity = min(max(color.opacity, 0), 1)
        return "\(attribute)=\"\(color.hex)\"" + (opacity < 0.999 ? " \(opacityName)=\"\(num(CGFloat(opacity), digits: 3))\"" : "")
    }

    private func image(_ rect: CGRect, data: Data, type: String) -> String {
        image(rect, base64: data.base64EncodedString(), type: type)
    }

    private func image(_ rect: CGRect, base64: String, type: String) -> String {
        let url = "data:image/\(type);base64,\(base64)"
        return "<image \(rectAttributes(rect)) preserveAspectRatio=\"none\" href=\"\(url)\" xlink:href=\"\(url)\"/>"
    }

    private func encoded(_ image: CGImage, type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// A path as SVG path data.
    nonisolated private func pathData(_ path: CGPath) -> String {
        var parts: [String] = []
        path.applyWithBlock { element in
            let points = element.pointee.points
            func p(_ index: Int) -> String { "\(num(points[index].x)) \(num(points[index].y))" }
            switch element.pointee.type {
            case .moveToPoint: parts.append("M" + p(0))
            case .addLineToPoint: parts.append("L" + p(0))
            case .addQuadCurveToPoint: parts.append("Q" + p(0) + " " + p(1))
            case .addCurveToPoint: parts.append("C" + p(0) + " " + p(1) + " " + p(2))
            case .closeSubpath: parts.append("Z")
            @unknown default: break
            }
        }
        return parts.joined()
    }

    /// A number for SVG: never in a local format, with at most `digits` decimals.
    nonisolated private func num(_ value: CGFloat, digits: Int = 2) -> String {
        guard value.isFinite else { return "0" }
        var text = String(format: "%.\(digits)f", Double(value))
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// Text made safe inside XML: markup characters escaped, and characters XML can't hold left out.
    private func escape(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            case "\t", "\n", "\r": result.unicodeScalars.append(scalar)
            default:
                let value = scalar.value
                guard value >= 0x20, value != 0xFFFE, value != 0xFFFF else { continue }
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}
