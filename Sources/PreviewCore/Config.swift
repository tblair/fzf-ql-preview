import Foundation
import TOMLDecoder

public struct Config: Equatable, Sendable {
    public struct FZF: Equatable, Sendable {
        public var ctrlT = true
        public var altC = true
        public var zoxide = true
        public var fzfTab = true
        public var treeKey = "ctrl-e"
    }

    /// Shell commands in which {} stands for the path. Nil picks the best one installed.
    public struct Commands: Equatable, Sendable {
        public var text: String?
        public var directory: String?
        public var directoryTree: String?
    }

    public struct Rule: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case render
            case command(String, tree: String?)
        }
        public var extensions: [String]
        public var action: Action
    }

    public var graphics = GraphicsProtocol.auto
    public var timeoutMS = 3000
    public var cacheMB = 200
    /// Download files that are only in iCloud in order to preview them.
    public var eagerICloudPreviews = false
    /// Longer than `timeoutMS`, because a download depends on the network.
    public var iCloudTimeoutMS = 15_000
    /// Folders that Quick Look draws as the document they hold. Apps are not here, because all it
    /// has for them is an icon.
    public var bundles = ["key", "numbers", "pages", "rtfd"]
    public var fzf = FZF()
    public var commands = Commands()
    /// The user's rules, which are checked before `builtInRules`.
    public var rules: [Rule] = []

    public init() {}

    public var timeout: TimeInterval { Double(timeoutMS) / 1000 }
    public var iCloudTimeout: TimeInterval { Double(iCloudTimeoutMS) / 1000 }

    /// Text on disk, but better drawn.
    public static let builtInRules = [Rule(extensions: ["svg"], action: .render)]

    // MARK: - Loading

    public struct Invalid: Error, CustomStringConvertible {
        public var description: String
    }

    public static func defaultPath(environment env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let base = env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (env["HOME"] ?? NSHomeDirectory()) + "/.config"
        return base + "/fzf-ql-preview/config.toml"
    }

    /// The defaults when there is no config file. Throws `Invalid` when there is a broken one.
    public static func load(path: String = defaultPath()) throws -> Config {
        guard FileManager.default.fileExists(atPath: path) else { return Config() }
        do {
            return try parse(String(contentsOfFile: path, encoding: .utf8))
        } catch let error as Invalid {
            throw Invalid(description: "\(path): \(error.description)")
        } catch {
            throw Invalid(description: "\(path): \(error)")
        }
    }

    public static func parse(_ toml: String) throws -> Config {
        let file = try TOMLDecoder().decode(File.self, from: toml)
        var config = Config()
        if let name = file.protocol {
            guard let value = GraphicsProtocol(rawValue: name) else {
                throw Invalid(description: "protocol must be auto, kitty, sixel or none, not \"\(name)\"")
            }
            config.graphics = value
        }
        if let value = file.timeout_ms {
            guard (1...60_000).contains(value) else { throw Invalid(description: "timeout_ms must be from 1 to 60000") }
            config.timeoutMS = value
        }
        if let value = file.cache_mb {
            guard (0...100_000).contains(value) else { throw Invalid(description: "cache_mb must be from 0 to 100000") }
            config.cacheMB = value
        }
        config.eagerICloudPreviews = file.eager_icloud_previews ?? config.eagerICloudPreviews
        if let value = file.icloud_timeout_ms {
            guard (1...600_000).contains(value) else { throw Invalid(description: "icloud_timeout_ms must be from 1 to 600000") }
            config.iCloudTimeoutMS = value
        }
        if let value = file.bundles { config.bundles = try value.map(checkedExtension) }
        config.fzf.ctrlT = file.fzf?.ctrl_t ?? config.fzf.ctrlT
        config.fzf.altC = file.fzf?.alt_c ?? config.fzf.altC
        config.fzf.zoxide = file.fzf?.zoxide ?? config.fzf.zoxide
        config.fzf.fzfTab = file.fzf?.fzf_tab ?? config.fzf.fzfTab
        if let key = file.fzf?.tree_key {
            guard key.range(of: "^[a-z0-9-]*$", options: .regularExpression) != nil else {
                throw Invalid(description: "tree_key must be an FZF key name such as \"ctrl-e\"")
            }
            config.fzf.treeKey = key
        }
        config.commands = Commands(
            text: file.commands?.text, directory: file.commands?.directory,
            directoryTree: file.commands?.directory_tree)
        config.rules = try (file.rules ?? []).map { rule in
            let extensions = try rule.extensions.map(checkedExtension)
            guard !extensions.isEmpty else { throw Invalid(description: "a rule has no extensions") }
            switch (rule.render ?? false, rule.command) {
            case (true, nil): return Rule(extensions: extensions, action: .render)
            case (false, let command?): return Rule(extensions: extensions, action: .command(command, tree: rule.tree_command))
            default:
                throw Invalid(description: "the rule for \(extensions.joined(separator: ", ")) needs either render = true or a command")
            }
        }
        return config
    }

    /// Extensions become shell patterns, so only allow characters that are safe there.
    private static func checkedExtension(_ text: String) throws -> String {
        let name = text.hasPrefix(".") ? String(text.dropFirst()) : text
        guard name.range(of: "^[A-Za-z0-9_+-]+(\\.[A-Za-z0-9_+-]+)*$", options: .regularExpression) != nil else {
            throw Invalid(description: "\"\(text)\" is not a file extension")
        }
        return name.lowercased()
    }

    private struct File: Decodable {
        struct FZF: Decodable {
            var ctrl_t: Bool?
            var alt_c: Bool?
            var zoxide: Bool?
            var fzf_tab: Bool?
            var tree_key: String?
        }
        struct Commands: Decodable {
            var text: String?
            var directory: String?
            var directory_tree: String?
        }
        struct Rule: Decodable {
            var extensions: [String]
            var render: Bool?
            var command: String?
            var tree_command: String?
        }
        var `protocol`: String?
        var timeout_ms: Int?
        var cache_mb: Int?
        var eager_icloud_previews: Bool?
        var icloud_timeout_ms: Int?
        var bundles: [String]?
        var fzf: FZF?
        var commands: Commands?
        var rules: [Rule]?
    }

    /// Shown by `config --default`. Every setting is commented out, so it changes nothing as is.
    public static let starter = """
        # fzf-ql-preview configuration. Uncomment a line to change it.
        # Open a new shell afterwards: `fzf-ql-preview init` reads this file at startup.

        # How to draw images: auto, kitty, sixel or none.
        # protocol = "auto"

        # Give up on a slow file after this long.
        # timeout_ms = 3000

        # Disk space for thumbnails in ~/Library/Caches/fzf-ql-preview. 0 keeps none.
        # cache_mb = 200

        # Download files that are only in iCloud when they are previewed.
        # eager_icloud_previews = false

        # How long a preview waits for such a download.
        # icloud_timeout_ms = 15000

        # Folders to preview as a single file. The tree view still shows what is inside.
        # bundles = ["key", "numbers", "pages", "rtfd"]

        # [fzf]
        # ctrl_t = true          # set up the Ctrl-T preview
        # alt_c = true           # set up the Alt-C preview
        # zoxide = true          # set up the preview in zoxide's `zi`, if installed
        # fzf_tab = true         # set up the fzf-tab preview
        # tree_key = "ctrl-e"    # switches between list and tree; "" for none

        # Commands run by sh, with {} replaced by the (already quoted) path.
        # By default bat and eza if installed when `init` runs, or else head, ls and find.
        # [commands]
        # text = "bat --color=always --style=numbers --line-range :500 -- {}"
        # directory = "eza --color=always -lh -- {}"
        # directory_tree = "eza --color=always -T -L 2 -- {}"

        # Choose what happens for some extensions. The first matching rule wins.
        # [[rules]]
        # extensions = ["html"]
        # render = true                      # draw it with Quick Look

        # [[rules]]
        # extensions = ["parquet"]
        # command = "some-tool {}"
        # tree_command = "some-tool --tree {}"   # optional

        """
}
