import Photos
import PhotosUI
import SwiftUI
import SqueezeKit

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var showCompress = false
    @State private var showSettings = false
    @State private var pendingStart: (CompressionSettings, Bool)?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.access == .limited {
                        LimitedAccessCard()
                    } else {
                        SavingsHeader()
                    }
                    controls
                }
                .padding(.horizontal)
                .padding(.bottom, 8)

                if model.items.isEmpty, !model.isLoading {
                    ContentUnavailableView("No Photos or Videos", systemImage: "photo.on.rectangle",
                                           description: Text("When there are photos and videos in your library, the largest show up here."))
                        .padding(.top, 40)
                } else {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(model.visibleItems) { item in
                            MediaCell(item: item, selected: model.selection.contains(item.id))
                                .onTapGesture { model.toggle(item) }
                        }
                    }
                    .sensoryFeedback(.selection, trigger: model.selection)
                }

                if model.access == .limited {
                    Text("Allowing full access only lets Squeeze read sizes and make copies. Nothing leaves your iPhone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { showSettings = true }
                }
                ToolbarItem(placement: .topBarTrailing) { selectMenu }
            }
            .safeAreaInset(edge: .bottom) { selectionBar }
            .refreshable { model.reload() }
            .sheet(isPresented: $showCompress, onDismiss: startPending) {
                CompressSheet(items: model.selectedItems, defaults: model.settings.compression, removeOriginals: model.settings.removeOriginals) { settings, remove in
                    pendingStart = (settings, remove)
                    showCompress = false
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }

    private func startPending() {
        guard let (settings, remove) = pendingStart else { return }
        pendingStart = nil
        model.compress(model.selectedItems, settings: settings, removeOriginals: remove)
    }

    private var controls: some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            Picker("Show", selection: $model.filter) {
                ForEach(AppModel.Filter.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)

            Spacer(minLength: 0)

            Menu {
                Picker("Sort", selection: $model.sort) {
                    ForEach(AppModel.Sort.allCases) { Text($0.label).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(model.sort.label)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
            }
            .accessibilityLabel(Text("Sort: \(String(localized: model.sort.label))"))
        }
    }

    private var selectMenu: some View {
        Menu {
            ForEach(model.quickPicks) { pick in
                Button {
                    model.select(pick)
                } label: {
                    Text(pick.label)
                    Text(pick.items.isEmpty ? String(localized: "None") : Bytes.format(pick.bytes))
                }
                .disabled(pick.items.isEmpty)
            }
            Divider()
            Button("Clear Selection", role: .destructive) { model.selection = [] }
                .disabled(model.selection.isEmpty)
        } label: {
            Text("Select")
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 1) {
                if model.selection.isEmpty {
                    Text("Nothing selected").font(.headline)
                    Text("Tap items to choose them").font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                } else {
                    Text(Words.items(model.selection.count)).font(.headline)
                    Text(Bytes.format(model.selectedBytes)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button {
                showCompress = true
            } label: {
                Text("Compress").padding(.horizontal, 8)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(model.selection.isEmpty)
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal)
        .padding(.bottom, 4)
    }
}

private struct SavingsHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("You could free up")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Text("~\(Bytes.estimate(model.potentialSavings))")
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .foregroundStyle(Color.savings)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.default, value: model.potentialSavings)
            Text("\(Bytes.format(model.freeBytes)) free on this iPhone · \(model.settings.compression.presetName)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if model.isMeasuring {
                ProgressView(value: Double(model.measuredCount), total: Double(max(model.items.count, 1))) {
                    Text("Measuring your library… \(model.measuredCount.formatted()) of \(model.items.count.formatted())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
        }
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct LimitedAccessCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Squeeze can see \(Words.items(model.items.count))")
                .font(.headline)
            Text("Only the ones you picked. Together they could be about \(Bytes.estimate(model.potentialSavings)) smaller. Allow full access to find your largest files.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Select More") {
                    if let top = UIApplication.topViewController {
                        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top) { _ in
                            Task { @MainActor in model.reload() }
                        }
                    }
                }
                .buttonStyle(.bordered)
                Button("Allow Full Access") { UIApplication.openSettings() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }
}

private struct MediaCell: View {
    let item: MediaItem
    let selected: Bool

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { Thumbnail(id: item.id) }
            .clipped()
            .overlay(alignment: .bottom) { footer }
            .overlay(alignment: .topLeading) { badge.padding(5) }
            .overlay(alignment: .topTrailing) { check.padding(6) }
            .overlay {
                if selected {
                    Rectangle().strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .opacity(item.unsupported == nil ? 1 : 0.55)
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.accessibilityLabel)
            .accessibilityAddTraits(item.isCandidate ? (selected ? [.isButton, .isSelected] : .isButton) : [])
    }

    private var footer: some View {
        HStack(alignment: .lastTextBaseline) {
            if let bytes = item.bytes {
                Text(item.isSizeEstimate ? "~\(Bytes.format(bytes))" : Bytes.format(bytes)).font(.caption.weight(.semibold)).monospacedDigit()
            }
            Spacer(minLength: 2)
            if item.isVideo {
                Text(Words.duration(item.duration)).font(.caption2.weight(.medium)).monospacedDigit()
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.top, 14)
        .padding(.bottom, 4)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private var badge: some View {
        if item.isSqueezedCopy {
            Badge(text: "Squeezed", systemImage: "checkmark")
        } else if item.hasCopy {
            Badge(text: "Copy made")
        } else if let unsupported = item.unsupported {
            switch unsupported {
            case .liveEffect: Badge(text: "Loop", systemImage: "livephoto")
            case .slowMotion: Badge(text: "Slo-mo")
            case .cinematic: Badge(text: "Cinematic")
            case .spatial: Badge(text: "Spatial")
            case .raw: Badge(text: "RAW")
            case .animated: Badge(text: "GIF")
            }
        }
    }

    @ViewBuilder private var check: some View {
        if item.isCandidate {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.2))
                .shadow(color: .black.opacity(0.3), radius: 2)
                .contentTransition(.symbolEffect(.replace))
        }
    }
}
