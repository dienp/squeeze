import SwiftUI
import SqueezeKit

/// What the batch did, then the guided two steps to actually get the space back.
struct SummaryView: View {
    let runner: BatchRunner

    private enum Step { case summary, emptyTrash, freed }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var step: Step = .summary
    @State private var working = false
    @State private var waitingForPhotos = false
    @State private var freeAfter: Int64 = 0
    @State private var removedCount = 0
    @State private var errorText: String?
    @State private var askedOnce = false

    private var completedIDs: [String] { runner.completed.map(\.item.id) }
    private var showGuide: Bool { !model.settings.guideFinished && !runner.removeOriginals }

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    switch step {
                    case .summary: summary
                    case .emptyTrash: emptyTrash
                    case .freed: freed
                    }
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) { buttons }
            .toolbar {
                if step != .freed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { model.closeBatch() }
                    }
                }
            }
        }
        .animation(.smooth, value: step)
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, waitingForPhotos else { return }
            waitingForPhotos = false
            freeAfter = DeviceStorage.freeBytes()
            step = .freed
        }
        .task {
            if runner.removeOriginals, !askedOnce, !completedIDs.isEmpty {
                askedOnce = true
                try? await Task.sleep(for: .milliseconds(500))
                await freeUp()
            }
        }
        .alert("Couldn't Move the Originals", isPresented: .init(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorText ?? "")
        }
    }

    // MARK: Step 1: what happened

    private var summary: some View {
        VStack(alignment: .leading, spacing: 20) {
            if runner.completed.isEmpty {
                Text(runner.phase == .stopped ? "Stopped" : "Nothing to squeeze")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                Text(runner.phase == .stopped
                     ? "Nothing was changed. Your originals are as they were."
                     : "These are already as small as they get. Nothing was changed.")
                    .font(.title3).foregroundStyle(.secondary)
            } else {
                Text("\(Bytes.format(runner.savedBytes)) smaller")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.savings)
                Text(copiesMessage)
                    .font(.title3).foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                let videos = runner.completed.filter(\.item.isVideo)
                let photos = runner.completed.filter { !$0.item.isVideo }
                if !videos.isEmpty { groupRow(title: Words.videos(videos.count), entries: videos) }
                if !photos.isEmpty {
                    if !videos.isEmpty { Divider() }
                    groupRow(title: Words.photos(photos.count), entries: photos)
                }
                ForEach(otherLines, id: \.self) { line in
                    Divider()
                    HStack {
                        Text(line[0]).font(.body.weight(.medium))
                        Spacer()
                        Text(line[1]).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal)
            .background(.background.secondary, in: .rect(cornerRadius: 16))

            if !runner.completed.isEmpty {
                if showGuide {
                    GuideCard(step: .freeUp)
                } else {
                    Label("Originals go to Recently Deleted first, so you can restore them for 30 days.", systemImage: "arrow.uturn.backward.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var copiesMessage: String {
        let n = runner.completed.count
        let copies = n == 1 ? String(localized: "1 compressed copy is in Photos.") : String(localized: "\(n) compressed copies are in Photos.")
        let stopped = runner.phase == .stopped ? String(localized: "Stopped early. ") : ""
        return stopped + copies + " " + String(localized: "Your originals are untouched, so no space is free yet.")
    }

    private func groupRow(title: String, entries: [BatchRunner.Entry]) -> some View {
        let input = entries.reduce(Int64(0)) { if case let .done(i, _) = $1.state { $0 + i } else { $0 } }
        let output = entries.reduce(Int64(0)) { if case let .done(_, o) = $1.state { $0 + o } else { $0 } }
        return HStack {
            Text(title).font(.body.weight(.medium))
            Spacer()
            SizeChange(before: Bytes.format(input), after: Bytes.format(output)).font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 12)
    }

    private var otherLines: [[String]] {
        var lines: [[String]] = []
        let small = runner.entries.filter { $0.state == .skipped(.alreadySmall) }
        if !small.isEmpty {
            let v = small.count(where: \.item.isVideo), p = small.count - v
            let what = [v > 0 ? Words.videos(v) : nil, p > 0 ? Words.photos(p) : nil].compactMap(\.self).joined(separator: ", ")
            lines.append([String(localized: "\(what) skipped"), String(localized: "Already as small as it gets")])
        }
        if !runner.failed.isEmpty {
            lines.append([Words.items(runner.failed.count) + " " + String(localized: "not compressed"), String(localized: "Originals kept")])
        }
        let untouched = runner.entries.count { [.stopped, .notStarted, .skipped(.byYou)].contains($0.state) }
        if untouched > 0 {
            lines.append([Words.items(untouched) + " " + String(localized: "not started"), String(localized: "Originals kept")])
        }
        return lines
    }

    // MARK: Step 2: empty Recently Deleted

    private var emptyTrash: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("One more step").font(.system(size: 34, weight: .bold, design: .rounded))
            Text(removedCount == 1
                 ? "The original is in Recently Deleted. It still counts toward your storage until you empty it, or for 30 days."
                 : "The \(removedCount) originals are in Recently Deleted. They still count toward your storage until you empty it, or for 30 days.")
                .font(.title3).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 18) {
                StepRow(number: 1, text: "Open Photos")
                StepRow(number: 2, text: "Under Utilities, tap Recently Deleted")
                StepRow(number: 3, text: "Tap Select, then Delete All")
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: .rect(cornerRadius: 16))

            Label("Squeeze checks your free space when you come back.", systemImage: "arrow.triangle.2.circlepath")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private struct StepRow: View {
        let number: Int
        let text: LocalizedStringResource
        var body: some View {
            HStack(spacing: 14) {
                Text("\(number)")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor, in: .circle)
                    .accessibilityHidden(true)
                Text(text)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Step \(number): \(String(localized: text))"))
        }
    }

    // MARK: Step 3: measured result

    private var freed: some View {
        let before = runner.freeAtStart
        let gained = freeAfter - before
        let didFree = gained > 50_000_000
        let maxFree = Double(max(before, freeAfter, 1))
        return VStack(alignment: .leading, spacing: 20) {
            Text("\(Bytes.format(freeAfter)) free")
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(didFree ? Color.savings : Color.primary)
            Text(didFree
                 ? "Up from \(Bytes.format(before)). Squeeze freed \(Bytes.format(gained)) on this iPhone."
                 : "Free space hasn't changed yet. The originals are still waiting in Recently Deleted.")
                .font(.title3).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 14) {
                bar(label: "Before", value: before, fraction: Double(before) / maxFree, color: .secondary)
                bar(label: "Now", value: freeAfter, fraction: Double(freeAfter) / maxFree, color: didFree ? .savings : .secondary)
            }
            .padding()
            .background(.background.secondary, in: .rect(cornerRadius: 16))

            if didFree, model.records.freedBytes > 0 {
                Text("All time with Squeeze: \(Bytes.format(model.records.freedBytes)) freed from \(Words.items(model.records.freed.count))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func bar(label: LocalizedStringResource, value: Int64, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Bytes.format(value)) free").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: max(geo.size.width * fraction, 8))
                    }
            }
            .frame(height: 10)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 10) {
            switch step {
            case .summary:
                if runner.completed.isEmpty {
                    wide("Done", prominent: true) { model.closeBatch() }
                } else {
                    wide("Free Up \(Bytes.format(runner.savedBytes))", prominent: true) { Task { await freeUp() } }
                        .disabled(working)
                        .guideHighlight(showGuide, in: Capsule().inset(by: -3))
                    wide("Not Now", prominent: false) { model.closeBatch() }
                }
            case .emptyTrash:
                wide("Open Photos", prominent: true) {
                    waitingForPhotos = true
                    UIApplication.openPhotos()
                }
                wide("Later", prominent: false) { model.closeBatch() }
            case .freed:
                if freeAfter - runner.freeAtStart <= 50_000_000 {
                    wide("Open Photos", prominent: false) {
                        waitingForPhotos = true
                        UIApplication.openPhotos()
                    }
                }
                wide("Done", prominent: true) { model.closeBatch() }
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.bottom, 4)
        .frame(maxWidth: 560)
    }

    private func wide(_ title: LocalizedStringResource, prominent: Bool, action: @escaping () -> Void) -> some View {
        Group {
            if prominent {
                Button(action: action) { Text(title).frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
            } else {
                Button(action: action) { Text(title).frame(maxWidth: .infinity) }.buttonStyle(.glass)
            }
        }
    }

    private func freeUp() async {
        working = true
        defer { working = false }
        do {
            let ids = completedIDs
            if try await model.library.moveToRecentlyDeleted(ids) {
                model.records.markRemoved(originals: Set(ids))
                removedCount = ids.count
                step = .emptyTrash
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}
