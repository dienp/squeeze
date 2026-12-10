import Foundation

/// One copy Squeeze made, kept so the app knows what is already done and what can still be freed.
nonisolated struct CopyRecord: Codable, Hashable, Sendable, Identifiable {
    var id: String { copyID }
    let originalID: String
    let copyID: String
    let kind: MediaItem.Kind
    let inputBytes: Int64
    let outputBytes: Int64
    let date: Date
    /// The original was moved out of the library.
    var originalRemoved: Bool

    var saved: Int64 { max(inputBytes - outputBytes, 0) }
}

/// Copy records, saved as JSON in Application Support.
@Observable
final class RecordStore {
    private(set) var records: [CopyRecord] = []
    private let url: URL

    init(directory: URL? = nil) {
        let base = directory ?? (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        url = base.appendingPathComponent("copies.json")
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([CopyRecord].self, from: data) {
            records = saved
        }
    }

    var copyIDs: Set<String> { Set(records.map(\.copyID)) }
    var originalIDs: Set<String> { Set(records.map(\.originalID)) }

    /// Originals that are still in the library, with copies ready.
    var waiting: [CopyRecord] { records.filter { !$0.originalRemoved } }
    var waitingBytes: Int64 { waiting.reduce(0) { $0 + $1.saved } }

    var freed: [CopyRecord] { records.filter(\.originalRemoved) }
    var freedBytes: Int64 { freed.reduce(0) { $0 + $1.saved } }

    func add(_ record: CopyRecord) {
        records.append(record)
        save()
    }

    func markRemoved(originals: Set<String>) {
        var changed = false
        for index in records.indices where originals.contains(records[index].originalID) && !records[index].originalRemoved {
            records[index].originalRemoved = true
            changed = true
        }
        if changed { save() }
    }

    /// Forget copies the person deleted themselves.
    func dropCopies(notIn existing: Set<String>) {
        let before = records.count
        records.removeAll { !existing.contains($0.copyID) && !$0.originalRemoved }
        if records.count != before { save() }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(records)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            assertionFailure("Couldn't save records: \(error)")
        }
    }
}
