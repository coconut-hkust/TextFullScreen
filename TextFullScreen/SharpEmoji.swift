import SwiftUI
import CoreText
import Foundation

/// Draws emoji with Twemoji, a vector emoji font bundled with the app, so they stay sharp at any size.
///
/// Apple Color Emoji holds only pictures, the largest 160 pixels across. The big text is often over
/// a thousand points tall, so those pictures were stretched many times over and looked blurry.
/// Twemoji's emoji are drawn from shapes, like letters are. Emoji newer than Twemoji (or any it
/// lacks) still come from Apple Color Emoji.
///
/// Emoji art: Twemoji by Twitter, CC BY 4.0. Font: Twemoji Mozilla, Apache 2.0.
/// See THIRD_PARTY_NOTICES.md.
nonisolated enum SharpEmoji {
    /// The bundled font, or nil if it couldn't be loaded.
    private static let descriptor: CTFontDescriptor? = {
        guard let url = Bundle.main.url(forResource: "Twemoji.Mozilla", withExtension: "ttf"),
              let data = try? Data(contentsOf: url),
              let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor]
        else { return nil }
        return descriptors.first
    }()

    /// Twemoji at `size` points.
    static func font(size: CGFloat) -> CTFont? {
        descriptor.map { CTFontCreateWithFontDescriptor($0, size, nil) }
    }

    /// Whether `character` shows as a color emoji and Twemoji can draw it. Digits, "#" and "*"
    /// count as emoji in Unicode but stay text unless followed by the emoji sign (U+FE0F).
    static func draws(_ character: Character, with font: CTFont) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first, first.properties.isEmoji else { return false }
        let looksLikeEmoji = first.properties.isEmojiPresentation
            || scalars.contains { $0.value == 0xFE0F }
            || (scalars.count > 1 && scalars.dropFirst().contains { $0.properties.isEmojiModifier || $0.value == 0x200D })
        guard looksLikeEmoji else { return false }

        let utf16 = Array(String(first).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        // For a character outside the Basic Multilingual Plane (two UTF-16 units), Core Text
        // puts the glyph in the first slot and leaves the second at 0
        return CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count) && glyphs[0] != 0
    }

    /// The UTF-16 ranges of `text` that Twemoji should draw.
    static func ranges(in text: String, font: CTFont) -> [NSRange] {
        var result: [NSRange] = []
        var location = 0
        for character in text {
            let length = character.utf16.count
            if draws(character, with: font) {
                if let last = result.last, NSMaxRange(last) == location {
                    result[result.count - 1].length += length
                } else {
                    result.append(NSRange(location: location, length: length))
                }
            }
            location += length
        }
        return result
    }

    /// Sets Twemoji at `size` on the emoji in a Core Text attributed string.
    static func apply(to string: NSMutableAttributedString, size: CGFloat) {
        guard let font = font(size: size) else { return }
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        for range in ranges(in: string.string, font: font) {
            string.addAttribute(fontKey, value: font, range: range)
        }
    }

    // MARK: Drawn bounds

    /// The area the Twemoji glyphs in `line` paint, relative to the line's origin; null if it has none.
    ///
    /// Twemoji is a color font: each emoji is drawn from colored layer glyphs, and the glyph itself
    /// has no outline. So Core Text's glyph path bounds see nothing there, and the emoji must be
    /// measured separately.
    static func drawnBounds(of line: CTLine) -> CGRect {
        var result = CGRect.null
        let fontKey = kCTFontAttributeName as String
        for case let run as CTRun in CTLineGetGlyphRuns(line) as NSArray {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[fontKey], CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() else { continue }
            let font = value as! CTFont
            guard CTFontCopyPostScriptName(font) as String == postScriptName else { continue }

            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            let size = CTFontGetSize(font)
            for (glyph, position) in zip(glyphs, positions) {
                let unit = unitBounds(of: glyph, in: font)
                guard !unit.isNull else { continue }
                result = result.union(CGRect(x: position.x + unit.minX * size, y: position.y + unit.minY * size,
                                             width: unit.width * size, height: unit.height * size))
            }
        }
        return result
    }

    private static let postScriptName = "TwemojiMozilla"
    private static let boundsLock = NSLock()
    nonisolated(unsafe) private static var boundsCache: [CGGlyph: CGRect] = [:]

    /// The area `glyph` paints at a size of 1 point, relative to its origin, found by drawing it
    /// once and finding the painted pixels. Null if it paints nothing.
    private static func unitBounds(of glyph: CGGlyph, in font: CTFont) -> CGRect {
        boundsLock.lock()
        defer { boundsLock.unlock() }
        if let cached = boundsCache[glyph] { return cached }

        let size: CGFloat = 128
        let side = 384, origin = CGPoint(x: 128, y: 128) // Room for anything that reaches past the em square
        let measured: CGRect = {
            let sized = CTFontCreateCopyWithAttributes(font, size, nil, nil)
            guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
                  let data = context.data
            else { return .null }
            var glyph = glyph
            var position = origin
            CTFontDrawGlyphs(sized, &glyph, &position, 1, context)

            let pixels = data.bindMemory(to: UInt8.self, capacity: side * side)
            var minX = side, minY = side, maxX = -1, maxY = -1
            for row in 0..<side {
                for column in 0..<side where pixels[row * side + column] > 8 {
                    minX = min(minX, column); maxX = max(maxX, column)
                    minY = min(minY, row); maxY = max(maxY, row)
                }
            }
            guard maxX >= 0 else { return .null }
            // Rows run top down in memory; Core Graphics' y runs upward from the bottom row
            let bottom = CGFloat(side - 1 - maxY), top = CGFloat(side - minY)
            return CGRect(x: (CGFloat(minX) - origin.x) / size, y: (bottom - origin.y) / size,
                          width: CGFloat(maxX + 1 - minX) / size, height: (top - bottom) / size)
        }()
        boundsCache[glyph] = measured
        return measured
    }

    /// Sets Twemoji at `size` on the emoji in a SwiftUI attributed string.
    static func apply(to string: inout AttributedString, size: CGFloat) {
        guard let ctFont = font(size: size) else { return }
        let swiftUIFont = Font(ctFont)
        var index = string.startIndex
        while index < string.endIndex {
            let next = string.characters.index(after: index)
            if draws(string.characters[index], with: ctFont) {
                string[index..<next].font = swiftUIFont
            }
            index = next
        }
    }
}
