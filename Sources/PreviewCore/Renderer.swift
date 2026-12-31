import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Turns a file into something a preview window can show.
public struct Renderer {
    public var config: Config
    public var terminal: TerminalInfo
    public var size: PreviewSize
    public var style: Style
    public var cache: ThumbnailCache

    public init(config: Config, terminal: TerminalInfo, size: PreviewSize, style: Style = Style(), cache: ThumbnailCache? = nil) {
        self.config = config
        self.terminal = terminal
        self.size = size
        self.style = style
        self.cache = cache ?? ThumbnailCache(limitMB: config.cacheMB)
    }

    /// Always returns something to show, whatever goes wrong.
    public func render(_ path: String, tree: Bool = false) -> String {
        if config.eagerICloudPreviews, let waiting = CloudFile.fetch(path, timeout: config.iCloudTimeout, style: style) {
            return waiting
        }
        guard let file = FileInfo(path: path) else {
            return style.paint("Not found: \(Text.printable(path))", "33") + "\n"
        }
        guard !file.isDataless, file.isDirectory || (file.isRegularFile && file.size > 0) else {
            return file.summary(style: style, note: file.isRegularFile && file.size == 0 ? "Empty file" : nil)
        }

        let isArchive = ArchiveReader.handles(file.name)
        var archiveError: String?
        if isArchive {
            switch listing(file, tree: tree) {
            case .success(let text): return text
            case .failure(let error): archiveError = error.message
            }
        }
        if terminal.output != .none, let image = image(for: file) { return image }
        // Many documents are zip files inside, so their contents are still worth showing.
        if !isArchive, file.isRegularFile, ArchiveReader.isZip(file.path),
            case .success(let text) = listing(file, tree: tree) {
            return text
        }
        return file.summary(style: style, note: archiveError)
    }

    private func listing(_ file: FileInfo, tree: Bool) -> Result<String, ArchiveReader.Failure> {
        ArchiveReader.read(file.path, timeout: config.timeout).map {
            ArchiveFormatter(style: style).format($0, tree: tree)
        }
    }

    // MARK: - Images

    private func image(for file: FileInfo) -> String? {
        let key = ThumbnailCache.key(for: file, width: size.pixelWidth, height: size.pixelHeight)
        var url = cache.find(key)
        var data: Data?
        if url == nil {
            guard let thumbnail = thumbnail(for: file), let png = Self.png(thumbnail) else { return nil }
            data = png
            url = cache.store(png, as: key)
        }
        guard let png = data ?? url.flatMap({ try? Data(contentsOf: $0, options: .alwaysMapped) }),
            let pixels = Self.pngSize(png)
        else { return nil }

        switch terminal.output {
        case .kitty:
            let cells = size.cells(width: pixels.width, height: pixels.height)
            let source: KittyEncoder.Source = terminal.isRemote ? .inline(png) : url.map { .file($0.path) } ?? .inline(png)
            return KittyEncoder.encode(
                source, id: ThumbnailCache.imageID(for: key),
                columns: cells.columns, rows: cells.rows, tmux: terminal.insideTmux)
        case .sixel:
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            return SixelEncoder.encode(image).map { $0 + "\n" }
        case .auto, .none:
            return nil
        }
    }

    private func thumbnail(for file: FileInfo) -> CGImage? {
        if let image = quickLook(file, .thumbnail) { return image }
        // Apps and other bundles have no thumbnail, but their icon identifies them.
        return file.isDirectory ? quickLook(file, .icon) : nil
    }

    private func quickLook(_ file: FileInfo, _ type: QLThumbnailGenerator.Request.RepresentationTypes) -> CGImage? {
        var target = CGSize(width: size.pixelWidth, height: size.pixelHeight)
        if type == .icon {
            let side = min(target.width, target.height, 512)
            target = CGSize(width: side, height: side)
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: file.path), size: target, scale: 1, representationTypes: type)
        let result = Box<CGImage>()
        let done = DispatchSemaphore(value: 0)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            result.value = representation?.cgImage
            done.signal()
        }
        guard done.wait(timeout: .now() + config.timeout) == .success else {
            QLThumbnailGenerator.shared.cancel(request)
            return nil
        }
        return result.value
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// Reads the size from a PNG's fixed-position header.
    static func pngSize(_ data: Data) -> (width: Int, height: Int)? {
        guard data.count > 24, data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        func number(at offset: Int) -> Int {
            data[(data.startIndex + offset)..<(data.startIndex + offset + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        let (width, height) = (number(at: 16), number(at: 20))
        return width > 0 && height > 0 ? (width, height) : nil
    }
}

/// Carries a value out of a callback. The semaphore orders the write before the read.
final class Box<Value>: @unchecked Sendable {
    var value: Value?
}
