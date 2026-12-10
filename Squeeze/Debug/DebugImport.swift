#if DEBUG
import Foundation
import Photos

/// Debug builds only: adds test Live Photos to the library.
///
/// Put pairs named `<name>.jpg` or `<name>.heic` plus `<name>.mov` in the app's
/// Documents/LiveImport folder; they are added as Live Photos on the next launch, any other
/// file is added on its own, and the folder is removed. The simulator can't capture Live Photos, so this is how they get there.
nonisolated enum DebugImport {
    @concurrent static func run() async {
        let folder = URL.documentsDirectory.appendingPathComponent("LiveImport", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !names.isEmpty else { return }
        let videos = names.filter { $0.lowercased().hasSuffix(".mov") }
        for video in videos {
            let base = (video as NSString).deletingPathExtension
            guard let still = names.first(where: { ($0 as NSString).deletingPathExtension == base && !$0.lowercased().hasSuffix(".mov") }) else { continue }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: folder.appendingPathComponent(still), options: nil)
                    request.addResource(with: .pairedVideo, fileURL: folder.appendingPathComponent(video), options: nil)
                    request.creationDate = .now
                }
                print("DebugImport: added Live Photo \(base)")
            } catch {
                print("DebugImport: \(base) failed: \(error)")
            }
        }
        // Anything else is added on its own, as a photo or video.
        let paired = Set(videos.flatMap { video -> [String] in
            let base = (video as NSString).deletingPathExtension
            return names.filter { ($0 as NSString).deletingPathExtension == base }
        })
        for name in names where !paired.contains(name) || !names.contains(where: { $0 != name && ($0 as NSString).deletingPathExtension == (name as NSString).deletingPathExtension }) {
            let isVideo = ["mov", "mp4"].contains((name as NSString).pathExtension.lowercased())
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: folder.appendingPathComponent(name), options: nil)
                }
                print("DebugImport: added \(name)")
            } catch {
                print("DebugImport: \(name) failed: \(error)")
            }
        }
        try? FileManager.default.removeItem(at: folder)
    }
}
#endif
