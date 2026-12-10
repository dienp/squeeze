import Photos
import SwiftUI

/// The Squeeze mark: two arrows pressing on a square.
nonisolated struct SqueezeGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 56
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(6, 6)); path.addLine(to: p(18, 18))
        path.move(to: p(18, 8.5)); path.addLine(to: p(18, 18)); path.addLine(to: p(8.5, 18))
        path.move(to: p(50, 50)); path.addLine(to: p(38, 38))
        path.move(to: p(38, 47.5)); path.addLine(to: p(38, 38)); path.addLine(to: p(47.5, 38))
        path.addRoundedRect(in: CGRect(origin: p(23.5, 23.5), size: CGSize(width: 9 * s, height: 9 * s)), cornerSize: CGSize(width: 2.5 * s, height: 2.5 * s))
        return path
    }
}

/// A photo or video thumbnail from PhotoKit, filling its frame.
struct Thumbnail: View {
    let id: String
    @State private var image: UIImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Rectangle().fill(.quaternary)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity)
                }
            }
            .task(id: id) {
                let target = CGSize(width: geo.size.width * displayScale, height: geo.size.height * displayScale)
                for await next in ThumbnailLoader.images(for: id, size: target) {
                    image = next
                }
            }
        }
        .accessibilityHidden(true)
    }
}

nonisolated enum ThumbnailLoader {
    private static let manager = PHCachingImageManager()

    /// A quick, low-quality image first, then the final one.
    static func images(for id: String, size: CGSize) -> AsyncStream<UIImage> {
        AsyncStream { continuation in
            guard size.width > 0, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
                continuation.finish()
                return
            }
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            let request = manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, info in
                if let image { continuation.yield(image) }
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !degraded { continuation.finish() }
            }
            continuation.onTermination = { _ in manager.cancelImageRequest(request) }
        }
    }
}

/// Small capsule label on thumbnails: "Squeezed", "Live".
struct Badge: View {
    let text: LocalizedStringResource
    var systemImage: String?

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(.black.opacity(0.55), in: .capsule)
    }
}

/// Before → after, with the after figure in green.
struct SizeChange: View {
    let before: String
    let after: String

    var body: some View {
        HStack(spacing: 4) {
            Text(before).foregroundStyle(.secondary)
            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary).accessibilityHidden(true)
            Text(after).foregroundStyle(Color.savings)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(before) to \(after)"))
    }
}

extension UIApplication {
    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { shared.open(url) }
    }

    static func openPhotos() {
        if let url = URL(string: "photos-redirect://") { shared.open(url) }
    }

    /// For UIKit-only pickers, such as the limited-library picker.
    static var topViewController: UIViewController? {
        let scene = shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
