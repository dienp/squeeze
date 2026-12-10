import Foundation
import Photos
import SqueezeKit

/// Why Squeeze leaves an item alone: a plain copy would lose something, or the person turned
/// that kind off in Settings.
nonisolated enum Unsupported: String, Codable, Sendable {
    case liveEffect, cinematic, spatial
    /// Turned off in Settings.
    case slowMotion, raw, inCloud

    var reason: LocalizedStringResource {
        switch self {
        case .liveEffect: "Loop and Bounce effects play only as they are"
        case .cinematic: "Cinematic videos keep their focus edits only as they are"
        case .spatial: "Spatial media isn't supported yet"
        case .slowMotion: "Slo-mo videos are turned off in Settings"
        case .raw: "RAW photos are turned off in Settings"
        case .inCloud: "iCloud items are turned off in Settings"
        }
    }
}

/// One photo or video in the library, with what Squeeze knows about it.
nonisolated struct MediaItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case photo, video }

    let id: String
    let kind: Kind
    let created: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: TimeInterval
    let isEdited: Bool
    /// Shown with motion. Its copy re-encodes the still and keeps the video.
    let isLivePhoto: Bool
    /// A GIF or other animation. Its copy keeps every frame.
    let isAnimated: Bool
    /// Recorded at a high frame rate with a slow part. Its copy plays the slow part as it is now, for good.
    let isSlowMotion: Bool
    /// Has a RAW file. Its copy is a HEIC or JPEG of how the photo looks now; the RAW data isn't copied.
    var isRAW = false
    /// The original is only in iCloud, so compressing it downloads it first.
    var isInCloud = false
    /// Kinds no copy can keep whole.
    private let alwaysSkipped: Unsupported?
    var unsupported: Unsupported?

    /// What removing the original frees: every resource of the asset. Nil until measured.
    var bytes: Int64?
    /// The rendition that gets compressed (the edited version when there is one).
    var sourceBytes: Int64?
    /// A Live Photo's video, kept as it is in the copy.
    var pairedVideoBytes: Int64 = 0
    /// Only in iCloud and not measurable without downloading: the sizes are typical ones.
    var isSizeEstimate = false
    var typeIdentifier: String?
    /// A copy Squeeze made.
    var isSqueezedCopy = false
    /// An original Squeeze already made a copy of.
    var hasCopy = false

    var isVideo: Bool { kind == .video }

    init(_ asset: PHAsset) {
        id = asset.localIdentifier
        kind = asset.mediaType == .video ? .video : .photo
        created = asset.creationDate
        pixelWidth = asset.pixelWidth
        pixelHeight = asset.pixelHeight
        duration = asset.duration
        isEdited = asset.hasAdjustments
        // A Live Photo with Live turned off plays as a still, so its copy is a plain photo.
        isLivePhoto = asset.playbackStyle == .livePhoto
        isAnimated = asset.playbackStyle == .imageAnimated
        let subtypes = asset.mediaSubtypes
        isSlowMotion = subtypes.contains(.videoHighFrameRate)
        if asset.playbackStyle == .videoLooping { alwaysSkipped = .liveEffect }
        else if subtypes.contains(.videoCinematic) { alwaysSkipped = .cinematic }
        else if subtypes.contains(.spatialMedia) { alwaysSkipped = .spatial }
        else { alwaysSkipped = nil }
        unsupported = alwaysSkipped
    }

    /// Applies the Settings choices for the kinds a copy changes.
    mutating func applyChoices(includeRAW: Bool, includeSlowMotion: Bool, includeICloud: Bool) {
        unsupported = alwaysSkipped
            ?? (isSlowMotion && !includeSlowMotion ? .slowMotion : nil)
            ?? (isRAW && !includeRAW ? .raw : nil)
            ?? (isInCloud && !includeICloud ? .inCloud : nil)
    }

    /// Can be offered for compression.
    var isCandidate: Bool { unsupported == nil && !isSqueezedCopy && !hasCopy && bytes != nil }

    /// "Video · 4K · 12:03" or "Photo · 48 MP".
    var title: String {
        switch kind {
        case .video:
            let edge = min(pixelWidth, pixelHeight)
            let res = edge >= 2160 ? "4K" : edge >= 1080 ? "1080p" : edge >= 720 ? "720p" : "\(edge)p"
            return isSlowMotion
                ? String(localized: "Slo-mo · \(res) · \(Words.duration(duration))")
                : String(localized: "Video · \(res) · \(Words.duration(duration))")
        case .photo:
            let mp = Double(pixelWidth * pixelHeight) / 1_000_000
            let megapixels = mp >= 10 ? String(format: "%.0f", mp) : String(format: "%.1f", mp)
            if isAnimated { return String(localized: "Animated · \(pixelWidth)×\(pixelHeight)") }
            if isRAW { return String(localized: "RAW Photo · \(megapixels) MP") }
            return isLivePhoto ? String(localized: "Live Photo · \(megapixels) MP") : String(localized: "Photo · \(megapixels) MP")
        }
    }

    /// For VoiceOver: "Video, 12:03, 1.82 GB, already compressed".
    var accessibilityLabel: String {
        let kindName: String = switch kind {
        case .video: isSlowMotion ? String(localized: "Slo-mo video, \(Words.duration(duration))") : String(localized: "Video, \(Words.duration(duration))")
        case .photo: isAnimated ? String(localized: "Animated image") : isRAW ? String(localized: "RAW photo") : isLivePhoto ? String(localized: "Live Photo") : String(localized: "Photo")
        }
        var parts = [kindName]
        if let bytes { parts.append(isSizeEstimate ? String(localized: "about \(Bytes.format(bytes))") : Bytes.format(bytes)) }
        if isInCloud { parts.append(String(localized: "in iCloud")) }
        if isSqueezedCopy { parts.append(String(localized: "already compressed")) }
        if let unsupported { parts.append(String(localized: unsupported.reason)) }
        return parts.joined(separator: ", ")
    }

    /// What the copy replaces: the compressed rendition, plus a Live Photo's video, or for a RAW
    /// photo everything (the RAW file isn't carried over).
    var replacedBytes: Int64? {
        if isRAW { return bytes }
        return (sourceBytes ?? bytes).map { $0 + pairedVideoBytes }
    }

    /// Expected size of the copy, from the same model the encoder uses.
    func estimate(_ settings: CompressionSettings) -> Int64? {
        guard let source = sourceBytes ?? bytes else { return nil }
        switch kind {
        case .photo where isAnimated:
            return SizeEstimator.animated(bytes: source, pixelWidth: pixelWidth, pixelHeight: pixelHeight, settings: settings.photo)
        case .photo where isLivePhoto:
            return SizeEstimator.livePhoto(stillBytes: source, videoBytes: pairedVideoBytes, pixelWidth: pixelWidth, pixelHeight: pixelHeight, typeIdentifier: typeIdentifier, settings: settings.photo)
        case .photo:
            return SizeEstimator.photo(bytes: source, pixelWidth: pixelWidth, pixelHeight: pixelHeight, typeIdentifier: typeIdentifier, settings: settings.photo)
        case .video:
            // A slo-mo copy plays at up to 60 fps; the encoder's model needs to know.
            let frameRate = isSlowMotion ? Double(VideoCompressor.renderedFrameRateCap) : nil
            return SizeEstimator.video(bytes: source, duration: duration, pixelWidth: pixelWidth, pixelHeight: pixelHeight, frameRate: frameRate, settings: settings.video)
        }
    }

    /// Bytes this item would free, or 0 when the copy wouldn't be worth making.
    func expectedSavings(_ settings: CompressionSettings) -> Int64 {
        guard let before = replacedBytes, let after = estimate(settings), isWorthKeeping(input: before, output: after) else { return 0 }
        return before - after
    }
}
