import BackgroundTasks
import Foundation

/// Keeps a batch going after the person leaves the app, with iOS's own progress UI on the
/// Lock Screen and in the Dynamic Island (BGContinuedProcessingTask, iOS 26).
final class BackgroundWork {
    var onExpire: (() -> Void)?
    private var task: BGContinuedProcessingTask?
    private var latest: (fraction: Double, title: String, subtitle: String)?

    func begin(title: String, subtitle: String) {
        // iOS stops the app if the identifier isn't in Info.plist, so build it from the listed
        // wildcard itself, not the bundle ID (re-signing tools often change the bundle ID).
        guard let prefix = Self.permittedPrefix else { return }
        let identifier = prefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { @Sendable [weak self] task in
            let box = Locked<BGTask?>(task)
            Task { @MainActor in
                guard let continued = box.value as? BGContinuedProcessingTask else {
                    box.value?.setTaskCompleted(success: false)
                    return
                }
                if let self { self.attach(continued) } else { continued.setTaskCompleted(success: true) }
            }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Not available here (for example in Simulator): the batch runs while the app is open.
        }
    }

    /// "app.squeeze.Squeeze.compress." from the Info.plist entry "app.squeeze.Squeeze.compress.*".
    private static let permittedPrefix: String? = {
        let listed = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        return listed.first { $0.hasSuffix(".*") }.map { String($0.dropLast()) }
    }()

    func update(fraction: Double, title: String, subtitle: String) {
        latest = (fraction, title, subtitle)
        guard let task else { return }
        task.progress.completedUnitCount = Int64((fraction * 1000).rounded())
        task.updateTitle(title, subtitle: subtitle)
    }

    func end(success: Bool) {
        if let task {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: success)
        }
        task = nil
    }

    private func attach(_ task: BGContinuedProcessingTask) {
        self.task = task
        task.progress.totalUnitCount = 1000
        task.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor in
                self?.onExpire?()
                self?.end(success: false)
            }
        }
        if let latest { update(fraction: latest.fraction, title: latest.title, subtitle: latest.subtitle) }
    }
}
