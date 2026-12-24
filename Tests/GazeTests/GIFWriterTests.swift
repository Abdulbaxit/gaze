import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Gaze

// GIFWriter has its own LZW encoder, so these decode what it writes with ImageIO and compare pixels.

private typealias RGB = (r: UInt8, g: UInt8, b: UInt8)

private func image(width: Int, height: Int, _ paint: (Int, Int) -> RGB) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let c = paint(x, y), i = (y * width + x) * 4
            bytes[i] = c.r; bytes[i + 1] = c.g; bytes[i + 2] = c.b
        }
    }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                   shouldInterpolate: false, intent: .defaultIntent)!
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> RGB {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    let i = (y * image.width + x) * 4
    return (bytes[i], bytes[i + 1], bytes[i + 2])
}

private func close(_ a: RGB, _ b: RGB) -> Bool {
    abs(Int(a.r) - Int(b.r)) <= 3 && abs(Int(a.g) - Int(b.g)) <= 3 && abs(Int(a.b) - Int(b.b)) <= 3
}

private func delay(_ source: CGImageSource, _ index: Int) -> Double? {
    let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
    let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
    return gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
}

@Suite struct GIFWriterTests {
    private let red: RGB = (220, 30, 40), blue: RGB = (30, 60, 220)

    @Test func mergesRepeatsAndStoresOnlyWhatChanged() throws {
        let plain = image(width: 40, height: 30) { _, _ in red }
        let square = image(width: 40, height: 30) { x, y in (10..<20).contains(x) && (5..<15).contains(y) ? blue : red }
        var writer = GIFWriter(width: 40, height: 30, samples: [plain, square])
        writer.add(plain, centiseconds: 4)
        writer.add(plain, centiseconds: 4)
        writer.add(square, centiseconds: 5)

        let source = try #require(CGImageSourceCreateWithData(writer.finish() as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 2)
        #expect(delay(source, 0) == 0.08)
        #expect(delay(source, 1) == 0.05)
        let loops = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        #expect(loops?[kCGImagePropertyGIFLoopCount] as? Int == 0)

        let last = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
        #expect(close(pixel(last, 15, 10), blue))
        #expect(close(pixel(last, 2, 2), red))   // shown through from the first frame
    }

    @Test func longFramesSurviveTheCodeTableFillingUp() throws {
        // Random pixels in eight colours fill LZW's 4096-entry table several times over.
        let colours: [RGB] = [(0, 0, 0), (255, 255, 255), red, blue, (30, 200, 80), (240, 200, 20), (150, 40, 200), (20, 200, 220)]
        let width = 160, height = 120
        var state: UInt64 = 1
        let picks = (0..<width * height).map { _ -> Int in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 61)
        }
        let noisy = image(width: width, height: height) { x, y in colours[picks[y * width + x]] }
        var writer = GIFWriter(width: width, height: height, samples: [noisy])
        writer.add(noisy, centiseconds: 10)

        let source = try #require(CGImageSourceCreateWithData(writer.finish() as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var wrong = 0
        for y in stride(from: 0, to: height, by: 3) {
            for x in stride(from: 0, to: width, by: 3) where !close(pixel(decoded, x, y), colours[picks[y * width + x]]) {
                wrong += 1
            }
        }
        #expect(wrong == 0)
    }
}
