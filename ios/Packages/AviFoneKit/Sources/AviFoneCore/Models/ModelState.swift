import Foundation

/// Lifecycle of a downloadable on-device model (the summary model and the speech models).
public enum ModelState: Equatable, Sendable {
    /// Not checked yet.
    case probing
    case notDownloaded(resumeBytes: Int64, totalBytes: Int64?)
    case downloading(bytes: Int64, totalBytes: Int64?)
    case verifying
    /// Unpacking an archive after the download was verified.
    case installing
    case ready
    case failed(reason: String, resumeBytes: Int64)

    /// A download, check or unpacking is under way.
    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .installing: true
        default: false
        }
    }

    /// A tap on Download makes sense.
    public var canDownload: Bool {
        switch self {
        case .notDownloaded, .failed: true
        default: false
        }
    }
}

/// One file of a model.
public struct RemoteFile: Hashable, Sendable {
    /// Name in the model directory once installed.
    public let name: String
    /// Nil for a member of an archive.
    public let url: URL?
    /// Exact size, checked after the download.
    public let sizeBytes: Int64
    /// Lower-case hex SHA-256, or nil to skip the hash check.
    public let sha256: String?

    public init(name: String, url: URL?, sizeBytes: Int64, sha256: String?) {
        self.name = name
        self.url = url
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}
