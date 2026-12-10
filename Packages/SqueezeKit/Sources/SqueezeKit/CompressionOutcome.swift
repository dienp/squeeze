import Foundation

/// Why an item was left as it is.
public enum SkipReason: String, Codable, Sendable, Equatable {
    /// The copy would not be meaningfully smaller than the original.
    case alreadyOptimal
}

/// The result of compressing one file.
public enum CompressionOutcome: Sendable, Equatable {
    /// A smaller copy was written to `url`.
    case compressed(url: URL, inputBytes: Int64, outputBytes: Int64)
    /// No copy was kept.
    case skipped(SkipReason, inputBytes: Int64)

    public var inputBytes: Int64 {
        switch self {
        case let .compressed(_, input, _): input
        case let .skipped(_, input): input
        }
    }

    public var outputBytes: Int64? {
        if case let .compressed(_, _, output) = self { output } else { nil }
    }
}

public enum CompressionError: Error, Equatable, LocalizedError {
    case unreadableInput
    case noVideoTrack
    case encoderUnavailable(String)
    case writeFailed(String)
    case livePhotoUnpaired

    public var errorDescription: String? {
        switch self {
        case .unreadableInput: "The file couldn't be read."
        case .noVideoTrack: "The video has no picture track."
        case let .encoderUnavailable(name): "This device can't encode \(name)."
        case let .writeFailed(reason): "The copy couldn't be written. \(reason)"
        case .livePhotoUnpaired: "This Live Photo's motion couldn't be kept, so it was left as it is."
        }
    }
}

/// A copy has to be at least this much smaller than the original to be kept.
/// Below it, saving the copy isn't worth losing the original's exact bytes.
public let minimumSavingsRatio = 0.10

func fileSize(_ url: URL) -> Int64 {
    let values = try? url.resourceValues(forKeys: [.fileSizeKey])
    return Int64(values?.fileSize ?? 0)
}

public func isWorthKeeping(input: Int64, output: Int64) -> Bool {
    guard input > 0, output > 0 else { return false }
    return Double(output) <= Double(input) * (1 - minimumSavingsRatio)
}
