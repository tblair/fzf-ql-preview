import ArgumentParser
import Foundation
import PreviewCore

struct FZFQLPreview: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fzf-ql-preview",
        abstract: "FZF previews for any file on a Mac.",
        discussion: "Add this to the end of ~/.zshrc: \(UserShell.zsh.setupLine)\nThere are also --bash and --fish.",
        version: fzfQLPreviewVersion,
        subcommands: [Init.self, Render.self, Info.self, Fetch.self, ConfigCommand.self, Cache.self, Doctor.self]
    )
}

struct Init: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print shell code that sets up FZF.")

    @Flag(help: "The shell to print code for.")
    var shell: UserShell

    func run() {
        let found = OptionalTool.find()
        let setup = ShellInit(
            config: loadConfig(warn: true), executable: executablePath(), tools: Set(found.keys),
            toolFolders: OptionalTool.foldersBehindShims(found), hasZoxide: OptionalTool.hasZoxide())
        print(setup.code(for: shell), terminator: "")
    }
}

struct Render: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Draw a file, or list an archive.")

    @Argument var path: String
    @Flag(help: "Show archives as a tree.") var tree = false
    @Option(help: "Space to fill, in cells, such as 80x24.") var size: String?
    @Option(name: .customLong("protocol"), help: "auto, kitty, sixel or none.") var graphics: GraphicsProtocol?

    func validate() throws {
        if let size, PreviewSize.parse(size) == nil { throw ValidationError("--size must look like 80x24.") }
    }

    func run() {
        let config = loadConfig(warn: false)
        let renderer = Renderer(
            config: config, terminal: .detect(override: graphics ?? config.graphics), size: .current(explicit: size))
        finish(renderer.render(path, tree: tree))
    }
}

struct Info: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Describe a file without opening it.")

    @Argument var path: String

    func run() {
        finish(FileInfo(path: path)?.summary(style: Style()) ?? "Not found: \(Text.printable(path))\n")
    }
}

/// Used by the preview script, which then carries on as for any other file.
struct Fetch: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Download a file that is only in iCloud.", shouldDisplay: false)

    @Argument var path: String

    func run() {
        let waiting = CloudFile.fetch(path, timeout: loadConfig(warn: false).iCloudTimeout)
        finish(waiting ?? "", status: waiting == nil ? 0 : 1)
    }
}

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config", abstract: "Print the config file's path, or a starter config.")

    @Flag(name: .customLong("default"), help: "Print a commented starter config.") var showDefault = false

    func run() {
        print(showDefault ? Config.starter : Config.defaultPath() + "\n", terminator: "")
    }
}

struct Cache: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Manage saved thumbnails.", subcommands: [Clear.self])

    struct Clear: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete all saved thumbnails.")

        func run() {
            print("Deleted \(ThumbnailCache(limitMB: 0).clear()) thumbnails.")
        }
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check the setup and report problems.")

    func run() {
        print(PreviewCore.Doctor.report())
    }
}

extension GraphicsProtocol: ExpressibleByArgument {}
extension UserShell: EnumerableFlag {}

func loadConfig(warn: Bool) -> Config {
    do {
        return try Config.load()
    } catch {
        // Never break shell startup over a typo in the config.
        if warn { FileHandle.standardError.write(Data("fzf-ql-preview: using the defaults. \(error)\n".utf8)) }
        return Config()
    }
}

/// The real location, which skips the shims that version managers put on PATH.
func executablePath() -> String {
    (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().path
}

/// Writes the output and exits at once, without waiting for work that ran out of time.
func finish(_ text: String, status: Int32 = 0) -> Never {
    try? FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
    exit(status)
}

// FZF closes the pipe when the user moves on. That is not an error.
signal(SIGPIPE, SIG_IGN)
FZFQLPreview.main()
