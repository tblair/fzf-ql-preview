import Darwin
import Foundation
import UniformTypeIdentifiers

/// Facts about a file that can be read without opening it, so an iCloud file that has not been
/// downloaded stays that way.
public struct FileInfo: Sendable {
    public var path: String
    public var size: Int64
    public var modified: Date
    public var created: Date
    public var mode: mode_t
    /// The contents are only in the cloud. Reading them would start a download.
    public var isDataless: Bool
    public var linkTarget: String?

    public init?(path: String) {
        let url = URL(fileURLWithPath: path)
        self.path = url.path
        var link = stat()
        guard lstat(self.path, &link) == 0 else { return nil }
        var target = link
        if link.st_mode & S_IFMT == S_IFLNK {
            linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: self.path)
            // A broken link is described as the link itself.
            if stat(self.path, &target) != 0 { target = link }
        }
        size = target.st_size
        mode = target.st_mode
        modified = Date(target.st_mtimespec)
        created = Date(target.st_birthtimespec)
        isDataless = target.st_flags & UInt32(SF_DATALESS) != 0
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var pathExtension: String { (path as NSString).pathExtension.lowercased() }
    public var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
    public var isRegularFile: Bool { mode & S_IFMT == S_IFREG }

    public var kind: String {
        switch mode & S_IFMT {
        case S_IFLNK: return "Broken link"
        case S_IFIFO: return "Named pipe"
        case S_IFSOCK: return "Socket"
        case S_IFCHR, S_IFBLK: return "Device"
        case S_IFDIR where pathExtension.isEmpty: return "Folder"
        default: break
        }
        guard !pathExtension.isEmpty, let type = UTType(filenameExtension: pathExtension) else { return "File" }
        return type.localizedDescription ?? "\(pathExtension.uppercased()) file"
    }

    /// The text shown when there is nothing to draw.
    public func summary(style: Style, note: String? = nil) -> String {
        var rows = [("Kind", kind)]
        if let linkTarget { rows.append(("Link to", Text.printable(linkTarget))) }
        if isRegularFile {
            rows.append(("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
        }
        let format = Date.FormatStyle(date: .abbreviated, time: .shortened)
        rows.append(("Created", created.formatted(format)))
        rows.append(("Modified", modified.formatted(format)))
        if isDataless { rows.append(("iCloud", "Not downloaded")) }

        var out = style.paint(Text.printable(name), "1") + "\n\n"
        for (label, value) in rows {
            out += style.paint(label.padding(toLength: 10, withPad: " ", startingAt: 0), "2") + value + "\n"
        }
        if let note { out += "\n" + style.paint(Text.printable(note), "33") + "\n" }
        return out
    }
}

private extension Date {
    init(_ time: timespec) {
        self.init(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }
}

/// Adds terminal colours, unless the user asked for none.
public struct Style: Sendable {
    public var enabled: Bool

    public init(enabled: Bool) { self.enabled = enabled }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        enabled = (environment["NO_COLOR"] ?? "").isEmpty
    }

    public func paint(_ text: String, _ codes: String) -> String {
        enabled && !codes.isEmpty ? "\u{1B}[\(codes)m\(text)\u{1B}[0m" : text
    }
}

public enum Text {
    /// Escapes characters that could control the terminal. File names are untrusted input.
    public static func printable(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            // Format characters include the ones that reverse text to disguise a name.
            case .control, .lineSeparator, .paragraphSeparator, .surrogate:
                out.append(contentsOf: "\\u{\(String(scalar.value, radix: 16))}".unicodeScalars)
            case .format where (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value):
                out.append(contentsOf: "\\u{\(String(scalar.value, radix: 16))}".unicodeScalars)
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }
}
