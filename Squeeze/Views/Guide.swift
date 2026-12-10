import SwiftUI

/// The first-run walkthrough. It runs inside the real screens, one step per screen, from picking
/// something to getting the space back, and ends after the first batch that made a copy.
enum GuideStep: Int, CaseIterable {
    case pick = 1, compress, start, freeUp

    var title: LocalizedStringResource {
        switch self {
        case .pick: "Pick a photo or video"
        case .compress: "Tap Compress"
        case .start: "Choose quality, then start"
        case .freeUp: "Done! Now get the space back"
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .pick: "The biggest ones are at the top. Tap one to pick it, or swipe across a few."
        case .compress: "Next you'll see how much smaller it gets. Nothing changes until you start."
        case .start: "Balanced looks the same on iPhone and TV. Tap Preview to compare first, or Compress to begin."
        case .freeUp: "Your smaller copies are in Photos, next to the originals. Tap Free Up to remove the originals. You can bring them back for 30 days."
        }
    }

    var symbol: String {
        switch self {
        case .pick: "hand.tap"
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .start: "slider.horizontal.3"
        case .freeUp: "sparkles"
        }
    }
}

/// One step of the walkthrough: where you are, what to do, and a way out.
struct GuideCard: View {
    let step: GuideStep
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: step.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.gradient, in: .circle)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Step \(step.rawValue) of \(GuideStep.allCases.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                    dots
                    Spacer(minLength: 0)
                    Button(step == .freeUp ? "Got It" : "Skip") { finish() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                        .accessibilityLabel(step == .freeUp ? Text("Got it, end the walkthrough") : Text("Skip the walkthrough"))
                }
                Text(step.title)
                    .font(.headline)
                Text(step.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Walkthrough, step \(step.rawValue) of \(GuideStep.allCases.count)"))
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .id(step)
    }

    private var dots: some View {
        HStack(spacing: 4) {
            ForEach(GuideStep.allCases, id: \.self) { s in
                Capsule()
                    .fill(s.rawValue <= step.rawValue ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: s == step ? 14 : 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    private func finish() {
        withAnimation(.smooth) { model.settings.guideFinished = true }
    }
}

extension View {
    /// A soft, breathing ring that points at what to tap next in the walkthrough.
    func guideHighlight<S: InsettableShape>(_ active: Bool, in shape: S) -> some View {
        overlay {
            if active {
                GuideRing(shape: shape).allowsHitTesting(false)
            }
        }
    }
}

private struct GuideRing<S: InsettableShape>: View {
    let shape: S
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            shape.strokeBorder(Color.accentColor, lineWidth: 3)
        } else {
            shape
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .phaseAnimator([false, true]) { ring, on in
                    ring
                        .opacity(on ? 1 : 0.35)
                        .shadow(color: Color.accentColor.opacity(on ? 0.6 : 0), radius: on ? 8 : 0)
                } animation: { _ in .easeInOut(duration: 0.9) }
        }
    }
}
