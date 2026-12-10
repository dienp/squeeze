@preconcurrency import AVFoundation
import CoreMedia
import VideoToolbox

/// What the encoder will do with one video.
public struct VideoPlan: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var frameRate: Double
    /// The rate frames arrive at; above `frameRate`, frames are dropped evenly.
    public var sourceFrameRate: Double
    public var bitrate: Int
    public var codec: VideoCodec
    public var isHDR: Bool
    public var durationSeconds: Double
    public var estimatedBytes: Int64
}

/// Re-encodes videos with AVAssetReader → AVAssetWriter on the hardware encoder.
///
/// HDR (HLG or PQ) sources stay HDR as 10-bit HEVC with their colour tags. Audio is passed
/// through untouched. Creation date, location and camera metadata are copied unless
/// location is turned off.
public struct VideoCompressor: Sendable {
    public init() {}

    static let audioBitrateGuess = 192_000.0

    /// - Parameter sourceFrameRate: the capture rate, when the asset can't say (a composition).
    public func plan(for asset: AVAsset, settings: VideoSettings, inputBytes: Int64, timeRange: CMTimeRange? = nil, sourceFrameRate: Double? = nil) async throws -> VideoPlan {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CompressionError.noVideoTrack }
        let (naturalSize, nominalRate, formats) = try await track.load(.naturalSize, .nominalFrameRate, .formatDescriptions)
        let duration: Double
        if let timeRange {
            duration = timeRange.duration.seconds
        } else {
            duration = try await asset.load(.duration).seconds
        }
        let isHDR = formats.first.map(Self.isHDR) ?? false
        let codec: VideoCodec = isHDR ? .hevc : settings.codec
        let dims = VideoBitrateModel.outputDimensions(
            width: Int(naturalSize.width.rounded()), height: Int(naturalSize.height.rounded()), resolution: settings.resolution
        )
        let sourceRate = sourceFrameRate ?? (Double(nominalRate) > 0 ? Double(nominalRate) : 30)
        let fps = VideoBitrateModel.outputFrameRate(source: sourceRate, settings: settings)
        let sourceBitrate = duration > 0 && timeRange == nil ? Double(inputBytes) * 8 / duration : nil
        var effective = settings
        effective.codec = codec
        let bitrate = VideoBitrateModel.targetBitrate(
            width: dims.width, height: dims.height, frameRate: fps, settings: effective, isHDR: isHDR, sourceBitrate: sourceBitrate
        )
        let estimate = Int64((Double(bitrate) + Self.audioBitrateGuess) * max(duration, 0) / 8)
        return VideoPlan(
            width: dims.width, height: dims.height, frameRate: fps, sourceFrameRate: sourceRate, bitrate: bitrate,
            codec: codec, isHDR: isHDR, durationSeconds: duration, estimatedBytes: estimate
        )
    }

    /// Compresses the video at `input` into a new folder inside `directory`.
    /// The returned URL's parent folder belongs to the caller; remove it when done with the copy.
    ///
    /// - Parameters:
    ///   - timeRange: encode only this part (used for quick previews). Previews are never skipped.
    ///   - progress: called with 0...1 as frames are written, from a background queue.
    public func compress(
        _ input: URL,
        settings: CompressionSettings,
        into directory: URL,
        timeRange: CMTimeRange? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> CompressionOutcome {
        let asset = AVURLAsset(url: input)
        let metadata = try await asset.load(.metadata)
        return try await transcode(
            asset, inputBytes: fileSize(input), metadata: metadata, audioMix: nil, settings: settings,
            name: input.deletingPathExtension().lastPathComponent, into: directory, timeRange: timeRange, progress: progress
        )
    }

    /// Fastest frame rate a rendered slo-mo keeps. Its slow part plays at the capture rate divided
    /// by the slow-down (240 fps slowed 8× is 30 fps), so more only adds frames to the normal-speed parts.
    public static let renderedFrameRateCap = 60

    /// Renders a time-remapped composition, such as a slo-mo video as Photos plays it, into an
    /// ordinary video at its own speed: the slow part is slowed for good.
    ///
    /// - Parameters:
    ///   - composition: what Photos returns for the video's current version.
    ///   - audioMix: the mix Photos returned with it, if any.
    ///   - original: the recorded file, for its metadata (date, camera, place).
    ///   - inputBytes: what the copy replaces, for the 10% rule.
    public func compress(
        rendering composition: AVAsset,
        audioMix: AVAudioMix? = nil,
        original: URL?,
        inputBytes: Int64,
        settings: CompressionSettings,
        into directory: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> CompressionOutcome {
        var rendered = settings
        rendered.video.maxFrameRate = min(settings.video.maxFrameRate ?? Self.renderedFrameRateCap, Self.renderedFrameRateCap)
        var metadata: [AVMetadataItem] = []
        var captureRate = 240.0
        if let original {
            let recorded = AVURLAsset(url: original)
            metadata = try await recorded.load(.metadata)
            if let rate = try await recorded.loadTracks(withMediaType: .video).first?.load(.nominalFrameRate), rate > 0 { captureRate = Double(rate) }
        }
        return try await transcode(
            composition, inputBytes: inputBytes, metadata: metadata, audioMix: audioMix, rendersAudio: true, sourceFrameRate: captureRate, settings: rendered,
            name: original?.deletingPathExtension().lastPathComponent ?? "video", into: directory, timeRange: nil, progress: progress
        )
    }

    private func transcode(
        _ asset: AVAsset,
        inputBytes: Int64,
        metadata: [AVMetadataItem],
        audioMix: AVAudioMix?,
        rendersAudio: Bool = false,
        sourceFrameRate: Double? = nil,
        settings: CompressionSettings,
        name: String,
        into directory: URL,
        timeRange: CMTimeRange?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> CompressionOutcome {
        let plan = try await plan(for: asset, settings: settings.video, inputBytes: inputBytes, timeRange: timeRange, sourceFrameRate: sourceFrameRate)

        // Don't spend minutes encoding something that can't win.
        if timeRange == nil, !isWorthKeeping(input: inputBytes, output: plan.estimatedBytes) {
            return .skipped(.alreadyOptimal, inputBytes: inputBytes)
        }

        // Each encode gets its own folder: AVAssetWriter keeps a temporary file next to its
        // output and removes it asynchronously after a cancel, so the whole folder goes on failure.
        let work = directory.appendingPathComponent("encode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let output = work.appendingPathComponent(name).appendingPathExtension("mov")
        do {
            let session = try await TranscodeSession(
                asset: asset, metadata: settings.keepLocation ? metadata : metadata.filter(MetadataFilter.isNotLocation),
                audioMix: audioMix, rendersAudio: rendersAudio, output: output, plan: plan,
                timeRange: timeRange, progress: progress
            )
            try await withTaskCancellationHandler {
                try await session.run()
            } onCancel: {
                session.cancel()
            }
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }

        let outputBytes = fileSize(output)
        if timeRange == nil, !isWorthKeeping(input: inputBytes, output: outputBytes) {
            try? FileManager.default.removeItem(at: work)
            return .skipped(.alreadyOptimal, inputBytes: inputBytes)
        }
        return .compressed(url: output, inputBytes: inputBytes, outputBytes: outputBytes)
    }

    static func isHDR(_ format: CMFormatDescription) -> Bool {
        guard let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String else {
            return false
        }
        return transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            || transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    static func colorProperties(_ format: CMFormatDescription?, isHDR: Bool) -> [String: String] {
        func value(_ key: CFString) -> String? {
            format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) as? String }
        }
        if let primaries = value(kCMFormatDescriptionExtension_ColorPrimaries),
           let transfer = value(kCMFormatDescriptionExtension_TransferFunction),
           let matrix = value(kCMFormatDescriptionExtension_YCbCrMatrix) {
            return [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix]
        }
        if isHDR {
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
        }
        return [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]
    }
}

/// One reader → writer run. All mutable state is touched only on each track's own serial queue,
/// or under `lock`.
private final class TranscodeSession: @unchecked Sendable {
    /// Each lane's reader output and writer input are used only on the lane's own queue.
    struct Lane: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let isVideo: Bool
        let queue: DispatchQueue
    }

    let reader: AVAssetReader
    let writer: AVAssetWriter
    let lanes: [Lane]
    let start: CMTime
    let duration: Double
    let minFrameInterval: Double?
    let progress: @Sendable (Double) -> Void

    private let lock = NSLock()
    private var cancelled = false
    private var finishers: [LaneFinish] = []
    private var lastKeptVideoTime = -Double.infinity
    private var lastReported = -1.0

    init(
        asset: AVAsset,
        metadata: [AVMetadataItem],
        audioMix: AVAudioMix?,
        rendersAudio: Bool,
        output: URL,
        plan: VideoPlan,
        timeRange: CMTimeRange?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw CompressionError.noVideoTrack }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let (transform, formats) = try await videoTrack.load(.preferredTransform, .formatDescriptions)
        let assetDuration = try await asset.load(.duration)

        reader = try AVAssetReader(asset: asset)
        writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true
        writer.metadata = metadata

        let range = timeRange ?? CMTimeRange(start: .zero, duration: assetDuration)
        if timeRange != nil { reader.timeRange = range }
        start = range.start
        duration = max(range.duration.seconds, 0.001)
        self.progress = progress

        minFrameInterval = plan.frameRate + 0.5 < plan.sourceFrameRate ? 1 / plan.frameRate : nil

        // Video lane.
        let pixelFormat = plan.isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat])
        videoOut.alwaysCopiesSampleData = false

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.bitrate,
            AVVideoExpectedSourceFrameRateKey: plan.frameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            AVVideoAllowFrameReorderingKey: true
        ]
        switch plan.codec {
        case .hevc:
            compression[AVVideoProfileLevelKey] = plan.isHDR
                ? kVTProfileLevel_HEVC_Main10_AutoLevel as String
                : kVTProfileLevel_HEVC_Main_AutoLevel as String
            if plan.isHDR {
                compression[kVTCompressionPropertyKey_HDRMetadataInsertionMode as String] = kVTHDRMetadataInsertionMode_Auto as String
            }
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: plan.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoColorPropertiesKey: VideoCompressor.colorProperties(formats.first, isHDR: plan.isHDR),
            AVVideoCompressionPropertiesKey: compression
        ]
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw CompressionError.encoderUnavailable(plan.codec == .hevc ? "HEVC" : "H.264")
        }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoIn.transform = transform
        videoIn.expectsMediaDataInRealTime = false

        guard reader.canAdd(videoOut), writer.canAdd(videoIn) else { throw CompressionError.writeFailed("The video track couldn't be set up.") }
        reader.add(videoOut)
        writer.add(videoIn)
        var lanes = [Lane(output: videoOut, input: videoIn, isVideo: true, queue: DispatchQueue(label: "squeeze.video"))]

        if rendersAudio {
            // Time-remapped audio can't be passed through: mix it down, stretched to the new
            // timing with its pitch kept, and encode it as AAC.
            if !audioTracks.isEmpty {
                let mixOut = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
                mixOut.audioMix = audioMix
                mixOut.audioTimePitchAlgorithm = .spectral
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 160_000
                ])
                input.expectsMediaDataInRealTime = false
                if reader.canAdd(mixOut), writer.canAdd(input) {
                    reader.add(mixOut)
                    writer.add(input)
                    lanes.append(Lane(output: mixOut, input: input, isVideo: false, queue: DispatchQueue(label: "squeeze.audio.mix")))
                }
            }
        } else {
            // Audio lanes, passed through as they are.
            for (index, track) in audioTracks.enumerated() {
                let hint = try await track.load(.formatDescriptions).first
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
                input.expectsMediaDataInRealTime = false
                if reader.canAdd(out), writer.canAdd(input) {
                    reader.add(out)
                    writer.add(input)
                    lanes.append(Lane(output: out, input: input, isVideo: false, queue: DispatchQueue(label: "squeeze.audio.\(index)")))
                }
            }
        }
        self.lanes = lanes
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    /// Stops reading and writing. Once the writer is cancelled it stops asking for data,
    /// so every lane still waiting is released here.
    func cancel() {
        let waiting = lock.withLock { cancelled = true; return finishers }
        reader.cancelReading()
        writer.cancelWriting()
        waiting.forEach { $0.run() }
    }

    func run() async throws {
        guard writer.startWriting() else { throw writer.error ?? CompressionError.writeFailed("The writer didn't start.") }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? CompressionError.unreadableInput
        }
        writer.startSession(atSourceTime: start)

        await withTaskGroup(of: Void.self) { group in
            for index in lanes.indices {
                group.addTask { [self] in await pump(lanes[index]) }
            }
        }

        if isCancelled || Task.isCancelled {
            writer.cancelWriting()
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? CompressionError.unreadableInput
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? CompressionError.writeFailed("The writer stopped early.")
        }
        progress(1)
    }

    private func pump(_ lane: Lane) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finish = LaneFinish(continuation)
            lock.withLock { finishers.append(finish) }
            if isCancelled { finish.run(); return }
            lane.input.requestMediaDataWhenReady(on: lane.queue) {
                guard !finish.isDone else { return }
                while lane.input.isReadyForMoreMediaData {
                    guard !self.isCancelled, let buffer = lane.output.copyNextSampleBuffer() else {
                        if !self.isCancelled { lane.input.markAsFinished() }
                        finish.run()
                        return
                    }
                    if lane.isVideo {
                        let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                        if self.shouldDrop(time) { continue }
                        self.report(time)
                    }
                    if !lane.input.append(buffer) {
                        self.reader.cancelReading()
                        finish.run()
                        return
                    }
                }
            }
        }
    }

    /// Frame-rate cap: keep a frame only if enough time has passed since the last kept one.
    /// Only called on the video lane's queue.
    private func shouldDrop(_ time: Double) -> Bool {
        guard let interval = minFrameInterval else { return false }
        if time - lastKeptVideoTime < interval * 0.95 { return true }
        lastKeptVideoTime = time
        return false
    }

    private func report(_ time: Double) {
        let fraction = min(max((time - start.seconds) / duration, 0), 0.999)
        if fraction - lastReported >= 0.005 {
            lastReported = fraction
            progress(fraction)
        }
    }
}

/// Resumes a lane's continuation exactly once, from whichever side gets there first:
/// the lane running out of samples, or a cancel.
private final class LaneFinish: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    var isDone: Bool { lock.withLock { continuation == nil } }

    func run() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}
