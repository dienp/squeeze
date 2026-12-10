import SwiftUI
import SqueezeKit

/// Progress while the batch runs, then the summary.
struct BatchFlowView: View {
    let runner: BatchRunner
    @State private var showSummary = false

    var body: some View {
        ZStack {
            if showSummary {
                SummaryView(runner: runner).transition(.move(edge: .trailing))
            } else {
                BatchProgressView(runner: runner).transition(.move(edge: .leading))
            }
        }
        .animation(.smooth, value: showSummary)
        .sensoryFeedback(.success, trigger: runner.phase == .finished)
        .task(id: runner.isOver) {
            guard runner.isOver else { return }
            try? await Task.sleep(for: .milliseconds(700))
            showSummary = true
        }
    }
}

struct BatchProgressView: View {
    let runner: BatchRunner
    @State private var confirmStop = false

    private var paused: Bool { runner.isPaused }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ring
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)

                if case let .pausedForSpace(needed) = runner.phase, let i = runner.currentIndex {
                    Section { OutOfSpaceCard(runner: runner, item: runner.entries[i].item, needed: needed) }
                }

                Section {
                    ForEach(runner.entries) { entry in
                        EntryRow(entry: entry, runner: runner, paused: paused && runner.currentIndex.map { runner.entries[$0].id } == entry.id)
                    }
                } footer: {
                    if !paused {
                        Text("You can lock your iPhone or switch apps. Progress shows on the Lock Screen and in the Dynamic Island.")
                    }
                }
            }
            .navigationTitle(paused ? "Paused" : "Compressing")
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button(role: .destructive) {
                    confirmStop = true
                } label: {
                    Text(paused ? "Stop and Keep Finished Items" : "Stop").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .padding(.horizontal)
                .padding(.bottom, 4)
                .disabled(runner.isOver)
            }
            .alert("Stop compressing?", isPresented: $confirmStop) {
                Button("Stop and Keep Finished Items", role: .destructive) { runner.stop() }
                Button("Keep Compressing", role: .cancel) {}
            } message: {
                Text(stopMessage)
            }
        }
    }

    private var subtitle: String {
        if paused {
            let done = String(localized: "\(runner.completed.count) done")
            let attention = String(localized: "\(runner.attentionCount) need attention")
            return "\(done) · \(attention) · " + String(localized: "\(Bytes.format(runner.savedBytes)) smaller so far")
        }
        return "\(runner.positionText) · " + String(localized: "\(runner.settings.presetName) preset")
    }

    private var stopMessage: String {
        let done = runner.completed.count
        var parts: [String] = []
        if done > 0 {
            parts.append(done == 1 ? String(localized: "The finished copy is already in Photos and stays there.")
                         : String(localized: "The \(done) finished copies are already in Photos and stay there."))
        }
        if let i = runner.currentIndex, runner.entries[i].state.isActive {
            let percent = Int((progress(of: runner.entries[i].state) * 100).rounded())
            let kind = runner.entries[i].item.isVideo ? String(localized: "video") : String(localized: "photo")
            parts.append(String(localized: "The \(kind) in progress (\(percent)%) is discarded and its original stays as it is."))
        }
        return parts.isEmpty ? String(localized: "Nothing has been changed yet.") : parts.joined(separator: " ")
    }

    private var ring: some View {
        let fraction = runner.fraction
        return ZStack {
            Circle().stroke(.quaternary, lineWidth: 12)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(paused ? Color.warning : Color.accentColor, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth, value: fraction)
            VStack(spacing: 2) {
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Group {
                    if runner.savedBytes > 0 {
                        Text("\(Bytes.format(runner.savedBytes)) smaller").foregroundStyle(Color.savings)
                    } else {
                        Text(runner.positionText).foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .contentTransition(.numericText())
            }
            .animation(.default, value: fraction)
        }
        .frame(width: 190, height: 190)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Compressing"))
        .accessibilityValue(Text("\(Int((fraction * 100).rounded())) percent, \(Bytes.format(runner.savedBytes)) smaller so far"))
    }
}

func progress(of state: BatchRunner.State) -> Double {
    switch state {
    case let .downloading(p): p
    case let .compressing(p): p
    case .saving: 1
    default: 0
    }
}

private struct EntryRow: View {
    let entry: BatchRunner.Entry
    let runner: BatchRunner
    let paused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(id: entry.item.id)
                .frame(width: 52, height: 52)
                .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.item.title).font(.subheadline.weight(.semibold))
                detail.font(.footnote)
                if entry.state.isActive {
                    ProgressView(value: progress(of: entry.state)).tint(.accentColor)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var detail: some View {
        let size = Bytes.format(entry.item.bytes ?? 0)
        if paused {
            Text("Paused: not enough space").foregroundStyle(Color.warning)
        } else {
            switch entry.state {
            case .waiting:
                Text("\(size) · Waiting").foregroundStyle(.secondary)
            case let .downloading(p):
                Text(p > 0 && p < 1 ? String(localized: "Downloading from iCloud… \(Int(p * 100))%") : String(localized: "Getting the original…"))
                    .foregroundStyle(.secondary)
            case let .compressing(p):
                if let left = runner.itemTimeLeft(p) {
                    Text("\(size) · \(Words.timeLeft(left))").foregroundStyle(.secondary)
                } else {
                    Text("\(size) · Compressing").foregroundStyle(.secondary)
                }
            case .saving:
                Text("Adding to Photos…").foregroundStyle(.secondary)
            case let .done(input, output):
                SizeChange(before: Bytes.format(input), after: Bytes.format(output))
            case .skipped(.alreadySmall):
                Text("Already as small as it gets. Original kept.").foregroundStyle(.secondary)
            case .skipped(.byYou):
                Text("Skipped. Original kept.").foregroundStyle(.secondary)
            case let .failed(message):
                Text(message).foregroundStyle(Color.warning)
            case .stopped:
                Text("Stopped. Original kept.").foregroundStyle(.secondary)
            case .notStarted:
                Text("Not started").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch entry.state {
        case let .done(input, output):
            Text("−\(Bytes.percentSmaller(before: input, after: output))%")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Color.savings).monospacedDigit()
        case .skipped:
            Text("Skipped").font(.footnote).foregroundStyle(.secondary)
        case .failed:
            Button("Retry") { runner.retry(entry.id) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        case .compressing, .downloading:
            Text("\(Int((progress(of: entry.state) * 100).rounded()))%")
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        default:
            EmptyView()
        }
    }
}

private struct OutOfSpaceCard: View {
    let runner: BatchRunner
    let item: MediaItem
    let needed: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text("Your iPhone is out of space").font(.headline)
            } icon: {
                Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(Color.warning)
            }
            Text("This \(item.isVideo ? String(localized: "video") : String(localized: "photo")) needs about \(Bytes.estimate(needed)) for its copy, and \(Bytes.format(runner.freeNow)) is free. Your finished copies are safe.")
                .font(.subheadline)
            if runner.stillShort {
                Text("Still not enough space.").font(.footnote.weight(.semibold)).foregroundStyle(Color.warning)
            }
            HStack(spacing: 10) {
                Button("Try Again") { runner.tryAgain() }
                    .buttonStyle(.borderedProminent)
                Button(item.isVideo ? "Skip This Video" : "Skip This Photo") { runner.skipCurrent() }
                    .buttonStyle(.bordered)
            }
            Text("To make room, delete apps or files in Settings › General › iPhone Storage, then try again. Squeeze starts again by itself once there's enough space.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}
