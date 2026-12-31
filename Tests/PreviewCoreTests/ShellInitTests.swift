import Foundation
import Testing

@testable import PreviewCore

/// Runs the generated script with stand-ins that report how they were called.
private struct Harness {
    let temp: TempFolder
    var config = Config()
    let tools: Set<OptionalTool>

    init(tools: Set<OptionalTool> = [.bat, .eza]) throws {
        temp = try TempFolder()
        self.tools = tools
        for tool in tools.subtracting([.rg]).map(\.rawValue) + ["it's helper"] {
            let label = tool == "it's helper" ? "HELPER" : tool
            try temp.write("tools/\(tool)", "#!/bin/sh\nprintf '\(label)'; for a; do printf ' [%s]' \"$a\"; done\n", mode: 0o755)
        }
    }

    func preview(_ path: String, tree: Bool = false) throws -> String {
        // A quote in the program's own path must survive too.
        let script = ShellInit(config: config, executable: temp.path("tools/it's helper"), tools: tools).script()
        var environment = ["PATH": temp.path("tools") + ":/usr/bin:/bin"]
        // The real rg, because what matters is how it judges files.
        if tools.contains(.rg) {
            environment = ProcessInfo.processInfo.environment
            environment["PATH"] = temp.path("tools") + ":" + (environment["PATH"] ?? "")
        }
        if tree { environment["FZF_QL_PREVIEW_TREE"] = "1" }
        return try temp.run("/bin/sh", "-c", script, "preview", path, environment: environment)
    }
}

/// fish does not come with macOS, so its tests only run where it is installed.
private let shells: [(shell: UserShell, path: String)] = [(.zsh, "/bin/zsh"), (.bash, "/bin/bash")]
    + (Shell.output("which", ["fish"]).map { [(.fish, $0.trimmingCharacters(in: .newlines))] } ?? [])

private func startupFlag(_ shell: UserShell) -> String {
    switch shell {
    case .zsh: "-f"
    case .bash: "--norc"
    case .fish: "--no-config"
    }
}

private let binary = "\u{0}\u{1}\u{2}binary\u{0}"

@Suite struct ShellInitTests {
    @Test(arguments: ["notes", "a b.txt", "it's.txt", "\"q\".md", "$HOME.txt", "`id`.txt", "$(id).txt", "-n", "a;b", "*", "new\nline"])
    func textGoesToBatWithoutStartingTheHelper(name: String) throws {
        let harness = try Harness()
        try harness.temp.write(name, "text\n")
        let shown = name.hasPrefix("-") ? "./" + name : name
        let output = try harness.preview(name)
        #expect(output.hasPrefix("bat ") && output.hasSuffix(" [--] [\(shown)]"), "\(output)")
    }

    @Test func emptyFilesAreText() throws {
        let harness = try Harness()
        try harness.temp.write("empty.bin", "")
        #expect(try harness.preview("empty.bin").hasPrefix("bat "))
    }

    @Test func foldersGoToEza() throws {
        let harness = try Harness()
        try harness.temp.write("some dir/x", "x")
        #expect(try harness.preview("some dir") == "eza [--color=always] [-lh] [--] [some dir]")
        #expect(try harness.preview("some dir", tree: true) == "eza [--color=always] [-T] [-L] [2] [--] [some dir]")
    }

    @Test(arguments: ["photo.JPG", "no-extension", "a b.zip", "it's $x.pdf", "-rf"])
    func otherFilesGoToTheHelper(name: String) throws {
        let harness = try Harness()
        try harness.temp.write(name, binary)
        let shown = name.hasPrefix("-") ? "./" + name : name
        #expect(try harness.preview(name) == "HELPER [render] [\(shown)]")
        #expect(try harness.preview(name, tree: true) == "HELPER [render] [--tree] [\(shown)]")
    }

    /// Only the system can mark a file as cloud-only, so a stand-in for stat says that it is.
    @Test func cloudFilesAreOnlyFetchedWhenAskedTo() throws {
        var harness = try Harness()
        try harness.temp.write("a.txt", "text\n")
        try harness.temp.write("tools/stat", "#!/bin/sh\necho compressed,dataless\n", mode: 0o755)
        func preview() throws -> String {
            let script = ShellInit(config: harness.config, executable: harness.temp.path("tools/it's helper"), tools: harness.tools)
                .script().replacingOccurrences(of: "/usr/bin/stat", with: harness.temp.path("tools/stat"))
            return try harness.temp.run(
                "/bin/sh", "-c", script, "preview", "a.txt", environment: ["PATH": harness.temp.path("tools") + ":/usr/bin:/bin"])
        }
        #expect(try preview() == "HELPER [info] [a.txt]")

        harness.config.eagerICloudPreviews = true
        let fetched = try preview()
        #expect(fetched.hasPrefix("HELPER [fetch] [a.txt]\nbat ") || fetched.hasPrefix("HELPER [fetch] [a.txt]bat "), "\(fetched)")

        // Not here in time: fetch has said so, and nothing may read the file.
        try harness.temp.write("tools/it's helper", "#!/bin/sh\nprintf waiting; exit 1\n", mode: 0o755)
        #expect(try preview() == "waiting")
    }

    @Test func builtInRulesAndBundles() throws {
        let harness = try Harness()
        try harness.temp.write("a.SvG", "<svg/>")
        try harness.temp.write("My Notes.RTFD/TXT.rtf", "x")
        try harness.temp.write("Some.app/Contents/Info.plist", "x")
        #expect(try harness.preview("a.SvG") == "HELPER [render] [a.SvG]")
        #expect(try harness.preview("My Notes.RTFD") == "HELPER [render] [My Notes.RTFD]")
        #expect(try harness.preview("My Notes.RTFD/") == "HELPER [render] [My Notes.RTFD/]")
        #expect(try harness.preview("My Notes.RTFD", tree: true).hasPrefix("eza [--color=always] [-T]"))
        #expect(try harness.preview("Some.app").hasPrefix("eza [--color=always] [-lh]"))
    }

    @Test func pipesAndMissingFilesAreNotOpened() throws {
        let harness = try Harness()
        try harness.temp.run("/usr/bin/mkfifo", "pipe")
        try harness.temp.run("/bin/ln", "-s", "nowhere", "broken")
        #expect(try harness.preview("pipe") == "HELPER [info] [pipe]")
        #expect(try harness.preview("broken") == "HELPER [info] [broken]")
    }

    @Test func userRulesComeFirst() throws {
        var harness = try Harness()
        harness.config = try Config.parse("""
            [commands]
            text = "printf 'TEXT %s' {}"
            [[rules]]
            extensions = ["svg"]
            command = "printf 'LIST %s' {}"
            tree_command = "printf 'TREE %s' {}"
            """)
        try harness.temp.write("a b.svg", "<svg/>")
        try harness.temp.write("a.txt", "x")
        #expect(try harness.preview("a b.svg") == "LIST a b.svg")
        #expect(try harness.preview("a b.svg", tree: true) == "TREE a b.svg")
        #expect(try harness.preview("a.txt") == "TEXT a.txt")
    }

    @Test func worksWithoutOptionalTools() throws {
        let harness = try Harness(tools: [])
        try harness.temp.write("dir/inner/deep/x", "x")
        try harness.temp.write("a.txt", "hello\n")
        #expect(try harness.preview("a.txt") == "hello\n")
        #expect(try harness.preview("dir").contains("inner"))
        #expect(try harness.preview("dir", tree: true) == "inner\n    deep\n")
    }

    @Test(.enabled(if: OptionalTool.find()[.rg] != nil))
    func rgTellsTextFromOtherFiles() throws {
        let harness = try Harness(tools: [.bat, .rg])
        for (name, text) in [("a b.txt", "text\n"), ("-n", "text"), ("blank", "\n\n"), ("empty", "")] {
            try harness.temp.write(name, text)
            #expect(try harness.preview(name).hasPrefix("bat "), "\(name)")
        }
        for (name, text) in [("a b.png", binary), ("-rf", "text first\n" + binary)] {
            try harness.temp.write(name, text)
            #expect(try harness.preview(name).hasPrefix("HELPER [render]"), "\(name)")
        }
    }

    @Test func findsInstalledTools() throws {
        let temp = try TempFolder()
        try temp.write("one/bat", "", mode: 0o755)
        try temp.write("one/eza", "not a program")
        try temp.write("two/rg/inside", "a folder, not a program")
        try temp.write("two/bat", "", mode: 0o755)
        #expect(OptionalTool.find(path: temp.path("one") + "::" + temp.path("two")) == [.bat: temp.path("one/bat")])
        #expect(OptionalTool.find(path: "").isEmpty)
    }

    /// A stand-in for mise, with shims for all three tools but no folder for rg.
    private func miseShims(_ temp: TempFolder, script: String) throws -> [OptionalTool: String] {
        try temp.write("bin/mise", "#!/bin/sh\n" + script, mode: 0o755)
        try temp.write("real tools/bat", "#!/bin/sh\necho real bat\n", mode: 0o755)
        try temp.write("real tools/eza", "#!/bin/sh\necho real eza\n", mode: 0o755)
        try temp.write("shims/.keep", "")
        for tool in OptionalTool.allCases { try temp.run("/bin/ln", "-s", "../bin/mise", "shims/" + tool.rawValue) }
        return OptionalTool.find(path: temp.path("shims"))
    }

    @Test func skipsMiseShimsUntilTheirFolderGoesAway() throws {
        let temp = try TempFolder()
        let found = try miseShims(temp, script: """
            case $0 in */mise) echo '/nowhere'; echo '\(temp.path("real tools"))' ;; *) echo shim ;; esac
            """)
        let folders = OptionalTool.foldersBehindShims(found)
        #expect(folders == [temp.path("real tools")])

        try temp.write("a.txt", "x")
        let script = ShellInit(config: Config(), executable: "/x", tools: [.bat, .eza], toolFolders: folders).script()
        func preview(_ name: String) throws -> String {
            try temp.run("/bin/sh", "-c", script, "preview", name, environment: ["PATH": temp.path("shims") + ":/usr/bin:/bin"])
        }
        #expect(try preview("a.txt") == "real bat\n")
        #expect(try preview("shims") == "real eza\n")
        try temp.run("/bin/mv", "real tools", "upgraded")
        #expect(try preview("a.txt") == "shim\n")
    }

    @Test(arguments: ["exit 1", "exec sleep 20"])
    func brokenOrStuckMiseIsIgnored(script: String) throws {
        let temp = try TempFolder()
        let found = try miseShims(temp, script: script)
        let start = Date()
        #expect(OptionalTool.foldersBehindShims(found).isEmpty)
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func toolsWithoutShimsDoNotRunMise() throws {
        let temp = try TempFolder()
        try temp.write("one/bat", "", mode: 0o755)
        #expect(OptionalTool.foldersBehindShims(OptionalTool.find(path: temp.path("one"))).isEmpty)
        #expect(!ShellInit(config: Config(), executable: "/x", tools: [.bat]).script().contains("PATH="))
    }

    @Test func scriptNamesOnlyTheChosenTools() {
        let all = ShellInit(config: Config(), executable: "/x", tools: [.bat, .eza, .rg]).script()
        let none = ShellInit(config: Config(), executable: "/x", tools: []).script()
        for name in ["/head", "/ls", "/find", "/grep"] { #expect(!all.contains(name) && none.contains(name)) }
        for name in ["bat ", "eza ", "rg "] { #expect(all.contains(name) && !none.contains(name)) }
        #expect(!(all + none).contains("command -v"))
    }

    // MARK: - zsh code

    @Test func isValidShell() throws {
        let temp = try TempFolder()
        for tools in [[], Set(OptionalTool.allCases)] {
            let setup = ShellInit(config: Config(), executable: "/x/it's here/fzf-ql-preview", tools: tools)
            try temp.write("script.sh", setup.script())
            for (shell, path) in shells {
                try temp.write("init", setup.code(for: shell))
                try temp.run(path, "-n", temp.path("init"))
                // The script must come back out of the shell's quoting unchanged.
                let script = try temp.run(path, startupFlag(shell), "-c", "source ./init; printenv FZF_QL_PREVIEW_SCRIPT")
                #expect(script == setup.script() + "\n", "\(shell)")
            }
            try temp.run("/bin/sh", "-n", temp.path("script.sh"))
        }
    }

    @Test(arguments: ["FZF_CTRL_T_OPTS", "FZF_ALT_C_OPTS"])
    func keepsExistingOptionsAndRunsOnlyOnce(name: String) throws {
        let temp = try TempFolder()
        for (shell, path) in shells {
            try temp.write("init", ShellInit(config: Config(), executable: "/x").code(for: shell))
            func options(_ code: String, _ environment: [String: String]) throws -> String {
                try temp.run(path, startupFlag(shell), "-c", code + "; printenv \(name)",
                             environment: environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path]) { $1 })
            }
            let once = try options("source ./init", [name: "--bind 'ctrl-/:toggle-preview'"])
            #expect(once.hasPrefix("--bind 'ctrl-/:toggle-preview' --preview "), "\(shell)")
            #expect(try options("source ./init; source ./init", [name: "--bind 'ctrl-/:toggle-preview'"]) == once)
            #expect(try options("source ./init", [:]).hasPrefix(" --preview "), "\(shell)")
        }
    }

    @Test func zoxideKeepsYourOptionsOrItsOwn() throws {
        let temp = try TempFolder()
        for (shell, path) in shells {
            try temp.write("init", ShellInit(config: Config(), executable: "/x", hasZoxide: true).code(for: shell))
            func options(_ environment: [String: String]) throws -> String {
                try temp.run(path, startupFlag(shell), "-c", "source ./init; source ./init; printenv _ZO_FZF_OPTS",
                             environment: environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path]) { $1 })
            }
            let added = " --preview 'sh -c \"$FZF_QL_PREVIEW_SCRIPT\" preview {2..}' --bind 'resize:refresh-preview'"
                + " --bind 'ctrl-e:transform:sh -c \"$FZF_QL_PREVIEW_TOGGLE\" toggle 2..'\n"
            let mine = ["FZF_DEFAULT_OPTS": "--color 'fg:1'"]
            #expect(try options(mine) == "--color 'fg:1' " + ShellInit.zoxideDefaults + added, "\(shell)")
            #expect(try options([:]) == " " + ShellInit.zoxideDefaults + added, "\(shell)")
            #expect(try options(mine.merging(["_ZO_FZF_OPTS": "--height=9"]) { $1 }) == "--height=9" + added, "\(shell)")
        }
        #expect(!ShellInit(config: Config(), executable: "/x").code(for: .zsh).contains("_ZO_"))
        let off = try Config.parse("[fzf]\nzoxide = false")
        #expect(!ShellInit(config: off, executable: "/x", hasZoxide: true).code(for: .zsh).contains("_ZO_"))
    }

    /// Fails when a new zoxide changes the options that `zoxideDefaults` copies.
    @Test(.enabled(if: OptionalTool.hasZoxide()))
    func zoxideDefaultsAreUpToDate() throws {
        let temp = try TempFolder()
        try temp.write("bin/fzf", "#!/bin/sh\nprintf '%s\\n' \"$@\" > args\nexit 130\n", mode: 0o755)
        try temp.write("folder/x", "")
        var environment = ProcessInfo.processInfo.environment
        environment["_ZO_FZF_OPTS"] = nil
        environment["_ZO_DATA_DIR"] = temp.path("db")
        environment["PATH"] = temp.path("bin") + ":" + (environment["PATH"] ?? "")
        try temp.run("/usr/bin/env", "zoxide", "add", temp.path("folder"), environment: environment)
        _ = try? temp.run("/usr/bin/env", "zoxide", "query", "-i", environment: environment)
        let arguments = try String(contentsOfFile: temp.path("args"), encoding: .utf8).split(separator: "\n")
        // These three are passed whatever _ZO_FZF_OPTS says.
        #expect(arguments.prefix(3) == ["--delimiter=\t", "--nth=2", "--read0"])
        #expect(arguments.dropFirst(3).filter { !$0.hasPrefix("--preview=") }.joined(separator: " ") == ShellInit.zoxideDefaults)
    }

    @Test func onlyZshSetsUpFzfTab() {
        let setup = ShellInit(config: Config(), executable: "/x")
        for shell in UserShell.allCases { #expect(setup.code(for: shell).contains("zstyle") == (shell == .zsh)) }
    }

    /// Presses the key in a real FZF, because only FZF can say whether the view changed.
    @Test(.enabled(if: Shell.output("fzf", ["--version"]) != nil), arguments: ["", "--header-label ' Mine '"], shells.flatMap { [(setup: $0, locale: "C"), (setup: $0, locale: "en_US.UTF-8")] })
    func treeKeySwitchesBackAndForth(options: String, variant: (setup: (shell: UserShell, path: String), locale: String)) throws {
        let temp = try TempFolder()
        let ((shell, path), locale) = variant
        try temp.write("init", ShellInit(config: Config(), executable: "/x").code(for: shell))
        try temp.write("run", """
            source ./init
            export FZF_QL_PREVIEW_SCRIPT='printf "%s\\n" "${FZF_QL_PREVIEW_TREE:-0}" >> log'
            export FZF_DEFAULT_OPTS="$FZF_CTRL_T_OPTS"
            echo item | fzf --bind 'ctrl-x:execute-silent:printf "%s" "$FZF_HEADER_LABEL" > label' \(options)
            """)
        try temp.write("log", "")
        // script(1) gives FZF the terminal it needs.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", path, startupFlag(shell), "run"]
        process.currentDirectoryURL = temp.url
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["TERM": "xterm-256color", "SHELL": path, "FZF_CTRL_T_OPTS": "", "LC_ALL": locale]) { $1 }
        let keys = Pipe()
        process.standardInput = keys
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { process.terminate() }

        func contents(_ name: String) -> String { (try? String(contentsOfFile: temp.path(name), encoding: .utf8)) ?? "" }
        func waitFor(_ expected: String, in name: String) {
            let limit = Date(timeIntervalSinceNow: 5)
            while contents(name) != expected, Date() < limit { usleep(20_000) }
            #expect(contents(name) == expected)
        }
        waitFor("0\n", in: "log")
        for expected in ["0\n1\n", "0\n1\n0\n", "0\n1\n0\n1\n", "0\n1\n0\n1\n0\n"] {
            keys.fileHandleForWriting.write(Data([0x05]))
            waitFor(expected, in: "log")
        }
        // The user's own label comes back unchanged.
        keys.fileHandleForWriting.write(Data([0x18]))
        if !options.isEmpty { waitFor(" Mine ", in: "label") }
        keys.fileHandleForWriting.write(Data([0x03]))
    }

    @Test func settingsTurnPartsOff() throws {
        func code(_ settings: String) throws -> String {
            try ShellInit(config: .parse("[fzf]\n" + settings), executable: "/x").code(for: .zsh)
        }
        let onlyAltC = try code("ctrl_t = false")
        #expect(!onlyAltC.contains("FZF_CTRL_T_OPTS") && onlyAltC.contains("FZF_ALT_C_OPTS"))
        #expect(onlyAltC.contains("export FZF_QL_PREVIEW_TOGGLE"))
        #expect(try !code("alt_c = false").contains("FZF_ALT_C_OPTS"))

        let code = try code("ctrl_t = false\nalt_c = false\nfzf_tab = false")
        #expect(!code.contains("FZF_QL_PREVIEW_TOGGLE"))
        #expect(!code.contains("FZF_CTRL_T_OPTS"))
        #expect(!code.contains("zstyle"))
        #expect(code.contains("FZF_QL_PREVIEW_SCRIPT"))
    }
}
