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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        compression = (defaults.data(forKey: "compression").flatMap { try? JSONDecoder().decode(CompressionSettings.self, from: $0) })
            ?? .preset(.balanced)
        removeOriginals = defaults.object(forKey: "removeOriginals") as? Bool ?? false
        includeICloud = defaults.object(forKey: "includeICloud") as? Bool ?? true
        useMobileData = defaults.object(forKey: "useMobileData") as? Bool ?? false
    }

    var keepLocation: Bool {
        get { compression.keepLocation }
        set { compression.keepLocation = newValue }
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
