@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import SqueezeKit

@Suite("Videos", .serialized)
struct VideoCompressorTests {
    let compressor = VideoCompressor()

    struct Facts {
        var width: Int, height: Int, fps: Double, seconds: Double, codec: FourCharCode
    }

    func facts(_ url: URL) async throws -> Facts {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (size, fps, formats) = try await track.load(.naturalSize, .nominalFrameRate, .formatDescriptions)
        let duration = try await asset.load(.duration).seconds
        return Facts(
            width: Int(size.width), height: Int(size.height), fps: Double(fps), seconds: duration,
            codec: CMFormatDescriptionGetMediaSubType(try #require(formats.first))
        )
    }

    @Test func balancedMakesASmallerHEVCAtTheSameSizeAndLength() async throws {
        let dir = try Fixtures.tempDirectory()
        let input = try await Fixtures.video(width: 1280, height: 720, fps: 30, seconds: 2, in: dir)
        let progress = ProgressLog()
        let outcome = try await compressor.compress(input, settings: .preset(.balanced), into: dir) { progress.add($0) }
        guard case let .compressed(url, inputBytes, outputBytes) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        #expect(outputBytes <= inputBytes * 9 / 10)
        let out = try await facts(url)
        #expect(out.codec == kCMVideoCodecType_HEVC)
        #expect(out.width == 1280 && out.height == 720)
        #expect(abs(out.seconds - 2) < 0.1)
        #expect(progress.values.last == 1)
        #expect(progress.values == progress.values.sorted(), "Progress only moves forward")
    }

    @Test func maxSavingsCapsResolutionAndFrameRate() async throws {
        let dir = try Fixtures.tempDirectory()
        let input = try await Fixtures.video(width: 2560, height: 1440, fps: 60, seconds: 1, bitrate: 40_000_000, in: dir)
        let outcome = try await compressor.compress(input, settings: .preset(.maxSavings), into: dir)
        guard case let .compressed(url, _, _) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        let out = try await facts(url)
        #expect(out.width == 1920 && out.height == 1080)
        #expect(abs(out.fps - 30) < 1.5, "Got \(out.fps) fps")
        #expect(abs(out.seconds - 1) < 0.1)
    }

    @Test func h264OutputWorks() async throws {
        let dir = try Fixtures.tempDirectory()
        let input = try await Fixtures.video(width: 1280, height: 720, fps: 30, seconds: 1, in: dir)
        var settings = CompressionSettings.preset(.balanced)
        settings.video.codec = .h264
        guard case let .compressed(url, _, _) = try await compressor.compress(input, settings: settings, into: dir) else {
            Issue.record("Expected a copy"); return
        }
        #expect(try await facts(url).codec == kCMVideoCodecType_H264)
    }

    @Test func previewEncodesOnlyTheRequestedSegment() async throws {
        let dir = try Fixtures.tempDirectory()
        let input = try await Fixtures.video(width: 1280, height: 720, fps: 30, seconds: 3, in: dir)
        let range = CMTimeRange(start: CMTime(seconds: 1, preferredTimescale: 600), duration: CMTime(seconds: 1, preferredTimescale: 600))
        guard case let .compressed(url, _, _) = try await compressor.compress(input, settings: .preset(.balanced), into: dir, timeRange: range) else {
            Issue.record("Expected a preview"); return
        }
        #expect(abs(try await facts(url).seconds - 1) < 0.1)
    }

    @Test func lowBitrateVideosAreSkippedWithoutEncoding() async throws {
        let dir = try Fixtures.tempDirectory()
        // A flat, already tiny video: nothing Balanced could do would save 10%.
        let input = try await Fixtures.video(width: 640, height: 360, fps: 30, seconds: 2, bitrate: 300_000, grain: false, in: dir)
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).count
        let outcome = try await compressor.compress(input, settings: .preset(.balanced), into: dir)
        guard case .skipped(.alreadyOptimal, _) = outcome else { Issue.record("Expected a skip, got \(outcome)"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == before)
    }

    @Test func cancellingStopsAndCleansUp() async throws {
        let dir = try Fixtures.tempDirectory()
        let input = try await Fixtures.video(width: 1920, height: 1080, fps: 30, seconds: 4, in: dir)
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).count
        let task = Task { try await compressor.compress(input, settings: .preset(.high), into: dir) }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let after = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(after.count == before, "Left behind: \(after)")
    }

    @Test func planMatchesTheEstimator() async throws {
        let dir = try Fixtures.tempDirectory()
        let input = try await Fixtures.video(width: 1280, height: 720, fps: 30, seconds: 2, in: dir)
        let bytes = fileSize(input)
        let plan = try await compressor.plan(for: AVURLAsset(url: input), settings: CompressionSettings.preset(.balanced).video, inputBytes: bytes)
        let estimate = SizeEstimator.video(bytes: bytes, duration: 2, pixelWidth: 1280, pixelHeight: 720, frameRate: 30, settings: CompressionSettings.preset(.balanced).video)
        #expect(abs(Double(plan.estimatedBytes - estimate)) / Double(estimate) < 0.02)
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []
    func add(_ value: Double) { lock.withLock { storage.append(value) } }
    var values: [Double] { lock.withLock { storage } }
}
