import AppKit
import CoreVideo

/// `Gaze --selftest a.jpg b.jpg …` checks the recognition pipeline on still photos: one face found
/// in each, and how similar every pair is (the same person should score well above 0.4).
enum SelfTest {
    static func run(_ paths: [String]) -> Int32 {
        guard FaceEngine.shared.model != nil else {
            print("model: FAILED – \(FaceEngine.shared.loadError ?? "?")")
            return 1
        }
        print("model: loaded")
        var vectors: [(String, [Float])] = []
        for path in paths {
            let name = (path as NSString).lastPathComponent
            guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let pixels = pixelBuffer(image) else {
                print("\(name): couldn't read")
                continue
            }
            let reading = FaceEngine.shared.analyse(pixels, embed: true)
            let eyes = reading.eyeOpenness.map { String(format: "%.2f", $0) } ?? "-"
            print("\(name): faces \(reading.faceCount), eyes open \(eyes), embedding \(reading.embedding?.count ?? 0)")
            if let e = reading.embedding { vectors.append((name, e)) }
        }
        for i in vectors.indices {
            for j in vectors.indices where j > i {
                print(String(format: "similarity %@ ↔ %@: %.3f", vectors[i].0, vectors[j].0,
                             FaceMath.cosine(vectors[i].1, vectors[j].1)))
            }
        }
        return vectors.isEmpty ? 1 : 0
    }

    private static func pixelBuffer(_ image: CGImage) -> CVPixelBuffer? {
        // Scale down like the camera's 640×480 frames.
        let scale = min(1, 640 / Double(max(image.width, image.height)))
        let width = Int(Double(image.width) * scale), height = Int(Double(image.height) * scale)
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
                == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}
