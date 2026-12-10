import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Re-encodes still images with ImageIO.
///
/// Uses `CGImageDestinationAddImageFromSource`, so orientation, EXIF, TIFF, IPTC and
/// Apple maker notes are carried over, and HDR gain maps are kept (and scaled with the image).
public struct PhotoCompressor: Sendable {
    public init() {}

    /// True when this device can write HEIC.
    public static var canEncodeHEIC: Bool {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return types.contains(UTType.heic.identifier)
    }

    /// Compresses the image at `input` into `directory`.
    /// Returns `.skipped(.alreadyOptimal)` and writes nothing when the copy would not be at least 10% smaller.
    public func compress(
        _ input: URL,
        settings: PhotoSettings,
        keepLocation: Bool,
        into directory: URL
    ) throws -> CompressionOutcome {
        let inputBytes = fileSize(input)
        let output = try encode(input, settings: settings, keepLocation: keepLocation, into: directory)
        let outputBytes = fileSize(output)
        guard isWorthKeeping(input: inputBytes, output: outputBytes) else {
            try? FileManager.default.removeItem(at: output)
            return .skipped(.alreadyOptimal, inputBytes: inputBytes)
        }
        return .compressed(url: output, inputBytes: inputBytes, outputBytes: outputBytes)
    }

    /// Writes the re-encoded image into `directory` and returns it, whatever its size.
    func encode(_ input: URL, settings: PhotoSettings, keepLocation: Bool, into directory: URL) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { throw CompressionError.unreadableInput }

        let format: PhotoFormat = (settings.format == .heic && !Self.canEncodeHEIC) ? .jpeg : settings.format
        let type: UTType = format == .heic ? .heic : .jpeg
        let output = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(type.preferredFilenameExtension ?? "img")

        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else {
            throw CompressionError.encoderUnavailable(type.localizedDescription ?? type.identifier)
        }

        var options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: settings.quality,
            kCGImageDestinationPreserveGainMap: true
        ]

        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let cap = settings.maxLongEdge, max(width, height) > cap {
            options[kCGImageDestinationImageMaxPixelSize] = cap
        }
        // ImageIO drops Apple's maker notes when it resizes into JPEG. They hold the Live Photo
        // pairing and HDR rendering hints, so hand them back explicitly.
        if let maker = properties[kCGImagePropertyMakerAppleDictionary] {
            options[kCGImagePropertyMakerAppleDictionary] = maker
        }
        if !keepLocation {
            // Setting a property to kCFNull removes it from the copy.
            options[kCGImagePropertyGPSDictionary] = kCFNull
        }

        CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: output)
            throw CompressionError.writeFailed("ImageIO couldn't finish the \(type.preferredFilenameExtension ?? "image") file.")
        }
        return output
    }
}
