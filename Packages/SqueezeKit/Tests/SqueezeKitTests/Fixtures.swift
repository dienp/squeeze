@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Generates realistic-ish test media on the fly, so the tests carry no binary fixtures.
enum Fixtures {
    static func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SqueezeKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A camera-like JPEG: smooth gradients plus sensor-style grain, saved at high quality,
    /// with EXIF and (optionally) GPS, like a photo straight from a phone.
    static func jpeg(width: Int, height: Int, quality: Double = 0.95, withGPS: Bool = true, liveIdentifier: String? = nil, in directory: URL) throws -> URL {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var seed: UInt32 = 0x9E3779B9
        pixels.withUnsafeMutableBufferPointer { buffer in
            for y in 0..<height {
                for x in 0..<width {
                    seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                    let grain = Int(seed & 0x1F) - 16
                    let i = (y * width + x) * 4
                    buffer[i] = UInt8(clamping: x * 255 / width + grain)
                    buffer[i + 1] = UInt8(clamping: y * 255 / height + grain)
                    buffer[i + 2] = UInt8(clamping: (x + y) * 128 / (width + height) + 60 + grain)
                }
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let url = directory.appendingPathComponent("photo-\(width)x\(height).jpg")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:07:14 18:32:05"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17 Pro"]
        ]
        if let liveIdentifier {
            properties[kCGImagePropertyMakerAppleDictionary] = ["17": liveIdentifier]
        }
        if withGPS {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 10.7769, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 106.7009, kCGImagePropertyGPSLongitudeRef: "E"
            ]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FixtureError.couldNotWrite }
        return url
    }

    /// An H.264 video, by default full of grain (hard to compress) at a high bitrate like a phone recording.
    /// Without grain it is a flat, cheap-to-encode picture, like a screen recording.
    /// With `liveIdentifier` it is shaped like a Live Photo's video: the content identifier in its
    /// metadata and a timed still-image-time marker.
    static func video(width: Int, height: Int, fps: Int32, seconds: Double, bitrate: Int = 24_000_000, grain: Bool = true, liveIdentifier: String? = nil, in directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent("video-\(width)x\(height)-\(fps)-\(UUID().uuidString.prefix(4)).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var marker: AVAssetWriterInputMetadataAdaptor?
        if let liveIdentifier {
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = "com.apple.quicktime.content.identifier" as NSString
            item.value = liveIdentifier as NSString
            item.dataType = "com.apple.metadata.datatype.UTF-8"
            let place = AVMutableMetadataItem()
            place.keySpace = .quickTimeMetadata
            place.key = "com.apple.quicktime.location.ISO6709" as NSString
            place.value = "+10.7769+106.7009/" as NSString
            place.dataType = "com.apple.metadata.datatype.UTF-8"
            writer.metadata = [item, place]
            marker = try stillImageTimeAdaptor()
            writer.add(marker!.assetWriterInput)
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate, AVVideoExpectedSourceFrameRateKey: fps]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? FixtureError.couldNotWrite }
        writer.startSession(atSourceTime: .zero)
        if let marker {
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = "com.apple.quicktime.still-image-time" as NSString
            item.value = 0 as NSNumber
            item.dataType = "com.apple.metadata.datatype.int8"
            let middle = CMTime(seconds: seconds / 2, preferredTimescale: 600)
            marker.append(AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: middle, duration: CMTime(value: 1, timescale: 600))))
            marker.assetWriterInput.markAsFinished()
        }

        let frames = Int(Double(fps) * seconds)
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { throw FixtureError.couldNotWrite }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw FixtureError.couldNotWrite }
            CVPixelBufferLockBaseAddress(buffer, [])
            // Luma: random grain. Chroma: flat, shifting with time.
            let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
            let lumaBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * height
            if grain { arc4random_buf(luma, lumaBytes) } else { memset(luma, Int32(60 + frame % 120), lumaBytes) }
            let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
            memset(chroma, Int32(100 + frame % 50), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)) else {
                throw writer.error ?? FixtureError.couldNotWrite
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? FixtureError.couldNotWrite }
        return url
    }

    private static func stillImageTimeAdaptor() throws -> AVAssetWriterInputMetadataAdaptor {
        let spec: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: "com.apple.metadata.datatype.int8"
        ]
        var description: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &description
        )
        guard let description else { throw FixtureError.couldNotWrite }
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        return AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
    }

    /// A Live Photo: a camera-like still and a short video sharing one content identifier.
    static func livePhoto(identifier: String = UUID().uuidString, videoIdentifier: String? = nil, in directory: URL) async throws -> (photo: URL, video: URL, identifier: String) {
        let photo = try jpeg(width: 2016, height: 1512, liveIdentifier: identifier, in: directory)
        let video = try await video(width: 960, height: 720, fps: 30, seconds: 1.5, bitrate: 6_000_000, liveIdentifier: videoIdentifier ?? identifier, in: directory)
        return (photo, video, identifier)
    }

    enum FixtureError: Error { case couldNotWrite }
}
