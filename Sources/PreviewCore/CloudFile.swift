import Foundation

/// Fetches files whose contents are only in the cloud.
public enum CloudFile {
    static let unfinished = "Still downloading. Come back to this file to see it."

    /// Returns whether the contents arrived in time. An iCloud download carries on after a
    /// timeout, because the system does it rather than this program.
    public static func download(_ path: String, timeout: TimeInterval) -> Bool {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let deadline = Date(timeIntervalSinceNow: timeout)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
            } catch {
                // Other cloud services fetch a file when something reads it.
                guard let file = try? FileHandle(forReadingFrom: url) else { return }
                _ = try? file.read(upToCount: 1)
            }
        }
        while isDataless(url.path) {
            guard Date() < deadline else { return false }
            usleep(20_000)
        }
        return true
    }

    private static func isDataless(_ path: String) -> Bool {
        FileInfo(path: path)?.isDataless ?? false
    }

    /// Downloads if needed. Returns nil once the file can be read, or else what to show instead.
    public static func fetch(_ path: String, timeout: TimeInterval, style: Style = Style()) -> String? {
        guard let file = FileInfo(path: path), file.isDataless, !download(file.path, timeout: timeout) else { return nil }
        return file.summary(style: style, note: unfinished)
    }
}
