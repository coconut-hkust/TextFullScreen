import SwiftUI
import CoreText

// MARK: - The scene

/// How the text is placed on the screen.
nonisolated enum SceneMode: Hashable, Sendable, Codable {
    /// Shrunk until all of it fits, filling at most `fill` of the screen's width and height.
    case fitted(fill: Double)
    /// Kept large and moved across the screen. `sizeScale` is the share of the largest size that fits.
    case moving(direction: ScrollDirection, speed: Double, sizeScale: Double, keepsRows: Bool)
    /// Fitted and still, with its gradient flowing through the letters.
    case flowing(direction: ScrollDirection, speed: Double, fill: Double)

    var isMoving: Bool {
        if case .moving = self { return true }
        return false
    }
}

/// Everything needed to draw one screenful of text: the words, their style, how they're placed,
/// and the effects. A plain value, so it can be kept, compared, drawn into a GIF or sent to
/// another device.
nonisolated struct TextScene: Hashable, Sendable, Codable {
    var text: String
    var font: TextFont
    var weight: TextWeight
    /// The plain text color, as it shows on this background.
    var color: TextColor
    var gradient: TextGradient?
    var sharpEmoji: Bool
    var mode: SceneMode
    var effects: TextEffects = .none
    /// True on a black page or a dark wallpaper, so shadows and neon pick colors that show.
    var pageIsDark = false
    /// The host's line spacing, sent with a joined banner's scene so every device lays the text out
    /// alike. Nil means this device's own (see `LineMetrics`).
    var lineMetrics: LineMetrics? = nil

    /// A font's ascent and line height, as shares of its point size.
    ///
    /// Apple gives the same system font a different line height on the Mac than on iPhone and iPad
    /// (about 1.3% shorter). Moving text is sized by its line height, so on its own each device
    /// would draw the letters a little bigger or smaller, move them that much faster or slower, and
    /// drift out of step on every trip across.
    nonisolated struct LineMetrics: Hashable, Sendable, Codable {
        var ascent: Double
        var lineHeight: Double

        /// This device's metrics for a font.
        init(_ font: CTFont) {
            let size = max(CTFontGetSize(font), 1)
            ascent = Double(CTFontGetAscent(font) / size)
            lineHeight = Double(SceneLayout.lineHeight(of: font) / size)
        }
    }

    /// True when the scene changes from frame to frame.
    var isAnimated: Bool {
        switch mode {
        case .fitted: effects.isAnimated
        case .moving, .flowing: true
        }
    }
}

// MARK: - Layout

/// One run of characters in a single font, drawn as one piece.
struct SceneRun {
    let string: String
    let font: Font
    /// Left edge, from the line's origin.
    let x: CGFloat
    let width: CGFloat
    /// The run's characters, as offsets into the displayed text.
    let characters: Range<Int>
}

/// One character (or emoji) of a line, drawn on its own when letters move on their own.
struct SceneCluster {
    let string: String
    let font: Font
    let x: CGFloat
    let width: CGFloat
    /// Offset into the displayed text.
    let character: Int
    /// Which letter this is, counting only the ones that show (not spaces).
    let piece: Int
    /// Which word it's part of.
    let word: Int
}

struct SceneLine {
    /// Where the line's baseline starts, in block space (y grows downward).
    let origin: CGPoint
    let runs: [SceneRun]
    let clusters: [SceneCluster]
    /// Width without trailing spaces.
    let width: CGFloat
}

/// What decides the layout, so it's only worked out again when one of these changes.
nonisolated struct SceneLayoutKey: Hashable {
    var text: String
    var font: TextFont
    var weight: TextWeight
    var sharpEmoji: Bool
    var mode: LayoutKind
    var size: CGSize
    var reserve: CGSize
    var metrics: TextScene.LineMetrics?

    nonisolated enum LayoutKind: Hashable {
        case fitted(fill: Double)
        case pan(keepsRows: Bool, sizeScale: Double)
        case rise(sizeScale: Double)
    }

    init(scene: TextScene, size: CGSize) {
        text = scene.text
        font = scene.font
        weight = scene.weight
        sharpEmoji = scene.sharpEmoji
        self.size = size
        switch scene.mode {
        case .fitted(let fill), .flowing(_, _, let fill):
            mode = .fitted(fill: fill)
        case .moving(let direction, _, let sizeScale, let keepsRows):
            mode = direction.isHorizontal ? .pan(keepsRows: keepsRows, sizeScale: sizeScale) : .rise(sizeScale: sizeScale)
        }
        reserve = SceneLayout.reserve(for: scene.effects)
        metrics = scene.lineMetrics
    }
}

/// The text laid out with Core Text: its rows, where each run and character sits, and how big it
/// all is. Fitted text is sized by the outlines of the glyphs it draws, so it fills the screen;
/// moving text keeps a large size and is laid out once, then moved.
final class SceneLayout {
    let displayText: String
    let fontSize: CGFloat
    let lineHeight: CGFloat
    let lines: [SceneLine]
    /// The drawn glyphs, in block space.
    let inkBounds: CGRect
    /// The rows' line boxes, in block space.
    let blockBounds: CGRect
    let wordCount: Int
    let pieceCount: Int

    /// Space left on each side of rising text, as a fraction of the screen width.
    static let riseSideMargin: CGFloat = 0.03

    private init(displayText: String, fontSize: CGFloat, lineHeight: CGFloat, lines: [SceneLine],
                 inkBounds: CGRect, blockBounds: CGRect, wordCount: Int, pieceCount: Int) {
        self.displayText = displayText
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.lines = lines
        self.inkBounds = inkBounds
        self.blockBounds = blockBounds
        self.wordCount = wordCount
        self.pieceCount = pieceCount
    }

    /// The share of the width and height the text keeps for itself, leaving room for an effect
    /// that reaches past the letters (a wave's swing, a shadow, a reflection).
    nonisolated static func reserve(for effects: TextEffects) -> CGSize {
        var width: CGFloat = 1, height: CGFloat = 1
        switch effects.look {
        case .none: break
        case .glow, .neon: width *= 0.94; height *= 0.92
        case .shadow: width *= 0.96; height *= 0.95
        case .shadowText: width *= 0.93; height *= 0.92
        }
        switch effects.animation {
        case .none, .pulse: break
        case .wave: height *= 0.84
        case .bounce: height *= 0.8
        case .shake: width *= 0.95; height *= 0.95
        case .reflection: height *= 0.6
        case .rainbowTrail: width *= 0.9; height *= 0.86
        }
        return CGSize(width: width, height: height)
    }

    /// Lays out the text, or returns nil when there's nothing to draw.
    static func make(_ key: SceneLayoutKey, makeFont: (CGFloat) -> CTFont) -> SceneLayout? {
        let size = key.size
        let metrics = key.metrics
        guard size.width > 1, size.height > 1 else { return nil }
        switch key.mode {
        case .fitted(let fill):
            let fill = CGFloat(min(max(fill, 0.1), 1))
            let box = CGSize(width: size.width * fill * key.reserve.width, height: size.height * fill * key.reserve.height)
            return fitted(key.text, in: box, sharpEmoji: key.sharpEmoji, metrics: metrics, makeFont: makeFont)
        case .pan(let keepsRows, let sizeScale):
            let display = keepsRows ? key.text : key.text.split(whereSeparator: \.isNewline).joined(separator: " ")
            let rows = keepsRows ? max(1, key.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count) : 1
            let fontSize = panFontSize(in: size, rows: rows, metrics: metrics, makeFont: makeFont) * CGFloat(sizeScale) * key.reserve.height
            return moving(display, fontSize: max(1, fontSize), wrapWidth: nil, sharpEmoji: key.sharpEmoji, metrics: metrics, makeFont: makeFont)
        case .rise(let sizeScale):
            let lineWidth = size.width * (1 - 2 * riseSideMargin)
            let fontSize = riseFontSize(key.text, in: size, lineWidth: lineWidth, metrics: metrics, makeFont: makeFont) * CGFloat(sizeScale) * key.reserve.height
            return moving(key.text, fontSize: max(1, fontSize), wrapWidth: lineWidth, sharpEmoji: key.sharpEmoji, metrics: metrics, makeFont: makeFont)
        }
    }

    // MARK: Fitted

    /// The largest size whose drawn glyphs fit `box`, found by bisection. Rows break only where
    /// the text has a line break.
    private static func fitted(_ text: String, in box: CGSize, sharpEmoji: Bool, metrics: TextScene.LineMetrics?, makeFont: (CGFloat) -> CTFont) -> SceneLayout? {
        let rows = rowRanges(of: text)
        var low: CGFloat = 1
        var high: CGFloat = max(box.width, box.height) * 4
        var best: CGFloat?
        for _ in 0..<26 {
            let size = (low + high) / 2
            let font = makeFont(size)
            if let ink = inkBounds(text, rows: rows, font: font, sharpEmoji: sharpEmoji, metrics: metrics),
               ink.width <= box.width, ink.height <= box.height {
                best = size
                low = size
            } else {
                high = size
            }
            if high - low < 0.25 { break }
        }
        guard let best else { return nil }
        return build(text, rows: rows, font: makeFont(best), sharpEmoji: sharpEmoji, metrics: metrics, alignment: .center)
    }

    /// The drawn area of all the rows at `font`, or nil if there's only whitespace.
    private static func inkBounds(_ text: String, rows: [Range<Int>], font: CTFont, sharpEmoji: Bool, metrics: TextScene.LineMetrics?) -> CGRect? {
        let characters = Array(text)
        let lineHeight = Self.lineHeight(of: font, metrics)
        var ink = CGRect.null
        for (index, row) in rows.enumerated() {
            let line = ctLine(String(characters[row]), font: font, sharpEmoji: sharpEmoji)
            let advance = lineWidth(line)
            if let glyphs = lineInk(line, sharpEmoji: sharpEmoji) {
                ink = ink.union(glyphs.offsetBy(dx: -advance / 2, dy: CGFloat(index) * lineHeight))
            }
        }
        return ink.isNull ? nil : ink
    }

    // MARK: Moving

    /// The largest pan size: rows sharing the screen height, unless the screen is so narrow that
    /// only a sliver of a letter would show.
    private static func panFontSize(in screen: CGSize, rows: Int, metrics: TextScene.LineMetrics?, makeFont: (CGFloat) -> CTFont) -> CGFloat {
        let referenceSize: CGFloat = 100
        let reference = makeFont(referenceSize)
        var largest = referenceSize * screen.height / (lineHeight(of: reference, metrics) * CGFloat(rows))
        // On an iPhone held upright, a line as tall as the screen makes each letter wider than
        // the screen. Keep at least a couple of letters across instead.
        let averageLetterWidth = width(of: "abcdefghijklmnopqrstuvwxyz", in: reference) / 26
        largest = min(largest, referenceSize * screen.width / (2.5 * averageLetterWidth))
        return largest
    }

    /// The largest rise size: one row as tall as the screen at most, and the widest word fitting
    /// across, so no word is split in two.
    private static func riseFontSize(_ text: String, in screen: CGSize, lineWidth: CGFloat, metrics: TextScene.LineMetrics?, makeFont: (CGFloat) -> CTFont) -> CGFloat {
        let referenceSize: CGFloat = 100
        let reference = makeFont(referenceSize)
        let largest = referenceSize * screen.height / lineHeight(of: reference, metrics)
        return min(largest, sizeFittingWidestRun(text, within: lineWidth, reference: reference, makeFont: makeFont))
    }

    private static func sizeFittingWidestRun(_ text: String, within lineWidth: CGFloat, reference: CTFont, makeFont: (CGFloat) -> CTFont) -> CGFloat {
        let widest = unbreakableRuns(in: text)
            .map { (run: $0, width: width(of: $0, in: reference)) }
            .sorted { $0.width > $1.width }
            .prefix(5)
        guard let first = widest.first, first.width > 0 else { return .infinity }
        var size = CTFontGetSize(reference) * lineWidth / first.width
        // Apple's system fonts change shape with size (optical sizing), so widths aren't exactly
        // proportional to size. Re-measure the widest runs at the estimated size and correct.
        for _ in 0..<2 {
            let font = makeFont(size)
            let widestAtSize = widest.map { width(of: $0.run, in: font) }.max() ?? 0
            guard widestAtSize > 0 else { break }
            size *= lineWidth / widestAtSize
        }
        // A little slack so rounding never pushes a word onto two lines.
        return size * 0.98
    }

    /// The pieces of text a line can't be broken inside, found with the Unicode line-breaking
    /// rules: usually words, but single characters in Chinese and Japanese.
    private static func unbreakableRuns(in text: String) -> Set<String> {
        let string = text as NSString
        let range = CFRange(location: 0, length: string.length)
        guard let tokenizer = CFStringTokenizerCreate(nil, string, range, kCFStringTokenizerUnitLineBreak, nil) else { return [] }
        var runs = Set<String>()
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let tokenRange = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let run = string.substring(with: NSRange(location: tokenRange.location, length: tokenRange.length))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Skip freak runs, like a long code with nowhere to break; those are left to split.
            if !run.isEmpty, run.count <= 24 { runs.insert(run) }
        }
        return runs
    }

    /// Moving text at a set size: one row per line of text, or wrapped to `wrapWidth` when rising.
    private static func moving(_ text: String, fontSize: CGFloat, wrapWidth: CGFloat?, sharpEmoji: Bool, metrics: TextScene.LineMetrics?, makeFont: (CGFloat) -> CTFont) -> SceneLayout? {
        let font = makeFont(fontSize)
        var rows = rowRanges(of: text)
        if let wrapWidth {
            rows = wrap(text, rows: rows, font: font, width: wrapWidth, sharpEmoji: sharpEmoji)
        }
        return build(text, rows: rows, font: font, sharpEmoji: sharpEmoji, metrics: metrics, alignment: wrapWidth == nil ? .leading : .center)
    }

    /// Breaks each row where it gets wider than `width`, with the system's line-breaking rules.
    private static func wrap(_ text: String, rows: [Range<Int>], font: CTFont, width: CGFloat, sharpEmoji: Bool) -> [Range<Int>] {
        let characters = Array(text)
        var result: [Range<Int>] = []
        for row in rows {
            let string = String(characters[row])
            guard !string.isEmpty else { result.append(row); continue }
            let attributed = attributedLine(string, font: font, sharpEmoji: sharpEmoji)
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            let utf16Offsets = utf16StartOffsets(of: string)
            var start = 0 // UTF-16
            let length = (string as NSString).length
            while start < length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
                let end = min(length, start + count)
                let first = characterIndex(forUTF16: start, in: utf16Offsets)
                let last = characterIndex(forUTF16: end, in: utf16Offsets)
                result.append((row.lowerBound + first)..<(row.lowerBound + max(first + 1, last)))
                start = end
            }
        }
        return result
    }

    // MARK: Building

    private enum Alignment { case center, leading }

    /// The final layout: each row's runs and characters, ready to draw.
    private static func build(_ text: String, rows: [Range<Int>], font: CTFont, sharpEmoji: Bool, metrics: TextScene.LineMetrics?, alignment: Alignment) -> SceneLayout? {
        let characters = Array(text)
        let words = TextGradient.wordIndexes(in: text)
        let lineHeight = Self.lineHeight(of: font, metrics)
        let ascent = metrics.map { CGFloat($0.ascent) * CTFontGetSize(font) } ?? CTFontGetAscent(font)
        var lines: [SceneLine] = []
        var ink = CGRect.null
        var piece = 0

        for (index, row) in rows.enumerated() {
            let rowCharacters = Array(characters[row])
            let string = String(rowCharacters)
            let line = ctLine(string, font: font, sharpEmoji: sharpEmoji)
            let width = lineWidth(line)
            let baseline = CGFloat(index) * lineHeight
            let x: CGFloat = alignment == .center ? -width / 2 : 0
            let origin = CGPoint(x: x, y: baseline)
            let offsets = utf16StartOffsets(of: string)

            var runs: [SceneRun] = []
            for case let run as CTRun in CTLineGetGlyphRuns(line) as NSArray {
                let range = CTRunGetStringRange(run)
                let first = characterIndex(forUTF16: range.location, in: offsets)
                let last = characterIndex(forUTF16: range.location + range.length, in: offsets)
                guard last > first else { continue }
                let runString = String(rowCharacters[first..<last])
                guard !runString.allSatisfy(\.isNewline) else { continue }
                let count = CTRunGetGlyphCount(run)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
                let runX = positions.map(\.x).min() ?? 0
                let runWidth = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
                runs.append(SceneRun(string: runString, font: Font(runFont(run) ?? font), x: runX, width: runWidth,
                                     characters: (row.lowerBound + first)..<(row.lowerBound + last)))
            }

            var clusters: [SceneCluster] = []
            for (offset, character) in rowCharacters.enumerated() where !character.isWhitespace {
                let start = CTLineGetOffsetForStringIndex(line, offsets[offset], nil)
                let end = CTLineGetOffsetForStringIndex(line, offsets[offset + 1], nil)
                let characterOffset = row.lowerBound + offset
                let runFont = runs.first { $0.characters.contains(characterOffset) }?.font ?? Font(font)
                clusters.append(SceneCluster(
                    string: String(character), font: runFont, x: min(start, end), width: abs(end - start),
                    character: characterOffset, piece: piece,
                    word: characterOffset < words.count ? (words[characterOffset] ?? 0) : 0
                ))
                piece += 1
            }

            lines.append(SceneLine(origin: origin, runs: runs, clusters: clusters, width: width))
            if let glyphs = lineInk(line, sharpEmoji: sharpEmoji) {
                ink = ink.union(glyphs.offsetBy(dx: x, dy: baseline))
            }
        }

        guard !ink.isNull else { return nil } // Only whitespace: nothing to draw
        let widest = lines.map(\.width).max() ?? 0
        let blockX: CGFloat = alignment == .center ? -widest / 2 : 0
        let block = CGRect(x: blockX, y: -ascent, width: widest, height: CGFloat(rows.count) * lineHeight)
        let wordCount = (words.compactMap { $0 }.max() ?? -1) + 1
        return SceneLayout(displayText: text, fontSize: CTFontGetSize(font), lineHeight: lineHeight, lines: lines,
                           inkBounds: ink, blockBounds: block, wordCount: max(wordCount, 1), pieceCount: piece)
    }

    // MARK: Core Text helpers

    nonisolated static func lineHeight(of font: CTFont) -> CGFloat {
        CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
    }

    /// The line height from `metrics` (another device's, in a joined banner) when given, otherwise
    /// this device's own.
    private static func lineHeight(of font: CTFont, _ metrics: TextScene.LineMetrics?) -> CGFloat {
        metrics.map { CGFloat($0.lineHeight) * CTFontGetSize(font) } ?? lineHeight(of: font)
    }

    /// Character ranges of the text's rows, split at line breaks.
    private static func rowRanges(of text: String) -> [Range<Int>] {
        var rows: [Range<Int>] = []
        var start = 0
        for (offset, character) in text.enumerated() where character.isNewline {
            rows.append(start..<offset)
            start = offset + 1
        }
        rows.append(start..<text.count)
        return rows
    }

    private static func attributedLine(_ string: String, font: CTFont, sharpEmoji: Bool) -> NSAttributedString {
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let attributed = NSMutableAttributedString(string: string, attributes: [fontKey: font])
        if sharpEmoji { SharpEmoji.apply(to: attributed, size: CTFontGetSize(font)) }
        return attributed
    }

    private static func ctLine(_ string: String, font: CTFont, sharpEmoji: Bool) -> CTLine {
        CTLineCreateWithAttributedString(attributedLine(string, font: font, sharpEmoji: sharpEmoji))
    }

    /// The line's advance without trailing spaces.
    private static func lineWidth(_ line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
    }

    /// The drawn area of a line in block space (y downward, from its baseline start), or nil.
    private static func lineInk(_ line: CTLine, sharpEmoji: Bool) -> CGRect? {
        var glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        if sharpEmoji {
            // Twemoji's emoji have no glyph outlines, so their drawn area is measured apart
            let emoji = SharpEmoji.drawnBounds(of: line)
            if !emoji.isNull { glyphs = glyphs.isNull || glyphs.isEmpty ? emoji : glyphs.union(emoji) }
        }
        guard !glyphs.isNull, !glyphs.isEmpty else { return nil }
        // Core Text's y grows upward; flip to block space
        return CGRect(x: glyphs.minX, y: -glyphs.maxY, width: glyphs.width, height: glyphs.height)
    }

    private static func runFont(_ run: CTRun) -> CTFont? {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let value = attributes[kCTFontAttributeName as String],
              CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() else { return nil }
        return (value as! CTFont)
    }

    private static func width(of string: String, in font: CTFont) -> CGFloat {
        let line = ctLine(string, font: font, sharpEmoji: false)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// For each character of `string`, where it starts in UTF-16, plus the total length at the end.
    private static func utf16StartOffsets(of string: String) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(string.count + 1)
        var location = 0
        for character in string {
            offsets.append(location)
            location += character.utf16.count
        }
        offsets.append(location)
        return offsets
    }

    /// The character that starts at (or contains) a UTF-16 offset.
    private static func characterIndex(forUTF16 offset: Int, in offsets: [Int]) -> Int {
        var low = 0, high = offsets.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if offsets[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }
}
