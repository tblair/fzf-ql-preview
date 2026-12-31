import Darwin
import Foundation

public enum GraphicsProtocol: String, Codable, Sendable {
    case auto, kitty, sixel, none
}

/// What the terminal can draw, judged only from the environment: FZF owns the terminal while a
/// preview runs, so asking it directly would garble FZF's input.
public struct TerminalInfo: Equatable, Sendable {
    public var name: String
    public var output: GraphicsProtocol
    public var insideTmux = false
    /// The terminal is on another machine, so it cannot read our files.
    public var isRemote = false

    public init(name: String, output: GraphicsProtocol, insideTmux: Bool = false, isRemote: Bool = false) {
        self.name = name
        self.output = output
        self.insideTmux = insideTmux
        self.isRemote = isRemote
    }

    public static func detect(
        environment env: [String: String] = ProcessInfo.processInfo.environment,
        override: GraphicsProtocol = .auto,
        tmuxClient: () -> TmuxClient? = TmuxClient.current
    ) -> TerminalInfo {
        var info: TerminalInfo
        if env["TMUX"] != nil {
            let client = tmuxClient()
            let outer = outerTerminal(term: client?.termName ?? "", program: client?.termType ?? "", env: [:])
            info = TerminalInfo(name: "tmux in \(outer.name)", output: outer.output, insideTmux: true)
            // tmux redraws sixel itself, but only when built with it and the outer terminal has it.
            if outer.output != .kitty {
                info.output = client?.features.contains("sixel") == true ? .sixel : .none
            }
        } else {
            info = outerTerminal(term: env["TERM"] ?? "", program: env["TERM_PROGRAM"] ?? "", env: env)
            if env["ZELLIJ"] != nil {
                // Zellij handles sixel only, and the terminal around it still has to draw it.
                info.name = "Zellij in \(info.name)"
                info.output = info.output == .sixel ? .sixel : .none
            }
        }
        info.isRemote = env["SSH_CONNECTION"] != nil || env["SSH_TTY"] != nil
        if override != .auto { info.output = override }
        return info
    }

    private static func outerTerminal(term: String, program: String, env: [String: String]) -> TerminalInfo {
        let term = term.lowercased()
        let program = program.lowercased()
        // TERM_PROGRAM first: the terminal in front sets it, while others may be inherited.
        if program.hasPrefix("ghostty") || term == "xterm-ghostty" { return .init(name: "Ghostty", output: .kitty) }
        if program.hasPrefix("iterm") { return .init(name: "iTerm2", output: .sixel) }
        if program.hasPrefix("wezterm") || term == "wezterm" { return .init(name: "WezTerm", output: .sixel) }
        if program.hasPrefix("apple_terminal") { return .init(name: "Terminal", output: .none) }
        if program.hasPrefix("kitty") || term == "xterm-kitty" || env["KITTY_WINDOW_ID"] != nil {
            return .init(name: "Kitty", output: .kitty)
        }
        for name in ["foot", "mlterm", "contour"] where term.hasPrefix(name) {
            return .init(name: name, output: .sixel)
        }
        let label = [program, term].first { !$0.isEmpty } ?? "unknown terminal"
        return .init(name: label, output: .none)
    }
}

/// The terminal a tmux session is shown in.
public struct TmuxClient: Sendable {
    public var termName: String
    public var termType: String
    public var features: Set<String>
    public var allowsPassthrough: Bool

    public init(termName: String, termType: String, features: Set<String>, allowsPassthrough: Bool) {
        self.termName = termName
        self.termType = termType
        self.features = features
        self.allowsPassthrough = allowsPassthrough
    }

    public static func current() -> TmuxClient? {
        let format = "#{client_termname}\t#{client_termtype}\t#{client_termfeatures}\t#{allow-passthrough}"
        guard let out = Shell.output("tmux", ["display-message", "-p", format]) else { return nil }
        let parts = out.trimmingCharacters(in: .newlines).components(separatedBy: "\t")
        guard parts.count == 4 else { return nil }
        return TmuxClient(
            termName: parts[0], termType: parts[1],
            features: Set(parts[2].split(separator: ",").map(String.init)),
            allowsPassthrough: parts[3] == "on" || parts[3] == "all" || parts[3] == "1"
        )
    }
}

enum Shell {
    /// Runs a program from PATH and returns its output, or nil if it is missing or fails.
    /// With a timeout, a program that takes longer is stopped and counts as failed.
    static func output(_ program: String, _ arguments: [String], timeout: TimeInterval? = nil) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [program] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        // waitUntilExit can take some 60 ms to notice that a program has ended.
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return nil }
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { process.terminate() }
            }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ended.wait()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

/// The space a preview may fill.
public struct PreviewSize: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var cellWidth: Int
    public var cellHeight: Int

    public init(columns: Int, rows: Int, cellWidth: Int = 10, cellHeight: Int = 20) {
        self.columns = min(max(columns, 1), KittyEncoder.maxCells)
        self.rows = min(max(rows, 1), KittyEncoder.maxCells)
        self.cellWidth = max(cellWidth, 1)
        self.cellHeight = max(cellHeight, 1)
    }

    public var pixelWidth: Int { columns * cellWidth }
    public var pixelHeight: Int { rows * cellHeight }

    /// Cells needed to show an image of this many pixels at its own size.
    public func cells(width: Int, height: Int) -> (columns: Int, rows: Int) {
        (min((width + cellWidth - 1) / cellWidth, columns), min((height + cellHeight - 1) / cellHeight, rows))
    }

    /// Uses `explicit` (such as "80x24"), then FZF's variables, then the whole terminal.
    public static func current(
        explicit: String? = nil,
        environment env: [String: String] = ProcessInfo.processInfo.environment
    ) -> PreviewSize {
        var window = winsize()
        let tty = open("/dev/tty", O_RDONLY | O_NOCTTY | O_CLOEXEC)
        if tty >= 0 {
            _ = ioctl(tty, UInt(TIOCGWINSZ), &window)
            close(tty)
        }
        let (columns, rows) = (Int(window.ws_col), Int(window.ws_row))
        let hasPixels = columns > 0 && rows > 0 && window.ws_xpixel > 0 && window.ws_ypixel > 0
        let cell = hasPixels ? (Int(window.ws_xpixel) / columns, Int(window.ws_ypixel) / rows) : (10, 20)

        let wanted = explicit.flatMap(parse)
        return PreviewSize(
            columns: wanted?.0 ?? env["FZF_PREVIEW_COLUMNS"].flatMap(Int.init) ?? (columns > 0 ? columns : 80),
            rows: wanted?.1 ?? env["FZF_PREVIEW_LINES"].flatMap(Int.init) ?? (rows > 1 ? rows - 1 : 24),
            cellWidth: cell.0, cellHeight: cell.1
        )
    }

    public static func parse(_ text: String) -> (Int, Int)? {
        let parts = text.lowercased().split(separator: "x").compactMap { Int($0) }
        return parts.count == 2 && parts.allSatisfy { $0 > 0 } ? (parts[0], parts[1]) : nil
    }
}
