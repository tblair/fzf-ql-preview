import CArchive
import Darwin
import Foundation

/// What is inside an archive, as a folder tree.
public struct ArchiveContents {
    public final class Node {
        public let name: String
        public internal(set) var isDirectory: Bool
        public internal(set) var permissions: mode_t = 0
        /// For a folder, the total of everything inside it. Nil when the archive does not say.
        public internal(set) var size: Int64?
        public internal(set) var modified: Date?
        public internal(set) var linkTarget: String?
        public internal(set) var children: [String: Node] = [:]

        init(name: String, isDirectory: Bool) {
            self.name = name
            self.isDirectory = isDirectory
        }

        public var sortedChildren: [Node] {
            children.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    public var root = Node(name: "", isDirectory: true)
    public var format = "Archive"
    public var entryCount = 0
    public var isEncrypted = false
    /// Reading stopped early: too slow, too many entries, or damaged.
    public var partialReason: String?

    /// Adds an entry, creating the parent folders that many archives leave out.
    mutating func add(
        path: String, isDirectory: Bool, permissions: mode_t, size: Int64?, modified: Date?, linkTarget: String?
    ) {
        let parts = path.split(separator: "/").filter { $0 != "." }.prefix(256).map(String.init)
        guard let last = parts.last else { return }
        entryCount += 1
        var ancestors = [root]
        for part in parts.dropLast() {
            let parent = ancestors[ancestors.count - 1]
            let child = parent.children[part] ?? Node(name: part, isDirectory: true)
            child.isDirectory = true
            parent.children[part] = child
            ancestors.append(child)
        }
        let parent = ancestors[ancestors.count - 1]
        let node = parent.children[last] ?? Node(name: last, isDirectory: isDirectory)
        parent.children[last] = node
        node.permissions = permissions
        node.modified = modified
        node.linkTarget = linkTarget
        guard !isDirectory else {
            node.isDirectory = true
            return
        }
        // A tar can hold the same path twice; the later one replaces the earlier.
        let (change, overflow) = (size ?? 0).subtractingReportingOverflow(node.size ?? 0)
        node.size = size
        for folder in ancestors where size != nil && !overflow {
            folder.size = (folder.size ?? 0).addingReportingOverflow(change).partialValue
        }
    }
}

public enum ArchiveReader {
    public struct Failure: Error, Equatable {
        public var message: String
    }

    static let maxEntries = 100_000

    private static let archiveExtensions: Set<String> = [
        "7z", "a", "aar", "apk", "ar", "cab", "cb7", "cbr", "cbt", "cbz", "cpio", "crx", "deb", "ear", "ipa", "iso",
        "jar", "lha", "lzh", "pkg", "rar", "rpm", "tar", "taz", "tbz", "tbz2", "tgz", "tlz", "txz", "tzst", "war",
        "whl", "xar", "xpi", "zip",
    ]
    /// These hold either a tar or a single compressed file.
    private static let compressionExtensions: Set<String> = ["bz2", "gz", "lz", "lz4", "lzma", "xz", "z", "zst"]

    public static func handles(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return archiveExtensions.contains(ext) || compressionExtensions.contains(ext)
    }

    public static func isZip(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 4)) == Data([0x50, 0x4B, 0x03, 0x04])
    }

    /// Lists an archive without unpacking it to disk. A compressed tar has to be read from the
    /// start, so this returns whatever was found when time runs out.
    public static func read(_ path: String, timeout: TimeInterval) -> Result<ArchiveContents, Failure> {
        let reading = Reading()
        let done = DispatchSemaphore(value: 0)
        // Skipping one large entry can take longer than the timeout, so wait from outside.
        DispatchQueue.global(qos: .userInitiated).async {
            reading.run(path)
            done.signal()
        }
        let finished = done.wait(timeout: .now() + timeout) == .success
        return reading.finish(timedOut: !finished)
    }

    /// State shared by the reading thread and the one waiting for it, guarded by `lock`.
    private final class Reading: @unchecked Sendable {
        private let lock = NSLock()
        private var contents = ArchiveContents()
        private var failure: String?
        private var stopped = false

        func finish(timedOut: Bool) -> Result<ArchiveContents, Failure> {
            lock.lock()
            defer { lock.unlock() }
            stopped = true
            if timedOut { contents.partialReason = "stopped after the time limit" }
            if let failure {
                guard contents.entryCount > 0 else { return .failure(Failure(message: failure)) }
                contents.partialReason = failure
            }
            if timedOut, contents.entryCount == 0 { return .failure(Failure(message: "Took too long to read")) }
            return .success(contents)
        }

        func run(_ path: String) {
            // libarchive converts names using the C locale, which starts out as plain ASCII.
            setlocale(LC_CTYPE, "UTF-8")
            guard let archive = archive_read_new() else { return fail("Could not read the archive") }
            defer { archive_read_free(archive) }
            archive_read_support_filter_all(archive)
            archive_read_support_format_all(archive)

            // "Raw" accepts any file at all, so only offer it for a lone compressed file.
            let name = (path as NSString).lastPathComponent
            let inner = (name as NSString).deletingPathExtension
            let isLoneFile = compressionExtensions.contains((name as NSString).pathExtension.lowercased())
                && !inner.lowercased().hasSuffix(".tar")
            if isLoneFile { archive_read_support_format_raw(archive) }

            guard archive_read_open_filename(archive, path, 65536) == ARCHIVE_OK else {
                return fail(errorText(archive))
            }
            while true {
                var pointer: OpaquePointer?
                let status = archive_read_next_header(archive, &pointer)
                if status == ARCHIVE_EOF { return }
                guard status == ARCHIVE_OK || status == ARCHIVE_WARN, let entry = pointer else {
                    return fail(errorText(archive))
                }
                guard add(entry, archive: archive, loneName: isLoneFile ? inner : nil) else { return }
            }
        }

        /// Returns false when reading should stop.
        private func add(_ entry: OpaquePointer, archive: OpaquePointer, loneName: String?) -> Bool {
            let format = archive_format_name(archive).map { String(cString: $0) } ?? "Archive"
            let isRaw = format == "raw"
            let path = isRaw
                ? loneName ?? "data"
                : string(archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry)) ?? ""
            let link = string(archive_entry_symlink_utf8(entry) ?? archive_entry_symlink(entry))
            let isDirectory = archive_entry_filetype(entry) == S_IFDIR

            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return false }
            guard contents.entryCount < maxEntries else {
                contents.partialReason = "stopped after \(maxEntries) entries"
                return false
            }
            contents.format = isRaw ? "Compressed file" : Self.shortName(format)
            if archive_entry_is_encrypted(entry) != 0 { contents.isEncrypted = true }
            contents.add(
                path: path, isDirectory: isDirectory, permissions: archive_entry_perm(entry),
                size: archive_entry_size_is_set(entry) != 0 ? archive_entry_size(entry) : nil,
                modified: archive_entry_mtime_is_set(entry) != 0
                    ? Date(timeIntervalSince1970: Double(archive_entry_mtime(entry))) : nil,
                linkTarget: link)
            return true
        }

        /// libarchive names exact variants, such as "ZIP 2.0 (deflation)" or "GNU tar format".
        private static func shortName(_ format: String) -> String {
            let lowercased = format.lowercased()
            if lowercased.hasPrefix("zip") { return "Zip" }
            if lowercased.contains("tar") || lowercased.contains("pax") { return "Tar" }
            return format
        }

        private func string(_ pointer: UnsafePointer<CChar>?) -> String? {
            pointer.map { String(cString: $0) }
        }

        private func errorText(_ archive: OpaquePointer) -> String {
            string(archive_error_string(archive)) ?? "Could not read the archive"
        }

        private func fail(_ message: String) {
            lock.lock()
            failure = message
            lock.unlock()
        }
    }
}
