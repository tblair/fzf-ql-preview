import Foundation

public enum Doctor {
    /// The first FZF release this is known to work with.
    static let minimumFZF = "0.76"

    public static func report(environment env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        var lines: [String] = []
        func add(_ label: String, _ value: String) {
            lines.append(label.padding(toLength: 12, withPad: " ", startingAt: 0) + value)
        }

        let path = Config.defaultPath(environment: env)
        var config = Config()
        do {
            config = try Config.load(path: path)
            add("Config", FileManager.default.fileExists(atPath: path) ? path : "\(path) (not there, using defaults)")
        } catch {
            add("Config", "PROBLEM: \(error)")
        }

        let terminal = TerminalInfo.detect(environment: env, override: config.graphics)
        add("Terminal", terminal.name)
        switch terminal.output {
        case .kitty: add("Images", "Kitty graphics")
        case .sixel: add("Images", "Sixel")
        case .auto, .none: add("Images", "None: files that cannot be listed show a text summary")
        }
        if terminal.insideTmux, terminal.output == .kitty, TmuxClient.current()?.allowsPassthrough != true {
            add("tmux", "PROBLEM: images need `set -g allow-passthrough on` in tmux.conf")
        }

        if let version = Shell.output("fzf", ["--version"])?.split(separator: " ").first {
            let isOld = version.compare(minimumFZF, options: .numeric) == .orderedAscending
            add("FZF", isOld ? "\(version) (older than \(minimumFZF), the oldest version tested)" : String(version))
        } else {
            add("FZF", "PROBLEM: not found")
        }
        let installed = OptionalTool.find(path: env["PATH"] ?? "")
        for tool in OptionalTool.allCases {
            add(tool.rawValue, installed[tool] != nil ? "found" : "not found, using \(tool.substitute)")
        }
        add("zoxide", OptionalTool.hasZoxide(path: env["PATH"] ?? "") ? "found" : "not found (optional)")
        let shell = UserShell(rawValue: ((env["SHELL"] ?? "") as NSString).lastPathComponent) ?? .zsh
        add("Shell", env["FZF_QL_PREVIEW_SCRIPT"] == nil
            ? "not set up: add \(shell.setupLine) to \(shell.startupFile)" : "set up")
        return lines.joined(separator: "\n")
    }
}
