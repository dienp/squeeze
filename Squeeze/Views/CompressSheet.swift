import SwiftUI
import SqueezeKit

/// Choose quality and what happens to originals, then start.
struct CompressSheet: View {
    let items: [MediaItem]
    let onStart: (CompressionSettings, Bool) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CompressionSettings
    @State private var removeOriginals: Bool
    @State private var showCustom = false
    @State private var showPreview = false

    init(items: [MediaItem], defaults: CompressionSettings, removeOriginals: Bool, onStart: @escaping (CompressionSettings, Bool) -> Void) {
        self.items = items
        self.onStart = onStart
        _draft = State(initialValue: defaults)
        _removeOriginals = State(initialValue: removeOriginals)
    }

    private var videoCount: Int { items.count(where: \.isVideo) }
    private var photoCount: Int { items.count - videoCount }

    private var kindsLine: String {
        [videoCount > 0 ? Words.videos(videoCount) : nil, photoCount > 0 ? Words.photos(photoCount) : nil]
            .compactMap(\.self).joined(separator: " · ")
    }

    /// What changes in copies of kinds that don't come back exactly like the original.
    private var kindNotes: [String] {
        var notes: [String] = []
        let raw = items.count(where: \.isRAW)
        if raw > 0 {
            notes.append(raw == 1
                ? String(localized: "The RAW photo is saved as \(draft.photo.format.name). Its RAW data stays with the original.")
                : String(localized: "\(raw) RAW photos are saved as \(draft.photo.format.name). Their RAW data stays with the originals."))
        }
        let slowMotion = items.count(where: \.isSlowMotion)
        if slowMotion > 0 {
            notes.append(slowMotion == 1
                ? String(localized: "The slo-mo video is saved with its slow part built in, at up to 60 fps, so it plays the same everywhere.")
                : String(localized: "\(slowMotion) slo-mo videos are saved with their slow parts built in, at up to 60 fps, so they play the same everywhere."))
        }
        let gifs = items.count(where: { $0.isAnimated && $0.typeIdentifier == "com.compuserve.gif" })
        if gifs > 0, draft.photo.format == .heic {
            notes.append(String(localized: "Animated GIFs are saved as animated HEIC, which most apps outside Apple's can't play."))
        }
        return notes
    }

    private func totals(_ settings: CompressionSettings) -> (before: Int64, after: Int64) {
        items.reduce((Int64(0), Int64(0))) { sum, item in
            let before = item.bytes ?? 0
            return (sum.0 + before, sum.1 + before - item.expectedSavings(settings))
        }
    }

    var body: some View {
        let (before, after) = totals(draft)
        let saved = before - after
        NavigationStack {
            Form {
                if !model.settings.guideFinished {
                    Section {
                        GuideCard(step: .start)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

                Section {
                    hero(before: before, after: after, saved: saved)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))

                Section {
                    preflight(after: after)
                    ForEach(kindNotes, id: \.self) { note in
                        Label {
                            Text(note).font(.subheadline).foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "info.circle").foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Quality") {
                    ForEach(QualityPreset.allCases) { preset in presetRow(preset) }
                }

                Section {
                    DisclosureGroup("Custom settings", isExpanded: $showCustom) { customRows }
                }

                Section {
                    originalsRow(remove: false, label: "Keep originals")
                    originalsRow(remove: true, label: "Move originals to Recently Deleted")
                } header: {
                    Text("Originals")
                } footer: {
                    Text(removeOriginals
                         ? "After compressing, iOS asks once to move the originals to Recently Deleted in Photos. They still use space there until it’s emptied, or for 30 days."
                         : "Copies are added to Photos next to the originals. Free up the space from the summary when you’re happy with them.")
                }

                Section {
                    Toggle("Keep location", isOn: $draft.keepLocation)
                }
            }
            .contentMargins(.bottom, 24, for: .scrollContent)
            .navigationTitle("Compress \(Words.itemsTitle(items.count))")
            .navigationSubtitle(kindsLine)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { footer }
            .navigationDestination(isPresented: $showPreview) {
                CompareView(items: items, settings: draft)
            }
        }
    }

    private func hero(before: Int64, after: Int64, saved: Int64) -> some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Bytes.format(before)).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").font(.title3).foregroundStyle(.tertiary).accessibilityHidden(true)
                Text("~\(Bytes.estimate(after))")
            }
            .font(.system(.largeTitle, design: .rounded, weight: .bold))
            .monospacedDigit()
            .contentTransition(.numericText())
            Text("\(Bytes.format(saved)) smaller (\(Bytes.percentSmaller(before: before, after: after))%)")
                .font(.headline)
                .foregroundStyle(Color.savings)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .animation(.snappy, value: after)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func preflight(after: Int64) -> some View {
        let needed = after + 100_000_000
        let free = model.freeBytes
        if free < needed {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Not enough free space").font(.headline)
                    Text("Needs about \(Bytes.estimate(needed)) while copies are made. Only \(Bytes.format(free)) is free. Select fewer items, or free up space in iPhone Storage first.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
            }
        } else {
            Label {
                Text("Needs about \(Bytes.estimate(needed)) free while copies are made. \(Bytes.format(free)) is free. A file that can't get smaller is kept as it is.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.savings)
            }
        }
    }

    private func presetRow(_ preset: QualityPreset) -> some View {
        let on = draft.matchingPreset == preset
        let after = totals(.preset(preset, keepLocation: draft.keepLocation)).after
        return Button {
            withAnimation(.snappy) { draft = .preset(preset, keepLocation: draft.keepLocation) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(preset.name).foregroundStyle(.primary)
                        if preset == .balanced {
                            Text("Recommended")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tint)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.tint.opacity(0.12), in: .capsule)
                        }
                    }
                    Text(preset.detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Text("~\(Bytes.estimate(after))").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(on ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var customRows: some View {
        Text("Videos").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
        Picker("Codec", selection: $draft.video.codec) {
            ForEach(VideoCodec.allCases) { Text($0.name).tag($0) }
        }
        Picker("Max resolution", selection: $draft.video.resolution) {
            ForEach(VideoResolution.allCases) { Text($0.name).tag($0) }
        }
        Picker("Frame rate", selection: $draft.video.maxFrameRate) {
            Text("Keep original").tag(Int?.none)
            Text("Up to 60 fps").tag(Int?.some(60))
            Text("Up to 30 fps").tag(Int?.some(30))
        }
        LabeledContent("HDR", value: String(localized: "Keep (10-bit)"))

        Text("Photos").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase).padding(.top, 8)
        Picker("Format", selection: $draft.photo.format) {
            ForEach(PhotoFormat.allCases) { Text($0.name).tag($0) }
        }
        Picker("Max size", selection: $draft.photo.maxLongEdge) {
            Text("Keep original").tag(Int?.none)
            Text("4032 px").tag(Int?.some(4032))
            Text("3024 px").tag(Int?.some(3024))
            Text("2048 px").tag(Int?.some(2048))
        }
        VStack(alignment: .leading) {
            LabeledContent("Quality", value: "\(Int((draft.photo.quality * 100).rounded()))%")
            Slider(value: $draft.photo.quality, in: 0.5...0.95, step: 0.01) { Text("Quality") }
        }
    }

    private func originalsRow(remove: Bool, label: LocalizedStringResource) -> some View {
        Button {
            removeOriginals = remove
        } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
                    .opacity(removeOriginals == remove ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(removeOriginals == remove ? .isSelected : [])
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Text("\(draft.presetName) · \(removeOriginals ? String(localized: "Originals: Remove") : String(localized: "Originals: Keep")) · \(draft.keepLocation ? String(localized: "Location: Keep") : String(localized: "Location: Remove"))")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button {
                    showPreview = true
                } label: {
                    Text("Preview").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                Button {
                    onStart(draft, removeOriginals)
                } label: {
                    Text(removeOriginals ? "Compress & Remove" : "Compress").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .guideHighlight(!model.settings.guideFinished, in: Capsule().inset(by: -3))
            }
            .controlSize(.large)
        }
        .padding(.horizontal)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(.bar)
    }
}
