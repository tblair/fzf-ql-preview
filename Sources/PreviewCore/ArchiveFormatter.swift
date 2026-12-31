import Darwin
import Foundation

/// Prints archive contents the way eza prints folders.
public struct ArchiveFormatter {
    typealias Node = ArchiveContents.Node

    public var style: Style
    public var colors: LSColors
    public var now: Date
    static let maxLines = 1000
    static let treeDepth = 2

    public init(style: Style, colors: LSColors = LSColors(), now: Date = Date()) {
        self.style = style
        self.colors = colors
        self.now = now
    }

    public func format(_ contents: ArchiveContents, tree: Bool) -> String {
        var lines = [header(contents)]
        if let reason = contents.partialReason {
            lines.append(style.paint("Partial list: \(Text.printable(reason))", "33"))
        }
        lines.append("")

        // macOS puts file metadata in a second top-level folder. It is only noise here.
        var top = contents.root.sortedChildren.filter { $0.name != "__MACOSX" }
        if top.isEmpty { top = contents.root.sortedChildren }
        var wrapper: [String] = []
        while top.count == 1, top[0].isDirectory, !top[0].children.isEmpty, wrapper.count < 16 {
            wrapper.append(top[0].name)
            top = top[0].sortedChildren
        }
        if !wrapper.isEmpty {
            lines.append(style.paint(Text.printable(wrapper.joined(separator: "/") + "/"), colors.directory))
        }
        if tree {
            appendTree(top, prefix: "", depth: 1, to: &lines)
        } else {
            lines += list(top)
        }
        if lines.count > Self.maxLines {
            lines = lines.prefix(Self.maxLines) + [style.paint("… more not shown", "2")]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func header(_ contents: ArchiveContents) -> String {
        var parts = [contents.format, contents.entryCount == 1 ? "1 entry" : "\(contents.entryCount) entries"]
        if let size = contents.root.size { parts.append("\(Self.size(size)) unpacked") }
        if contents.isEncrypted { parts.append("encrypted") }
        return style.paint(Text.printable(parts.joined(separator: ", ")), "1")
    }

    // MARK: - List

    private func list(_ nodes: [Node]) -> [String] {
        guard !nodes.isEmpty else { return [] }
        let nodes = nodes.prefix(Self.maxLines)
        let sizes = nodes.map { $0.size.map(Self.size) ?? "-" }
        let dates = nodes.map { $0.modified.map(date) ?? "-" }
        let sizeWidth = max(4, sizes.map(\.count).max() ?? 0)
        let dateWidth = max(13, dates.map(\.count).max() ?? 0)

        let titles = [("Permissions", 0), ("Size", sizeWidth - 4), ("Date Modified", 0), ("Name", dateWidth - 13)]
        var lines = [titles.map { String(repeating: " ", count: $0.1) + style.paint($0.0, "4") }.joined(separator: " ")]
        for (index, node) in nodes.enumerated() {
            let size = sizes[index]
            let codes = size == "-" ? "1;90" : size.last!.isLetter ? "1;32" : "32"
            lines.append([
                permissions(node) + " ",
                String(repeating: " ", count: sizeWidth - size.count) + style.paint(size, codes),
                style.paint(dates[index], "34") + String(repeating: " ", count: dateWidth - dates[index].count),
                name(node),
            ].joined(separator: " "))
        }
        return lines
    }

    private func permissions(_ node: Node) -> String {
        let isLink = node.linkTarget != nil
        var out = isLink ? style.paint("l", "36") : node.isDirectory ? style.paint("d", colors.directory) : "."
        // Zips made on Windows, and folders an archive only implies, carry no permissions.
        guard node.permissions != 0 else { return out + style.paint("---------", "1;90") }
        for (index, letter) in "rwxrwxrwx".enumerated() {
            guard node.permissions & (0o400 >> mode_t(index)) != 0 else {
                out += style.paint("-", "1;90")
                continue
            }
            let codes = ["33", "31", "32"][index % 3]
            out += style.paint(String(letter), index == 0 ? "1;33" : codes)
        }
        return out
    }

    private func name(_ node: Node) -> String {
        let name = style.paint(Text.printable(node.name), colors.codes(for: node))
        guard let target = node.linkTarget else { return name }
        return name + style.paint(" -> ", "1;90") + Text.printable(target)
    }

    // MARK: - Tree

    private func appendTree(_ nodes: [Node], prefix: String, depth: Int, to lines: inout [String]) {
        for (index, node) in nodes.enumerated() {
            guard lines.count <= Self.maxLines else { return }
            let isLast = index == nodes.count - 1
            var line = style.paint(prefix + (isLast ? "└── " : "├── "), "1;90") + name(node)
            let hidden = depth == Self.treeDepth ? node.children.count : 0
            if hidden > 0 { line += style.paint(" (\(hidden) \(hidden == 1 ? "item" : "items"))", "2") }
            lines.append(line)
            if depth < Self.treeDepth {
                appendTree(node.sortedChildren, prefix: prefix + (isLast ? "    " : "│   "), depth: depth + 1, to: &lines)
            }
        }
    }

    // MARK: - Values

    /// eza's short form: 171, 4.3k, 21k.
    static func size(_ bytes: Int64) -> String {
        guard bytes >= 1000 else { return String(bytes) }
        var value = Double(bytes)
        var unit = ""
        for next in ["k", "M", "G", "T", "P", "E"] where value >= 999.5 {
            value /= 1000
            unit = next
        }
        return String(format: value < 9.95 ? "%.1f" : "%.0f", value) + unit
    }

    private func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        formatter.dateFormat = sameYear ? "dd MMM HH:mm" : "dd MMM  yyyy"
        return formatter.string(from: date)
    }
}

extension LSColors {
    var directory: String { codes(for: ArchiveContents.Node(name: "", isDirectory: true)) }
}
