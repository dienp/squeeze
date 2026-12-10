import AVFoundation
import ImageIO
import SwiftUI
import SqueezeKit

/// Before and after, item by item, at the chosen settings.
struct CompareView: View {
    let items: [MediaItem]
    let settings: CompressionSettings

    @Environment(AppModel.self) private var model
    @State private var index = 0
    @State private var previews: [String: PreviewResult] = [:]
    @State private var failures: [String: String] = [:]

    private var item: MediaItem { items[index] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                stage
                    .frame(maxWidth: .infinity)
                    .aspectRatio(stageAspect, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 16))

                if let preview = previews[item.id] {
                    if let frame = preview.frameLabel {
                        Text(frame).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(preview.compressed == nil ? "Nothing to compare: this one can't get smaller." : "Drag to compare. Pinch to zoom in to 1:1.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text(item.title).font(.headline)
                    Spacer()
                    if items.count > 1 { pager }
                }

                facts
            }
            .padding()
        }
        .navigationTitle("Preview")
        .navigationSubtitle(String(localized: "\(settings.presetName) preset"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: index) { await load(item) }
    }

    private var stageAspect: CGFloat {
        guard item.pixelWidth > 0, item.pixelHeight > 0 else { return 1 }
        return max(min(CGFloat(item.pixelWidth) / CGFloat(item.pixelHeight), 1.8), 0.75)
    }

    @ViewBuilder private var stage: some View {
        if let preview = previews[item.id] {
            if let compressed = preview.compressed {
                SplitCompare(original: preview.original, compressed: compressed, label: preview.accessibilityLabel)
            } else {
                Image(uiImage: preview.original).resizable().scaledToFit()
            }
        } else if let failure = failures[item.id] {
            ContentUnavailableView("No Preview", systemImage: "exclamationmark.triangle", description: Text(failure))
                .background(.background.secondary)
        } else {
            ZStack {
                Thumbnail(id: item.id).blur(radius: 12).opacity(0.6)
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Making a preview…").font(.footnote).foregroundStyle(.secondary)
                }
                .padding()
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
            }
        }
    }

    private var pager: some View {
        HStack(spacing: 4) {
            Button("Previous", systemImage: "chevron.left") { index = (index + items.count - 1) % items.count }
                .labelStyle(.iconOnly)
            Text("\(index + 1) of \(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            Button("Next", systemImage: "chevron.right") { index = (index + 1) % items.count }
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
    }

    private var facts: some View {
        let preview = previews[item.id]
        return VStack(spacing: 0) {
            FactRow(label: "Size", value: preview?.sizeText ?? "…")
            Divider()
            FactRow(label: "Format", value: preview?.formatText ?? "…")
            Divider()
            FactRow(label: "Kept", value: preview?.keptText ?? "…")
        }
        .padding(.horizontal)
        .background(.background.secondary, in: .rect(cornerRadius: 14))
    }

    private struct FactRow: View {
        let label: LocalizedStringResource
        let value: String
        var body: some View {
            LabeledContent { Text(value).multilineTextAlignment(.trailing) } label: { Text(label) }
                .padding(.vertical, 11)
        }
    }

    private func load(_ item: MediaItem) async {
        guard previews[item.id] == nil else { return }
        failures[item.id] = nil
        do {
            let result = try await PreviewMaker.make(item, settings: settings, library: model.library, allowNetwork: model.settings.includeICloud)
            previews[item.id] = result
        } catch is CancellationError {
        } catch {
            failures[item.id] = error.localizedDescription
        }
    }
}

/// Original on the left of the divider, compressed copy on the right.
private struct SplitCompare: View {
    let original: UIImage
    let compressed: UIImage
    let label: String

    @State private var split: CGFloat = 0.5
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack {
                images
                    .scaleEffect(zoom)
                    .offset(offset)
                    .frame(width: width, height: geo.size.height)
                    .clipped()
                    .gesture(magnify(size: geo.size))
                    .simultaneousGesture(pan(size: geo.size))
                    .onTapGesture(count: 2) { withAnimation(.snappy) { resetOrZoom() } }

                divider(width: width, height: geo.size.height)
            }
            .overlay(alignment: .topLeading) { Badge(text: "Original").padding(10) }
            .overlay(alignment: .topTrailing) { Badge(text: "Compressed").padding(10) }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(Text("Divider at \(Int(split * 100)) percent"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: split = min(split + 0.1, 1)
            case .decrement: split = max(split - 0.1, 0)
            @unknown default: break
            }
        }
    }

    private var images: some View {
        ZStack {
            Image(uiImage: original).resizable().scaledToFill()
            Image(uiImage: compressed).resizable().scaledToFill()
                .mask {
                    GeometryReader { geo in
                        Rectangle().frame(width: geo.size.width * (1 - split)).offset(x: geo.size.width * split)
                    }
                }
        }
    }

    private func divider(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(.white).frame(width: 2).shadow(radius: 2)
            Image(systemName: "arrow.left.and.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.black)
                .frame(width: 36, height: 36)
                .background(.white, in: .circle)
                .shadow(radius: 3)
        }
        .frame(width: 44, height: height)
        .contentShape(.rect)
        .position(x: width * split, y: height / 2)
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            split = min(max(value.location.x / width, 0), 1)
        })
    }

    private func magnify(size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in zoom = min(max(baseZoom * value.magnification, 1), 6) }
            .onEnded { _ in
                baseZoom = zoom
                if zoom == 1 { withAnimation(.snappy) { offset = .zero; baseOffset = .zero } }
            }
    }

    private func pan(size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoom > 1 else { return }
                let limitX = size.width * (zoom - 1) / 2, limitY = size.height * (zoom - 1) / 2
                offset = CGSize(
                    width: min(max(baseOffset.width + value.translation.width, -limitX), limitX),
                    height: min(max(baseOffset.height + value.translation.height, -limitY), limitY)
                )
            }
            .onEnded { _ in baseOffset = offset }
    }

    private func resetOrZoom() {
        if zoom > 1 { zoom = 1; baseZoom = 1; offset = .zero; baseOffset = .zero } else { zoom = 3; baseZoom = 3 }
    }
}

nonisolated struct PreviewResult: Sendable {
    let original: UIImage
    /// Nil when no smaller copy is possible.
    let compressed: UIImage?
    let sizeText: String
    let formatText: String
    let keptText: String
    let frameLabel: String?
    var accessibilityLabel: String { "\(sizeText). " + String(localized: "Original on the left of the divider, compressed copy on the right.") }
}

/// Makes a real copy (a whole photo, or a 2-second segment of a video) to compare against.
nonisolated enum PreviewMaker {
    @concurrent static func make(_ item: MediaItem, settings: CompressionSettings, library: PhotoLibrary, allowNetwork: Bool) async throws -> PreviewResult {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return switch item.kind {
        case .photo: try await photo(item, settings: settings, library: library, allowNetwork: allowNetwork, folder: folder)
        case .video: try await video(item, settings: settings, library: library, allowNetwork: allowNetwork, folder: folder)
        }
    }

    private static func photo(_ item: MediaItem, settings: CompressionSettings, library: PhotoLibrary, allowNetwork: Bool, folder: URL) async throws -> PreviewResult {
        let input: URL
        let outcome: CompressionOutcome
        if item.isLivePhoto {
            // Same path as the batch, so the sizes and the 10% rule cover the still and its video.
            let live = try await library.exportLivePhoto(item.id, to: folder, allowNetwork: allowNetwork) { _ in }
            try Task.checkCancellation()
            input = live.photo
            switch try await Work.livePhoto(live.photo, video: live.video, settings: settings, into: folder) {
            case let .compressed(photo, _, inBytes, outBytes): outcome = .compressed(url: photo, inputBytes: inBytes, outputBytes: outBytes)
            case let .skipped(reason, inBytes): outcome = .skipped(reason, inputBytes: inBytes)
            }
        } else {
            input = try await library.exportPhoto(item.id, to: folder, allowNetwork: allowNetwork) { _ in }
            try Task.checkCancellation()
            outcome = item.isAnimated
                ? try await Work.animated(input, settings: settings, into: folder)
                : try await Work.photo(input, settings: settings, into: folder)
        }
        guard let original = downsample(input) else { throw CompressionError.unreadableInput }
        let mp = Double(item.pixelWidth * item.pixelHeight) / 1_000_000
        let mpText = mp >= 10 ? String(format: "%.0f MP", mp) : String(format: "%.1f MP", mp)
        let sourceFormat = formatName(input)
        var kept = [String(localized: "Date"), String(localized: "camera")]
        if settings.keepLocation { kept.insert(String(localized: "place"), at: 1) }
        if item.isLivePhoto { kept.append(String(localized: "Live motion")) }
        if item.isAnimated { kept.append(String(localized: "animation")) }
        switch outcome {
        case .skipped(_, let bytes):
            return PreviewResult(
                original: original, compressed: nil,
                sizeText: String(localized: "No smaller copy possible (\(Bytes.format(bytes)))"),
                formatText: String(localized: "\(sourceFormat), already compact"),
                keptText: String(localized: "Original stays as it is"), frameLabel: nil
            )
        case let .compressed(url, inBytes, outBytes):
            let outMP: String = {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return mpText }
                let m = Double(w * h) / 1_000_000
                return m >= 10 ? String(format: "%.0f MP", m) : String(format: "%.1f MP", m)
            }()
            return PreviewResult(
                original: original, compressed: downsample(url),
                sizeText: "\(Bytes.format(inBytes)) → \(Bytes.format(outBytes)) (−\(Bytes.percentSmaller(before: inBytes, after: outBytes))%)",
                formatText: "\(sourceFormat) → \(formatName(url)), \(outMP)",
                keptText: kept.joined(separator: ", ").capitalizedFirst, frameLabel: nil
            )
        }
    }

    private static func video(_ item: MediaItem, settings: CompressionSettings, library: PhotoLibrary, allowNetwork: Bool, folder: URL) async throws -> PreviewResult {
        let source = try await library.videoFile(item.id, to: folder, allowNetwork: allowNetwork) { _ in }
        try Task.checkCancellation()
        let asset = AVURLAsset(url: source.url)
        let duration = try await asset.load(.duration).seconds
        let at = max(min(duration * 0.4, duration - 2.2), 0)
        let range = CMTimeRange(start: CMTime(seconds: at, preferredTimescale: 600), duration: CMTime(seconds: min(2, duration), preferredTimescale: 600))
        let outcome = try await VideoCompressor().compress(source.url, settings: settings, into: folder, timeRange: range)
        guard case let .compressed(segment, _, _) = outcome else { throw CompressionError.unreadableInput }
        let frameTime = at + min(1, duration / 2)
        let original = try await frame(asset, at: frameTime)
        let compressed = try await frame(AVURLAsset(url: segment), at: frameTime - at)

        let plan = try await VideoCompressor().plan(for: asset, settings: settings.video, inputBytes: item.sourceBytes ?? item.bytes ?? 0)
        let inBytes = item.sourceBytes ?? item.bytes ?? 0
        let estimate = item.estimate(settings) ?? plan.estimatedBytes
        let worth = isWorthKeeping(input: inBytes, output: estimate)
        let sourceCodec = try await codecName(asset)
        let edge = min(plan.width, plan.height)
        let res = edge >= 2160 ? "4K" : edge >= 1080 ? "1080p" : edge >= 720 ? "720p" : "\(edge)p"
        let target = plan.codec == .hevc ? (plan.isHDR ? "HEVC 10-bit" : "HEVC") : "H.264"
        var kept = [String(localized: "Date")]
        if settings.keepLocation { kept.append(String(localized: "place")) }
        if plan.isHDR { kept.append("HDR") }
        kept.append(String(localized: "audio"))
        if item.isSlowMotion { kept.append(String(localized: "slow motion")) }
        return PreviewResult(
            original: original, compressed: worth ? compressed : nil,
            sizeText: worth ? String(localized: "\(Bytes.format(inBytes)) → about \(Bytes.estimate(estimate))") : String(localized: "No smaller copy possible"),
            formatText: "\(sourceCodec) → \(target), \(res)",
            keptText: kept.joined(separator: ", "),
            frameLabel: String(localized: "Frame at \(Words.duration(frameTime))")
        )
    }

    private static func frame(_ asset: AVAsset, at seconds: Double) async throws -> UIImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 2400, height: 2400)
        let image: UIImage = try await withCheckedThrowingContinuation { continuation in
            generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 600)) { image, _, error in
                if let image { continuation.resume(returning: UIImage(cgImage: image)) }
                else { continuation.resume(throwing: error ?? CompressionError.unreadableInput) }
            }
        }
        return image
    }

    private static func codecName(_ asset: AVAsset) async throws -> String {
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await track.load(.formatDescriptions).first else { return "Video" }
        return switch CMFormatDescriptionGetMediaSubType(format) {
        case kCMVideoCodecType_HEVC: "HEVC"
        case kCMVideoCodecType_H264: "H.264"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes4444: "ProRes"
        default: "Video"
        }
    }

    /// Big enough to zoom in, small enough not to hold a 48 MP bitmap in memory.
    private static func downsample(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 3000
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    private static func formatName(_ url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(source) as String? else { return url.pathExtension.uppercased() }
        if type.contains("heic") || type.contains("heif") { return "HEIC" }
        if type.contains("jpeg") { return "JPEG" }
        if type.contains("png") { return "PNG" }
        return url.pathExtension.uppercased()
    }
}

nonisolated private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
