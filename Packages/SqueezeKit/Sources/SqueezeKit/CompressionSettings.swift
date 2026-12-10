import Foundation

/// The three presets shown on the Compress sheet.
public enum QualityPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case high
    case balanced
    case maxSavings

    public var id: String { rawValue }
}

public enum PhotoFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    /// HEIC (HEVC still image). Roughly half the size of JPEG at the same quality.
    case heic
    /// JPEG, for sharing with older devices and the web.
    case jpeg

    public var id: String { rawValue }
}

public enum VideoCodec: String, Codable, CaseIterable, Sendable, Identifiable {
    case hevc
    case h264

    public var id: String { rawValue }
}

/// A cap on the long edge of a video, in pixels.
public enum VideoResolution: String, Codable, CaseIterable, Sendable, Identifiable {
    case original
    case uhd4K
    case fullHD
    case hd

    public var id: String { rawValue }

    /// Maximum long edge in pixels, or nil for no cap.
    public var maxLongEdge: Int? {
        switch self {
        case .original: nil
        case .uhd4K: 3840
        case .fullHD: 1920
        case .hd: 1280
        }
    }
}

public struct PhotoSettings: Codable, Hashable, Sendable {
    public var format: PhotoFormat
    /// Lossy compression quality, 0...1.
    public var quality: Double
    /// Cap on the long edge in pixels, or nil to keep the original size.
    public var maxLongEdge: Int?

    public init(format: PhotoFormat, quality: Double, maxLongEdge: Int?) {
        self.format = format
        self.quality = quality
        self.maxLongEdge = maxLongEdge
    }
}

public struct VideoSettings: Codable, Hashable, Sendable {
    public var codec: VideoCodec
    public var resolution: VideoResolution
    /// Cap on frames per second, or nil to keep the source rate.
    public var maxFrameRate: Int?
    /// Bits per pixel per frame for HEVC at 1080p. Scaled for other sizes and codecs.
    public var bitsPerPixel: Double

    public init(codec: VideoCodec, resolution: VideoResolution, maxFrameRate: Int?, bitsPerPixel: Double) {
        self.codec = codec
        self.resolution = resolution
        self.maxFrameRate = maxFrameRate
        self.bitsPerPixel = bitsPerPixel
    }
}

/// Everything the engine needs to compress one batch.
public struct CompressionSettings: Codable, Hashable, Sendable {
    public var photo: PhotoSettings
    public var video: VideoSettings
    /// Keep GPS location in the copies.
    public var keepLocation: Bool

    public init(photo: PhotoSettings, video: VideoSettings, keepLocation: Bool) {
        self.photo = photo
        self.video = video
        self.keepLocation = keepLocation
    }

    /// High Quality and Balanced keep every video's resolution and frame rate and every photo's size;
    /// only Max Savings scales down.
    public static func preset(_ preset: QualityPreset, keepLocation: Bool = true) -> CompressionSettings {
        switch preset {
        case .high:
            CompressionSettings(
                photo: PhotoSettings(format: .heic, quality: 0.85, maxLongEdge: nil),
                video: VideoSettings(codec: .hevc, resolution: .original, maxFrameRate: nil, bitsPerPixel: 0.09),
                keepLocation: keepLocation
            )
        case .balanced:
            CompressionSettings(
                photo: PhotoSettings(format: .heic, quality: 0.72, maxLongEdge: nil),
                video: VideoSettings(codec: .hevc, resolution: .original, maxFrameRate: nil, bitsPerPixel: 0.06),
                keepLocation: keepLocation
            )
        case .maxSavings:
            CompressionSettings(
                photo: PhotoSettings(format: .heic, quality: 0.6, maxLongEdge: 3024),
                video: VideoSettings(codec: .hevc, resolution: .fullHD, maxFrameRate: 30, bitsPerPixel: 0.04),
                keepLocation: keepLocation
            )
        }
    }

    /// The preset these settings match exactly, ignoring location, or nil when they were customised.
    public var matchingPreset: QualityPreset? {
        QualityPreset.allCases.first { CompressionSettings.preset($0, keepLocation: keepLocation) == self }
    }
}
