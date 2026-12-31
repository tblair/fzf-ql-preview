import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import PreviewCore

@Suite struct TerminalTests {
    private func detect(_ env: [String: String], tmux: TmuxClient? = nil) -> TerminalInfo {
        TerminalInfo.detect(environment: env, tmuxClient: { tmux })
    }

    @Test func detectsTerminals() {
        #expect(detect(["TERM": "xterm-ghostty", "TERM_PROGRAM": "ghostty"]).output == .kitty)
        #expect(detect(["TERM": "xterm-kitty"]).output == .kitty)
        #expect(detect(["TERM": "xterm-256color", "KITTY_WINDOW_ID": "1"]).output == .kitty)
        #expect(detect(["TERM": "xterm-256color", "TERM_PROGRAM": "iTerm.app"]).output == .sixel)
        #expect(detect(["TERM": "xterm-256color", "TERM_PROGRAM": "WezTerm"]).output == .sixel)
        #expect(detect(["TERM": "xterm-256color", "TERM_PROGRAM": "Apple_Terminal"]).output == .none)
        #expect(detect([:]).output == .none)
        // Terminal opened from Kitty inherits its variables.
        #expect(detect(["TERM_PROGRAM": "Apple_Terminal", "KITTY_WINDOW_ID": "1"]).output == .none)
    }

    @Test func zellijNeedsAnOuterTerminalWithSixel() {
        #expect(detect(["ZELLIJ": "0", "TERM_PROGRAM": "ghostty"]).output == .none)
        #expect(detect(["ZELLIJ": "0", "TERM_PROGRAM": "WezTerm"]).output == .sixel)
    }

    @Test func tmuxDependsOnItsClient() {
        let env = ["TMUX": "x", "TERM": "tmux-256color", "TERM_PROGRAM": "tmux"]
        let ghostty = TmuxClient(termName: "xterm-ghostty", termType: "ghostty 1.4.0", features: [], allowsPassthrough: true)
        #expect(detect(env, tmux: ghostty).output == .kitty)
        #expect(detect(env, tmux: ghostty).insideTmux)
        var iterm = TmuxClient(termName: "xterm-256color", termType: "iTerm2 3.5", features: ["sixel"], allowsPassthrough: false)
        #expect(detect(env, tmux: iterm).output == .sixel)
        iterm.features = []
        #expect(detect(env, tmux: iterm).output == .none)
        #expect(detect(env).output == .none)
    }

    @Test func overrideAndRemote() {
        let info = TerminalInfo.detect(environment: ["SSH_CONNECTION": "x"], override: .kitty)
        #expect(info.output == .kitty)
        #expect(info.isRemote)
    }

    @Test func sizes() {
        let size = PreviewSize.current(explicit: "40x10", environment: ["FZF_PREVIEW_COLUMNS": "99"])
        #expect(size.columns == 40 && size.rows == 10)
        #expect(PreviewSize(columns: 5000, rows: 0).columns == KittyEncoder.maxCells)
        #expect(PreviewSize(columns: 5000, rows: 0).rows == 1)
        let cells = PreviewSize(columns: 40, rows: 10).cells(width: 101, height: 20)
        #expect(cells.columns == 11 && cells.rows == 1)
        for bad in ["", "x", "10", "0x5", "-1x5", "1x2x3", "axb"] { #expect(PreviewSize.parse(bad) == nil) }
    }
}

@Suite struct KittyTests {
    @Test func placesTheImageOnTextCells() {
        let text = KittyEncoder.encode(.file("/tmp/a.png"), id: 0x010203, columns: 2, rows: 2)
        let command = "\u{1B}_Ga=T,U=1,q=2,f=100,i=66051,c=2,r=2,t=f;L3RtcC9hLnBuZw==\u{1B}\\"
        let row0 = "\u{1B}[38;2;1;2;3m\u{10EEEE}\u{305}\u{305}\u{10EEEE}\u{305}\u{30D}\u{1B}[39m\n"
        let row1 = "\u{1B}[38;2;1;2;3m\u{10EEEE}\u{30D}\u{305}\u{10EEEE}\u{30D}\u{30D}\u{1B}[39m\n"
        #expect(Array(text.unicodeScalars) == Array((command + row0 + row1).unicodeScalars))
    }

    @Test func inlineDataIsSplit() {
        let data = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0) })
        let text = KittyEncoder.encode(.inline(data), id: 1, columns: 1, rows: 1)
        let chunks = text.components(separatedBy: "\u{1B}\\").dropLast()
        #expect(chunks.count == 4)
        let payload = chunks.map { String($0.split(separator: ";", maxSplits: 1)[1]) }
        #expect(payload.allSatisfy { $0.count <= 4096 })
        #expect(Data(base64Encoded: payload.joined()) == data)
        #expect(chunks.first!.contains("m=1") && chunks.last!.contains("m=0"))
    }

    @Test func tmuxGetsWrappedCommands() {
        let text = KittyEncoder.encode(.file("/a"), id: 1, columns: 1, rows: 1, tmux: true)
        #expect(text.hasPrefix("\u{1B}Ptmux;\u{1B}\u{1B}_G"))
        #expect(text.contains("\u{1B}\u{1B}\\\u{1B}\\"))
    }

    @Test func marksAreUnique() {
        #expect(Set(KittyEncoder.marks).count == 296)
    }
}

private func image(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(context)
    return context.makeImage()!
}

@Suite struct SixelTests {
    @Test func encodesASolidImage() throws {
        let red = image(4, 7) {
            $0.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            $0.fill(CGRect(x: 0, y: 0, width: 4, height: 7))
        }
        #expect(SixelEncoder.encode(red) == "\u{1B}P0;1;0q\"1;1;4;7#0;2;100;0;0#0!4~-#0!4@\u{1B}\\")
    }

    @Test func transparentPixelsAreLeftOut() {
        let half = image(4, 6) {
            $0.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            $0.fill(CGRect(x: 0, y: 0, width: 1, height: 6))
        }
        #expect(SixelEncoder.encode(half) == "\u{1B}P0;1;0q\"1;1;4;6#0;2;0;0;100#0~\u{1B}\\")
        #expect(SixelEncoder.encode(image(4, 6) { _ in }) != nil)
    }

    @Test func paletteStaysInLimits() {
        var pixels: [UInt8] = []
        for i in 0..<20_000 { pixels += [UInt8(i * 7 & 255), UInt8(i * 13 & 255), UInt8(i / 80), 255] }
        #expect(SixelEncoder.medianCut(pixels).count == 256)
    }
}

@Suite struct RendererTests {
    let temp: TempFolder
    let size = PreviewSize(columns: 20, rows: 10)

    init() throws { temp = try TempFolder() }

    private func renderer(_ output: GraphicsProtocol, remote: Bool = false, cacheMB: Int = 10) -> Renderer {
        Renderer(
            config: Config(), terminal: TerminalInfo(name: "test", output: output, isRemote: remote), size: size,
            style: Style(enabled: false),
            cache: ThumbnailCache(directory: temp.url.appendingPathComponent("cache"), limitMB: cacheMB))
    }

    private func writePNG(_ name: String, width: Int, height: Int) throws {
        let picture = image(width, height) {
            $0.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        try #require(Renderer.png(picture)).write(to: URL(fileURLWithPath: temp.path(name)))
    }

    @Test func drawsAndCachesAnImage() throws {
        try writePNG("a.png", width: 800, height: 400)
        let first = renderer(.kitty).render(temp.path("a.png"))
        #expect(first.contains("t=f") && first.contains("c=20,r=5"))
        let cached = try FileManager.default.contentsOfDirectory(atPath: temp.path("cache"))
        #expect(cached.count == 1)
        #expect(renderer(.kitty).render(temp.path("a.png")) == first)
        let mode = try FileManager.default.attributesOfItem(atPath: temp.path("cache"))[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test func neverEnlarges() throws {
        try writePNG("tiny.png", width: 30, height: 20)
        #expect(renderer(.kitty).render(temp.path("tiny.png")).contains("c=3,r=1"))
    }

    @Test func sendsDataWhenTheTerminalCannotReadIt() throws {
        try writePNG("a.png", width: 80, height: 40)
        #expect(renderer(.kitty, remote: true).render(temp.path("a.png")).contains("t=d"))
        #expect(renderer(.kitty, cacheMB: 0).render(temp.path("a.png")).contains("t=d"))
    }

    @Test func otherOutputs() throws {
        try writePNG("a.png", width: 80, height: 40)
        #expect(renderer(.sixel).render(temp.path("a.png")).hasPrefix("\u{1B}P"))
        #expect(renderer(.none).render(temp.path("a.png")).contains("Kind      PNG image"))
    }

    @Test func alwaysShowsSomething() throws {
        try temp.write("empty.pdf", "")
        try temp.write("broken.png", "not a png")
        try temp.write("broken.zip", "not a zip")
        try temp.run("/bin/ln", "-s", "nowhere", "link")
        try temp.run("/usr/bin/mkfifo", "pipe")
        let render = renderer(.kitty)
        #expect(render.render(temp.path("empty.pdf")).contains("Empty file"))
        #expect(render.render(temp.path("link")).contains("Broken link"))
        #expect(render.render(temp.path("pipe")).contains("Named pipe"))
        #expect(render.render(temp.path("gone")).contains("Not found"))
        for name in ["broken.png", "broken.zip"] { #expect(!render.render(temp.path(name)).isEmpty) }
    }

    @Test func zipBasedFilesListTheirContents() throws {
        try temp.write("src/inner.txt", "x")
        try temp.run("/usr/bin/zip", "-qj", temp.path("a.zip"), temp.path("src/inner.txt"))
        try temp.run("/bin/mv", temp.path("a.zip"), temp.path("a.unknownthing"))
        #expect(renderer(.none).render(temp.path("a.unknownthing")).contains("inner.txt"))
    }
}

@Suite struct CacheTests {
    @Test func keysFollowTheFile() throws {
        let temp = try TempFolder()
        try temp.write("a", "one")
        let first = try #require(FileInfo(path: temp.path("a")))
        #expect(ThumbnailCache.key(for: first, width: 1, height: 2) == ThumbnailCache.key(for: first, width: 1, height: 2))
        #expect(ThumbnailCache.key(for: first, width: 1, height: 2) != ThumbnailCache.key(for: first, width: 2, height: 1))
        try temp.write("a", "three")
        let second = try #require(FileInfo(path: temp.path("a")))
        #expect(ThumbnailCache.key(for: first, width: 1, height: 2) != ThumbnailCache.key(for: second, width: 1, height: 2))
    }

    @Test func prunesTheOldestAndClears() throws {
        let temp = try TempFolder()
        let cache = ThumbnailCache(directory: temp.url, limitMB: 1)
        try temp.write("keep.txt", "not ours")
        let block = Data(count: 400_000)
        for (index, name) in ["a", "b"].enumerated() {
            let url = try #require(cache.store(block, as: name))
            let date = Date(timeIntervalSinceNow: Double(index) * 10 - 100)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        // Using "a" again makes "b" the oldest.
        #expect(cache.find("a") != nil)
        #expect(cache.store(block, as: "c") != nil)
        #expect(cache.find("a") != nil && cache.find("b") == nil && cache.find("c") != nil)
        #expect(cache.clear() == 2)
        #expect(FileManager.default.fileExists(atPath: temp.path("keep.txt")))
    }

    @Test func zeroKeepsNothing() throws {
        let temp = try TempFolder()
        #expect(ThumbnailCache(directory: temp.url, limitMB: 0).store(Data([1]), as: "a") == nil)
    }
}
