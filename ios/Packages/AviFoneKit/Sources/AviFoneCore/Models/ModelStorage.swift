import Foundation

/// Where downloaded models live: Application Support, kept out of iCloud and device backups.
public enum ModelStorage {
    public static func directory(_ path: String) -> URL {
        let root = URL.applicationSupportDirectory.appending(path: "models", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = root
        try? excluded.setResourceValues(values)
        return root.appending(path: path, directoryHint: .isDirectory)
    }
}

extension URL {
    /// Size of the file here; 0 if there is none.
    public var fileSize: Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path(percentEncoded: false))
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
