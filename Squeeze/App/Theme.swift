import SwiftUI
import SqueezeKit

extension Color {
    /// Savings figures: "1.70 GB smaller", "−75%".
    static let savings = Color(light: 0x1A7F37, dark: 0x30D158)
    /// Out of space, paused.
    static let warning = Color(light: 0xA34F00, dark: 0xFF9F0A)

    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        })
    }
}

extension QualityPreset {
    var name: LocalizedStringResource {
        switch self {
        case .high: "High Quality"
        case .balanced: "Balanced"
        case .maxSavings: "Max Savings"
        }
    }

    var detail: LocalizedStringResource {
        switch self {
        case .high: "Looks the same even zoomed in"
        case .balanced: "No visible difference on iPhone or TV"
        case .maxSavings: "1080p video, softer fine detail"
        }
    }
}

extension PhotoFormat {
    var name: String { self == .heic ? "HEIC" : "JPEG" }
}

extension VideoCodec {
    var name: String { self == .hevc ? "HEVC (H.265)" : "H.264" }
    var shortName: String { self == .hevc ? "HEVC" : "H.264" }
}

extension VideoResolution {
    var name: LocalizedStringResource {
        switch self {
        case .original: "Keep original"
        case .uhd4K: "4K"
        case .fullHD: "1080p"
        case .hd: "720p"
        }
    }
}

extension CompressionSettings {
    /// "Balanced", or "Custom" once anything was changed.
    var presetName: String {
        matchingPreset.map { String(localized: $0.name) } ?? String(localized: "Custom")
    }
}

/// Numbers with words, the way the canvas writes them.
nonisolated enum Words {
    static func items(_ count: Int) -> String {
        count == 1 ? String(localized: "1 item") : String(localized: "\(count) items")
    }

    /// Title case, for navigation titles: "Compress 4 Items".
    static func itemsTitle(_ count: Int) -> String {
        count == 1 ? String(localized: "1 Item") : String(localized: "\(count) Items")
    }

    static func videos(_ count: Int) -> String {
        count == 1 ? String(localized: "1 video") : String(localized: "\(count) videos")
    }

    static func photos(_ count: Int) -> String {
        count == 1 ? String(localized: "1 photo") : String(localized: "\(count) photos")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func timeLeft(_ seconds: TimeInterval) -> String {
        if seconds < 45 { return String(localized: "Less than a minute left") }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return minutes == 1 ? String(localized: "About 1 min left") : String(localized: "About \(minutes) min left") }
        let hours = Double(seconds) / 3600
        return String(localized: "About \(String(format: "%.1f", hours)) h left")
    }
}
