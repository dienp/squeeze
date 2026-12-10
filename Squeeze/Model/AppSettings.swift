import Foundation
import SqueezeKit

/// The person's defaults, kept in UserDefaults.
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    var compression: CompressionSettings { didSet { store(compression, "compression") } }
    var removeOriginals: Bool { didSet { defaults.set(removeOriginals, forKey: "removeOriginals") } }
    var includeICloud: Bool { didSet { defaults.set(includeICloud, forKey: "includeICloud") } }
    var useMobileData: Bool { didSet { defaults.set(useMobileData, forKey: "useMobileData") } }
    /// Offer RAW photos; their copies are HEIC or JPEG.
    var includeRAW: Bool { didSet { defaults.set(includeRAW, forKey: "includeRAW") } }
    /// Offer slo-mo videos; their copies play the slow part as it is now.
    var includeSlowMotion: Bool { didSet { defaults.set(includeSlowMotion, forKey: "includeSlowMotion") } }
    /// Look for a newer Squeeze on GitHub once a day.
    var checkForUpdates: Bool { didSet { defaults.set(checkForUpdates, forKey: "checkForUpdates") } }
    /// The first-run walkthrough was finished or skipped.
    var guideFinished: Bool { didSet { defaults.set(guideFinished, forKey: "guideFinished") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var stored = defaults.data(forKey: "compression").flatMap { try? JSONDecoder().decode(CompressionSettings.self, from: $0) }
        // Balanced used to cap video at 60 fps; it now keeps the original frame rate.
        if var old = stored, old.video.maxFrameRate == 60 {
            old.video.maxFrameRate = nil
            if old.matchingPreset == .balanced { stored = old }
        }
        compression = stored ?? .preset(.balanced)
        removeOriginals = defaults.object(forKey: "removeOriginals") as? Bool ?? false
        includeICloud = defaults.object(forKey: "includeICloud") as? Bool ?? true
        useMobileData = defaults.object(forKey: "useMobileData") as? Bool ?? false
        includeRAW = defaults.object(forKey: "includeRAW") as? Bool ?? true
        includeSlowMotion = defaults.object(forKey: "includeSlowMotion") as? Bool ?? true
        checkForUpdates = defaults.object(forKey: "checkForUpdates") as? Bool ?? true
        guideFinished = defaults.bool(forKey: "guideFinished")
    }

    var keepLocation: Bool {
        get { compression.keepLocation }
        set { compression.keepLocation = newValue }
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
