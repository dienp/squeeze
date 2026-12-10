import Foundation
import Photos
import SqueezeKit

/// Kinds of media Squeeze leaves alone, because a plain re-encode would lose something.
nonisolated enum Unsupported: String, Codable, Sendable {
    case liveEffect, slowMotion, cinematic, spatial, raw, animated

    var reason: LocalizedStringResource {
        switch self {
        case .liveEffect: "Loop and Bounce effects play only as they are"
        case .slowMotion: "Slo-mo videos keep their timing only as they are"
        case .cinematic: "Cinematic videos keep their focus edits only as they are"
        case .spatial: "Spatial media isn't supported yet"
        case .raw: "RAW photos are skipped"
        case .animated: "Animated images are skipped"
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
        let subtypes = asset.mediaSubtypes
        if asset.playbackStyle == .videoLooping { unsupported = .liveEffect }
        else if subtypes.contains(.videoHighFrameRate) { unsupported = .slowMotion }
        else if subtypes.contains(.videoCinematic) { unsupported = .cinematic }
        else if subtypes.contains(.spatialMedia) { unsupported = .spatial }
        else if subtypes.contains(.photoAnimation) { unsupported = .animated }
    }

    /// Can be offered for compression.
    var isCandidate: Bool { unsupported == nil && !isSqueezedCopy && !hasCopy && bytes != nil }

    /// "Video · 4K · 12:03" or "Photo · 48 MP".
    var title: String {
        switch kind {
        case .video:
            let edge = min(pixelWidth, pixelHeight)
            let res = edge >= 2160 ? "4K" : edge >= 1080 ? "1080p" : edge >= 720 ? "720p" : "\(edge)p"
            return String(localized: "Video · \(res) · \(Words.duration(duration))")
        case .photo:
            let mp = Double(pixelWidth * pixelHeight) / 1_000_000
            let megapixels = mp >= 10 ? String(format: "%.0f", mp) : String(format: "%.1f", mp)
            return isLivePhoto ? String(localized: "Live Photo · \(megapixels) MP") : String(localized: "Photo · \(megapixels) MP")
        }
    }

    /// For VoiceOver: "Video, 12:03, 1.82 GB, already compressed".
    var accessibilityLabel: String {
        var parts = [kind == .video ? String(localized: "Video, \(Words.duration(duration))") : isLivePhoto ? String(localized: "Live Photo") : String(localized: "Photo")]
        if let bytes { parts.append(isSizeEstimate ? String(localized: "about \(Bytes.format(bytes))") : Bytes.format(bytes)) }
        if isSqueezedCopy { parts.append(String(localized: "already compressed")) }
        if let unsupported { parts.append(String(localized: unsupported.reason)) }
        return parts.joined(separator: ", ")
    }

    /// What the copy replaces: the compressed rendition, plus a Live Photo's video.
    var replacedBytes: Int64? { (sourceBytes ?? bytes).map { $0 + pairedVideoBytes } }

    /// Expected size of the copy, from the same model the encoder uses.
    func estimate(_ settings: CompressionSettings) -> Int64? {
        guard let source = sourceBytes ?? bytes else { return nil }
        switch kind {
        case .photo where isLivePhoto:
            return SizeEstimator.livePhoto(stillBytes: source, videoBytes: pairedVideoBytes, pixelWidth: pixelWidth, pixelHeight: pixelHeight, typeIdentifier: typeIdentifier, settings: settings.photo)
        case .photo:
            return SizeEstimator.photo(bytes: source, pixelWidth: pixelWidth, pixelHeight: pixelHeight, typeIdentifier: typeIdentifier, settings: settings.photo)
        case .video:
            return SizeEstimator.video(bytes: source, duration: duration, pixelWidth: pixelWidth, pixelHeight: pixelHeight, frameRate: nil, settings: settings.video)
        }
    }

    /// Bytes this item would free, or 0 when the copy wouldn't be worth making.
    func expectedSavings(_ settings: CompressionSettings) -> Int64 {
        guard let before = replacedBytes, let after = estimate(settings), isWorthKeeping(input: before, output: after) else { return 0 }
        return before - after
    }
}
