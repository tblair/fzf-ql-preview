import Foundation

/// Name colours from LS_COLORS, the setting that eza, ls and fd share.
public struct LSColors: Sendable {
    private var types: [String: String] = [:]
    private var suffixes: [String: String] = [:]

    static let fallback = "di=1;34:ln=36:ex=1;32:*.zip=31:*.tar=31:*.gz=31:*.jpg=35:*.png=35:*.svg=35:*.mp4=35:*.mp3=36"

    public init(_ text: String? = ProcessInfo.processInfo.environment["LS_COLORS"]) {
        let source = text.flatMap { $0.isEmpty ? nil : $0 } ?? Self.fallback
        for item in source.split(separator: ":") {
            guard let equals = item.lastIndex(of: "=") else { continue }
            let (key, codes) = (item[..<equals], String(item[item.index(after: equals)...]))
            // These codes are sent to the terminal, so accept nothing but colour numbers.
            guard codes.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ";") }) else { continue }
            if key.hasPrefix("*") {
                suffixes[key.dropFirst().lowercased()] = codes
            } else {
                types[String(key)] = codes
            }
        }
    }

    public func codes(for node: ArchiveContents.Node) -> String {
        if node.linkTarget != nil { return types["ln"].flatMap { $0 == "target" ? nil : $0 } ?? "36" }
        if node.isDirectory { return types["di"] ?? "1;34" }
        if node.permissions & 0o111 != 0, let codes = types["ex"] { return codes }
        // The longest match wins, so *.tar.gz beats *.gz.
        let name = node.name.lowercased()
        var start = name.startIndex
        while start < name.endIndex {
            if let codes = suffixes[String(name[start...])] { return codes }
            start = name.index(after: start)
        }
        return types["fi"] ?? ""
    }
}
