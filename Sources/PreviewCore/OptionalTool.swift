import Foundation

/// Tools that previews use when they are installed. macOS has a substitute for each.
public enum OptionalTool: String, CaseIterable, Sendable {
    case bat, eza, rg

    var substitute: String {
        switch self {
        case .bat: "head"
        case .eza: "ls and find"
        case .rg: "grep"
        }
    }

    /// The first match for each tool on a PATH. Nothing is run, to keep shell startup fast.
    public static func find(path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> [OptionalTool: String] {
        let folders = path.split(separator: ":")
        var found: [OptionalTool: String] = [:]
        for tool in allCases {
            found[tool] = locate(tool.rawValue, in: folders)
        }
        return found
    }

    /// zoxide is not a tool that previews use, but its `zi` list can show them.
    public static func hasZoxide(path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> Bool {
        locate("zoxide", in: path.split(separator: ":")) != nil
    }

    private static func locate(_ name: String, in folders: [Substring]) -> String? {
        folders.lazy.map { "\($0)/\(name)" }.first { file in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: file, isDirectory: &isFolder)
                && !isFolder.boolValue && FileManager.default.isExecutableFile(atPath: file)
        }
    }

    /// The folders that hold the real programs behind any mise shims. A shim starts mise, which
    /// then starts the tool, and that costs more than most previews do.
    public static func foldersBehindShims(_ found: [OptionalTool: String]) -> [String] {
        // Every shim is a link to mise itself.
        let shims = found.compactMapValues { file -> String? in
            let target = URL(fileURLWithPath: file).resolvingSymlinksInPath()
            return target.lastPathComponent == "mise" ? target.path : nil
        }
        // One call lists every tool's folder. `mise which` would need a call for each tool.
        guard let mise = shims.values.first, let output = Shell.output(mise, ["bin-paths"], timeout: 1) else { return [] }
        let real = find(path: output.split(separator: "\n").joined(separator: ":"))
        var folders: [String] = []
        for tool in allCases where shims[tool] != nil {
            guard let file = real[tool] else { continue }
            let folder = (file as NSString).deletingLastPathComponent
            if !folders.contains(folder) { folders.append(folder) }
        }
        return folders
    }
}
