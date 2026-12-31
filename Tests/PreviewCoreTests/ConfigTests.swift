import Foundation
import Testing

@testable import PreviewCore

@Suite struct ConfigTests {
    @Test func missingFileGivesDefaults() throws {
        #expect(try Config.load(path: "/nonexistent/config.toml") == Config())
    }

    @Test func starterChangesNothing() throws {
        #expect(try Config.parse(Config.starter) == Config())
    }

    /// The starter documents each default, so it must still be valid with the comments removed.
    @Test func starterIsValidWhenUncommented() throws {
        let settings = Config.starter.split(separator: "\n").filter {
            $0.range(of: #"^# (\[|[a-z_]+ = )"#, options: .regularExpression) != nil
        }
        let config = try Config.parse(settings.map { String($0.dropFirst(2)) }.joined(separator: "\n"))
        #expect(config.timeoutMS == Config().timeoutMS)
        #expect(config.cacheMB == Config().cacheMB)
        #expect(config.iCloudTimeoutMS == Config().iCloudTimeoutMS)
        #expect(config.eagerICloudPreviews == Config().eagerICloudPreviews)
        #expect(config.bundles == Config().bundles)
        #expect(config.fzf == Config().fzf)
        #expect(config.rules.count == 2)
    }

    @Test func partialConfigKeepsOtherDefaults() throws {
        let config = try Config.parse("""
            protocol = "sixel"
            cache_mb = 0
            eager_icloud_previews = true
            icloud_timeout_ms = 60000
            [fzf]
            tree_key = ""
            [commands]
            text = "cat {}"
            [[rules]]
            extensions = [".PARQUET", "tar.gz"]
            command = "tool {}"
            """)
        #expect(config.graphics == .sixel)
        #expect(config.cacheMB == 0)
        #expect(config.eagerICloudPreviews)
        #expect(config.iCloudTimeout == 60)
        #expect(config.timeout == 3)
        #expect(config.timeoutMS == 3000)
        #expect(config.fzf.treeKey == "")
        #expect(config.fzf.ctrlT)
        #expect(config.commands.text == "cat {}")
        #expect(config.commands.directory == nil)
        #expect(config.rules == [.init(extensions: ["parquet", "tar.gz"], action: .command("tool {}", tree: nil))])
    }

    @Test(arguments: [
        "protocol = \"tektronix\"",
        "timeout_ms = 0",
        "icloud_timeout_ms = 0",
        "timeout_ms = \"soon\"",
        "cache_mb = -1",
        "protocol = ",
        "[fzf]\ntree_key = \"x:execute(ls)\"",
        "[[rules]]\nextensions = [\"a) rm x;; b\"]\nrender = true",
        "[[rules]]\nextensions = [\"*\"]\nrender = true",
        "[[rules]]\nextensions = [\"a\"]",
        "[[rules]]\nextensions = [\"a\"]\nrender = true\ncommand = \"x\"",
        "[[rules]]\nextensions = []\nrender = true",
    ])
    func rejectsBrokenConfig(toml: String) {
        #expect(throws: (any Error).self) { try Config.parse(toml) }
    }

    @Test func pathFollowsXDG() {
        #expect(Config.defaultPath(environment: ["XDG_CONFIG_HOME": "/x", "HOME": "/h"]) == "/x/fzf-ql-preview/config.toml")
        #expect(Config.defaultPath(environment: ["XDG_CONFIG_HOME": "", "HOME": "/h"]) == "/h/.config/fzf-ql-preview/config.toml")
    }
}
