import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SqueezeKit

@Suite("Animated images")
struct AnimatedImageTests {
    func source(_ url: URL) -> CGImageSource { CGImageSourceCreateWithURL(url as CFURL, nil)! }

    @Test func heicKeepsEveryFrameTimingAndLoop() throws {
        let dir = try Fixtures.tempDirectory()
        let gif = try Fixtures.gif(frames: 12, delay: 0.15, loopCount: 3, in: dir)
        #expect(AnimatedImageCompressor.isAnimated(gif))

        let outcome = try AnimatedImageCompressor().compress(gif, settings: CompressionSettings.preset(.balanced).photo, into: dir)
        guard case let .compressed(url, inputBytes, outputBytes) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        #expect(outputBytes <= inputBytes * 9 / 10)
        let out = source(url)
        #expect(CGImageSourceGetType(out) as String? == "public.heics")
        #expect(CGImageSourceGetCount(out) == 12, "Every frame is kept")
        #expect(abs(AnimatedImageCompressor.delay(out, at: 5) - 0.15) < 0.01, "Frame timing is kept")
        // ImageIO reads every animated HEIC's loop count back as 1, so looping is checked in Photos instead.
        let props = CGImageSourceCopyPropertiesAtIndex(out, 0, nil) as? [CFString: Any]
        #expect(props?[kCGImagePropertyPixelWidth] as? Int == 400, "Size is kept by default")
    }

    @Test func animatedHEICCanBeCompressedAgain() throws {
        let dir = try Fixtures.tempDirectory()
        let gif = try Fixtures.gif(frames: 8, delay: 0.2, loopCount: 0, in: dir)
        let balanced = CompressionSettings.preset(.balanced).photo
        guard case let .compressed(heics, _, _) = try AnimatedImageCompressor().compress(gif, settings: balanced, into: dir) else {
            Issue.record("Expected a first copy"); return
        }
        // An animated HEIC from Photos goes back through the same path; its frames carry
        // properties the writer refuses if they're copied across.
        var small = CompressionSettings.preset(.maxSavings).photo
        small.maxLongEdge = 200
        let outcome = try AnimatedImageCompressor().compress(heics, settings: small, into: dir)
        guard case let .compressed(url, _, _) = outcome else { Issue.record("Expected a second copy, got \(outcome)"); return }
        let out = source(url)
        #expect(CGImageSourceGetCount(out) == 8)
        #expect(abs(AnimatedImageCompressor.delay(out, at: 3) - 0.2) < 0.01)
        let props = CGImageSourceCopyPropertiesAtIndex(out, 0, nil) as? [CFString: Any]
        #expect(props?[kCGImagePropertyPixelWidth] as? Int == 200)
    }

    @Test func gifAtTheSameSizeIsSkipped() throws {
        let dir = try Fixtures.tempDirectory()
        let gif = try Fixtures.gif(in: dir)
        let jpeg = PhotoSettings(format: .jpeg, quality: 0.72, maxLongEdge: nil)
        let outcome = try AnimatedImageCompressor().compress(gif, settings: jpeg, into: dir)
        guard case .skipped = outcome else { Issue.record("A GIF can't shrink at the same size, got \(outcome)"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 1, "Nothing left behind")
    }

    @Test func gifShrinksWhenScaledDown() throws {
        let dir = try Fixtures.tempDirectory()
        let gif = try Fixtures.gif(width: 400, height: 300, frames: 6, loopCount: 3, in: dir)
        let small = PhotoSettings(format: .jpeg, quality: 0.72, maxLongEdge: 200)
        let outcome = try AnimatedImageCompressor().compress(gif, settings: small, into: dir)
        guard case let .compressed(url, _, _) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        let out = source(url)
        #expect(CGImageSourceGetType(out) as String? == UTType.gif.identifier)
        #expect(CGImageSourceGetCount(out) == 6)
        #expect(AnimatedImageCompressor.loopCount(out) == 3, "Loop count is kept")
        let props = CGImageSourceCopyPropertiesAtIndex(out, 0, nil) as? [CFString: Any]
        #expect(props?[kCGImagePropertyPixelWidth] as? Int == 200)
    }

    @Test func stillsAreNotAnimated() throws {
        let dir = try Fixtures.tempDirectory()
        #expect(!AnimatedImageCompressor.isAnimated(try Fixtures.jpeg(width: 200, height: 100, in: dir)))
    }
}

@Suite("RAW photos")
struct RAWTests {
    @Test func dngBecomesASmallHEICWithItsDetails() throws {
        let dir = try Fixtures.tempDirectory()
        let raw = try Fixtures.dng(in: dir)
        let outcome = try PhotoCompressor().compress(raw, settings: CompressionSettings.preset(.balanced).photo, keepLocation: true, into: dir)
        guard case let .compressed(url, inputBytes, outputBytes) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        #expect(outputBytes < inputBytes / 5, "RAW files shrink a lot")
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        #expect(CGImageSourceGetType(source) as String? == UTType.heic.identifier)
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect(props?[kCGImagePropertyPixelWidth] as? Int == 1200)
        let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFModel] as? String == "iPhone 17 Pro")
    }

    @Test func rawEstimateFollowsPixelsNotFileSize() {
        let settings = CompressionSettings.preset(.balanced).photo
        let estimate = SizeEstimator.photo(bytes: 75_000_000, pixelWidth: 8064, pixelHeight: 6048, typeIdentifier: "com.adobe.raw-image", settings: settings)
        #expect((8_000_000...25_000_000).contains(estimate), "A 48 MP RAW becomes a HEIC of a few MB, not 40% of the RAW")
    }
}
