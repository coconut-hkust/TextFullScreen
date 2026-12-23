import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Puts an animated GIF together one picture at a time.
///
/// ImageIO keeps every picture uncompressed until the whole GIF is finished, which for a few
/// seconds of 4K is several gigabytes. Here each picture is compressed by ImageIO on its own, as
/// a GIF of one picture, as soon as it's drawn (several at once, off the main thread), and its
/// compressed blocks are then joined up in one file.
nonisolated struct GIFWriter {
    private(set) var data: Data

    init(width: Int, height: Int) {
        data = Data("GIF89a".utf8)
        data.append(Self.bytes(width))
        data.append(Self.bytes(height))
        data.append(contentsOf: [0x70, 0, 0]) // No shared colors: each picture has its own 256
        // Loop for ever
        data.append(contentsOf: [0x21, 0xFF, 11])
        data.append(Data("NETSCAPE2.0".utf8))
        data.append(contentsOf: [3, 1, 0, 0, 0])
    }

    mutating func append(_ picture: Data) { data.append(picture) }

    mutating func finish() -> Data {
        data.append(0x3B)
        return data
    }

    /// One picture's blocks, shown for `hundredths` of a second. Nil if it couldn't be made.
    static func picture(_ image: CGImage, hundredths: Int) -> Data? {
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.gif.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return blocks(of: [UInt8](encoded as Data), hundredths: hundredths)
    }

    /// Takes the picture out of a GIF holding just one, with its colors beside it.
    private static func blocks(of gif: [UInt8], hundredths: Int) -> Data? {
        /// The bytes a color table takes, from the flags that say it's there.
        func tableLength(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1) }

        guard gif.count > 13 else { return nil }
        let sharedFlags = gif[10]
        let shared = 13..<(13 + tableLength(sharedFlags))
        var index = shared.upperBound
        var transparent: UInt8?
        while index < gif.count {
            switch gif[index] {
            case 0x21: // An extension; only the see-through color matters
                guard index + 7 < gif.count else { return nil }
                if gif[index + 1] == 0xF9, gif[index + 3] & 1 == 1 { transparent = gif[index + 6] }
                index += 2
                while index < gif.count, gif[index] != 0 { index += Int(gif[index]) + 1 }
                index += 1
            case 0x2C: // The picture
                guard index + 10 < gif.count else { return nil }
                let ownFlags = gif[index + 9]
                let own = (index + 10)..<(index + 10 + tableLength(ownFlags))
                let (flags, table) = own.isEmpty ? (sharedFlags, shared) : (ownFlags, own)
                var end = own.upperBound + 1 // past the code size
                while end < gif.count, gif[end] != 0 { end += Int(gif[end]) + 1 }
                guard end < gif.count, !table.isEmpty else { return nil }

                var result = Data(capacity: end - index + table.count + 8)
                // Left in place, as the next picture covers it all
                result.append(contentsOf: [0x21, 0xF9, 4, transparent == nil ? 0x04 : 0x05])
                result.append(bytes(hundredths))
                result.append(contentsOf: [transparent ?? 0, 0])
                result.append(contentsOf: gif[index..<(index + 9)])
                // Interlacing as it was, and the colors as this picture's own
                result.append((ownFlags & 0x40) | 0x80 | (flags & 7))
                result.append(contentsOf: gif[table])
                result.append(contentsOf: gif[own.upperBound..<end])
                // Apple's reader refuses a picture packed tighter than about 1,100 pixels to a
                // byte, taking it for a trap, which a big and almost blank one is. Some empty
                // bytes after the picture's end, which decoders skip, keep it under that
                let width = Int(gif[index + 5]) | Int(gif[index + 6]) << 8
                let height = Int(gif[index + 7]) | Int(gif[index + 8]) << 8
                var padding = width * height / 1000 - (end - own.upperBound)
                while padding > 0 {
                    let length = min(padding, 255)
                    result.append(UInt8(length))
                    result.append(Data(count: length))
                    padding -= length
                }
                result.append(0)
                return result
            default:
                return nil
            }
        }
        return nil
    }

    /// A number as GIF keeps it: two bytes, the small one first.
    private static func bytes(_ value: Int) -> Data {
        let value = UInt16(clamping: value)
        return Data([UInt8(value & 0xFF), UInt8(value >> 8)])
    }
}
