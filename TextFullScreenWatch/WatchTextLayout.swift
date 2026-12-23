import SwiftUI
import CoreText
import UIKit

/// Text laid out in centered rows at the largest size whose drawn glyphs fit, the way the iPhone
/// app sizes it: by the outlines of the letters, not their line boxes, so a short word or one
/// emoji fills the screen. Rows break only where the text has a line break.
struct WatchTextLayout {
    struct Line {
        let ctLine: CTLine
        /// Where the line's baseline starts, in layout space (y grows upward).
        let origin: CGPoint
    }

    let lines: [Line]
    /// The union of the glyph outlines, in layout space.
    let inkBounds: CGRect
    let fontSize: CGFloat

    /// Lays out `text` as large as fits in `limit`; a dimension of `.infinity` doesn't limit it.
    /// `cornerRadius` keeps the corners of the text inside a screen with rounded corners.
    init?(text: String, look: WatchLook, limit: CGSize, cornerRadius: CGFloat = 0) {
        guard limit.width > 1, limit.height > 1 else { return nil }
        let paragraphs = Self.paragraphs(of: text, gradient: look.gradient)
        let finite = [limit.width, limit.height].filter(\.isFinite)
        guard let largest = finite.max() else { return nil }

        // The drawn size grows with the font size, so find the largest one that fits by bisection
        var low: CGFloat = 1
        var high = largest * 3
        var best: WatchTextLayout?
        for _ in 0..<24 {
            let size = (low + high) / 2
            if let candidate = Self.layout(paragraphs, font: Self.font(for: look, size: size), limit: limit, cornerRadius: cornerRadius) {
                best = candidate
                low = size
            } else {
                high = size
            }
            if high - low < 0.25 { break }
        }
        guard let best else { return nil }
        self = best
    }

    private init(lines: [Line], inkBounds: CGRect, fontSize: CGFloat) {
        self.lines = lines
        self.inkBounds = inkBounds
        self.fontSize = fontSize
    }

    // MARK: Fonts

    /// The chosen family if the watch has it, otherwise the system typeface in the chosen design.
    static func font(for look: WatchLook, size: CGFloat) -> CTFont {
        let weight: UIFont.Weight = switch look.weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
        if let family = look.fontFamily, UIFont.familyNames.contains(family) {
            let descriptor = UIFontDescriptor(fontAttributes: [
                .family: family,
                .traits: [UIFontDescriptor.TraitKey.weight: weight],
            ])
            return UIFont(descriptor: descriptor, size: size) as CTFont
        }
        var descriptor = UIFont.systemFont(ofSize: size, weight: weight).fontDescriptor
        let design: UIFontDescriptor.SystemDesign = switch look.fontDesign {
        case .default: .default
        case .rounded: .rounded
        case .serif: .serif
        case .monospaced: .monospaced
        }
        if let designed = descriptor.withDesign(design) { descriptor = designed }
        return UIFont(descriptor: descriptor, size: size) as CTFont
    }

    // MARK: Laying out

    /// `text` split at line breaks, each character colored by a per-character or per-word
    /// gradient, or left to take the drawing color.
    private static func paragraphs(of text: String, gradient: WatchTextGradient?) -> [NSAttributedString] {
        let fromContext = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)

        // Which piece (character or word) each character belongs to, for colored pieces
        var pieces: [Int?] = []
        var pieceCount = 0
        if let gradient, gradient.style != .whole {
            var inWord = false
            for character in text {
                if character.isWhitespace {
                    pieces.append(nil)
                    inWord = false
                } else if gradient.style == .perCharacter || !inWord {
                    pieces.append(pieceCount)
                    pieceCount += 1
                    inWord = true
                } else {
                    pieces.append(pieceCount - 1)
                }
            }
        }

        var result: [NSAttributedString] = []
        var current = NSMutableAttributedString()
        for (offset, character) in text.enumerated() {
            if character.isNewline {
                result.append(current)
                current = NSMutableAttributedString()
                continue
            }
            let attributes: [NSAttributedString.Key: Any]
            if let gradient, offset < pieces.count, let piece = pieces[offset] {
                attributes = [colorKey: gradient.color(ofPiece: piece, count: pieceCount).cgColor]
            } else {
                attributes = [fromContext: true]
            }
            current.append(NSAttributedString(string: String(character), attributes: attributes))
        }
        result.append(current)
        return result
    }

    /// The text at `font`, one row per line of text, or nil if its drawn letters don't fit.
    private static func layout(_ paragraphs: [NSAttributedString], font: CTFont, limit: CGSize, cornerRadius: CGFloat) -> WatchTextLayout? {
        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)

        var lines: [Line] = []
        var ink = CGRect.null
        var baseline: CGFloat = 0
        for paragraph in paragraphs {
            let withFont = NSMutableAttributedString(attributedString: paragraph)
            withFont.addAttribute(fontKey, value: font, range: NSRange(location: 0, length: withFont.length))
            let ctLine = CTLineCreateWithAttributedString(withFont as CFAttributedString)
            let advance = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(ctLine))
            let origin = CGPoint(x: -advance / 2, y: baseline) // Centered on x = 0
            lines.append(Line(ctLine: ctLine, origin: origin))
            let glyphs = CTLineGetBoundsWithOptions(ctLine, .useGlyphPathBounds)
            if !glyphs.isNull, !glyphs.isEmpty {
                ink = ink.union(glyphs.offsetBy(dx: origin.x, dy: origin.y))
            }
            baseline -= lineHeight
        }

        guard !ink.isNull else { return nil } // Only spaces: nothing to draw
        guard ink.width <= limit.width, ink.height <= limit.height else { return nil }
        if cornerRadius > 0 {
            // How far the text's corners reach into the screen's rounded corners
            let dx = ink.width / 2 - (limit.width / 2 - cornerRadius)
            let dy = ink.height / 2 - (limit.height / 2 - cornerRadius)
            if dx > 0, dy > 0, hypot(dx, dy) > cornerRadius { return nil }
        }
        return WatchTextLayout(lines: lines, inkBounds: ink, fontSize: CTFontGetSize(font))
    }

    // MARK: Drawing

    /// Draws the text with its drawn letters' top-left corner at `inkOrigin` (in the canvas's
    /// top-down coordinates), in `color` or painted with a whole-text gradient.
    func draw(in cg: CGContext, inkOrigin: CGPoint, canvasSize: CGSize, look: WatchLook) {
        guard let gradient = look.gradient, gradient.style == .whole, !gradient.layers.isEmpty else {
            drawText(in: cg, inkOrigin: inkOrigin, color: look.textColor.cgColor)
            return
        }
        let area = gradient.followsText
            ? CGRect(origin: inkOrigin, size: inkBounds.size)
            : CGRect(origin: .zero, size: canvasSize)
        // Painted into one layer, so the gradient only shows where there's a letter
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        drawText(in: cg, inkOrigin: inkOrigin, color: CGColor(gray: 0, alpha: 1))
        for (index, layer) in gradient.layers.enumerated() {
            guard let cgGradient = layer.cgGradient else { continue }
            cg.setBlendMode(index == 0 ? .sourceIn : .sourceAtop)
            cg.drawLinearGradient(
                cgGradient,
                start: CGPoint(x: area.minX + layer.startX * area.width, y: area.minY + layer.startY * area.height),
                end: CGPoint(x: area.minX + layer.endX * area.width, y: area.minY + layer.endY * area.height),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        cg.endTransparencyLayer()
    }

    private func drawText(in cg: CGContext, inkOrigin: CGPoint, color: CGColor) {
        cg.saveGState()
        // Put the letters' top-left at `inkOrigin`, and flip to Core Text's upward y axis
        cg.translateBy(x: inkOrigin.x, y: inkOrigin.y + inkBounds.height)
        cg.scaleBy(x: 1, y: -1)
        cg.translateBy(x: -inkBounds.minX, y: -inkBounds.minY)
        cg.textMatrix = .identity
        cg.setFillColor(color)
        for line in lines {
            cg.textPosition = line.origin
            CTLineDraw(line.ctLine, cg)
        }
        cg.restoreGState()
    }
}

/// Keeps the last layout, so it's only worked out again when the text, look or size changes.
final class WatchLayoutCache {
    private struct Key: Equatable {
        var text: String
        var look: WatchLook
        var limit: CGSize
        var cornerRadius: CGFloat
    }

    private var key: Key?
    private var layout: WatchTextLayout?

    func layout(text: String, look: WatchLook, limit: CGSize, cornerRadius: CGFloat) -> WatchTextLayout? {
        // Moving speed doesn't change the layout
        var lookForLayout = look
        lookForLayout.speed = 1
        let key = Key(text: text, look: lookForLayout, limit: limit, cornerRadius: cornerRadius)
        if key == self.key { return layout }
        self.key = key
        layout = WatchTextLayout(text: text, look: look, limit: limit, cornerRadius: cornerRadius)
        return layout
    }
}

// MARK: - Colors

extension WatchColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity) }

    var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [red, green, blue, opacity].map { CGFloat($0) })
            ?? CGColor(gray: 0, alpha: 1)
    }
}

extension WatchGradientLayer {
    var cgGradient: CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                   colors: stops.map(\.color.cgColor) as CFArray,
                   locations: stops.map { CGFloat($0.location) })
    }

    var swiftUI: LinearGradient {
        LinearGradient(stops: stops.map { .init(color: $0.color.color, location: $0.location) },
                       startPoint: UnitPoint(x: startX, y: startY), endPoint: UnitPoint(x: endX, y: endY))
    }
}
