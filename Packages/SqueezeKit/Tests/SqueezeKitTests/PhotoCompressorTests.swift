import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SqueezeKit

@Suite("Photos")
struct PhotoCompressorTests {
    let compressor = PhotoCompressor()

    func properties(_ url: URL) -> [CFString: Any] {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
    }

    func type(_ url: URL) -> String? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    @Test func balancedMakesASmallerHEICThatKeepsMetadata() throws {
        let dir = try Fixtures.tempDirectory()
        let input = try Fixtures.jpeg(width: 2400, height: 1800, in: dir)
        let settings = CompressionSettings.preset(.balanced, keepLocation: true)

        let outcome = try compressor.compress(input, settings: settings.photo, keepLocation: true, into: dir)
        guard case let .compressed(url, inputBytes, outputBytes) = outcome else {
            Issue.record("Expected a compressed copy, got \(outcome)"); return
        }
        #expect(outputBytes <= inputBytes * 9 / 10)
        #expect(type(url) == UTType.heic.identifier)
        let props = properties(url)
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 2400)
        #expect(props[kCGImagePropertyGPSDictionary] != nil, "Location should be kept when asked")
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:07:14 18:32:05")
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFModel] as? String == "iPhone 17 Pro")
    }

    @Test func locationIsRemovedWhenTurnedOff() throws {
        let dir = try Fixtures.tempDirectory()
        let input = try Fixtures.jpeg(width: 1600, height: 1200, in: dir)
        let outcome = try compressor.compress(input, settings: CompressionSettings.preset(.balanced).photo, keepLocation: false, into: dir)
        guard case let .compressed(url, _, _) = outcome else { Issue.record("Expected a copy"); return }
        #expect(properties(url)[kCGImagePropertyGPSDictionary] == nil)
        #expect(properties(url)[kCGImagePropertyExifDictionary] != nil, "Other metadata stays")
    }

    @Test func maxSavingsCapsTheLongEdge() throws {
        let dir = try Fixtures.tempDirectory()
        let input = try Fixtures.jpeg(width: 4032, height: 3024, in: dir)
        let outcome = try compressor.compress(input, settings: CompressionSettings.preset(.maxSavings).photo, keepLocation: true, into: dir)
        guard case let .compressed(url, _, _) = outcome else { Issue.record("Expected a copy"); return }
        let props = properties(url)
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 3024)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 2268)
    }

    @Test func alreadyCompressedPhotosAreSkippedAndLeaveNothingBehind() throws {
        let dir = try Fixtures.tempDirectory()
        let input = try Fixtures.jpeg(width: 1600, height: 1200, in: dir)
        let settings = CompressionSettings.preset(.balanced).photo
        guard case let .compressed(once, _, _) = try compressor.compress(input, settings: settings, keepLocation: true, into: dir) else {
            Issue.record("Expected a first copy"); return
        }
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        let again = try compressor.compress(once, settings: settings, keepLocation: true, into: dir)
        guard case .skipped(.alreadyOptimal, _) = again else { Issue.record("Expected a skip, got \(again)"); return }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == before)
    }

    @Test func jpegOutputWorks() throws {
        let dir = try Fixtures.tempDirectory()
        let input = try Fixtures.jpeg(width: 1600, height: 1200, in: dir)
        var settings = CompressionSettings.preset(.balanced).photo
        settings.format = .jpeg
        settings.quality = 0.6
        guard case let .compressed(url, _, _) = try compressor.compress(input, settings: settings, keepLocation: true, into: dir) else {
            Issue.record("Expected a copy"); return
        }
        #expect(type(url) == UTType.jpeg.identifier)
    }

    @Test func unreadableInputThrows() throws {
        let dir = try Fixtures.tempDirectory()
        let bogus = dir.appendingPathComponent("not-an-image.jpg")
        try Data("hello".utf8).write(to: bogus)
        #expect(throws: CompressionError.self) {
            try compressor.compress(bogus, settings: CompressionSettings.preset(.balanced).photo, keepLocation: true, into: dir)
        }
    }

    @Test(arguments: [PhotoFormat.heic, .jpeg])
    func appleMakerNotesSurviveResizing(format: PhotoFormat) throws {
        let dir = try Fixtures.tempDirectory()
        let input = try Fixtures.jpeg(width: 4000, height: 3000, liveIdentifier: "5A1F2C3D-0000-4000-8000-123456789ABC", in: dir)
        let settings = PhotoSettings(format: format, quality: 0.6, maxLongEdge: 2000)
        let url = try compressor.encode(input, settings: settings, keepLocation: false, into: dir)
        let maker = properties(url)[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
        #expect((maker?["17"] as? String).flatMap(LivePhotoPairing.cleaned) == "5A1F2C3D-0000-4000-8000-123456789ABC")
        #expect(properties(url)[kCGImagePropertyPixelWidth] as? Int == 2000)
    }
}
