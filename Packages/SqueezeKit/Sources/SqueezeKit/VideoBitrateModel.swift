import Foundation

/// Picks output size and bitrate for a video. Shared by the encoder and the size estimate,
/// so what the Compress sheet promises is what the encoder aims for.
public enum VideoBitrateModel {
    static let referencePixels = 1920.0 * 1080.0
    /// Never encode below this, whatever the model says.
    static let floorBitrate = 400_000.0
    /// The copy aims for at most this share of the source bitrate.
    static let sourceCeiling = 0.85

    /// Output dimensions in the track's natural (unrotated) orientation, rounded to even numbers.
    public static func outputDimensions(width: Int, height: Int, resolution: VideoResolution) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (width, height) }
        var scale = 1.0
        if let cap = resolution.maxLongEdge, max(width, height) > cap {
            scale = Double(cap) / Double(max(width, height))
        }
        func even(_ value: Double) -> Int { max(2, Int((value / 2).rounded()) * 2) }
        return (even(Double(width) * scale), even(Double(height) * scale))
    }

    public static func outputFrameRate(source: Double, settings: VideoSettings) -> Double {
        let sourceRate = source > 0 ? source : 30
        guard let cap = settings.maxFrameRate else { return sourceRate }
        return min(sourceRate, Double(cap))
    }

    /// Target average bitrate in bits per second.
    public static func targetBitrate(
        width: Int,
        height: Int,
        frameRate: Double,
        settings: VideoSettings,
        isHDR: Bool,
        sourceBitrate: Double?
    ) -> Int {
        let pixels = Double(max(width * height, 1))
        // Bigger frames need fewer bits per pixel for the same look.
        var bpp = settings.bitsPerPixel * pow(referencePixels / pixels, 0.25)
        if settings.codec == .h264 && !isHDR { bpp *= 1.5 }
        if isHDR { bpp *= 1.2 }
        var rate = pixels * frameRate * bpp
        if let source = sourceBitrate, source > 0 {
            rate = min(rate, source * sourceCeiling)
        }
        return Int(max(rate, floorBitrate))
    }
}
