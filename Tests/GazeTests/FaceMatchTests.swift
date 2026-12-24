import Testing
@testable import Gaze

// Unit vectors stand in for SFace embeddings, so the matching rules can be tested without a camera.

/// A made-up face: a fixed pseudo-random unit vector. Different seeds are nearly unrelated.
private func face(_ seed: UInt64) -> [Float] {
    var state = seed &+ 0x9E37_79B9_7F4A_7C15
    return FaceMath.normalized((0..<128).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float((state >> 33) & 0xFFFF) / 32768 - 1
    })
}

/// Another look of `base` whose similarity to it is exactly `similarity`, varied by `seed`.
private func look(_ base: [Float], _ similarity: Float, seed: UInt64) -> [Float] {
    let other = face(seed)
    let dot = FaceMath.cosine(base, other)
    let away = FaceMath.normalized(zip(other, base).map { $0 - dot * $1 })   // at right angles to base
    let rest = (1 - similarity * similarity).squareRoot()
    return FaceMath.normalized(zip(base, away).map { similarity * $0 + rest * $1 })
}

private func reading(_ embedding: [Float]?, faces: Int = 1, eyes: Double = 0.3,
                     width: Double = 0.3, yaw: Double = 0) -> FaceReading {
    FaceReading(faceCount: faces, yaw: yaw, faceWidth: width, eyeOpenness: eyes, embedding: embedding)
}

private let me = face(1)

@Suite struct FaceMathTests {
    @Test func cosineOfUnitVectors() {
        #expect(abs(FaceMath.cosine(me, me) - 1) < 1e-5)
        #expect(abs(FaceMath.cosine(me, face(2))) < 0.3)
        #expect(FaceMath.cosine(me, [1, 0]) == -1)   // different lengths never match
    }

    @Test func lookHasTheAskedSimilarity() {
        #expect(abs(FaceMath.cosine(me, look(me, 0.57, seed: 4)) - 0.57) < 1e-4)
    }

    @Test func normalizedHasUnitLength() {
        let v = FaceMath.normalized([3, 4])
        #expect(abs(v[0] - 0.6) < 1e-6 && abs(v[1] - 0.8) < 1e-6)
        #expect(FaceMath.normalized([0, 0]) == [0, 0])
    }

    @Test func meanIsUnitLength() {
        let m = FaceMath.mean([face(1), face(2), face(3)])
        #expect(abs(m.reduce(0) { $0 + $1 * $1 } - 1) < 1e-4)
    }
}

@Suite struct UnlockDecisionTests {
    private let template = FaceTemplate(samples: [me, look(me, 0.9, seed: 9)], centroid: me)

    private func decision(blink: Bool = false) -> UnlockDecision {
        UnlockDecision(template: template, threshold: Strictness.normal.threshold, requireBlink: blink)
    }

    @Test func needsTwoMatchingFramesInARow() {
        var d = decision()
        d.feed(reading(me), at: 0)
        #expect(!d.matched)
        d.feed(reading(face(5)), at: 0.1)   // someone else breaks the streak
        d.feed(reading(me), at: 0.2)
        #expect(!d.matched)
        d.feed(reading(look(me, 0.95, seed: 3)), at: 0.3)
        #expect(d.matched && d.ready)
    }

    @Test func aSecondFaceResetsTheStreak() {
        var d = decision()
        d.feed(reading(me), at: 0)
        d.feed(reading(nil, faces: 2), at: 0.1)
        d.feed(reading(me), at: 0.2)
        #expect(!d.matched)
        d.feed(reading(me), at: 0.3)
        #expect(d.matched)
    }

    @Test func aFrameWithNoFaceKeepsTheStreak() {
        var d = decision()
        d.feed(reading(me), at: 0)
        d.feed(reading(nil, faces: 0), at: 0.1)
        d.feed(reading(me), at: 0.2)
        #expect(d.matched)
    }

    @Test func strangersNeverMatch() {
        var d = decision()
        for i in 0..<20 { d.feed(reading(face(UInt64(100 + i))), at: Double(i) / 10) }
        #expect(!d.matched)
        #expect(d.faceSeen)
        #expect(d.nearMiss == nil)
    }

    @Test func theSetupAverageMustAlsoMatch() {
        // A frame just like one odd sample, but far from the average face, is refused.
        let odd = face(7)
        var d = UnlockDecision(template: FaceTemplate(samples: [me, odd], centroid: me),
                               threshold: Strictness.normal.threshold, requireBlink: false)
        d.feed(reading(odd), at: 0)
        d.feed(reading(odd), at: 0.1)
        #expect(!d.matched)
    }

    @Test func aBlinkIsNeededWhenAskedFor() {
        var d = decision(blink: true)
        for i in 0..<8 { d.feed(reading(me), at: Double(i) * 0.05) }
        #expect(d.matched && !d.ready)
        d.feed(reading(me, eyes: 0.1), at: 0.45)
        d.feed(reading(me, eyes: 0.1), at: 0.5)
        d.feed(reading(me, eyes: 0.3), at: 0.55)
        #expect(d.blinked && d.ready)
    }

    @Test func aLookJustShortIsKeptAsANearMiss() {
        var d = UnlockDecision(template: FaceTemplate(samples: [me], centroid: me), threshold: 0.6, requireBlink: false)
        let close = look(me, 0.57, seed: 4)
        d.feed(reading(close), at: 0)
        #expect(!d.matched)
        #expect(d.nearMiss == close)
    }

    @Test func learnsFromTheLeastFamiliarMatchingFrame() {
        var d = UnlockDecision(template: FaceTemplate(samples: [me], centroid: me), threshold: 0.6, requireBlink: false)
        let familiar = look(me, 0.95, seed: 11), newer = look(me, 0.8, seed: 12)
        d.feed(reading(familiar), at: 0)
        d.feed(reading(newer), at: 0.1)
        #expect(d.matched)
        #expect(d.learnable == newer)
    }
}

@Suite struct LearningTests {
    @Test func skipsLooksItAlreadyKnows() {
        var t = FaceTemplate(samples: [me], centroid: me)
        let kept = t.learn(look(me, 0.95, seed: 2))
        #expect(!kept)
        #expect(t.learned == nil)
    }

    @Test func keepsANewLook() {
        var t = FaceTemplate(samples: [me], centroid: me)
        let glasses = look(me, 0.7, seed: 3)
        let kept = t.learn(glasses)
        #expect(kept)
        #expect(t.learned?.count == 1)
        #expect(abs(t.scores(glasses).best - 1) < 1e-5)
    }

    @Test func keepsOnlyTheNewestLooks() {
        var t = FaceTemplate(samples: [me], centroid: me)
        let looks = (0..<20).map { look(me, 0.7, seed: UInt64(200 + $0)) }
        let kept = looks.map { t.learn($0) }
        #expect(kept.allSatisfy { $0 })
        #expect(t.learned?.count == FaceTemplate.maxLearned)
        #expect(t.learned?.first == looks[20 - FaceTemplate.maxLearned])
        #expect(t.learned?.last == looks.last)
    }

    @Test func theSetupAverageNeverMoves() {
        var t = FaceTemplate(samples: [me], centroid: me)
        _ = t.learn(look(me, 0.7, seed: 3))
        #expect(t.centroid == me)
        #expect(abs(t.scores(look(me, 0.7, seed: 3)).centroid - 0.7) < 1e-4)
    }
}

@Suite struct EnrollerTests {
    @Test func collectsTwentyLooksAndMakesATemplate() throws {
        var e = Enroller()
        var time = 0.0, seed: UInt64 = 50
        while !e.done && time < 30 {
            e.feed(reading(look(me, 0.9, seed: seed)), at: time)
            time += 0.3
            seed += 1
        }
        #expect(e.samples.count == Enroller.target)
        let template = try #require(e.template())
        #expect(template.scores(me).centroid > 0.95)
    }

    @Test func asksForOneFaceCloseUpAndStraightOn() {
        var e = Enroller()
        e.feed(reading(nil, faces: 0), at: 0)
        #expect(e.hint == "Look at the camera")
        e.feed(reading(me, faces: 2), at: 0.3)
        #expect(e.hint == "Only one face, please")
        e.feed(reading(me, width: 0.1), at: 0.6)
        #expect(e.hint == "Come a little closer")
        e.feed(reading(me, yaw: 0.6), at: 0.9)
        #expect(e.hint == "Turn back towards the camera")
        #expect(e.samples.isEmpty)
    }

    @Test func leavesOutAnOddSample() throws {
        var e = Enroller()
        for i in 0..<Enroller.target {
            let embedding = i == 10 ? face(999) : look(me, 0.9, seed: UInt64(300 + i))   // a hand in the way
            e.feed(reading(embedding), at: Double(i + 1) * 0.3)
        }
        let template = try #require(e.template())
        #expect(template.samples.count == Enroller.target - 1)
        #expect(!template.samples.contains(face(999)))
    }
}

@Suite struct BlinkTests {
    @Test func aQuickBlinkCounts() {
        var b = BlinkDetector()
        for i in 0..<8 { b.feed(0.3, at: Double(i) * 0.05) }
        b.feed(0.1, at: 0.45)
        b.feed(0.3, at: 0.6)
        #expect(b.blinked)
    }

    @Test func eyesShutTooLongAreNotABlink() {
        var b = BlinkDetector()
        for i in 0..<8 { b.feed(0.3, at: Double(i) * 0.05) }
        for time in stride(from: 0.45, through: 1.2, by: 0.05) { b.feed(0.1, at: time) }
        b.feed(0.3, at: 1.25)
        #expect(!b.blinked)
    }
}

@Test func strictnessGetsStricterAndStaysAboveSFacesCutOff() {
    let thresholds = Strictness.allCases.map(\.threshold)
    #expect(thresholds == thresholds.sorted())
    #expect(thresholds.allSatisfy { $0 > 0.363 })
}
