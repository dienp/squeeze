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
    static func video(width: Int, height: Int, fps: Int32, seconds: Double, bitrate: Int = 24_000_000, grain: Bool = true, withAudio: Bool = false, liveIdentifier: String? = nil, in directory: URL) async throws -> URL {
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
        var audio: AVAssetWriterInput?
        if withAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
            ])
            a.expectsMediaDataInRealTime = false
            writer.add(a)
            audio = a
        }
        var audioFramesWritten = 0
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
            // Keep the audio level with the video, a 440 Hz tone in 1024-sample packets.
            if let audio {
                let until = Int(Double(frame + 1) / Double(fps) * 48_000)
                while audioFramesWritten + 1024 <= until {
                    while !audio.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                    audio.append(try tone(startingAt: audioFramesWritten, count: 1024))
                    audioFramesWritten += 1024
                }
            }
        }
        input.markAsFinished()
        audio?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? FixtureError.couldNotWrite }
        return url
    }

    private static func tone(startingAt start: Int, count: Int) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var samples = (0..<count).map { Int16(sin(Double(start + $0) * 2 * .pi * 440 / 48_000) * 8_000) }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count * 2, flags: 0, blockBufferOut: &block)
        guard let block, let format else { throw FixtureError.couldNotWrite }
        samples.withUnsafeMutableBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 2) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &buffer
        )
        guard let buffer else { throw FixtureError.couldNotWrite }
        return buffer
    }

    /// A slo-mo video the way Photos hands it over: a high-frame-rate recording in a composition
    /// whose middle part is stretched.
    static func slowMotion(seconds: Double = 2, slowFrom: Double = 0.5, slowTo: Double = 1.5, factor: Double = 8, in directory: URL) async throws -> (composition: AVMutableComposition, original: URL) {
        let original = try await video(width: 640, height: 360, fps: 240, seconds: seconds, bitrate: 40_000_000, withAudio: true, in: directory)
        let asset = AVURLAsset(url: original)
        let composition = AVMutableComposition()
        let duration = try await asset.load(.duration)
        try await composition.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: asset, at: .zero)
        let slow = CMTimeRange(start: CMTime(seconds: slowFrom, preferredTimescale: 600), end: CMTime(seconds: slowTo, preferredTimescale: 600))
        composition.scaleTimeRange(slow, toDuration: CMTime(seconds: (slowTo - slowFrom) * factor, preferredTimescale: 600))
        return (composition, original)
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

    /// An animated GIF with camera-like grain, which GIF stores badly, like most GIFs saved from the web.
    static func gif(width: Int = 400, height: Int = 300, frames: Int = 12, delay: Double = 0.1, loopCount: Int = 0, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("anim-\(UUID().uuidString.prefix(4)).gif")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil)!
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loopCount]] as CFDictionary)
        var seed: UInt32 = 0x2545F491
        for frame in 0..<frames {
            var pixels = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                    let grain = Int(seed & 0x1F) - 16
                    let i = (y * width + x) * 4
                    pixels[i] = UInt8(clamping: (x + frame * 12) * 255 / width % 256 + grain)
                    pixels[i + 1] = UInt8(clamping: y * 255 / height + grain)
                    pixels[i + 2] = UInt8(clamping: 120 + frame * 8 + grain)
                }
            }
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )!
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw FixtureError.couldNotWrite }
        return url
    }

    /// A linear DNG, the simplest kind of RAW file: 16-bit linear RGB with the tags a RAW decoder needs.
    static func dng(width: Int = 1200, height: Int = 900, in directory: URL) throws -> URL {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var samples = [UInt16]()
        samples.reserveCapacity(width * height * 3)
        var seed: UInt32 = 0x1234567
        for y in 0..<height {
            for x in 0..<width {
                seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                let n = Double(Int(seed & 0xF) - 8) / 255
                let r = Double(x) / Double(width) + n, g = 0.85 - 0.6 * Double(y) / Double(height) + n
                let b = (x / 40 + y / 40) % 2 == 0 ? 0.3 + n : 0.65 + n
                for v in [r, g, b] { samples.append(UInt16(max(0, min(1, linear(max(0, min(1, v))))) * 60000)) }
            }
        }
        var pixelData = Data(capacity: samples.count * 2)
        for s in samples { pixelData.append(UInt8(s & 0xFF)); pixelData.append(UInt8(s >> 8)) }

        // (tag, type, count, payload); types: 1 BYTE, 2 ASCII, 3 SHORT, 4 LONG, 5 RATIONAL, 10 SRATIONAL.
        var entries: [(UInt16, UInt16, UInt32, Data)] = []
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func add(_ tag: UInt16, _ type: UInt16, _ values: [Int]) {
            var d = Data()
            for v in values {
                switch type {
                case 1: d.append(UInt8(v))
                case 3: d.append(le(UInt16(v)))
                case 4: d.append(le(UInt32(v)))
                default: d.append(le(Int32(v)))
                }
            }
            entries.append((tag, type, UInt32(type == 5 || type == 10 ? values.count / 2 : values.count), d))
        }
        func text(_ tag: UInt16, _ s: String) { let d = Data((s + "\0").utf8); entries.append((tag, 2, UInt32(d.count), d)) }
        add(254, 4, [0]); add(256, 4, [width]); add(257, 4, [height]); add(258, 3, [16, 16, 16]); add(259, 3, [1])
        add(262, 3, [34892]); text(271, "Apple"); text(272, "iPhone 17 Pro"); add(273, 4, [0]); add(274, 3, [1])
        add(277, 3, [3]); add(278, 4, [height]); add(279, 4, [pixelData.count]); add(284, 3, [1])
        text(306, "2026:09:20 17:45:00"); add(50706, 1, [1, 4, 0, 0]); add(50707, 1, [1, 1, 0, 0]); text(50708, "iPhone 17 Pro")
        add(50717, 4, [60000])
        add(50721, 10, [32406, 10000, -15372, 10000, -4986, 10000, -9689, 10000, 18758, 10000, 415, 10000, 557, 10000, -2040, 10000, 10570, 10000])
        add(50728, 5, [1, 1, 1, 1, 1, 1]); add(50778, 3, [21])
        entries.sort { $0.0 < $1.0 }

        let ifdOffset = 8, ifdSize = 2 + entries.count * 12 + 4
        var extra = Data(), records = Data()
        let extraStart = ifdOffset + ifdSize
        var stripRecordIndex = -1
        for (i, (tag, type, count, payload)) in entries.enumerated() {
            records.append(le(tag)); records.append(le(type)); records.append(le(count))
            if tag == 273 { stripRecordIndex = i }
            if payload.count <= 4 {
                records.append(payload + Data(repeating: 0, count: 4 - payload.count))
            } else {
                if (extraStart + extra.count) % 2 == 1 { extra.append(0) }
                records.append(le(UInt32(extraStart + extra.count)))
                extra.append(payload)
            }
        }
        let stripOffset = extraStart + extra.count
        let at = stripRecordIndex * 12 + 8
        records.replaceSubrange(at..<at + 4, with: le(UInt32(stripOffset)))

        var file = Data("II".utf8) + le(UInt16(42)) + le(UInt32(ifdOffset)) + le(UInt16(entries.count))
        file.append(records); file.append(le(UInt32(0))); file.append(extra); file.append(pixelData)
        let url = directory.appendingPathComponent("raw-\(UUID().uuidString.prefix(4)).dng")
        try file.write(to: url)
        return url
    }

    enum FixtureError: Error { case couldNotWrite }
}
