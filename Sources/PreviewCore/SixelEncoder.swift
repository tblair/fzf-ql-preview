import CoreGraphics
import Foundation

/// Converts images to sixel: up to 256 colours, sent in bands six pixels tall.
public enum SixelEncoder {
    private static let transparent: UInt16 = .max

    public static func encode(_ image: CGImage) -> String? {
        let (width, height) = (image.width, image.height)
        guard width > 0, height > 0, let pixels = rgba(image) else { return nil }
        let palette = medianCut(pixels)
        let indexes = dither(pixels, width: width, height: height, palette: palette)

        // P2=1 leaves unpainted pixels showing the terminal's background.
        var out = Array("\u{1B}P0;1;0q\"1;1;\(width);\(height)".utf8)
        for (index, color) in palette.enumerated() {
            let percent = [color.0, color.1, color.2].map { String((Int($0) * 100 + 127) / 255) }
            out += "#\(index);2;\(percent.joined(separator: ";"))".utf8
        }
        var bits = [UInt8](repeating: 0, count: palette.count * width)
        for top in stride(from: 0, to: height, by: 6) {
            var used = [Bool](repeating: false, count: palette.count)
            for row in top..<min(top + 6, height) {
                for x in 0..<width {
                    let color = indexes[row * width + x]
                    guard color != transparent else { continue }
                    used[Int(color)] = true
                    bits[Int(color) * width + x] |= 1 << UInt8(row - top)
                }
            }
            var isFirst = true
            for color in 0..<palette.count where used[color] {
                if !isFirst { out.append(UInt8(ascii: "$")) }
                isFirst = false
                out += "#\(color)".utf8
                let start = color * width
                appendRuns(bits[start..<(start + width)], to: &out)
                for x in start..<(start + width) { bits[x] = 0 }
            }
            out.append(UInt8(ascii: "-"))
        }
        if out.last == UInt8(ascii: "-") { out.removeLast() }
        out += [0x1B, 0x5C]
        return String(decoding: out, as: UTF8.self)
    }

    private static func appendRuns(_ bits: ArraySlice<UInt8>, to out: inout [UInt8]) {
        var index = bits.startIndex
        // Blank space at the end of a line needs no data.
        let end = (bits.lastIndex { $0 != 0 } ?? bits.startIndex) + 1
        while index < end {
            var next = index + 1
            while next < end, bits[next] == bits[index] { next += 1 }
            let (count, character) = (next - index, bits[index] + 63)
            if count > 3 {
                out += "!\(count)".utf8
                out.append(character)
            } else {
                for _ in 0..<count { out.append(character) }
            }
            index = next
        }
    }

    private static func rgba(_ image: CGImage) -> [UInt8]? {
        let (width, height) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // Sixel pixels are either there or not, so undo the darkening of half-transparent ones.
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] >= 128 && pixels[i + 3] < 255 {
            let alpha = Int(pixels[i + 3])
            for c in 0..<3 { pixels[i + c] = UInt8(min(255, Int(pixels[i + c]) * 255 / alpha)) }
        }
        return pixels
    }

    // MARK: - Colours

    typealias Color = (UInt8, UInt8, UInt8)

    /// 15-bit colour, the precision used for counting and matching.
    private static func key(_ r: Int, _ g: Int, _ b: Int) -> Int { (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3) }

    /// Repeatedly splits the busiest group of colours, then averages each group.
    static func medianCut(_ pixels: [UInt8], limit: Int = 256) -> [Color] {
        var count = [Int](repeating: 0, count: 1 << 15)
        var sums = [(Int, Int, Int)](repeating: (0, 0, 0), count: 1 << 15)
        pixels.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: 4) where p[i + 3] >= 128 {
                let (r, g, b) = (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
                let k = key(r, g, b)
                count[k] += 1
                sums[k].0 += r
                sums[k].1 += g
                sums[k].2 += b
            }
        }
        func channel(_ key: Int, _ axis: Int) -> Int { key >> (10 - 5 * axis) & 31 }

        struct Group { var keys: [Int]; var axis: Int; var score: Int }
        func group(_ keys: [Int]) -> Group {
            let ranges = (0..<3).map { axis -> Int in
                let values = keys.lazy.map { channel($0, axis) }
                return (values.max() ?? 0) - (values.min() ?? 0)
            }
            let axis = ranges.indices.max { ranges[$0] < ranges[$1] }!
            let total = keys.reduce(0) { $0 + count[$1] }
            return Group(keys: keys, axis: axis, score: keys.count > 1 ? total * ranges[axis] : 0)
        }

        let present = count.indices.filter { count[$0] > 0 }
        guard !present.isEmpty else { return [] }
        var groups = [group(present)]
        while groups.count < limit {
            guard let index = groups.indices.max(by: { groups[$0].score < groups[$1].score }), groups[index].score > 0
            else { break }
            let old = groups[index]
            let keys = old.keys.sorted { channel($0, old.axis) < channel($1, old.axis) }
            let half = keys.reduce(0) { $0 + count[$1] } / 2
            var seen = 0
            var cut = 0
            while cut < keys.count - 1 {
                seen += count[keys[cut]]
                cut += 1
                if seen >= half { break }
            }
            groups[index] = group(Array(keys[..<cut]))
            groups.append(group(Array(keys[cut...])))
        }
        return groups.map { group in
            var (r, g, b, n) = (0, 0, 0, 0)
            for key in group.keys {
                r += sums[key].0
                g += sums[key].1
                b += sums[key].2
                n += count[key]
            }
            return (UInt8(r / n), UInt8(g / n), UInt8(b / n))
        }
    }

    /// Picks a palette entry for each pixel, passing the error on to its neighbours
    /// (Floyd-Steinberg), which hides the steps between colours.
    private static func dither(_ pixels: [UInt8], width: Int, height: Int, palette: [Color]) -> [UInt16] {
        var out = [UInt16](repeating: transparent, count: width * height)
        guard !palette.isEmpty else { return out }
        let entries = palette.map { (Int($0.0), Int($0.1), Int($0.2)) }
        var nearest = [Int16](repeating: -1, count: 1 << 15)
        var current = [Int](repeating: 0, count: (width + 2) * 3)
        var next = current
        pixels.withUnsafeBufferPointer { p in
            for y in 0..<height {
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    guard p[i + 3] >= 128 else { continue }
                    let e = (x + 1) * 3
                    let r = min(max(Int(p[i]) + current[e] / 16, 0), 255)
                    let g = min(max(Int(p[i + 1]) + current[e + 1] / 16, 0), 255)
                    let b = min(max(Int(p[i + 2]) + current[e + 2] / 16, 0), 255)
                    let k = key(r, g, b)
                    if nearest[k] < 0 {
                        var best = (index: 0, distance: Int.max)
                        for (index, c) in entries.enumerated() {
                            let (dr, dg, db) = (r - c.0, g - c.1, b - c.2)
                            let distance = 2 * dr * dr + 4 * dg * dg + 3 * db * db
                            if distance < best.distance { best = (index, distance) }
                        }
                        nearest[k] = Int16(best.index)
                    }
                    let index = Int(nearest[k])
                    out[y * width + x] = UInt16(index)
                    let error = (r - entries[index].0, g - entries[index].1, b - entries[index].2)
                    spread(error, 7, &current, e + 3)
                    spread(error, 3, &next, e - 3)
                    spread(error, 5, &next, e)
                    spread(error, 1, &next, e + 3)
                }
                swap(&current, &next)
                for i in next.indices { next[i] = 0 }
            }
        }
        return out
    }

    @inline(__always)
    private static func spread(_ error: (Int, Int, Int), _ weight: Int, _ row: inout [Int], _ at: Int) {
        row[at] += error.0 * weight
        row[at + 1] += error.1 * weight
        row[at + 2] += error.2 * weight
    }
}
