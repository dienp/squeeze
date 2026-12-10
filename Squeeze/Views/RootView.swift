import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.access {
            case .checking:
                Color(.systemGroupedBackground).ignoresSafeArea()
            case .notDetermined:
                WelcomeView()
            case .denied:
                AccessDeniedView()
            case .limited, .full:
                LibraryView()
            }
        }
        .animation(.default, value: model.access)
        .fullScreenCover(item: $model.batch) { runner in
            BatchFlowView(runner: runner)
                .interactiveDismissDisabled()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshAccess()
                model.refreshFreeSpace()
            }
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var asking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 16) {
                    SqueezeGlyph()
                        .stroke(.white, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                        .padding(14)
                        .frame(width: 80, height: 80)
                        .background(Color.accentColor.gradient, in: .rect(cornerRadius: 20))
                        .accessibilityHidden(true)
                    Text("Squeeze")
                        .font(.largeTitle.bold())
                    Text("Shrink photos and videos to a fraction of their size, at a quality you choose, and free up space on your iPhone.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 24) {
                    Feature(symbol: "chart.bar.xaxis", title: "Biggest files first",
                            detail: "Your library sorted by size, so a few taps free gigabytes.")
                    Feature(symbol: "sun.max", title: "Apple's own formats",
                            detail: "Hardware-encoded HEIC and HEVC. Dates, places and HDR stay with every copy.")
                    Feature(symbol: "checkmark.shield", title: "Private and on-device",
                            detail: "Nothing is uploaded. Originals stay until you choose to remove them.")
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 48)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                Button {
                    asking = true
                    Task { await model.requestAccess(); asking = false }
                } label: {
                    Text("Allow Photos Access")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(asking)
                Text("You can pick specific photos instead of your whole library. Full access lets Squeeze find your largest files.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)
            .frame(maxWidth: 560)
        }
    }

    private struct Feature: View {
        let symbol: String
        let title: LocalizedStringResource
        let detail: LocalizedStringResource

        var body: some View {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct AccessDeniedView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Photos Access Is Off", systemImage: "photo.badge.exclamationmark")
        } description: {
            Text("Squeeze needs access to your photos and videos to find the largest ones and make smaller copies. Nothing leaves your iPhone.")
        } actions: {
            Button("Open Settings") { UIApplication.openSettings() }
                .buttonStyle(.glassProminent)
        }
    }
}
