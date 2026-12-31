import CryptoKit
import Foundation

/// PNG thumbnails kept on disk, so that returning to a file is instant and the terminal can read
/// the image itself.
public struct ThumbnailCache: Sendable {
    public let directory: URL
    public let limit: Int

    public init(directory: URL = ThumbnailCache.defaultDirectory, limitMB: Int) {
        self.directory = directory
        self.limit = max(limitMB, 0) * 1_000_000
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("fzf-ql-preview", isDirectory: true)
    }

    /// Changes whenever the file or the preview size does.
    public static func key(for file: FileInfo, width: Int, height: Int) -> String {
        let modified = file.modified.timeIntervalSince1970
        let text = "v1\0\(file.path)\0\(modified)\0\(file.size)\0\(width)x\(height)"
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func imageID(for key: String) -> UInt32 {
        UInt32(key.prefix(6), radix: 16) ?? 1
    }

    public func url(for key: String) -> URL {
        directory.appendingPathComponent(key + ".png")
    }

    public func find(_ key: String) -> URL? {
        guard limit > 0 else { return nil }
        let url = url(for: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // Marks it as recently used, for pruning.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    public func store(_ png: Data, as key: String) -> URL? {
        guard limit > 0 else { return nil }
        let url = url(for: key)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try png.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        prune(keeping: url)
        return url
    }

    /// Deletes the least recently used thumbnails until the rest fit the limit.
    func prune(keeping kept: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        var files = thumbnails(keys).compactMap { url -> (url: URL, size: Int, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.size }
        files.sort { $0.date < $1.date }
        for file in files where total > limit && file.url.lastPathComponent != kept.lastPathComponent {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    /// Returns how many thumbnails were deleted.
    @discardableResult
    public func clear() -> Int {
        thumbnails([]).filter { (try? FileManager.default.removeItem(at: $0)) != nil }.count
    }

    private func thumbnails(_ keys: Set<URLResourceKey>) -> [URL] {
        let all = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        return (all ?? []).filter { $0.pathExtension == "png" }
    }
}
