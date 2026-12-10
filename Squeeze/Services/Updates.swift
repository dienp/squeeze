import Foundation
import Observation

/// A newer Squeeze offered by the source on GitHub.
nonisolated struct AvailableUpdate: Equatable, Sendable {
    let version: String
    let build: String?
    let notes: String
    let downloadURL: URL
}

/// Squeeze is installed with a sideloading app, which signs each version with the person's
/// own Apple ID. Releases on GitHub carry the unsigned app and a source file in the format
/// those apps read. This checks the same file and hands an update to the sideloading app.
@Observable
final class Updates {
    enum State: Equatable {
        case idle, checking, upToDate, available(AvailableUpdate), failed
    }

    private(set) var state: State = .idle
    let sourceURL: URL?
    let currentVersion: String
    let currentBuild: String
    private let defaults: UserDefaults
    private static let lastCheckedKey = "updatesLastChecked"

    init(bundle: Bundle = .main, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var source = bundle.object(forInfoDictionaryKey: "SqueezeUpdateSource") as? String
        #if DEBUG
        // -SqueezeUpdateSource <url> points a debug build at a test source.
        if let override = defaults.string(forKey: "SqueezeUpdateSource") { source = override }
        #endif
        sourceURL = source.flatMap(URL.init(string:))
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        currentBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    var available: AvailableUpdate? {
        if case let .available(update) = state { update } else { nil }
    }

    /// Checks at most about once a day.
    func checkIfDue() async {
        if let last = defaults.object(forKey: Self.lastCheckedKey) as? Date, Date.now.timeIntervalSince(last) < 20 * 3600 {
            return
        }
        await check()
    }

    func check() async {
        guard let sourceURL, state != .checking else { return }
        state = .checking
        do {
            let latest = try await Self.fetch(sourceURL)
            defaults.set(Date.now, forKey: Self.lastCheckedKey)
            if let latest, Self.isNewer(latest, thanVersion: currentVersion, build: currentBuild) {
                state = .available(latest)
            } else {
                state = .upToDate
            }
        } catch {
            state = .failed
        }
    }

    /// Downloads the new version's app file, for sideloading apps that open files rather than
    /// links (FlareStore imports it from the share sheet or from Files).
    @concurrent nonisolated static func downloadAppFile(_ update: AvailableUpdate) async throws -> URL {
        let (download, response) = try await URLSession.shared.download(from: update.downloadURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Squeeze-\(update.version).ipa")
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: download, to: file)
        return file
    }

    // MARK: Source

    @concurrent nonisolated static func fetch(_ url: URL) async throws -> AvailableUpdate? {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { return nil } // Nothing released yet.
            guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        }
        return try latest(in: data)
    }

    private nonisolated struct Source: Decodable {
        struct App: Decodable {
            struct Version: Decodable {
                let version: String
                let buildVersion: String?
                let localizedDescription: String?
                let downloadURL: URL
            }
            let versions: [Version]?
            // Older single-version fields.
            let version: String?
            let versionDescription: String?
            let downloadURL: URL?
        }
        let apps: [App]
    }

    /// The newest version in a source file.
    nonisolated static func latest(in data: Data) throws -> AvailableUpdate? {
        guard let app = try JSONDecoder().decode(Source.self, from: data).apps.first else { return nil }
        if let newest = app.versions?.max(by: { compare($0.version, $1.version) == .orderedAscending }) {
            return AvailableUpdate(version: newest.version, build: newest.buildVersion, notes: newest.localizedDescription ?? "", downloadURL: newest.downloadURL)
        }
        guard let version = app.version, let url = app.downloadURL else { return nil }
        return AvailableUpdate(version: version, build: nil, notes: app.versionDescription ?? "", downloadURL: url)
    }

    nonisolated static func isNewer(_ update: AvailableUpdate, thanVersion version: String, build: String) -> Bool {
        switch compare(update.version, version) {
        case .orderedDescending: true
        case .orderedAscending: false
        case .orderedSame: (update.build.flatMap(Int.init) ?? 0) > (Int(build) ?? 0)
        }
    }

    /// Compares dotted version numbers: 1.10 is newer than 1.9, and 1.0 equals 1.0.0.
    nonisolated static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

/// Sideloading apps that take links to install an app or add a source.
enum Sideloader: String, CaseIterable, Identifiable {
    case sideStore = "sidestore"
    case altStore = "altstore"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .sideStore: "SideStore"
        case .altStore: "AltStore"
        }
    }

    func install(_ ipa: URL) -> URL { link("install", ipa) }
    func addSource(_ source: URL) -> URL { link("source", source) }

    private func link(_ action: String, _ url: URL) -> URL {
        var components = URLComponents()
        components.scheme = rawValue
        components.host = action
        components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return components.url!
    }
}
