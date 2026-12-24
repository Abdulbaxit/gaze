import CoreImage
import CoreML
import Foundation
import Vision

/// What one camera frame tells us.
struct FaceReading {
    var faceCount = 0
    var yaw: Double?            // radians; 0 is straight at the camera
    var faceWidth: Double?      // share of the frame width the face takes up
    var eyeOpenness: Double?    // eye height ÷ eye width, both eyes averaged; drops when you blink
    var embedding: [Float]?     // SFace identity vector, unit length
}

/// Finds your face with Apple's Vision, lines it up the way SFace was trained, and turns it into
/// 128 numbers that describe who it is. Everything runs on this Mac.
///
/// SFace (OpenCV Zoo, Apache-2.0) converted to Core ML by Alistair77/FaceID-for-MacBook-macOS (MIT);
/// the alignment and channel order follow that project.
final class FaceEngine {
    static let shared = FaceEngine()
    static let modelName = "sface-2021dec"

    private(set) var model: MLModel?
    private(set) var loadError: String?
    private let context = CIContext()

    private init() {
        let candidates = [
            Bundle.main.url(forResource: "SFace", withExtension: "mlpackage", subdirectory: "Models"),
            URL(fileURLWithPath: "Resources/Models/SFace.mlpackage"),   // `swift run` from the repo
        ].compactMap { $0 }
        guard let source = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            loadError = "The face model is missing from Gaze.app"
            Log.info(loadError!)
            return
        }
        do {
            // Command Line Tools have no model compiler, so compile at launch (about a second).
            let compiled = try MLModel.compileModel(at: source)
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly   // Intel has no Neural Engine; CPU gives the same answer every time
            model = try MLModel(contentsOf: compiled, configuration: config)
            Log.info("face model loaded")
        } catch {
            loadError = "The face model couldn't load: \(error.localizedDescription)"
            Log.info(loadError!)
        }
    }

    /// ArcFace's 112×112 template: where the eyes, nose tip and mouth corners belong
    /// (image-left eye first), in Core Image's bottom-left coordinates.
    private static let alignedPoints: [CGPoint] = [
        (38.2946, 51.6963), (73.5318, 51.5014), (56.0252, 71.7366), (41.5493, 92.3655), (70.7299, 92.2041),
    ].map { CGPoint(x: $0.0, y: 112 - $0.1) }

    /// Average brightness of a BGRA frame, 0 (black) to 1 (white), from a sparse grid of pixels.
    static func brightness(_ pixels: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return 1 }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let row = CVPixelBufferGetBytesPerRow(pixels)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, count = 0
        for y in stride(from: 0, to: height, by: 16) {
            for x in stride(from: 0, to: width, by: 16) {
                let p = bytes + y * row + x * 4   // B, G, R, A
                sum += Int(p[2]) * 3 + Int(p[1]) * 6 + Int(p[0])
                count += 1
            }
        }
        return count == 0 ? 1 : Double(sum) / Double(count * 10 * 255)
    }

    /// How many faces are in the frame: face detection only, cheap enough to run while waiting.
    func countFaces(_ pixels: CVPixelBuffer) -> Int {
        let rects = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([rects])) != nil else { return 0 }
        return rects.results?.count ?? 0
    }

    func analyse(_ pixels: CVPixelBuffer, embed: Bool) -> FaceReading {
        var reading = FaceReading()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up)
        let rects = VNDetectFaceRectanglesRequest()
        guard (try? handler.perform([rects])) != nil, let faces = rects.results else { return reading }
        reading.faceCount = faces.count
        guard faces.count == 1, let face = faces.first else { return reading }
        reading.yaw = face.yaw?.doubleValue
        reading.faceWidth = Double(face.boundingBox.width)

        let landmarksRequest = VNDetectFaceLandmarksRequest()
        landmarksRequest.inputFaceObservations = [face]
        guard (try? handler.perform([landmarksRequest])) != nil,
              let marks = landmarksRequest.results?.first?.landmarks else { return reading }

        let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        if let left = marks.leftEye, let right = marks.rightEye {
            let a = Self.openness(left.pointsInImage(imageSize: size))
            let b = Self.openness(right.pointsInImage(imageSize: size))
            if let a, let b { reading.eyeOpenness = (a + b) / 2 }
        }
        if embed { reading.embedding = embedding(pixels, marks: marks, size: size) }
        return reading
    }

    private static func openness(_ points: [CGPoint]) -> Double? {
        guard points.count >= 4,
              let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max(), maxX > minX else { return nil }
        return Double((maxY - minY) / (maxX - minX))
    }

    private func embedding(_ pixels: CVPixelBuffer, marks: VNFaceLandmarks2D, size: CGSize) -> [Float]? {
        guard let model, let eye1 = marks.leftEye, let eye2 = marks.rightEye,
              let crest = marks.noseCrest, let lips = marks.outerLips else { return nil }
        func centre(_ region: VNFaceLandmarkRegion2D) -> CGPoint {
            let p = region.pointsInImage(imageSize: size)
            return CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
        }
        let mouth = lips.pointsInImage(imageSize: size)
        guard let noseTip = crest.pointsInImage(imageSize: size).min(by: { $0.y < $1.y }),
              let mouthLeft = mouth.min(by: { $0.x < $1.x }), let mouthRight = mouth.max(by: { $0.x < $1.x })
        else { return nil }
        let eyes = [centre(eye1), centre(eye2)].sorted { $0.x < $1.x }
        let align = FaceMath.similarityTransform(from: eyes + [noseTip, mouthLeft, mouthRight], to: Self.alignedPoints)

        var rgba = [UInt8](repeating: 0, count: 112 * 112 * 4)
        context.render(CIImage(cvPixelBuffer: pixels).transformed(by: align), toBitmap: &rgba, rowBytes: 112 * 4,
                       bounds: CGRect(x: 0, y: 0, width: 112, height: 112), format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        guard let input = try? MLMultiArray(shape: [1, 3, 112, 112], dataType: .float32) else { return nil }
        let plane = 112 * 112
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for i in 0..<plane {   // SFace wants OpenCV's BGR order, values 0–255
                buffer[i] = Float(rgba[i * 4 + 2])
                buffer[plane + i] = Float(rgba[i * 4 + 1])
                buffer[2 * plane + i] = Float(rgba[i * 4])
            }
        }
        guard let output = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["face": input])),
              let vector = output.featureValue(for: "embedding")?.multiArrayValue else { return nil }
        return FaceMath.normalized((0..<vector.count).map { vector[$0].floatValue })
    }
}

enum FaceMath {
    /// Least-squares rotation + uniform scale + shift that takes `src` onto `dst`.
    static func similarityTransform(from src: [CGPoint], to dst: [CGPoint]) -> CGAffineTransform {
        let n = CGFloat(src.count)
        let sm = CGPoint(x: src.map(\.x).reduce(0, +) / n, y: src.map(\.y).reduce(0, +) / n)
        let dm = CGPoint(x: dst.map(\.x).reduce(0, +) / n, y: dst.map(\.y).reduce(0, +) / n)
        var dot: CGFloat = 0, cross: CGFloat = 0, norm: CGFloat = 0
        for (s, d) in zip(src, dst) {
            let sx = s.x - sm.x, sy = s.y - sm.y, dx = d.x - dm.x, dy = d.y - dm.y
            dot += sx * dx + sy * dy
            cross += sx * dy - sy * dx
            norm += sx * sx + sy * sy
        }
        let a = dot / norm, b = cross / norm
        return CGAffineTransform(a: a, b: b, c: -b, d: a,
                                 tx: dm.x - (a * sm.x - b * sm.y), ty: dm.y - (b * sm.x + a * sm.y))
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return n > 0 ? v.map { $0 / n } : v
    }

    /// Both vectors are already unit length.
    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -1 }
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    static func mean(_ vectors: [[Float]]) -> [Float] {
        guard var sum = vectors.first else { return [] }
        for v in vectors.dropFirst() { for i in sum.indices { sum[i] += v[i] } }
        return normalized(sum)
    }
}
