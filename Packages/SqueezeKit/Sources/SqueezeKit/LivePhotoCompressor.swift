@preconcurrency import AVFoundation
import Foundation
import ImageIO

/// Reads the identifier that ties a Live Photo's still to its video.
///
/// Photos pairs the two files only when both carry the same content identifier: the still in
/// Apple maker note 17, the video in its `com.apple.quicktime.content.identifier` metadata.
public enum LivePhotoPairing {
    /// The Apple maker note key that holds the still's identifier.
    static let makerNoteKey = "17"

    public static func identifier(ofPhoto url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              let raw = maker[makerNoteKey] as? String
        else { return nil }
        return cleaned(raw)
    }

    public static func identifier(ofVideo url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.metadata) else { return nil }
        let items = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .quickTimeMetadataContentIdentifier)
        guard let item = items.first, let raw = try? await item.load(.stringValue) else { return nil }
        return cleaned(raw)
    }

    /// ImageIO pads short maker note strings to a fixed width.
    static func cleaned(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\0.").union(.whitespaces))
        return value.isEmpty ? nil : value
    }
}

/// What compressing a Live Photo produced.
public enum LivePhotoOutcome: Sendable, Equatable {
    /// A smaller still, and the video to save with it (the original file, or a copy without location).
    /// Sizes cover the whole Live Photo, still plus video.
    case compressed(photo: URL, video: URL, inputBytes: Int64, outputBytes: Int64)
    case skipped(SkipReason, inputBytes: Int64)
}

/// Compresses a Live Photo by re-encoding its still and keeping its video's frames exactly as they are.
///
/// The video is short and already efficient, and it carries timing metadata (the key frame)
/// that a re-encode could lose, so only the still is re-encoded. When location is turned off,
/// the video is rewritten without re-encoding to drop its GPS. Both keep the content
/// identifier, so Photos pairs the copy's still and video again.
public struct LivePhotoCompressor: Sendable {
    public init() {}

    /// Writes new files into `directory`; the 10% rule applies to the whole Live Photo.
    public func compress(
        photo: URL,
        pairedVideo: URL,
        settings: PhotoSettings,
        keepLocation: Bool,
        into directory: URL
    ) async throws -> LivePhotoOutcome {
        guard let identifier = LivePhotoPairing.identifier(ofPhoto: photo) else { throw CompressionError.livePhotoUnpaired }
        guard await LivePhotoPairing.identifier(ofVideo: pairedVideo) == identifier else { throw CompressionError.livePhotoUnpaired }

        let inputBytes = fileSize(photo) + fileSize(pairedVideo)
        let still = try PhotoCompressor().encode(photo, settings: settings, keepLocation: keepLocation, into: directory)
        var made = [still]
        func discard() { made.forEach { try? FileManager.default.removeItem(at: $0) } }

        do {
            // Without the identifier Photos would save a plain photo and drop the motion.
            guard LivePhotoPairing.identifier(ofPhoto: still) == identifier else { throw CompressionError.livePhotoUnpaired }

            var video = pairedVideo
            if !keepLocation, try await Self.hasLocation(pairedVideo) {
                video = try await Self.removingLocation(from: pairedVideo, into: directory)
                made.append(video)
                guard await LivePhotoPairing.identifier(ofVideo: video) == identifier else { throw CompressionError.livePhotoUnpaired }
            }

            let outputBytes = fileSize(still) + fileSize(video)
            guard isWorthKeeping(input: inputBytes, output: outputBytes) else {
                discard()
                return .skipped(.alreadyOptimal, inputBytes: inputBytes)
            }
            return .compressed(photo: still, video: video, inputBytes: inputBytes, outputBytes: outputBytes)
        } catch {
            discard()
            throw error
        }
    }

    static func hasLocation(_ url: URL) async throws -> Bool {
        try await AVURLAsset(url: url).load(.metadata).contains(where: MetadataFilter.isLocation)
    }

    /// Rewrites the movie with the same samples (passthrough, no re-encode) and without location.
    static func removingLocation(from url: URL, into directory: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let metadata = try await asset.load(.metadata)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw CompressionError.writeFailed("The Live Photo's video couldn't be rewritten.")
        }
        session.metadata = metadata.filter { !MetadataFilter.isLocation($0) }
        let output = directory.appendingPathComponent("live-\(UUID().uuidString).mov")
        try await session.export(to: output, as: .mov)
        return output
    }
}

enum MetadataFilter {
    static func isNotLocation(_ item: AVMetadataItem) -> Bool { !isLocation(item) }

    static func isLocation(_ item: AVMetadataItem) -> Bool {
        let id = item.identifier?.rawValue.lowercased() ?? ""
        let key = (item.key as? String)?.lowercased() ?? ""
        return id.contains("location") || id.contains("iso6709") || key.contains("location") || key.contains("iso6709")
    }
}
