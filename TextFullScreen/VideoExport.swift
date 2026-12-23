import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// How an exported MP4 is compressed.
nonisolated enum VideoCodec: String, CaseIterable, Identifiable, Sendable {
    /// Smaller files; plays on Apple devices since 2017 and most others.
    case h265
    /// Bigger files; plays on nearly everything.
    case h264

    static let standard = VideoCodec.h265

    var id: Self { self }

    var displayName: String {
        switch self {
        case .h265: "H.265 (HEVC)"
        case .h264: "H.264"
        }
    }

    fileprivate var type: AVVideoCodecType { self == .h265 ? .hevc : .h264 }

    /// The most bits a second a video is given, enough that sharp letters stay sharp. Plain pages
    /// use far less. Pictures closer together in time have more in common, so twice the frame
    /// rate needs only about 1.4 times the bits.
    fileprivate func bitRate(width: Int, height: Int, frameRate: ExportFrameRate) -> Int {
        let perPixel = self == .h265 ? 0.12 : 0.2
        let effectiveRate = (Double(frameRate.rawValue) * 30).squareRoot()
        return Int(min(max(Double(width * height) * effectiveRate * perPixel, 2_000_000), 120_000_000))
    }
}

/// Draws the current text, with its background, effects and movement, as an MP4 video: the same
/// trip or cycles a GIF shows, once through, starting and ending alike so players can loop it.
@MainActor
enum VideoMaker {
    /// Makes the video. `screen` is the shape it's drawn at (the window or screen, in points);
    /// `progress` is told how far along it is, 0...1. Returns nil if cancelled or it failed.
    static func make(scene: TextScene, background: WallpaperBackground?, pageColor: Color, screen: CGSize, size: GIFSize,
                     frameRate: ExportFrameRate, codec: VideoCodec, progress: @escaping (Double) -> Void) async -> GIFMaker.Result? {
        // Video pictures must be an even number of pixels each way
        guard let canvas = ExportCanvas(area: screen, size: size, isEven: true) else { return nil }
        let reel = await SceneReel(scene: scene, background: background, pageColor: pageColor, canvas: canvas)
        let frameCount = max(1, Int((reel.seconds * Double(frameRate.rawValue)).rounded()))

        // Written in a folder of its own, deleted again whatever happens, as it shows the person's text
        let folder = FileManager.default.temporaryDirectory.appending(path: "Export-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "video.mp4")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: codec.bitRate(width: canvas.width, height: canvas.height, frameRate: frameRate),
            AVVideoExpectedSourceFrameRateKey: frameRate.rawValue,
            // A picture to start from every second, for skipping about
            AVVideoMaxKeyFrameIntervalDurationKey: 1,
        ]
        if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let settings: [String: Any] = [
            AVVideoCodecKey: codec.type,
            AVVideoWidthKey: canvas.width,
            AVVideoHeightKey: canvas.height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: canvas.width,
            kCVPixelBufferHeightKey as String: canvas.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        // Moves the index to the front, so the video starts before all of it has loaded
        writer.shouldOptimizeForNetworkUse = true
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)

        for index in 0..<frameCount {
            while !input.isReadyForMoreMediaData, writer.status == .writing, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
            }
            let time = CMTime(value: CMTimeValue(index), timescale: CMTimeScale(frameRate.rawValue))
            // Each drawing is let go before the next, as a 4K one takes 30 MB or more
            let isAdded = !Task.isCancelled && writer.status == .writing && autoreleasepool {
                guard let image = reel.picture(at: Double(index) / Double(frameCount)),
                      let pool = adaptor.pixelBufferPool, let buffer = pixelBuffer(of: image, from: pool) else { return false }
                return adaptor.append(buffer, withPresentationTime: time)
            }
            guard isAdded else {
                writer.cancelWriting()
                return nil
            }
            progress(Double(index + 1) / Double(frameCount))
            await Task.yield()
        }
        input.markAsFinished()
        // So the last picture stays its full time
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(frameRate.rawValue)))
        await writer.finishWriting()
        // Mapped, not read in: the file's space is freed once the data is let go
        guard writer.status == .completed, !Task.isCancelled,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return GIFMaker.Result(data: data, name: GIFMaker.fileName(for: scene), type: .mpeg4Movie)
    }

    /// The picture as a buffer the video writer takes.
    private static func pixelBuffer(of image: CGImage, from pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                                      width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        // Tells the writer which colors these are, so they come out the same in the video
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        return buffer
    }
}
