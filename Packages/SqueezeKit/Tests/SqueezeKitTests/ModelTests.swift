import Foundation
import Testing
@testable import SqueezeKit

@Suite("Models")
struct ModelTests {
    @Test func presetsRoundTrip() {
        for preset in QualityPreset.allCases {
            #expect(CompressionSettings.preset(preset).matchingPreset == preset)
        }
        var custom = CompressionSettings.preset(.balanced)
        custom.video.codec = .h264
        #expect(custom.matchingPreset == nil)
    }

    @Test func outputDimensionsStayEvenAndKeepAspect() {
        let d = VideoBitrateModel.outputDimensions(width: 3840, height: 2160, resolution: .fullHD)
        #expect(d.width == 1920 && d.height == 1080)
        let portrait = VideoBitrateModel.outputDimensions(width: 2160, height: 3840, resolution: .hd)
        #expect(portrait.width == 720 && portrait.height == 1280)
        let odd = VideoBitrateModel.outputDimensions(width: 1999, height: 1001, resolution: .hd)
        #expect(odd.width % 2 == 0 && odd.height % 2 == 0)
        let small = VideoBitrateModel.outputDimensions(width: 640, height: 360, resolution: .fullHD)
        #expect(small.width == 640 && small.height == 360, "Never upscales")
    }

    @Test func stricterPresetsAimLower() {
        func rate(_ p: QualityPreset) -> Int {
            let s = CompressionSettings.preset(p).video
            let d = VideoBitrateModel.outputDimensions(width: 3840, height: 2160, resolution: s.resolution)
            return VideoBitrateModel.targetBitrate(width: d.width, height: d.height, frameRate: VideoBitrateModel.outputFrameRate(source: 60, settings: s), settings: s, isHDR: false, sourceBitrate: nil)
        }
        #expect(rate(.high) > rate(.balanced))
        #expect(rate(.balanced) > rate(.maxSavings))
    }

    @Test func bitrateNeverExceedsTheSource() {
        let s = CompressionSettings.preset(.high).video
        let r = VideoBitrateModel.targetBitrate(width: 1920, height: 1080, frameRate: 30, settings: s, isHDR: false, sourceBitrate: 2_000_000)
        #expect(r <= 1_700_000)
    }

    @Test func photoEstimatesAreSmallerAndOrdered() {
        func est(_ p: QualityPreset) -> Int64 {
            SizeEstimator.photo(bytes: 4_000_000, pixelWidth: 4032, pixelHeight: 3024, typeIdentifier: "public.jpeg", settings: CompressionSettings.preset(p).photo)
        }
        #expect(est(.high) < 4_000_000)
        #expect(est(.high) > est(.balanced))
        #expect(est(.balanced) > est(.maxSavings))
    }

    @Test func worthKeepingNeedsTenPercent() {
        #expect(isWorthKeeping(input: 1000, output: 900))
        #expect(!isWorthKeeping(input: 1000, output: 901))
    }

    @Test func byteFormatting() {
        #expect(Bytes.format(2_400_000_000) == "2.40 GB")
        #expect(Bytes.format(560_000_000) == "560 MB")
        #expect(Bytes.format(4_200_000) == "4.2 MB")
        #expect(Bytes.format(0) == "0 MB")
        #expect(Bytes.format(1_200) == "1 KB")
        #expect(Bytes.estimate(694_850_000) == "700 MB")
        #expect(Bytes.percentSmaller(before: 2_400_000_000, after: 700_000_000) == 71)
    }

    @Test func defaultPresetsKeepOriginalSizeAndFrameRate() {
        for preset in [QualityPreset.high, .balanced] {
            let settings = CompressionSettings.preset(preset)
            #expect(settings.video.resolution == .original)
            #expect(settings.video.maxFrameRate == nil)
            #expect(settings.photo.maxLongEdge == nil)
        }
    }
}
