import SwiftUI
import SqueezeKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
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
                } footer: {
                    Text("Slo-mo and Cinematic videos, and Loop or Bounce effects, are skipped.")
                }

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
                            "With Keep location off, copies are made without the place they were taken."
                        ])
                    } label: {
                        LabeledContent("Privacy", value: String(localized: "On this iPhone"))
                    }
                    NavigationLink("Help & FAQ") { HelpPage() }
                }
            }
            .navigationTitle("Settings")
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
        ("What about slo-mo, Cinematic videos and Loop or Bounce?",
         "A plain copy would lose their timing, focus edits or effect, so Squeeze leaves them alone."),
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
