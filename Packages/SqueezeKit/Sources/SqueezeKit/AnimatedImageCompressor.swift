import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Re-encodes animated images (GIF, animated PNG, WebP or HEIC) frame by frame, keeping
/// every frame, its timing and the loop count.
///
/// With HEIC chosen the copy is an animated HEIC, which Photos plays like a GIF and which is
/// usually far smaller. With JPEG chosen it stays a GIF, since JPEG can't animate; a GIF only
/// gets smaller when it's also scaled down.
public struct AnimatedImageCompressor: Sendable {
    public init() {}

    /// True when the file has more than one frame.
    public static func isAnimated(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    public func compress(_ input: URL, settings: PhotoSettings, into directory: URL) throws -> CompressionOutcome {
        let inputBytes = fileSize(input)
        guard let source = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw CompressionError.unreadableInput
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw CompressionError.unreadableInput }

        let output = try encode(source, frames: count, settings: settings, into: directory)
        let outputBytes = fileSize(output)
        guard isWorthKeeping(input: inputBytes, output: outputBytes) else {
            try? FileManager.default.removeItem(at: output)
            return .skipped(.alreadyOptimal, inputBytes: inputBytes)
        }
        return .compressed(url: output, inputBytes: inputBytes, outputBytes: outputBytes)
    }

    private func encode(_ source: CGImageSource, frames count: Int, settings: PhotoSettings, into directory: URL) throws -> URL {
        let asHEIC = settings.format == .heic && Self.canEncodeAnimatedHEIC
        let type: UTType = asHEIC ? UTType("public.heics") ?? .heic : .gif
        let output = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(asHEIC ? "heics" : "gif")
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, count, nil) else {
            throw CompressionError.encoderUnavailable(asHEIC ? "animated HEIC" : "GIF")
        }

        let loops = Self.loopCount(source)
        let containerKey = asHEIC ? kCGImagePropertyHEICSDictionary : kCGImagePropertyGIFDictionary
        let loopKey = asHEIC ? kCGImagePropertyHEICSLoopCount : kCGImagePropertyGIFLoopCount
        let delayKey = asHEIC ? kCGImagePropertyHEICSDelayTime : kCGImagePropertyGIFDelayTime
        CGImageDestinationSetProperties(destination, [containerKey: [loopKey: loops]] as CFDictionary)

        let longEdge = Self.canvasLongEdge(source)
        let cap = settings.maxLongEdge.flatMap { longEdge > $0 ? $0 : nil }
        for index in 0..<count {
            // Frames are decoded and added with only the properties set here. Copying them
            // straight from the source carries its own per-frame keys along, and the animated
            // HEIC writer refuses some of them (an animated HEIC source fails to save).
            guard let frame = Self.frame(source, at: index, maxLongEdge: cap) else { throw CompressionError.unreadableInput }
            var options: [CFString: Any] = [
                containerKey: [delayKey: Self.delay(source, at: index)]
            ]
            if asHEIC { options[kCGImageDestinationLossyCompressionQuality] = settings.quality }
            CGImageDestinationAddImage(destination, frame, options as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: output)
            throw CompressionError.writeFailed("ImageIO couldn't finish the animation.")
        }
        return output
    }

    static var canEncodeAnimatedHEIC: Bool {
        (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains("public.heics")
    }

    /// Frame properties live in a different dictionary for each format.
    private static var frameDictionaries: [(CFString, [CFString])] { [
        (kCGImagePropertyGIFDictionary, [kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime]),
        (kCGImagePropertyPNGDictionary, [kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime]),
        (kCGImagePropertyHEICSDictionary, [kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime]),
        (kCGImagePropertyWebPDictionary, [kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime])
    ] }

    static func delay(_ source: CGImageSource, at index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        for (dictionary, keys) in frameDictionaries {
            guard let frame = properties[dictionary] as? [CFString: Any] else { continue }
            for key in keys {
                if let value = (frame[key] as? NSNumber)?.doubleValue, value > 0 { return value }
            }
        }
        return 0.1
    }

    static func loopCount(_ source: CGImageSource) -> Int {
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let keys: [(CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFLoopCount),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGLoopCount),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSLoopCount),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPLoopCount)
        ]
        for (dictionary, key) in keys {
            if let value = ((properties[dictionary] as? [CFString: Any])?[key] as? NSNumber)?.intValue { return value }
        }
        return 0
    }

    private static func frame(_ source: CGImageSource, at index: Int, maxLongEdge: Int?) -> CGImage? {
        guard let maxLongEdge else { return CGImageSourceCreateImageAtIndex(source, index, nil) }
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
            kCGImageSourceCreateThumbnailWithTransform: false
        ] as CFDictionary)
    }

    private static func canvasLongEdge(_ source: CGImageSource) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        return max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }
}
