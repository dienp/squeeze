@preconcurrency import AVFoundation
import SwiftUI
import SqueezeKit

/// Compresses a batch one item at a time: get the original, make the copy, add it to Photos.
@Observable
final class BatchRunner: Identifiable {
    enum State: Equatable {
        case waiting
        case downloading(Double)
        case compressing(Double)
        case saving
        case done(input: Int64, output: Int64)
        case skipped(Skip)
        case failed(String)
        /// Was in progress when the person stopped; the copy was discarded.
        case stopped
        /// Never started because the person stopped.
        case notStarted

        var isFinished: Bool {
            switch self {
            case .done, .skipped, .failed, .stopped, .notStarted: true
            default: false
            }
        }

        var isActive: Bool {
            switch self {
            case .downloading, .compressing, .saving: true
            default: false
            }
        }
    }

    enum Skip: Equatable { case alreadySmall, byYou }

    enum Phase: Equatable {
        case running
        case pausedForSpace(needed: Int64)
        case finished
        case stopped
    }

    struct Entry: Identifiable {
        let item: MediaItem
        let estimate: Int64
        var state: State = .waiting
        var id: String { item.id }
        var weight: Double { Double(max(item.replacedBytes ?? 1, 1)) }
    }

    let id = UUID()
    let settings: CompressionSettings
    let removeOriginals: Bool
    let freeAtStart: Int64
    private(set) var entries: [Entry]
    private(set) var phase: Phase = .running
    private(set) var freeNow: Int64
    /// Set when "Try Again" found there still wasn't enough space.
    private(set) var stillShort = false

    private let library: PhotoLibrary
    private let records: RecordStore
    private let network: NetworkStatus
    private let allowICloud: Bool
    private let allowMobileData: Bool
    private let background = BackgroundWork()
    private let workDirectory: URL
    private var task: Task<Void, Never>?
    private var decision: Decision?
    private var mustWaitForSpace = false
    private var startedAt = Date()
    private var itemStartedAt = Date()

    private enum Decision { case tryAgain, skip }

    init(
        items: [MediaItem], settings: CompressionSettings, removeOriginals: Bool,
        library: PhotoLibrary, records: RecordStore, network: NetworkStatus,
        allowICloud: Bool, allowMobileData: Bool
    ) {
        self.entries = items.map { Entry(item: $0, estimate: $0.estimate(settings) ?? $0.bytes ?? 0) }
        self.settings = settings
        self.removeOriginals = removeOriginals
        self.library = library
        self.records = records
        self.network = network
        self.allowICloud = allowICloud
        self.allowMobileData = allowMobileData
        let free = DeviceStorage.freeBytes()
        self.freeAtStart = free
        self.freeNow = free
        self.workDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("Batch-\(id.uuidString)", isDirectory: true)
    }

    // MARK: Control

    var isActive: Bool { phase == .running || isPaused }
    var isPaused: Bool { if case .pausedForSpace = phase { true } else { false } }
    var isOver: Bool { phase == .finished || phase == .stopped }

    func start() {
        guard task == nil else { return }
        startedAt = Date()
        background.onExpire = { [weak self] in self?.stop() }
        background.begin(title: String(localized: "Compressing"), subtitle: positionText)
        task = Task { await run() }
    }

    /// Stops after discarding the item in progress. Finished copies stay in Photos.
    func stop() {
        task?.cancel()
    }

    func tryAgain() { decision = .tryAgain }
    func skipCurrent() { decision = .skip }

    /// Puts a failed item back in the queue.
    func retry(_ id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }), case .failed = entries[i].state else { return }
        entries[i].state = .waiting
        if task == nil {
            phase = .running
            background.begin(title: String(localized: "Compressing"), subtitle: positionText)
            task = Task { await run() }
        }
    }

    // MARK: Figures for the screens

    var currentIndex: Int? { entries.firstIndex { $0.state.isActive } ?? entries.firstIndex { $0.state == .waiting } }

    var positionText: String {
        let n = (currentIndex ?? entries.count - 1) + 1
        return String(localized: "Item \(n) of \(entries.count)")
    }

    var fraction: Double {
        let total = entries.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return 0 }
        let done = entries.reduce(0.0) { sum, entry in
            let part: Double = switch entry.state {
            case .waiting: 0
            case let .downloading(p): 0.1 * p
            case let .compressing(p): 0.1 + 0.85 * p
            case .saving: 0.97
            default: 1
            }
            return sum + part * entry.weight
        }
        return min(done / total, 1)
    }

    var completed: [Entry] { entries.filter { if case .done = $0.state { true } else { false } } }
    var skipped: [Entry] { entries.filter { if case .skipped = $0.state { true } else { false } } }
    var failed: [Entry] { entries.filter { if case .failed = $0.state { true } else { false } } }

    var inputBytes: Int64 { completed.reduce(0) { if case let .done(i, _) = $1.state { $0 + i } else { $0 } } }
    var outputBytes: Int64 { completed.reduce(0) { if case let .done(_, o) = $1.state { $0 + o } else { $0 } } }
    var savedBytes: Int64 { max(inputBytes - outputBytes, 0) }

    var attentionCount: Int { failed.count + (isPaused ? 1 : 0) }

    var timeLeft: TimeInterval? {
        let elapsed = Date().timeIntervalSince(startedAt)
        let f = fraction
        guard elapsed > 4, f > 0.02, f < 1 else { return nil }
        return elapsed / f * (1 - f)
    }

    /// Time left for the item in progress, from how fast it has gone so far.
    func itemTimeLeft(_ progress: Double) -> TimeInterval? {
        let elapsed = Date().timeIntervalSince(itemStartedAt)
        guard elapsed > 3, progress > 0.03, progress < 1 else { return nil }
        return elapsed / progress * (1 - progress)
    }

    // MARK: The loop

    private func run() async {
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        while !Task.isCancelled, let i = entries.firstIndex(where: { $0.state == .waiting }) {
            await process(i)
            updateBackground()
        }
        if Task.isCancelled {
            for i in entries.indices where entries[i].state == .waiting { entries[i].state = .notStarted }
            phase = .stopped
        } else {
            phase = .finished
        }
        try? FileManager.default.removeItem(at: workDirectory)
        freeNow = DeviceStorage.freeBytes()
        background.end(success: !Task.isCancelled)
        task = nil
    }

    private func process(_ i: Int) async {
        let item = entries[i].item
        // Room for the copy, plus the original's file for photos (videos are read in place).
        let needed = entries[i].estimate + (item.isVideo ? 0 : (item.replacedBytes ?? 0)) + 100_000_000
        guard await waitForSpace(needed) else {
            entries[i].state = Task.isCancelled ? .notStarted : .skipped(.byYou)
            return
        }

        let folder = workDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #if DEBUG
        defer { print("Squeeze item: \(item.title) [\(item.typeIdentifier ?? "?")] → \(entries[i].state)") }
        #endif
        let allowNetwork = allowICloud && (allowMobileData || !network.isExpensive)

        do {
            entries[i].state = .downloading(0)
            itemStartedAt = Date()
            let outcome: CompressionOutcome
            var pairedVideo: URL?
            switch item.kind {
            case .photo where item.isLivePhoto:
                let input = try await library.exportLivePhoto(item.id, to: folder, allowNetwork: allowNetwork, progress: reporter(i, download: true))
                entries[i].state = .compressing(0.3)
                switch try await Work.livePhoto(input.photo, video: input.video, settings: settings, into: folder) {
                case let .compressed(photo, video, inputBytes, outputBytes):
                    pairedVideo = video
                    outcome = .compressed(url: photo, inputBytes: inputBytes, outputBytes: outputBytes)
                case let .skipped(reason, inputBytes):
                    outcome = .skipped(reason, inputBytes: inputBytes)
                }
            case .photo where item.isAnimated:
                let input = try await library.exportPhoto(item.id, to: folder, allowNetwork: allowNetwork, progress: reporter(i, download: true))
                entries[i].state = .compressing(0.3)
                outcome = try await Work.animated(input, settings: settings, into: folder)
            case .photo:
                let input = try await library.exportPhoto(item.id, to: folder, allowNetwork: allowNetwork, progress: reporter(i, download: true))
                entries[i].state = .compressing(0.3)
                outcome = try await Work.photo(input, settings: settings, into: folder)
            case .video where item.isSlowMotion:
                itemStartedAt = Date()
                outcome = try await Work.slowMotion(
                    item.id, library: library, allowNetwork: allowNetwork, inputBytes: item.replacedBytes ?? 0,
                    settings: settings, into: folder,
                    downloading: reporter(i, download: true), compressing: reporter(i, download: false)
                )
            case .video:
                let input = try await library.videoFile(item.id, to: folder, allowNetwork: allowNetwork, progress: reporter(i, download: true))
                entries[i].state = .compressing(0)
                itemStartedAt = Date()
                outcome = try await VideoCompressor().compress(input.url, settings: settings, into: folder, progress: reporter(i, download: false))
            }
            try Task.checkCancellation()

            switch outcome {
            case .skipped:
                entries[i].state = .skipped(.alreadySmall)
            case let .compressed(url, input, output):
                entries[i].state = .saving
                let copyID = try await library.saveCopy(of: item.id, file: url, pairedVideo: pairedVideo, kind: item.kind, keepLocation: settings.keepLocation)
                // Removing the original frees all of its resources; a guessed size gives way to the real one.
                let freed = item.isSizeEstimate ? input : (item.bytes ?? input)
                records.add(CopyRecord(
                    originalID: item.id, copyID: copyID, kind: item.kind,
                    inputBytes: freed, outputBytes: output, date: .now, originalRemoved: false
                ))
                entries[i].state = .done(input: freed, output: output)
            }
        } catch is CancellationError {
            entries[i].state = .stopped
        } catch where Task.isCancelled {
            entries[i].state = .stopped
        } catch where Self.isOutOfSpace(error) {
            entries[i].state = .waiting
            mustWaitForSpace = true
        } catch {
            entries[i].state = .failed(error.localizedDescription)
        }
    }

    /// Progress callback for an item, from any thread.
    private func reporter(_ i: Int, download: Bool) -> @Sendable (Double) -> Void {
        { [weak self] value in
            Task { @MainActor in
                guard let self, !self.entries[i].state.isFinished else { return }
                self.entries[i].state = download ? .downloading(value) : .compressing(value)
                self.updateBackground()
            }
        }
    }

    /// Returns true once there's room, false if the person skipped this item or stopped.
    private func waitForSpace(_ needed: Int64) async -> Bool {
        freeNow = DeviceStorage.freeBytes()
        if freeNow >= needed, !mustWaitForSpace { return true }
        phase = .pausedForSpace(needed: needed)
        decision = nil
        stillShort = false
        background.update(fraction: fraction, title: String(localized: "Paused"), subtitle: String(localized: "Not enough free space"))
        defer {
            if !Task.isCancelled { phase = .running }
            mustWaitForSpace = false
            stillShort = false
        }
        let freeAtPause = freeNow
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            freeNow = DeviceStorage.freeBytes()
            switch decision {
            case .skip:
                return false
            case .tryAgain:
                decision = nil
                if freeNow >= needed { return true }
                stillShort = true
            case nil:
                // Starts again by itself once space was made.
                if freeNow >= needed, !mustWaitForSpace || freeNow > freeAtPause + 200_000_000 { return true }
            }
        }
        return false
    }

    private func updateBackground() {
        let title = isPaused ? String(localized: "Paused") : String(localized: "Compressing")
        let saved = Bytes.format(savedBytes)
        background.update(fraction: fraction, title: title, subtitle: String(localized: "\(positionText) · \(saved) smaller so far"))
    }

    private static func isOutOfSpace(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == AVFoundationErrorDomain, ns.code == AVError.diskFull.rawValue { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isOutOfSpace(underlying) }
        return false
    }
}

/// CPU work kept off the main actor.
nonisolated enum Work {
    @concurrent static func photo(_ input: URL, settings: CompressionSettings, into directory: URL) async throws -> CompressionOutcome {
        try PhotoCompressor().compress(input, settings: settings.photo, keepLocation: settings.keepLocation, into: directory)
    }

    @concurrent static func animated(_ input: URL, settings: CompressionSettings, into directory: URL) async throws -> CompressionOutcome {
        try AnimatedImageCompressor().compress(input, settings: settings.photo, into: directory)
    }

    /// Fetches the slo-mo as Photos plays it and renders it, all off the main actor so the
    /// composition never crosses actors.
    @concurrent static func slowMotion(
        _ id: String, library: PhotoLibrary, allowNetwork: Bool, inputBytes: Int64,
        settings: CompressionSettings, into directory: URL,
        downloading: @escaping @Sendable (Double) -> Void, compressing: @escaping @Sendable (Double) -> Void
    ) async throws -> CompressionOutcome {
        let source = try await library.slowMotionVideo(id, allowNetwork: allowNetwork, progress: downloading)
        compressing(0)
        return try await VideoCompressor().compress(
            rendering: source.asset, audioMix: source.audioMix, original: source.original,
            inputBytes: inputBytes, settings: settings, into: directory, progress: compressing
        )
    }

    @concurrent static func livePhoto(_ photo: URL, video: URL, settings: CompressionSettings, into directory: URL) async throws -> LivePhotoOutcome {
        try await LivePhotoCompressor().compress(photo: photo, pairedVideo: video, settings: settings.photo, keepLocation: settings.keepLocation, into: directory)
    }
}
