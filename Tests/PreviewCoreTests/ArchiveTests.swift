import Foundation
import Testing

@testable import PreviewCore

private func names(_ contents: ArchiveContents) -> Set<String> {
    var out: Set<String> = []
    func visit(_ node: ArchiveContents.Node, _ prefix: String) {
        for child in node.children.values {
            out.insert(prefix + child.name + (child.isDirectory ? "/" : ""))
            visit(child, prefix + child.name + "/")
        }
    }
    visit(contents.root, "")
    return out
}

private let plain = ArchiveFormatter(style: Style(enabled: false), colors: LSColors(""))

@Suite struct ArchiveTests {
    private func makeSource(in temp: TempFolder) throws {
        try temp.write("src/proj/README.md", "hello")
        try temp.write("src/proj/docs/café.txt", "12345678")
        try temp.write("src/proj/docs/deep/x.txt", "x")
        try temp.run("/bin/ln", "-s", "README.md", "src/proj/link")
    }

    @Test(arguments: ["zip", "tar", "tar.gz", "tar.xz", "tar.bz2", "7z"])
    func listsWhatBsdtarLists(ext: String) throws {
        let temp = try TempFolder()
        try makeSource(in: temp)
        let path = temp.path("a.\(ext)")
        try temp.run("/usr/bin/bsdtar", "-acf", path, "-C", temp.path("src"), "proj")
        let contents = try ArchiveReader.read(path, timeout: 10).get()
        let expected = Set(try temp.run("/usr/bin/env", "LC_ALL=en_US.UTF-8", "/usr/bin/bsdtar", "-tf", path)
            .split(separator: "\n").map { $0.precomposedStringWithCanonicalMapping })
        #expect(Set(names(contents).map(\.precomposedStringWithCanonicalMapping)) == expected)
        #expect(expected.contains("proj/docs/café.txt"))
        #expect(contents.root.size == 14)
        #expect(contents.partialReason == nil)
        #expect(contents.root.children["proj"]?.children["link"]?.linkTarget == "README.md")
    }

    @Test func readsRAR() throws {
        let temp = try TempFolder()
        let data = try #require(Data(base64Encoded: "UmFyIRoHAM+QcwAADQAAAAAAAADi6nQAgC4ABgAAAAYAAAADIDA6NgAAIlwUMA4ApIEAAGRvY3NcaGVsbG8udHh0aGVsbG8KSq50AIAnAAMAAAADAAAAA8of2R4AACJcFDAHAKSBAAB0b3AudHh0dG9wxD17AEAHAA=="))
        try data.write(to: URL(fileURLWithPath: temp.path("a.rar")))
        let contents = try ArchiveReader.read(temp.path("a.rar"), timeout: 5).get()
        // The docs folder is only implied by a path.
        #expect(names(contents) == ["docs/", "docs/hello.txt", "top.txt"])
        #expect(contents.root.children["docs"]?.size == 6)
    }

    @Test func nameALoneCompressedFileAfterItsArchive() throws {
        let temp = try TempFolder()
        try temp.write("notes.txt", "hello")
        try temp.run("/usr/bin/gzip", temp.path("notes.txt"))
        let contents = try ArchiveReader.read(temp.path("notes.txt.gz"), timeout: 5).get()
        #expect(names(contents) == ["notes.txt"])
        #expect(contents.format == "Compressed file")
    }

    @Test func notesEncryption() throws {
        let temp = try TempFolder()
        try temp.write("secret.txt", "hello")
        try temp.run("/usr/bin/zip", "-qj", "-P", "test", temp.path("a.zip"), temp.path("secret.txt"))
        let contents = try ArchiveReader.read(temp.path("a.zip"), timeout: 5).get()
        #expect(contents.isEncrypted)
        #expect(plain.format(contents, tree: false).contains("encrypted"))
    }

    @Test func emptyArchive() throws {
        let temp = try TempFolder()
        try temp.run("/usr/bin/bsdtar", "-cf", temp.path("a.tar"), "-T", "/dev/null")
        let contents = try ArchiveReader.read(temp.path("a.tar"), timeout: 5).get()
        #expect(contents.entryCount == 0)
        #expect(plain.format(contents, tree: true).contains("0 entries"))
    }

    @Test func truncatedArchiveShowsWhatWasRead() throws {
        let temp = try TempFolder()
        try temp.write("src/one.txt", "1")
        try temp.write("src/two.bin", String(repeating: "x", count: 50_000))
        try temp.run("/usr/bin/bsdtar", "-cf", temp.path("a.tar"), "-C", temp.path("src"), "one.txt", "two.bin")
        let data = try Data(contentsOf: URL(fileURLWithPath: temp.path("a.tar")))
        try data.prefix(20_000).write(to: URL(fileURLWithPath: temp.path("cut.tar")))
        let contents = try ArchiveReader.read(temp.path("cut.tar"), timeout: 5).get()
        #expect(names(contents).contains("one.txt"))
        #expect(contents.partialReason != nil)
    }

    @Test func garbageFails() throws {
        let temp = try TempFolder()
        try temp.write("a.zip", "this is not a zip file")
        #expect(throws: ArchiveReader.Failure.self) { try ArchiveReader.read(temp.path("a.zip"), timeout: 5).get() }
    }

    @Test func stopsAtTheTimeLimit() throws {
        let temp = try TempFolder()
        // Large enough for libarchive to recognise the format before the pipe stalls.
        try temp.write("src/a.txt", String(repeating: "a", count: 200_000))
        try temp.write("src/z.txt", String(repeating: "z", count: 5000))
        try temp.run("/usr/bin/bsdtar", "-cf", temp.path("whole.tar"), "-C", temp.path("src"), "a.txt", "z.txt")
        // A pipe that sends one entry and then stalls stands in for a huge or slow archive.
        try temp.run("/usr/bin/mkfifo", "a.tar")
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: "/bin/sh")
        writer.arguments = ["-c", "exec > a.tar; /usr/bin/head -c 150000 whole.tar; exec /bin/sleep 5"]
        writer.currentDirectoryURL = temp.url
        try writer.run()
        defer { writer.terminate() }
        let start = Date()
        let contents = try ArchiveReader.read(temp.path("a.tar"), timeout: 1).get()
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(names(contents).contains("a.txt"))
        #expect(contents.partialReason == "stopped after the time limit")
    }

    // MARK: - Tree building and printing

    private func contents(_ entries: [(String, Int64)]) -> ArchiveContents {
        var out = ArchiveContents()
        for (path, size) in entries {
            out.add(
                path: path, isDirectory: path.hasSuffix("/"), permissions: 0o644, size: size,
                modified: nil, linkTarget: nil)
        }
        return out
    }

    @Test func repeatedPathReplacesTheEarlierOne() {
        let result = contents([("a/x", 10), ("a/x", 4)])
        #expect(result.root.size == 4)
        #expect(result.root.children["a"]?.size == 4)
    }

    @Test func hostilePathsAndSizesAreHarmless() {
        let deep = String(repeating: "d/", count: 100_000) + "f"
        let result = contents([(deep, 1), ("/abs", .max), ("b", .max), ("./", 0), ("", 1), ("../up", 1)])
        #expect(result.root.children["abs"] != nil)
        #expect(!plain.format(result, tree: true).isEmpty)
        #expect(!plain.format(result, tree: false).isEmpty)
    }

    @Test func namesCannotControlTheTerminal() {
        let text = plain.format(contents([("a\u{1B}[31mb\n\u{202E}c", 1)]), tree: false)
        #expect(!text.contains("\u{1B}"))
        #expect(!text.contains("\u{202E}"))
        #expect(text.contains("a\\u{1b}[31mb"))
    }

    @Test func opensASingleWrapperFolder() {
        let text = plain.format(contents([("app/one", 1), ("app/sub/two", 2), ("__MACOSX/app/._one", 1)]), tree: false)
        #expect(text.contains("\napp/\n"))
        #expect(!text.contains("__MACOSX"))
        #expect(text.contains("sub"))
        #expect(!text.contains("two"))
    }

    @Test func treeCountsWhatItHides() {
        let text = plain.format(contents([("a/b/c", 1), ("a/b/d", 1), ("z", 1)]), tree: true)
        #expect(text.hasSuffix("""
            ├── a
            │   └── b (2 items)
            └── z

            """))
    }

    @Test(arguments: [(171, "171"), (999, "999"), (1000, "1.0k"), (4321, "4.3k"), (9960, "10k"), (21_400, "21k"), (999_600, "1.0M"), (2_764_928, "2.8M")])
    func sizesMatchEza(bytes: Int64, text: String) {
        #expect(ArchiveFormatter.size(bytes) == text)
    }

    @Test func lsColors() {
        let colors = LSColors("di=1;2:ex=3:*.gz=4:*.tar.gz=5:*README.md=6:*.bad=1\u{1B}]0;x")
        func node(_ name: String, folder: Bool = false) -> ArchiveContents.Node { .init(name: name, isDirectory: folder) }
        #expect(colors.codes(for: node("x.tar.gz")) == "5")
        #expect(colors.codes(for: node("x.gz")) == "4")
        #expect(colors.codes(for: node("README.md")) == "6")
        #expect(colors.codes(for: node("d", folder: true)) == "1;2")
        #expect(colors.codes(for: node("x.bad")) == "")
    }
}
