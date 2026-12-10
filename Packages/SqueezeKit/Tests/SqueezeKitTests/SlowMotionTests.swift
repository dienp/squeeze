@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import SqueezeKit

@Suite("Slo-mo")
struct SlowMotionTests {
    func frameTimes(_ url: URL) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var times: [Double] = []
        while let buffer = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(buffer) > 0 { times.append(CMSampleBufferGetPresentationTimeStamp(buffer).seconds) }
        }
        return times.sorted()
    }

    @Test func slowPartIsBakedInAtItsOwnSpeed() async throws {
        let dir = try Fixtures.tempDirectory()
        let slomo = try await Fixtures.slowMotion(in: dir)
        let inputBytes = fileSize(slomo.original)

        let outcome = try await VideoCompressor().compress(
            rendering: slomo.composition, original: slomo.original, inputBytes: inputBytes,
            settings: .preset(.balanced), into: dir
        )
        guard case let .compressed(url, input, output) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        #expect(input == inputBytes)
        #expect(output < input)

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 9) < 0.3, "0.5 s + 1 s slowed 8× + 0.5 s plays for 9 s, got \(duration)")
        #expect(try await !asset.loadTracks(withMediaType: .audio).isEmpty, "Sound is kept")

        let times = try await frameTimes(url)
        let normal = times.filter { $0 < 0.45 }
        let slow = times.filter { $0 > 1 && $0 < 8 }
        #expect((20...32).contains(normal.count), "Normal-speed part is capped at 60 fps, got \(normal.count) frames in 0.45 s")
        #expect((200...215).contains(slow.count), "Slow part keeps every captured frame at 30 fps, got \(slow.count) frames in 7 s")
    }

    @Test func renderedCopyNeverExceedsSixtyFPS() async throws {
        let dir = try Fixtures.tempDirectory()
        let slomo = try await Fixtures.slowMotion(seconds: 1, slowFrom: 0.4, slowTo: 0.6, factor: 4, in: dir)
        let outcome = try await VideoCompressor().compress(
            rendering: slomo.composition, original: slomo.original, inputBytes: fileSize(slomo.original),
            settings: .preset(.high), into: dir
        )
        guard case let .compressed(url, _, _) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        let times = try await frameTimes(url)
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        #expect(gaps.allSatisfy { $0 > 1.0 / 60 * 0.9 }, "No two frames closer than 1/60 s")
    }
}
