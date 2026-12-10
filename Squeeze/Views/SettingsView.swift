import SwiftUI
import SqueezeKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var missingApp: String?
    @State private var fetchingAppFile = false
    @State private var appFileFailed: String?
    @State private var freeUpDone = false
    @State private var errorText: String?

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section { stats }

                Section("Defaults") {
                    Picker("Preset", selection: presetBinding) {
                        ForEach(QualityPreset.allCases) { Text($0.name).tag(Optional($0)) }
                        if settings.compression.matchingPreset == nil { Text("Custom").tag(QualityPreset?.none) }
                    }
                    Picker("Photo format", selection: $settings.compression.photo.format) {
                        ForEach(PhotoFormat.allCases) { Text($0.name).tag($0) }
                    }
                    Picker("Video codec", selection: $settings.compression.video.codec) {
                        ForEach(VideoCodec.allCases) { Text($0.shortName).tag($0) }
                    }
                    Picker("Originals", selection: $settings.removeOriginals) {
                        Text("Keep").tag(false)
                        Text("Remove").tag(true)
                    }
                }

                Section {
                    toggle("Keep location", detail: "Copies keep where they were taken", isOn: $settings.keepLocation)
                    toggle("Include iCloud items", detail: "Downloads originals first", isOn: $settings.includeICloud)
                    toggle("Use mobile data", detail: "For iCloud downloads", isOn: $settings.useMobileData)
                        .disabled(!settings.includeICloud)
                } header: {
                    Text("Behaviour")
                }

                Section {
                    toggle("RAW photos", detail: "Copies are HEIC or JPEG, without the RAW data", isOn: $settings.includeRAW)
                    toggle("Slo-mo videos", detail: "Copies keep the slow part as it is now, for good", isOn: $settings.includeSlowMotion)
                } header: {
                    Text("Include")
                } footer: {
                    Text("Cinematic and spatial videos, and Loop or Bounce effects, are always skipped.")
                }

                if updates.sourceURL != nil { updatesSection(checkAutomatically: $settings.checkForUpdates) }

                Section("Privacy & help") {
                    Button {
                        UIApplication.openSettings()
                    } label: {
                        LabeledContent("Photos access", value: model.access == .full ? String(localized: "Full") : String(localized: "Limited"))
                    }
                    .foregroundStyle(.primary)
                    NavigationLink {
                        InfoPage(title: "Privacy", paragraphs: [
                            "Squeeze works entirely on this iPhone. Photos and videos are never uploaded, and Squeeze has no account, analytics or ads.",
                            "Squeeze reads your library to measure file sizes and make copies. Copies are added to Photos. Originals are only removed when you choose to, and iOS asks you first.",
                            "With Keep location off, copies are made without the place they were taken.",
                            "With Check automatically on, Squeeze reads the list of versions on its GitHub page about once a day. Nothing about you or your library is sent."
                        ])
                    } label: {
                        LabeledContent("Privacy", value: String(localized: "On this iPhone"))
                    }
                    NavigationLink("Help & FAQ") { HelpPage() }
                    Button("Show Walkthrough Again") {
                        model.settings.guideFinished = false
                        model.selection = []
                        dismiss()
                    }
                }
            }
            .navigationTitle("Settings")
            .onChange(of: [settings.includeRAW, settings.includeSlowMotion, settings.includeICloud]) { model.refreshChoices() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Originals Moved to Recently Deleted", isPresented: $freeUpDone) {
                Button("Open Photos") { UIApplication.openPhotos() }
                Button("OK", role: .cancel) {}
            } message: {
                Text("They still count toward your storage until you empty Recently Deleted in Photos, or for 30 days.")
            }
            .alert("Couldn't Move the Originals", isPresented: .init(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK") {}
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private var presetBinding: Binding<QualityPreset?> {
        Binding {
            model.settings.compression.matchingPreset
        } set: { preset in
            if let preset { model.settings.compression = .preset(preset, keepLocation: model.settings.keepLocation) }
        }
    }

    private var stats: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Freed with Squeeze").font(.footnote).foregroundStyle(.secondary)
                Text(Bytes.format(model.records.freedBytes))
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .foregroundStyle(Color.savings)
                Text(Words.items(model.records.freed.count)).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                Text("Waiting to free").font(.footnote).foregroundStyle(.secondary)
                Text(Bytes.format(model.records.waitingBytes))
                    .font(.system(.title, design: .rounded, weight: .bold))
                if model.records.waitingBytes > 0 {
                    Button("Free Up") { Task { await freeUp() } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .padding(.top, 2)
                } else {
                    Text("Nothing waiting").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func updatesSection(checkAutomatically: Binding<Bool>) -> some View {
        Section {
            LabeledContent("Version", value: "\(updates.currentVersion) (\(updates.currentBuild))")
            if let update = updates.available {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Squeeze \(update.version) is available").font(.headline)
                    if !update.notes.isEmpty {
                        Text(update.notes).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Menu {
                    ForEach(Sideloader.allCases) { app in
                        Button("Update in \(app.name)") { open(app.install(update.downloadURL), in: app) }
                    }
                    Button("Update in FlareStore or Another App…") { Task { await shareAppFile(update) } }
                } label: {
                    HStack {
                        Text("Update…")
                        if fetchingAppFile {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(fetchingAppFile)
            } else {
                Button {
                    Task { await updates.check() }
                } label: {
                    HStack {
                        Text("Check for Updates")
                        Spacer()
                        switch updates.state {
                        case .checking: ProgressView()
                        case .upToDate: Text("Up to date").foregroundStyle(Color(.secondaryLabel))
                        case .failed: Text("Couldn't check").foregroundStyle(Color(.secondaryLabel))
                        case .idle, .available: EmptyView()
                        }
                    }
                }
                .disabled(updates.state == .checking)
            }
            toggle("Check automatically", detail: "About once a day, from GitHub", isOn: checkAutomatically)
            if let source = updates.sourceURL {
                Menu {
                    ForEach(Sideloader.allCases) { app in
                        Button("Add to \(app.name)") { open(app.addSource(source), in: app) }
                    }
                    Button("Copy Source Link") { UIPasteboard.general.url = source }
                } label: {
                    Text("Add Squeeze Source…")
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Your sideloading app signs and installs each new version. Add the Squeeze source to it to see updates there too. For FlareStore, copy the source link and add it there as a repository.")
        }
        .alert("\(missingApp ?? "") Isn't Installed", isPresented: Binding(get: { missingApp != nil }, set: { if !$0 { missingApp = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Choose the sideloading app you use, or Update in FlareStore or Another App to share the app file.")
        }
        .alert("Couldn't Download Squeeze \(appFileFailed ?? "")", isPresented: Binding(get: { appFileFailed != nil }, set: { if !$0 { appFileFailed = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection and try again.")
        }
    }

    /// FlareStore and similar apps take the app file itself: it's downloaded, then offered in
    /// the share sheet, where it can go straight to the app or to Files for its Import button.
    private func shareAppFile(_ update: AvailableUpdate) async {
        fetchingAppFile = true
        defer { fetchingAppFile = false }
        do {
            ShareSheet.present(try await Updates.downloadAppFile(update))
        } catch {
            appFileFailed = update.version
        }
    }

    private func open(_ url: URL, in app: Sideloader) {
        openURL(url) { accepted in
            if !accepted { missingApp = app.name }
        }
    }

    private func toggle(_ title: LocalizedStringResource, detail: LocalizedStringResource, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
            Text(detail)
        }
    }

    private func freeUp() async {
        let ids = model.records.waiting.map(\.originalID)
        do {
            if try await model.library.moveToRecentlyDeleted(ids) {
                model.records.markRemoved(originals: Set(ids))
                freeUpDone = true
                model.reload()
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct InfoPage: View {
    let title: LocalizedStringResource
    let paragraphs: [LocalizedStringResource]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(paragraphs.indices, id: \.self) { Text(paragraphs[$0]) }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(Text(title))
    }
}

private struct HelpPage: View {
    private let faq: [(LocalizedStringResource, LocalizedStringResource)] = [
        ("Will my photos look worse?",
         "Balanced is tuned so you can't see a difference on iPhone or TV. Use Preview to compare any item before you start."),
        ("Why didn't my free space go up?",
         "Removed originals go to Recently Deleted in Photos and still use space there for 30 days. Empty Recently Deleted to get the space back now."),
        ("Why was an item skipped?",
         "Squeeze only keeps a copy when it's at least 10% smaller. Items that are already compact stay as they are."),
        ("What happens to Live Photos?",
         "The photo is compressed and its motion is kept exactly as it is, so the copy still plays. A Live Photo with Live turned off is copied as a still."),
        ("What happens to slo-mo videos?",
         "The copy plays exactly as Photos plays it now, slow part included, at up to 60 frames per second. The slow part can't be moved afterwards. Turn slo-mo off in Settings to skip them."),
        ("What happens to RAW photos?",
         "The copy is a HEIC or JPEG of how the photo looks now, edits included. The RAW data isn't copied, so it goes when you remove the original. Turn RAW off in Settings to skip them."),
        ("What happens to GIFs and other animations?",
         "Every frame and its timing are kept. With HEIC the copy is an animated HEIC, usually far smaller; with JPEG it stays a GIF, which only gets smaller when it's scaled down."),
        ("What about Cinematic videos and Loop or Bounce?",
         "A plain copy would lose their focus edits or effect, so Squeeze leaves them alone."),
        ("How do I know what's only in iCloud?",
         "Items whose original is only in iCloud show a cloud next to their size. Squeeze downloads them before compressing, if Include iCloud items is on."),
        ("Are dates and places kept?",
         "Yes. Copies keep the date, camera details, HDR and favourite status. Location is kept unless you turn it off."),
        ("Can I keep using my iPhone while it works?",
         "Yes. You can lock your iPhone or switch apps, and progress shows on the Lock Screen and in the Dynamic Island.")
    ]

    var body: some View {
        List(faq.indices, id: \.self) { i in
            VStack(alignment: .leading, spacing: 6) {
                Text(faq[i].0).font(.headline)
                Text(faq[i].1).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
        .navigationTitle("Help & FAQ")
    }
}

/// The system share sheet, shown over whatever is on screen (a share sheet hosted inside a
/// SwiftUI sheet takes that sheet down with it).
private enum ShareSheet {
    static func present(_ file: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              var top = scene.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }
}
