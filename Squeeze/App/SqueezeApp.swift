import SwiftUI

@main
struct SqueezeApp: App {
    @State private var model = AppModel()
    @State private var updates = Updates()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(updates)
                .task { await model.start() }
                .onChange(of: scenePhase, initial: true) {
                    guard scenePhase == .active, model.settings.checkForUpdates else { return }
                    Task { await updates.checkIfDue() }
                }
        }
    }
}
