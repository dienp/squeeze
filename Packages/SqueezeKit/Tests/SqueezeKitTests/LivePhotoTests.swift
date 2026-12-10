@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import SqueezeKit

@Suite("Live Photos")
struct LivePhotoTests {
    let settings = CompressionSettings.preset(.balanced).photo

    @Test func fixtureIsPaired() async throws {
        let dir = try Fixtures.tempDirectory()
        let live = try await Fixtures.livePhoto(in: dir)
        #expect(LivePhotoPairing.identifier(ofPhoto: live.photo) == live.identifier)
        #expect(await LivePhotoPairing.identifier(ofVideo: live.video) == live.identifier)
    }

    @Test func stillIsCompressedAndStaysPaired() async throws {
        let dir = try Fixtures.tempDirectory()
        let live = try await Fixtures.livePhoto(in: dir)
        let stillBytes = fileSize(live.photo)
        let videoBytes = fileSize(live.video)

        let outcome = try await LivePhotoCompressor().compress(photo: live.photo, pairedVideo: live.video, settings: settings, keepLocation: true, into: dir)
        guard case let .compressed(url, video, inputBytes, outputBytes) = outcome else {
            Issue.record("Expected a compressed copy, got \(outcome)"); return
        }
        #expect(LivePhotoPairing.identifier(ofPhoto: url) == live.identifier, "The new still must keep the pairing")
        #expect(video == live.video, "With location kept, the original video is reused")
        #expect(inputBytes == stillBytes + videoBytes, "Input covers the whole Live Photo")
        #expect(outputBytes == fileSize(url) + videoBytes, "Output counts the video that is kept")
        #expect(fileSize(live.video) == videoBytes, "The video is left untouched")
    }

    @Test func pairingSurvivesJPEGAndResize() async throws {
        let dir = try Fixtures.tempDirectory()
        let live = try await Fixtures.livePhoto(in: dir)
        let small = PhotoSettings(format: .jpeg, quality: 0.6, maxLongEdge: 1000)
        let outcome = try await LivePhotoCompressor().compress(photo: live.photo, pairedVideo: live.video, settings: small, keepLocation: false, into: dir)
        guard case let .compressed(url, video, _, _) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        #expect(LivePhotoPairing.identifier(ofPhoto: url) == live.identifier)
        #expect(await LivePhotoPairing.identifier(ofVideo: video) == live.identifier)
    }

    @Test func locationOffStripsTheVideoWithoutReencoding() async throws {
        let dir = try Fixtures.tempDirectory()
        let live = try await Fixtures.livePhoto(in: dir)
        #expect(try await LivePhotoCompressor.hasLocation(live.video))

        let outcome = try await LivePhotoCompressor().compress(photo: live.photo, pairedVideo: live.video, settings: settings, keepLocation: false, into: dir)
        guard case let .compressed(url, video, _, outputBytes) = outcome else { Issue.record("Expected a copy, got \(outcome)"); return }
        #expect(video != live.video)
        #expect(try await !LivePhotoCompressor.hasLocation(video))
        #expect(await LivePhotoPairing.identifier(ofVideo: video) == live.identifier)
        #expect(outputBytes == fileSize(url) + fileSize(video))

        // Same frames: passthrough keeps the size within a few KB, and the key-frame marker track survives.
        #expect(abs(fileSize(video) - fileSize(live.video)) < 20_000)
        let tracks = try await AVURLAsset(url: video).loadTracks(withMediaType: .metadata)
        #expect(!tracks.isEmpty, "The still-image-time marker track must be kept")
    }

    @Test func mismatchedVideoIsRefused() async throws {
        let dir = try Fixtures.tempDirectory()
        let live = try await Fixtures.livePhoto(videoIdentifier: UUID().uuidString, in: dir)
        await #expect(throws: CompressionError.livePhotoUnpaired) {
            try await LivePhotoCompressor().compress(photo: live.photo, pairedVideo: live.video, settings: settings, keepLocation: true, into: dir)
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".heic") }
        #expect(leftovers.isEmpty)
    }

    @Test func stillWithoutIdentifierIsRefused() async throws {
        let dir = try Fixtures.tempDirectory()
        let photo = try Fixtures.jpeg(width: 1200, height: 900, in: dir)
        let video = try await Fixtures.video(width: 640, height: 480, fps: 30, seconds: 1, liveIdentifier: UUID().uuidString, in: dir)
        await #expect(throws: CompressionError.livePhotoUnpaired) {
            try await LivePhotoCompressor().compress(photo: photo, pairedVideo: video, settings: settings, keepLocation: true, into: dir)
        }
    }

    @Test func estimateAddsTheKeptVideo() {
        let still = SizeEstimator.photo(bytes: 4_000_000, pixelWidth: 4032, pixelHeight: 3024, typeIdentifier: "public.jpeg", settings: settings)
        let live = SizeEstimator.livePhoto(stillBytes: 4_000_000, videoBytes: 2_500_000, pixelWidth: 4032, pixelHeight: 3024, typeIdentifier: "public.jpeg", settings: settings)
        #expect(live == still + 2_500_000)
    }

    @Test func paddedMakerNoteIsCleaned() {
        #expect(LivePhotoPairing.cleaned("ABC-123......") == "ABC-123")
        #expect(LivePhotoPairing.cleaned("....") == nil)
    }
}

@Suite("Unmeasured originals")
struct TypicalSizeTests {
    @Test func photoGuessIsCameraLike() {
        let twelveMP = SizeEstimator.typicalPhotoBytes(pixelWidth: 4032, pixelHeight: 3024, isLivePhoto: false)
        #expect((2_000_000...3_500_000).contains(twelveMP))
        #expect(SizeEstimator.typicalPhotoBytes(pixelWidth: 4032, pixelHeight: 3024, isLivePhoto: true) == twelveMP + 3_000_000)
    }

    @Test func videoGuessFollowsResolution() {
        let minute4K = SizeEstimator.typicalVideoBytes(pixelWidth: 3840, pixelHeight: 2160, duration: 60)
        let minute1080 = SizeEstimator.typicalVideoBytes(pixelWidth: 1920, pixelHeight: 1080, duration: 60)
        #expect((300_000_000...450_000_000).contains(minute4K))
        #expect(minute1080 < minute4K)
    }
}
