import CoreGraphics
import Foundation

/// Writes an animated GIF for the README. Unlike ImageIO, it uses one palette for every frame, so
/// gradients don't shimmer from frame to frame, and it stores only the part of each frame that
/// changed, so a spinning ring on a still lock screen costs a few kilobytes a frame.
struct GIFWriter {
    let width: Int
    let height: Int
    private let palette: [(r: Int, g: Int, b: Int)]   // 255 colours; index 255 means "unchanged"
    private var nearest = [UInt8](repeating: 0, count: 64 * 64 * 64)
    private var known = [Bool](repeating: false, count: 64 * 64 * 64)
    private var canvas: [UInt8]?
    private var pending: (block: [UInt8], centiseconds: Int)?
    private var out = [UInt8]()

    private static let transparent: UInt8 = 255
    // An 8×8 Bayer matrix: ordered dithering, the same at every pixel in every frame.
    private static let bayer: [Int] = [0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26,
                                       12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20, 62, 30, 54, 22,
                                       3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25,
                                       15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61, 29, 53, 21]

    /// `samples` are frames that between them show every colour the animation uses.
    init(width: Int, height: Int, samples: [CGImage]) {
        self.width = width
        self.height = height
        var pixels = [(Int, Int, Int)]()
        for image in samples {
            let rgba = Self.rgba(image, width: width, height: height)
            var i = 0
            while i < rgba.count {
                pixels.append((Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2])))
                i += 4 * 3
            }
        }
        palette = Self.medianCut(pixels, colours: 255)

        out += Array("GIF89a".utf8)
        out += Self.word(width)
        out += Self.word(height)
        out += [0xF7, 0, 0]   // a global table of 256 colours
        for i in 0..<256 {
            let c = i < palette.count ? palette[i] : (r: 0, g: 0, b: 0)
            out += [UInt8(c.r), UInt8(c.g), UInt8(c.b)]
        }
        out += [0x21, 0xFF, 0x0B]
        out += Array("NETSCAPE2.0".utf8)
        out += [0x03, 0x01, 0, 0, 0]   // loop forever
    }

    /// Adds a frame shown for `centiseconds`. A frame the same as the one before only lengthens it.
    mutating func add(_ image: CGImage, centiseconds: Int) {
        let rgba = Self.rgba(image, width: width, height: height)
        var indices = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                let d = Self.bayer[(y & 7) * 8 + (x & 7)] / 8 - 4   // −4…3: about one palette step
                indices[y * width + x] = index(r: Int(rgba[p]) + d, g: Int(rgba[p + 1]) + d, b: Int(rgba[p + 2]) + d)
            }
        }

        guard let previous = canvas else {
            canvas = indices
            pending = (block(indices, x: 0, y: 0, w: width, h: height), centiseconds)
            return
        }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where indices[y * width + x] != previous[y * width + x] {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else {
            pending?.centiseconds += centiseconds
            return
        }
        let w = maxX - minX + 1, h = maxY - minY + 1
        var part = [UInt8](repeating: Self.transparent, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = (minY + y) * width + minX + x
                if indices[i] != previous[i] { part[y * w + x] = indices[i] }
            }
        }
        flush()
        canvas = indices
        pending = (block(part, x: minX, y: minY, w: w, h: h), centiseconds)
    }

    mutating func finish() -> Data {
        flush()
        out.append(0x3B)
        return Data(out)
    }

    private mutating func flush() {
        guard let pending else { return }
        // Leave the frame in place (disposal 1); index 255 shows the frame underneath.
        out += [0x21, 0xF9, 0x04, 0x05]
        out += Self.word(pending.centiseconds)
        out += [Self.transparent, 0]
        out += pending.block
        self.pending = nil
    }

    private func block(_ indices: [UInt8], x: Int, y: Int, w: Int, h: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x2C]
        for n in [x, y, w, h] { bytes += Self.word(n) }
        bytes += [0, 8]   // no local palette; 8-bit codes
        let data = Self.lzw(indices)
        var i = 0
        while i < data.count {
            let n = min(255, data.count - i)
            bytes.append(UInt8(n))
            bytes += data[i..<i + n]
            i += n
        }
        bytes.append(0)
        return bytes
    }

    private mutating func index(r: Int, g: Int, b: Int) -> UInt8 {
        let r6 = min(max(r, 0), 255) >> 2, g6 = min(max(g, 0), 255) >> 2, b6 = min(max(b, 0), 255) >> 2
        let key = (r6 << 12) | (g6 << 6) | b6
        if known[key] { return nearest[key] }
        let (cr, cg, cb) = (r6 << 2 | 2, g6 << 2 | 2, b6 << 2 | 2)
        var best = 0, bestDistance = Int.max
        for (i, c) in palette.enumerated() {
            let dr = c.r - cr, dg = c.g - cg, db = c.b - cb
            let distance = 3 * dr * dr + 4 * dg * dg + 2 * db * db
            if distance < bestDistance { best = i; bestDistance = distance }
        }
        known[key] = true
        nearest[key] = UInt8(best)
        return UInt8(best)
    }

    // MARK: - Helpers

    private static func word(_ n: Int) -> [UInt8] { [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF)] }

    /// The image as sRGB bytes, red, green, blue and alpha, on black.
    private static func rgba(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    /// Picks `colours` colours: keeps splitting, at its median, the box whose range times the square
    /// root of its size is largest, so smooth gradients get enough colours and small but distinct
    /// details (a green tick) still get their own.
    private static func medianCut(_ pixels: [(Int, Int, Int)], colours: Int) -> [(r: Int, g: Int, b: Int)] {
        typealias Box = [(Int, Int, Int)]
        func range(_ box: Box) -> (span: Int, channel: Int) {
            guard box.count > 1 else { return (0, 0) }
            var r0 = 255, g0 = 255, b0 = 255, r1 = 0, g1 = 0, b1 = 0
            for p in box {
                r0 = min(r0, p.0); r1 = max(r1, p.0)
                g0 = min(g0, p.1); g1 = max(g1, p.1)
                b0 = min(b0, p.2); b1 = max(b1, p.2)
            }
            let (r, g, b) = (r1 - r0, g1 - g0, b1 - b0)
            return r >= g && r >= b ? (r, 0) : g >= b ? (g, 1) : (b, 2)
        }
        var boxes: [Box] = [pixels]
        var ranges = [range(pixels)]
        while boxes.count < colours {
            let weights = boxes.indices.map { Double(ranges[$0].span) * Double(boxes[$0].count).squareRoot() }
            guard let pick = weights.indices.max(by: { weights[$0] < weights[$1] }), weights[pick] > 0 else { break }
            let channel = ranges[pick].channel
            let sorted = boxes[pick].sorted {
                channel == 0 ? $0.0 < $1.0 : channel == 1 ? $0.1 < $1.1 : $0.2 < $1.2
            }
            let middle = sorted.count / 2
            boxes[pick] = Array(sorted[..<middle])
            boxes.append(Array(sorted[middle...]))
            ranges[pick] = range(boxes[pick])
            ranges.append(range(boxes[boxes.count - 1]))
        }
        return boxes.map { box in
            let n = max(box.count, 1)
            var r = 0, g = 0, b = 0
            for p in box { r += p.0; g += p.1; b += p.2 }
            return (r: r / n, g: g / n, b: b / n)
        }
    }

    /// GIF's variable-width LZW, codes up to 12 bits, packed low bit first.
    private static func lzw(_ indices: [UInt8]) -> [UInt8] {
        let minCodeSize = 8, clear = 256, end = 257
        var codes = [UInt16](repeating: 0, count: 4096 * 256)
        var stamps = [UInt32](repeating: 0, count: 4096 * 256)
        var generation: UInt32 = 1
        var codeSize = minCodeSize + 1, maxCode = end
        var out = [UInt8](), buffer = 0, bits = 0
        func write(_ code: Int, _ size: Int) {
            buffer |= code << bits
            bits += size
            while bits >= 8 {
                out.append(UInt8(buffer & 0xFF))
                buffer >>= 8
                bits -= 8
            }
        }
        write(clear, codeSize)
        guard var current = indices.first.map(Int.init) else { return out }
        for value in indices.dropFirst() {
            let key = current << 8 | Int(value)
            if stamps[key] == generation {
                current = Int(codes[key])
                continue
            }
            write(current, codeSize)
            maxCode += 1
            codes[key] = UInt16(maxCode)
            stamps[key] = generation
            if maxCode >= 1 << codeSize { codeSize += 1 }
            if maxCode == 4095 {
                write(clear, codeSize)
                generation += 1
                codeSize = minCodeSize + 1
                maxCode = end
            }
            current = Int(value)
        }
        write(current, codeSize)
        write(clear, codeSize)
        write(end, minCodeSize + 1)
        if bits > 0 { out.append(UInt8(buffer & 0xFF)) }
        return out
    }
}
