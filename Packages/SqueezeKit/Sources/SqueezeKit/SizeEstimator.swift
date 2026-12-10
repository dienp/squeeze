import Foundation
import UniformTypeIdentifiers

/// Quick size estimates for the Library and the Compress sheet, before anything is encoded.
/// Video estimates use the same model as the encoder; photo estimates use measured ratios.
public enum SizeEstimator {
    public static func photo(bytes: Int64, pixelWidth: Int, pixelHeight: Int, typeIdentifier: String?, settings: PhotoSettings) -> Int64 {
        guard bytes > 0 else { return 0 }
        let q = min(max(settings.quality, 0), 1)
        let type = typeIdentifier.flatMap(UTType.init)
        var scale = 1.0
        let longEdge = max(pixelWidth, pixelHeight)
        if let cap = settings.maxLongEdge, longEdge > cap {
            let linear = Double(cap) / Double(longEdge)
            scale = linear * linear
        }
        // RAW files are many times larger than any rendering of them, so go by pixels instead.
        if let type, type.conforms(to: .rawImage) {
            let perPixel = settings.format == .heic ? 0.06 + 0.4 * q * q : 0.12 + 0.8 * q * q
            return min(bytes, Int64(Double(pixelWidth * pixelHeight) * perPixel * scale))
        }
        let ratio: Double
        if let type, type.conforms(to: .heic) || type.conforms(to: .heif) {
            ratio = 0.2 + 0.6 * q * q
        } else if let type, type.conforms(to: .png) {
            ratio = 0.12 + 0.2 * q
        } else {
            ratio = 0.12 + 0.5 * q * q
        }
        return min(bytes, Int64(Double(bytes) * ratio * scale))
    }

    public static func video(bytes: Int64, duration: Double, pixelWidth: Int, pixelHeight: Int, frameRate: Double?, isHDR: Bool = false, settings: VideoSettings) -> Int64 {
        guard bytes > 0, duration > 0 else { return bytes }
        let dims = VideoBitrateModel.outputDimensions(width: pixelWidth, height: pixelHeight, resolution: settings.resolution)
        let fps = VideoBitrateModel.outputFrameRate(source: frameRate ?? 30, settings: settings)
        let bitrate = VideoBitrateModel.targetBitrate(
            width: dims.width, height: dims.height, frameRate: fps, settings: settings,
            isHDR: isHDR, sourceBitrate: Double(bytes) * 8 / duration
        )
        let estimate = Int64((Double(bitrate) + VideoCompressor.audioBitrateGuess) * duration / 8)
        return min(bytes, estimate)
    }

    /// An animation's copy: animated HEIC is usually about a third of a GIF; a GIF copy only
    /// gets smaller by being scaled down.
    public static func animated(bytes: Int64, pixelWidth: Int, pixelHeight: Int, settings: PhotoSettings) -> Int64 {
        guard bytes > 0 else { return 0 }
        var scale = 1.0
        let longEdge = max(pixelWidth, pixelHeight)
        if let cap = settings.maxLongEdge, longEdge > cap {
            let linear = Double(cap) / Double(longEdge)
            scale = linear * linear
        }
        // Kept cautious: dithered or flat-colour GIFs can come out no smaller as HEIC, and
        // those are skipped, so promising less is better than promising space that isn't there.
        let ratio = settings.format == .heic ? 0.5 + 0.4 * settings.quality : 1.0
        return min(bytes, Int64(Double(bytes) * ratio * scale))
    }

    /// A Live Photo's copy: the still is re-encoded, the video kept as it is.
    public static func livePhoto(stillBytes: Int64, videoBytes: Int64, pixelWidth: Int, pixelHeight: Int, typeIdentifier: String?, settings: PhotoSettings) -> Int64 {
        photo(bytes: stillBytes, pixelWidth: pixelWidth, pixelHeight: pixelHeight, typeIdentifier: typeIdentifier, settings: settings) + max(videoBytes, 0)
    }

    // MARK: Originals that couldn't be measured

    /// What an iPhone photo of this size usually weighs, for originals stored only in iCloud
    /// when their exact size can't be read. HEIC from the camera runs near 0.22 bytes per pixel.
    public static func typicalPhotoBytes(pixelWidth: Int, pixelHeight: Int, isLivePhoto: Bool) -> Int64 {
        let still = Int64(Double(max(pixelWidth, 0) * max(pixelHeight, 0)) * 0.22)
        return still + (isLivePhoto ? 3_000_000 : 0)
    }

    /// What an iPhone video of this size and length usually weighs (HEVC at the camera's rates).
    public static func typicalVideoBytes(pixelWidth: Int, pixelHeight: Int, duration: Double) -> Int64 {
        let edge = min(pixelWidth, pixelHeight)
        let bitrate: Double = edge >= 2160 ? 50_000_000 : edge >= 1080 ? 17_000_000 : edge >= 720 ? 8_000_000 : 3_000_000
        return Int64(bitrate * max(duration, 0) / 8)
    }

    /// True when a copy is expected to be worth making.
    public static func worthCompressing(bytes: Int64, estimate: Int64) -> Bool {
        isWorthKeeping(input: bytes, output: estimate)
    }
}
