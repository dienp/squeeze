import Photos
import SwiftUI
import SqueezeKit

/// App state: access, the measured library, the selection and the running batch.
@Observable
final class AppModel {
    enum Access { case checking, notDetermined, denied, limited, full }

    enum Filter: String, CaseIterable, Identifiable {
        case all, videos, photos
        var id: String { rawValue }
        var label: LocalizedStringResource {
            switch self {
            case .all: "All"
            case .videos: "Videos"
            case .photos: "Photos"
            }
        }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case largest, newest, oldest
        var id: String { rawValue }
        var label: LocalizedStringResource {
            switch self {
            case .largest: "Largest first"
            case .newest: "Newest first"
            case .oldest: "Oldest first"
            }
        }
    }

    private(set) var access: Access = .checking
    private(set) var items: [MediaItem] = [] { didSet { reindex() } }
    private(set) var isLoading = false
    private(set) var measuredCount = 0
    private(set) var freeBytes: Int64 = DeviceStorage.freeBytes()

    var filter: Filter = .all
    var sort: Sort = .largest
    var selection: Set<String> = []

    /// The batch being compressed, shown full screen while set.
    var batch: BatchRunner?

    let settings = AppSettings()
    let records = RecordStore()
    let network = NetworkStatus()
    let library = PhotoLibrary()

    private var index: [String: Int] = [:]
    private var sizeCache: [String: PhotoLibrary.Measurement] = [:]
    private var observer: LibraryObserver?
    private var loadTask: Task<Void, Never>?
    private var changeTask: Task<Void, Never>?

    // MARK: Access

    func start() async {
        refreshAccess()
        #if DEBUG
        if access == .full { await DebugImport.run() }
        if access != .checking {
            print("Squeeze sizes: \(ResourceSize.usesPhotosMetadata ? "Photos metadata" : "documented calls only")")
        }
        #endif
        if access == .full || access == .limited { reload() }
    }

    func refreshAccess() {
        let old = access
        access = switch PhotoLibrary.status {
        case .notDetermined: .notDetermined
        case .authorized: .full
        case .limited: .limited
        default: .denied
        }
        if old != access, old != .checking, access == .full || access == .limited { reload() }
    }

    func requestAccess() async {
        _ = await PhotoLibrary.requestAccess()
        refreshAccess()
        if access == .full || access == .limited { reload() }
    }

    // MARK: Loading

    func reload() {
        if observer == nil {
            observer = LibraryObserver { [weak self] in self?.libraryChanged() }
        }
        loadTask?.cancel()
        loadTask = Task { await load() }
    }

    func refreshFreeSpace() { freeBytes = DeviceStorage.freeBytes() }

    private func libraryChanged() {
        // Saving copies changes the library on every item; catch up once the batch is over.
        guard batch == nil || batch?.isActive == false else { return }
        changeTask?.cancel()
        changeTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            reload()
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        refreshFreeSpace()

        // Reconcile records with what is still in the library.
        let known = records.records.flatMap { [$0.originalID, $0.copyID] }
        let existing = await library.existing(known)
        records.markRemoved(originals: Set(records.records.map(\.originalID)).subtracting(existing))
        records.dropCopies(notIn: existing)

        var fetched = await library.fetchAll()
        guard !Task.isCancelled else { return }
        let copies = records.copyIDs
        let originals = records.originalIDs
        for i in fetched.indices {
            fetched[i].isSqueezedCopy = copies.contains(fetched[i].id)
            fetched[i].hasCopy = originals.contains(fetched[i].id)
            if let m = sizeCache[fetched[i].id] { apply(m, to: &fetched[i]) }
        }
        items = fetched
        selection = selection.intersection(index.keys)
        measuredCount = items.count { $0.bytes != nil }

        // Measure what's new. Videos first: that's where the space is.
        let pending = items.filter { $0.bytes == nil }.sorted { $0.isVideo && !$1.isVideo }.map(\.id)
        for start in stride(from: 0, to: pending.count, by: 250) {
            guard !Task.isCancelled else { return }
            let chunk = Array(pending[start..<min(start + 250, pending.count)])
            let measured = await library.measure(chunk)
            guard !Task.isCancelled else { return }
            sizeCache.merge(measured) { $1 }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "SqueezeLogSizes") {
                for (id, m) in measured.sorted(by: { $0.key < $1.key }) {
                    print("size \(id.prefix(8)) total=\(m.total) source=\(m.source) paired=\(m.pairedVideo) estimate=\(m.isEstimate)")
                }
            }
            #endif
            var updated = items
            for (id, m) in measured {
                if let i = index[id] { apply(m, to: &updated[i]) }
            }
            items = updated
            measuredCount += measured.count
        }
    }

    private func apply(_ m: PhotoLibrary.Measurement, to item: inout MediaItem) {
        item.bytes = m.total
        item.sourceBytes = m.source
        item.pairedVideoBytes = item.isLivePhoto ? m.pairedVideo : 0
        item.isSizeEstimate = m.isEstimate
        item.typeIdentifier = m.typeIdentifier
        if m.isRAW, item.unsupported == nil { item.unsupported = .raw }
    }

    private func reindex() {
        index = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
    }

    func item(_ id: String) -> MediaItem? { index[id].map { items[$0] } }

    var isMeasuring: Bool { isLoading && measuredCount < items.count }

    // MARK: What the Library shows

    var visibleItems: [MediaItem] {
        let filtered = items.filter {
            switch filter {
            case .all: true
            case .videos: $0.isVideo
            case .photos: !$0.isVideo
            }
        }
        switch sort {
        case .largest: return filtered.sorted { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
        case .newest: return filtered.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
        case .oldest: return filtered.sorted { ($0.created ?? .distantFuture) < ($1.created ?? .distantFuture) }
        }
    }

    var candidates: [MediaItem] { items.filter(\.isCandidate) }

    /// What the default settings could free across the whole library.
    var potentialSavings: Int64 {
        candidates.reduce(0) { $0 + $1.expectedSavings(settings.compression) }
    }

    // MARK: Selection

    var selectedItems: [MediaItem] { selection.compactMap(item).sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + ($1.bytes ?? 0) } }

    func toggle(_ item: MediaItem) {
        guard item.isCandidate else { return }
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    struct QuickPick: Identifiable {
        let id: String
        let label: LocalizedStringResource
        let items: [MediaItem]
        var bytes: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }
    }

    var quickPicks: [QuickPick] {
        let ranked = candidates.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        let videos = ranked.filter(\.isVideo)
        return [
            QuickPick(id: "top10", label: "Top 10 largest", items: Array(ranked.prefix(10))),
            QuickPick(id: "big", label: "Videos over 500 MB", items: videos.filter { ($0.bytes ?? 0) >= 500_000_000 }),
            QuickPick(id: "videos", label: "All videos", items: videos)
        ]
    }

    func select(_ pick: QuickPick) { selection = Set(pick.items.map(\.id)) }

    // MARK: Compressing

    func compress(_ items: [MediaItem], settings: CompressionSettings, removeOriginals: Bool) {
        let runner = BatchRunner(
            items: items, settings: settings, removeOriginals: removeOriginals,
            library: library, records: records, network: network,
            allowICloud: self.settings.includeICloud, allowMobileData: self.settings.useMobileData
        )
        batch = runner
        selection = []
        runner.start()
    }

    func closeBatch() {
        batch = nil
        reload()
    }
}

/// Forwards PhotoKit change notifications to the main actor.
nonisolated final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let onChange: @MainActor @Sendable () -> Void

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        let onChange = onChange
        Task { @MainActor in onChange() }
    }
}
