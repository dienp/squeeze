import AVFoundation
import Photos
import UniformTypeIdentifiers
import SqueezeKit

/// Everything Squeeze does with PhotoKit. Work runs off the main actor.
nonisolated struct PhotoLibrary: Sendable {
    struct Measurement: Sendable {
        /// Every resource of the asset: what removing it frees.
        var total: Int64
        /// The rendition that gets compressed (the still, for a Live Photo).
        var source: Int64
        /// A Live Photo's video, kept as it is in the copy. 0 otherwise.
        var pairedVideo: Int64
        var typeIdentifier: String?
        var isRAW: Bool
        /// The original couldn't be read (only in iCloud) and its size is a typical one for its kind.
        var isEstimate: Bool
    }

    enum LibraryError: LocalizedError {
        case missing, noResource, iCloudUnavailable, saveFailed

        var errorDescription: String? {
            switch self {
            case .missing: String(localized: "This item is no longer in your library.")
            case .noResource: String(localized: "This item's original file couldn't be read.")
            case .iCloudUnavailable: String(localized: "Couldn't download from iCloud. Check your connection.")
            case .saveFailed: String(localized: "The copy couldn't be added to Photos.")
            }
        }
    }

    // MARK: Access

    static var status: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }

    static func requestAccess() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    // MARK: Reading

    @concurrent func fetchAll() async -> [MediaItem] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeAssetSourceTypes = [.typeUserLibrary]
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let result = PHAsset.fetchAssets(with: options)
        var items: [MediaItem] = []
        items.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in items.append(MediaItem(asset)) }
        return items
    }

    /// File sizes of the asset resources. See `ResourceSize` for how they're read.
    @concurrent func measure(_ ids: [String]) async -> [String: Measurement] {
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in assets.append(asset) }
        if ResourceSize.usesPhotosMetadata {
            var out: [String: Measurement] = [:]
            for asset in assets { out[asset.localIdentifier] = await Self.measurement(of: asset) }
            return out
        }
        // Reading files is I/O bound: a few at a time.
        return await withTaskGroup(of: (String, Measurement?).self) { group in
            var out: [String: Measurement] = [:]
            var next = 0
            func add() {
                guard next < assets.count else { return }
                let asset = assets[next]
                next += 1
                group.addTask { (asset.localIdentifier, await Self.measurement(of: asset)) }
            }
            for _ in 0..<4 { add() }
            while let (id, m) = await group.next() {
                out[id] = m
                add()
            }
            return out
        }
    }

    private static func measurement(of asset: PHAsset) async -> Measurement? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let primary = primaryResource(resources, for: asset) else { return nil }
        let type = UTType(primary.uniformTypeIdentifier)?.identifier
        let isRAW = resources.contains { UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) == true }
        let paired = asset.playbackStyle == .livePhoto ? pairedVideoResource(resources) : nil

        var sizes: [String: Int64] = [:]
        for resource in resources {
            if let size = await ResourceSize.of(resource, in: asset) { sizes[key(resource)] = size }
        }
        let total = sizes.values.reduce(0, +)

        guard let source = sizes[key(primary)] else {
            // Only in iCloud, and its size couldn't be read without downloading it.
            let isLive = paired != nil
            let guess = asset.mediaType == .video
                ? SizeEstimator.typicalVideoBytes(pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight, duration: asset.duration)
                : SizeEstimator.typicalPhotoBytes(pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight, isLivePhoto: false)
            let video: Int64 = isLive ? 3_000_000 : 0
            return Measurement(total: max(total, guess + video), source: guess, pairedVideo: video, typeIdentifier: type, isRAW: isRAW, isEstimate: true)
        }
        let video = paired.flatMap { sizes[key($0)] } ?? 0
        return Measurement(total: total, source: source, pairedVideo: video, typeIdentifier: type, isRAW: isRAW, isEstimate: false)
    }

    private static func key(_ resource: PHAssetResource) -> String {
        "\(resource.type.rawValue)/\(resource.originalFilename)"
    }

    /// Of the given ids, the ones still in the library.
    @concurrent func existing(_ ids: [String]) async -> Set<String> {
        guard !ids.isEmpty else { return [] }
        var found = Set<String>()
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
        return found
    }

    private static func primaryResource(_ resources: [PHAssetResource], for asset: PHAsset) -> PHAssetResource? {
        let wanted: [PHAssetResourceType] = asset.mediaType == .video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo]
        for type in wanted {
            if let match = resources.first(where: { $0.type == type }) { return match }
        }
        return nil
    }

    /// The current rendition of a Live Photo's video (the edited one when there is one).
    private static func pairedVideoResource(_ resources: [PHAssetResource]) -> PHAssetResource? {
        resources.first { $0.type == .fullSizePairedVideo } ?? resources.first { $0.type == .pairedVideo }
    }

    // MARK: Getting originals

    /// Writes the photo's current rendition (edits included) to `directory`.
    @concurrent func exportPhoto(_ id: String, to directory: URL, allowNetwork: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { throw LibraryError.missing }
        guard let resource = Self.primaryResource(PHAssetResource.assetResources(for: asset), for: asset) else { throw LibraryError.noResource }
        return try await Self.write(resource, into: directory, fallbackName: "photo", allowNetwork: allowNetwork, progress: progress)
    }

    /// Writes a Live Photo's still and video (current renditions) to `directory`.
    @concurrent func exportLivePhoto(_ id: String, to directory: URL, allowNetwork: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> (photo: URL, video: URL) {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { throw LibraryError.missing }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let still = Self.primaryResource(resources, for: asset), let video = Self.pairedVideoResource(resources) else { throw LibraryError.noResource }
        let photoURL = try await Self.write(still, into: directory, fallbackName: "photo", allowNetwork: allowNetwork) { progress($0 * 0.5) }
        let videoFolder = directory.appendingPathComponent("paired", isDirectory: true)
        try FileManager.default.createDirectory(at: videoFolder, withIntermediateDirectories: true)
        let videoURL = try await Self.write(video, into: videoFolder, fallbackName: "video.mov", allowNetwork: allowNetwork) { progress(0.5 + $0 * 0.5) }
        return (photoURL, videoURL)
    }

    private static func write(_ resource: PHAssetResource, into directory: URL, fallbackName: String, allowNetwork: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let url = directory.appendingPathComponent(resource.originalFilename.isEmpty ? fallbackName : resource.originalFilename)
        try? FileManager.default.removeItem(at: url)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        options.progressHandler = { progress($0) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                if let error { continuation.resume(throwing: Self.mapped(error)) } else { continuation.resume() }
            }
        }
        return url
    }

    /// A readable file for the video. Local videos are read where they are, so nothing is copied;
    /// iCloud videos are downloaded first. `isTemporary` says whether the caller should delete it.
    @concurrent func videoFile(_ id: String, to directory: URL, allowNetwork: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> (url: URL, isTemporary: Bool) {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { throw LibraryError.missing }
        let options = PHVideoRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = allowNetwork
        options.progressHandler = { value, _, _, _ in progress(value) }
        let url: URL? = await withCheckedContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                continuation.resume(returning: (avAsset as? AVURLAsset)?.url)
            }
        }
        if let url, FileManager.default.isReadableFile(atPath: url.path) { return (url, false) }

        // Edited or composed videos: write out the rendered file.
        guard let resource = Self.primaryResource(PHAssetResource.assetResources(for: asset), for: asset) else { throw LibraryError.noResource }
        return (try await Self.write(resource, into: directory, fallbackName: "video.mov", allowNetwork: allowNetwork, progress: progress), true)
    }

    private static func mapped(_ error: Error) -> Error {
        let ns = error as NSError
        if ns.domain == PHPhotosErrorDomain, ns.code == PHPhotosError.networkAccessRequired.rawValue { return LibraryError.iCloudUnavailable }
        if ns.domain == NSURLErrorDomain || ns.domain == "CloudPhotoLibraryErrorDomain" { return LibraryError.iCloudUnavailable }
        return error
    }

    // MARK: Writing

    /// Adds the copy to Photos with the original's date, place (if kept) and favourite flag.
    /// The file is moved into the library. A Live Photo's copy gets its video too, so Photos pairs them.
    /// Returns the new asset's identifier.
    @concurrent func saveCopy(of originalID: String, file: URL, pairedVideo: URL? = nil, kind: MediaItem.Kind, keepLocation: Bool) async throws -> String {
        guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [originalID], options: nil).firstObject else { throw LibraryError.missing }
        let date = original.creationDate
        let location = keepLocation ? original.location : nil
        let favorite = original.isFavorite
        let baseName = PHAssetResource.assetResources(for: original).first.map { ($0.originalFilename as NSString).deletingPathExtension } ?? "Squeezed"
        let filename = baseName + "." + file.pathExtension.uppercased()
        let created = Locked<String?>(nil)

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            options.originalFilename = filename
            request.addResource(with: kind == .photo ? .photo : .video, fileURL: file, options: options)
            if let pairedVideo {
                let videoOptions = PHAssetResourceCreationOptions()
                videoOptions.shouldMoveFile = true
                videoOptions.originalFilename = baseName + "." + pairedVideo.pathExtension.uppercased()
                request.addResource(with: .pairedVideo, fileURL: pairedVideo, options: videoOptions)
            }
            request.creationDate = date
            request.location = location
            request.isFavorite = favorite
            created.value = request.placeholderForCreatedAsset?.localIdentifier
        }
        guard let id = created.value else { throw LibraryError.saveFailed }
        return id
    }

    /// Moves originals to Recently Deleted. iOS asks the person first; returns false if they said no.
    @concurrent func moveToRecentlyDeleted(_ ids: [String]) async throws -> Bool {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { return true }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets)
            }
            return true
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            return false
        }
    }
}

/// A small lock-protected box for values set inside PhotoKit's change blocks.
nonisolated final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Reads resource sizes.
///
/// Photos knows every resource's size, but only through `fileSize`, a property missing from the
/// public headers. Squeeze reads it when it's there, because it's instant and covers originals that
/// are only in iCloud. When it isn't (a future iOS, or a build with `SQUEEZE_PUBLIC_API_ONLY`), sizes
/// come from documented calls instead: the video file's attributes, or counting the bytes Photos
/// streams for the resource. Those need the file on this device; anything else gets a typical size.
nonisolated enum ResourceSize {
    static let usesPhotosMetadata: Bool = {
        #if SQUEEZE_PUBLIC_API_ONLY
        return false
        #else
        // `-SqueezeDocumentedSizes YES` as a launch argument tries the documented path.
        if UserDefaults.standard.bool(forKey: "SqueezeDocumentedSizes") { return false }
        return PHAssetResource.instancesRespond(to: NSSelectorFromString("fileSize"))
        #endif
    }()

    static func of(_ resource: PHAssetResource, in asset: PHAsset) async -> Int64? {
        #if !SQUEEZE_PUBLIC_API_ONLY
        if usesPhotosMetadata {
            if let size = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value, size > 0 { return size }
        }
        #endif
        if resource.type == .video, let size = await originalVideoFileSize(asset) { return size }
        return await streamedSize(resource)
    }

    /// The original video's file, read where it is: no bytes are read, so this is instant.
    private static func originalVideoFileSize(_ asset: PHAsset) async -> Int64? {
        let options = PHVideoRequestOptions()
        options.version = .original
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = false
        let url: URL? = await withCheckedContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                continuation.resume(returning: (avAsset as? AVURLAsset)?.url)
            }
        }
        guard let size = try? url?.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { return nil }
        return Int64(size)
    }

    /// Counts the bytes Photos hands over for the resource, without keeping them.
    /// Fails (nil) for resources that are only in iCloud, since downloading isn't allowed here.
    private static func streamedSize(_ resource: PHAssetResource) async -> Int64? {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let count = Locked<Int64>(0)
        return await withCheckedContinuation { continuation in
            PHAssetResourceManager.default().requestData(for: resource, options: options) { data in
                count.value += Int64(data.count)
            } completionHandler: { error in
                continuation.resume(returning: error == nil && count.value > 0 ? count.value : nil)
            }
        }
    }
}
