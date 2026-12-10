import Foundation
import Network

nonisolated enum DeviceStorage {
    /// Space available for things the person asked for, as iPhone Storage counts it.
    static func freeBytes() -> Int64 {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

/// Whether the current connection is mobile data (or another metered one).
@Observable
final class NetworkStatus {
    private(set) var isExpensive = false
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let expensive = path.isExpensive
            Task { @MainActor in self?.isExpensive = expensive }
        }
        monitor.start(queue: DispatchQueue(label: "squeeze.network"))
    }

    deinit { monitor.cancel() }
}
