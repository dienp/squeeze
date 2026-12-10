import Foundation

public enum Bytes {
    /// "1.82 GB", "560 MB", "12.4 MB". Decimal units, like iPhone Storage.
    public static func format(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 MB" }
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 { return String(format: "%.2f GB", mb / 1000) }
        if mb >= 10 { return String(format: "%.0f MB", mb) }
        if mb >= 1 { return String(format: "%.1f MB", mb) }
        return String(format: "%.0f KB", max(Double(bytes) / 1000, 1))
    }

    /// Rounded for estimates: "about 700 MB" rather than a falsely precise "694.85 MB".
    public static func estimate(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 { return String(format: "%.2f GB", mb / 1000) }
        if mb >= 200 { return "\(Int((mb / 50).rounded()) * 50) MB" }
        return format(bytes)
    }

    /// "71%" smaller, from before and after sizes.
    public static func percentSmaller(before: Int64, after: Int64) -> Int {
        guard before > 0 else { return 0 }
        return Int((100 * (1 - Double(after) / Double(before))).rounded())
    }
}
