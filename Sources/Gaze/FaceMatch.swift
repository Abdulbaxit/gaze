import Foundation

/// Your enrolled face: several samples from slightly different angles, plus their average.
struct FaceTemplate: Codable {
    var samples: [[Float]]
    var centroid: [Float]
    var model: String = FaceEngine.modelName
    var created = Date()
    /// Looks learned after setup, newest last. Optional so templates saved before learning still load.
    var learned: [[Float]]?

    static let maxLearned = 15

    /// How well `embedding` matches: the closest sample (from setup or learned), and the average
    /// face from setup.
    func scores(_ embedding: [Float]) -> (best: Float, centroid: Float) {
        let best = (samples + (learned ?? [])).map { FaceMath.cosine($0, embedding) }.max() ?? -1
        return (best, FaceMath.cosine(centroid, embedding))
    }

    /// Keeps a look of you that Gaze hasn't seen yet (glasses, low light, a haircut), like Face ID's
    /// adaptive learning. Looks it already knows well teach nothing and are skipped; only the newest
    /// 15 are kept. The average face from setup never changes and must still match, so learning
    /// can't drift towards someone else.
    mutating func learn(_ embedding: [Float]) -> Bool {
        let closest = (samples + (learned ?? [])).map { FaceMath.cosine($0, embedding) }.max() ?? -1
        guard closest < 0.9 else { return false }
        learned = Array(((learned ?? []) + [embedding]).suffix(Self.maxLearned))
        return true
    }

    static func load() -> FaceTemplate? {
        guard let data = Keychain.load(.face, silently: true),
              let template = try? JSONDecoder().decode(FaceTemplate.self, from: data),
              template.model == FaceEngine.modelName, !template.samples.isEmpty else { return nil }
        return template
    }

    func save() throws {
        try Keychain.save(JSONEncoder().encode(self), as: .face)
    }
}

/// Spots a natural blink: the eyes close to well under their usual openness and open again within
/// 0.7 s. A printed photo can't blink. (Thresholds follow FakeID's detector.)
struct BlinkDetector {
    private var history: [Double] = []
    private var closedAt: TimeInterval?
    private var shutTooLong = false   // waits for the eyes to open before watching again
    private(set) var blinked = false

    mutating func feed(_ openness: Double?, at time: TimeInterval) {
        guard let openness else { return }
        history = Array((history + [openness]).suffix(40))
        guard history.count >= 6 else { return }
        let open = history.sorted()[Int(Double(history.count - 1) * 0.8)]   // the usual open-eye level
        if let start = closedAt {
            if openness > open * 0.8 {
                let length = time - start
                if length >= 0.03 && length <= 0.7 { blinked = true }
                closedAt = nil
            } else if time - start > 0.7 {
                closedAt = nil   // eyes shut too long, or looking down: not a blink
                shutTooLong = true
            }
        } else if shutTooLong {
            if openness > open * 0.8 { shutTooLong = false }
        } else if openness < open * 0.6 {
            closedAt = time
        }
    }
}

/// Decides, frame by frame, whether to unlock: two frames in a row must match you, and (if the
/// setting is on) you must blink at some point during the scan.
struct UnlockDecision {
    let template: FaceTemplate
    let threshold: Float
    let requireBlink: Bool

    private var streak = 0
    private var run: [(embedding: [Float], best: Float)] = []   // the frames of the current matching streak
    private var nearMissBest: Float = -1
    /// The closest look that fell just short, for learning if you then unlock with your password.
    private(set) var nearMiss: [Float]?
    private(set) var matched = false
    private(set) var lastScore: Float?
    private(set) var faceSeen = false
    private var blink = BlinkDetector()

    init(template: FaceTemplate, threshold: Float, requireBlink: Bool) {
        self.template = template
        self.threshold = threshold
        self.requireBlink = requireBlink
    }

    var blinked: Bool { blink.blinked }
    var ready: Bool { matched && (!requireBlink || blink.blinked) }

    mutating func feed(_ reading: FaceReading, at time: TimeInterval) {
        guard reading.faceCount == 1 else {
            if reading.faceCount > 1 { streak = 0 }
            return
        }
        faceSeen = true
        blink.feed(reading.eyeOpenness, at: time)
        guard let embedding = reading.embedding else { return }
        let scores = template.scores(embedding)
        lastScore = scores.best
        if scores.best >= threshold && scores.centroid >= threshold - 0.06 {
            streak += 1
            run.append((embedding, scores.best))
            if streak >= 2 { matched = true }
        } else {
            streak = 0
            run = []
            if scores.best >= threshold - 0.06, scores.centroid >= threshold - 0.12, scores.best > nearMissBest {
                nearMiss = embedding
                nearMissBest = scores.best
            }
        }
    }

    /// From the frames that recognized you, the one least like what Gaze already knows: the most to learn.
    var learnable: [Float]? { run.min { $0.best < $1.best }?.embedding }
}

/// Collects your face during setup: about 20 samples while you move your head a little, spaced out
/// in time so they cover different angles.
struct Enroller {
    static let target = 20
    private(set) var samples: [[Float]] = []
    private var lastTaken: TimeInterval = 0
    private(set) var hint = "Look at the camera"

    var progress: Double { Double(samples.count) / Double(Self.target) }
    var done: Bool { samples.count >= Self.target }

    mutating func feed(_ reading: FaceReading, at time: TimeInterval) {
        guard !done else { return }
        switch reading.faceCount {
        case 0: hint = "Look at the camera"; return
        case 1: break
        default: hint = "Only one face, please"; return
        }
        if let width = reading.faceWidth, width < 0.18 { hint = "Come a little closer"; return }
        if let yaw = reading.yaw, abs(yaw) > 0.45 { hint = "Turn back towards the camera"; return }
        guard let embedding = reading.embedding else { return }
        let percent = Int((progress * 100).rounded())
        hint = samples.count < 6
            ? "Hold still, looking at the camera (\(percent)%)"
            : "Slowly turn your head a little left and right (\(percent)%)"
        guard time - lastTaken >= 0.25 else { return }
        // Prefer frames that differ from the last one, but never wait more than a second for one,
        // so setup finishes even if you keep still.
        if let last = samples.last, FaceMath.cosine(last, embedding) > 0.985, time - lastTaken < 1 { return }
        samples.append(embedding)
        lastTaken = time
    }

    /// Drops samples that don't look like the rest (a bad frame, a hand in the way), then averages.
    func template() -> FaceTemplate? {
        guard done else { return nil }
        let centroid = FaceMath.mean(samples)
        let fits = samples.map { FaceMath.cosine($0, centroid) }
        let typical = fits.sorted()[fits.count / 2]
        let kept = zip(samples, fits).filter { $0.1 >= typical - 0.15 }.map(\.0)
        guard kept.count >= Self.target / 2 else { return nil }
        return FaceTemplate(samples: kept, centroid: FaceMath.mean(kept))
    }
}
