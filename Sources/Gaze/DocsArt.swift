import AppKit
import SwiftUI

/// `Gaze --render-docs <folder>`: draws the README's pictures from the lock-screen card's own shapes:
/// banner.png, unlock.gif, fallback.gif and dark.png. The GIFs are drawn frame by frame, which is
/// smooth and the same every time; the motion follows `FaceIDCard`'s springs, keyframes and
/// transitions, so keep the two in step when the card changes.
@MainActor
enum DocsArt {
    static func render(to folder: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try png(Banner(), to: folder.appendingPathComponent("banner.png"))
            try png(LockScene(pose: unlock(1.2).pose, light: 1),
                    to: folder.appendingPathComponent("dark.png"))
            try gif(duration: 5.8, scene: { t in let s = unlock(t); return LockScene(pose: s.pose, locked: s.locked) },
                    to: folder.appendingPathComponent("unlock.gif"))
            try gif(duration: 7.2, scene: { t in LockScene(pose: fallback(t)) },
                    to: folder.appendingPathComponent("fallback.gif"))
        } catch {
            FileHandle.standardError.write(Data("render-docs: \(error)\n".utf8))
            return 1
        }
        return 0
    }

    /// `Gaze --render-icon <folder.iconset>`: the app icon at every size macOS wants. Turn it into
    /// Resources/AppIcon.icns with `iconutil -c icns <folder.iconset> -o Resources/AppIcon.icns`.
    static func renderIcon(to folder: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for density in [1, 2] {
                let renderer = ImageRenderer(content: AppIcon(size: CGFloat(points * density)))
                renderer.scale = 1
                let name = density == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
                guard let image = renderer.cgImage,
                      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
                      (try? data.write(to: folder.appendingPathComponent(name))) != nil else { return 1 }
            }
        }
        return 0
    }

    // MARK: - Timelines

    private static let phaseSpring = Spring(duration: 0.34, bounce: 0.22)   // FaceIDCard's .animation
    private static let arriveSpring = Spring(duration: 0.42, bounce: 0.35)  // Badge's arrival

    /// Recognized: looking, checking, welcome back; the card zooms away and the Mac opens.
    static func unlock(_ t: Double) -> (pose: CardPose?, locked: Double) {
        let arrive = 0.3, check = 1.7, recognized = 2.7, leave = 4.0, relock = 5.4
        let locked = t < relock ? 1 - ease(t, from: leave, for: 0.35) : ease(t, from: relock, for: 0.35)
        guard t >= arrive, t < leave + 0.3 else { return (nil, locked) }

        var p = CardPose()
        p.gone = t < leave ? 1 - spring(t, from: arrive, arriveSpring) : ease(t, from: leave, for: 0.3, .easeIn)
        p.goneScale = t < leave ? 0.68 : 1.18
        p.ring = spring(t, from: check)
        let settled = spinAngle(recognized - check)
        p.spin = t < recognized ? spinAngle(t - check)
            : settled + (ceil(settled / 90) * 90 - settled) * spring(t, from: recognized)
        p.gap = 38 * (1 - spring(t, from: recognized))
        p.success = spring(t, from: recognized)
        p.check = ease(t, from: recognized + 0.14, for: 0.22, .easeOut)
        p.pop = t < recognized ? 1 : popKeyframes.value(time: t - recognized)
        p.labels(t, [(0, "Looking for you"), (check, "Checking"), (recognized, "Welcome back")], spring: { spring($0, from: $1) })
        return (p, locked)
    }

    /// Not you: looking, checking, not recognized; then the camera rests and the card asks for Touch ID.
    static func fallback(_ t: Double) -> CardPose? {
        let arrive = 0.3, check = 1.6, failed = 2.5, idle = 4.2, leave = 6.6
        guard t >= arrive, t < leave + 0.3 else { return nil }

        var p = CardPose()
        p.gone = t < leave ? 1 - spring(t, from: arrive, arriveSpring) : ease(t, from: leave, for: 0.3, .easeIn)
        p.goneScale = t < leave ? 0.68 : 1.18
        p.ring = spring(t, from: check) - spring(t, from: failed)
        let settled = spinAngle(failed - check)
        p.spin = t < failed ? spinAngle(t - check)
            : settled + (ceil(settled / 90) * 90 - settled) * spring(t, from: failed)
        p.failed = spring(t, from: failed) - spring(t, from: idle)
        p.shake = t < failed ? 0 : shakeKeyframes.value(time: t - failed)
        p.idle = spring(t, from: idle)
        p.hint = spring(t, from: idle)
        if t > idle {   // .symbolEffect(.pulse, options: .repeat(3))
            let cycle = (t - idle) / 0.9
            p.pulse = cycle < 3 ? 1 - 0.6 * pow(sin(cycle * .pi), 2) : 1
        }
        p.labels(t, [(0, "Looking for you"), (check, "Checking"), (failed, "Not recognized"), (idle, "Use your finger")],
                 spring: { spring($0, from: $1) })
        return p
    }

    /// FaceIDCard spins the ring by `time * 420` degrees; its four arcs repeat every 90°.
    private static func spinAngle(_ elapsed: Double) -> Double {
        90 + (max(elapsed, 0) * 420).truncatingRemainder(dividingBy: 90)
    }

    private static let shakeKeyframes = KeyframeTimeline(initialValue: CGFloat(0)) {
        KeyframeTrack {
            SpringKeyframe(-12, duration: 0.06)
            SpringKeyframe(11, duration: 0.08)
            SpringKeyframe(-8, duration: 0.08)
            SpringKeyframe(5, duration: 0.08)
            SpringKeyframe(0, duration: 0.16)
        }
    }

    private static let popKeyframes = KeyframeTimeline(initialValue: CGFloat(1)) {
        KeyframeTrack {
            SpringKeyframe(1.16, duration: 0.16, spring: .snappy)
            SpringKeyframe(1, duration: 0.3, spring: .bouncy)
        }
    }

    private static func spring(_ t: Double, from start: Double) -> Double { spring(t, from: start, phaseSpring) }

    private static func spring(_ t: Double, from start: Double, _ spring: Spring) -> Double {
        t <= start ? 0 : spring.value(target: 1.0, time: t - start)
    }

    private static func ease(_ t: Double, from start: Double, for duration: Double, _ curve: UnitCurve = .easeInOut) -> Double {
        curve.value(at: min(max((t - start) / duration, 0), 1))
    }

    // MARK: - Output

    private static let scale: CGFloat = 2

    private static func image(_ view: some View) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    private static func png(_ view: some View, to url: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: try image(view)).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url)
        print("Wrote \(url.lastPathComponent)")
    }

    /// 30 frames a second. The palette comes from a frame every half second, which between them show
    /// every colour the animation uses.
    private static func gif<V: View>(duration: Double, scene: (Double) -> V, to url: URL) throws {
        let fps = 30.0
        let samples = try stride(from: 0.0, to: duration, by: 0.5).map { try image(scene($0)) }
        guard let first = samples.first else { return }
        var writer = GIFWriter(width: first.width, height: first.height, samples: samples)
        var frame = 0
        while Double(frame) / fps < duration {
            let start = Int((Double(frame) / fps * 100).rounded())
            let next = Int((Double(frame + 1) / fps * 100).rounded())
            writer.add(try image(scene(Double(frame) / fps)), centiseconds: next - start)
            frame += 1
        }
        let data = writer.finish()
        try data.write(to: url)
        print("Wrote \(url.lastPathComponent): \(frame) frames, \(data.count / 1024) KB")
    }
}

// MARK: - The card at one moment

/// Everything about the lock-screen card at one moment. 0…1 values may overshoot, as springs do.
struct CardPose {
    var gone = 0.0          // 0 in place, 1 gone (blurred, faded, resized to goneScale)
    var goneScale = 0.68    // 0.68 while arriving, 1.18 while leaving
    var ring = 0.0          // 0 brackets around a face, 1 the spinner
    var spin = 90.0
    var gap = 38.0
    var success = 0.0       // green and glowing
    var check = 0.0         // how much of the checkmark is drawn
    var failed = 0.0        // a dimmed, frowning face
    var idle = 0.0          // the Touch ID glyph instead of the face
    var pulse = 1.0
    var shake: CGFloat = 0
    var pop: CGFloat = 1
    var label = ""
    var previousLabel: String?
    var labelChange = 1.0   // 0 shows the previous label, 1 the new one
    var hint = 0.0          // "or press a key to scan"

    /// Sets the label for time `t` from `(start, text)` steps, cross-fading as `.blurReplace` does.
    mutating func labels(_ t: Double, _ steps: [(Double, String)], spring: (Double, Double) -> Double) {
        guard let current = steps.lastIndex(where: { $0.0 <= t }) else { return }
        label = steps[current].1
        if current > 0 {
            previousLabel = steps[current - 1].1
            labelChange = min(max(spring(t, steps[current].0), 0), 1)
        }
    }
}

/// `FaceIDCard` drawn from a pose instead of a phase and a clock.
struct PosedCard: View {
    let pose: CardPose
    private let side: CGFloat = 66
    private var line: CGFloat { side * 0.06 }

    private var tint: Color {
        let s = min(max(pose.success, 0), 1)
        return Color(red: 1 - 0.76 * s, green: 1 - 0.14 * s, blue: 1 - 0.58 * s)   // white to (0.24, 0.86, 0.42)
    }

    var body: some View {
        let gone = min(max(pose.gone, 0), 1)
        VStack(spacing: 14) {
            glyph
                .frame(width: side, height: side)
                .offset(x: pose.shake)
                .scaleEffect(pose.pop)
            VStack(spacing: 2) {
                ZStack {
                    if let previous = pose.previousLabel, pose.labelChange < 1 {
                        title(previous).modifier(Swap(amount: pose.labelChange))
                    }
                    title(pose.label).modifier(Swap(amount: 1 - pose.labelChange))
                }
                if pose.hint > 0.01 {
                    Text("or press a key to scan")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                        .modifier(Swap(amount: 1 - min(pose.hint, 1)))
                }
            }
            .frame(height: 34, alignment: .top)
        }
        .padding(.top, 22)
        .frame(width: 160, height: 150)
        .background {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(Color.black.opacity(0.55))
                .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .strokeBorder(.white.opacity(0.09), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        }
        .environment(\.colorScheme, .dark)
        .scaleEffect(1 + (pose.goneScale - 1) * pose.gone)
        .blur(radius: 10 * gone)
        .opacity(1 - gone)
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.92))
            .lineLimit(1)
    }

    private var glyph: some View {
        let idle = min(max(pose.idle, 0), 1), success = min(max(pose.success, 0), 1)
        return ZStack {
            Image(systemName: "touchid")
                .font(.system(size: side * 0.86, weight: .light))
                .foregroundStyle(Color(red: 1, green: 0.3, blue: 0.4))
                .scaleEffect(0.6 + 0.4 * pose.idle)
                .opacity(idle * pose.pulse)
            face
                .scaleEffect(1 - 0.4 * pose.idle)
                .opacity(1 - idle)
        }
        .shadow(color: tint.opacity(0.65 * success), radius: 9 * success)
    }

    private var face: some View {
        let ring = min(max(pose.ring, 0), 1), failed = min(max(pose.failed, 0), 1)
        return ZStack {
            Brackets(radius: 0.25, closed: 0)
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
                .rotationEffect(.degrees(45 * pose.ring))
                .scaleEffect(1 - 0.3 * pose.ring)
                .opacity(1 - ring)
            Ring(gap: pose.gap)
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(pose.spin))
                .scaleEffect(1.3 - 0.3 * pose.ring)
                .opacity(ring)
            ZStack {
                Eyes()
                    .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                NoseAndMouth(smile: 1 - 1.55 * pose.failed)
                    .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            }
            .opacity((1 - ring) * (1 - 0.4 * failed))
            .scaleEffect(1 - 0.5 * pose.ring)
            Checkmark()
                .trim(from: 0, to: min(max(pose.check, 0), 1))
                .stroke(tint, style: StrokeStyle(lineWidth: line * 1.15, lineCap: .round, lineJoin: .round))
        }
    }

    /// `.blurReplace`, by amount: 0 in place, 1 gone.
    private struct Swap: ViewModifier {
        let amount: Double
        func body(content: Content) -> some View {
            content
                .scaleEffect(1 - 0.2 * amount)
                .blur(radius: 6 * amount)
                .opacity(1 - amount)
        }
    }
}

// MARK: - Scenes

/// The app icon: the card's face in its corner brackets, glowing white on the wallpaper's colours,
/// on macOS's icon grid (an 824-point rounded square on a 1024-point canvas, with a soft shadow).
struct AppIcon: View {
    let size: CGFloat   // pixels; drawn at scale 1

    var body: some View {
        let u = size / 1024
        let tile = 824 * u
        let corner = 185.4 * u
        // Small sizes get a bigger face and thicker lines, so they stay readable at 16 pixels.
        let glyph = size <= 64 ? tile * 0.66 : tile * 0.54
        let line = max(glyph * (size <= 64 ? 0.085 : 0.066), 1.2)
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.56), Color(red: 0.36, green: 0.15, blue: 0.5)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    ZStack {
                        RadialGradient(colors: [Color(red: 0.12, green: 0.62, blue: 0.75).opacity(0.7), .clear],
                                       center: UnitPoint(x: 0.1, y: 1), startRadius: 0, endRadius: tile * 0.75)
                        RadialGradient(colors: [Color(red: 0.86, green: 0.36, blue: 0.7).opacity(0.5), .clear],
                                       center: UnitPoint(x: 0.95, y: 0), startRadius: 0, endRadius: tile * 0.7)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                }
                .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(.white.opacity(0.16), lineWidth: max(2 * u, 0.5)))
                .frame(width: tile, height: tile)
                .shadow(color: .black.opacity(0.28), radius: 12 * u, y: 10 * u)
            ZStack {
                Brackets(radius: 0.25, closed: 0)
                    .stroke(.white, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
                Eyes()
                    .stroke(.white, style: StrokeStyle(lineWidth: line, lineCap: .round))
                NoseAndMouth(smile: 1)
                    .stroke(.white, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            }
            .frame(width: glyph, height: glyph)
            .shadow(color: .white.opacity(0.45), radius: 16 * u)
        }
        .frame(width: size, height: size)
    }
}

/// A made-up wallpaper: deep blue to violet with two soft glows.
private struct Wallpaper: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.06, green: 0.08, blue: 0.2), Color(red: 0.2, green: 0.1, blue: 0.32)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red: 0.1, green: 0.5, blue: 0.62).opacity(0.55), .clear],
                           center: UnitPoint(x: 0.12, y: 0.95), startRadius: 0, endRadius: 300)
            RadialGradient(colors: [Color(red: 0.75, green: 0.3, blue: 0.62).opacity(0.4), .clear],
                           center: UnitPoint(x: 0.92, y: 0.1), startRadius: 0, endRadius: 260)
        }
    }
}

/// The top of a lock screen with the card on it. `locked` 0 shows a desktop's menu bar instead of
/// the lock screen's prompt; `light` is the warm glow Gaze puts around the screen in the dark.
private struct LockScene: View {
    let pose: CardPose?
    var locked = 1.0
    var light = 0.0
    var size = CGSize(width: 440, height: 280)
    var prompt = true

    var body: some View {
        ZStack(alignment: .top) {
            Wallpaper()
            if light > 0 {
                Rectangle()
                    .fill(Color(red: 1, green: 0.97, blue: 0.92))
                    .mask(EllipticalGradient(colors: [.clear, .white], center: .center,
                                             startRadiusFraction: 0.12, endRadiusFraction: 0.5))
                    .opacity(light)
            }
            if locked < 1 {
                menuBar.opacity(1 - locked)
            }
            if let pose {
                PosedCard(pose: pose)
                    .padding(.top, prompt ? 26 : (size.height - 150) / 2)
            }
            if prompt && locked > 0 {
                VStack(spacing: 7) {
                    Spacer()
                    ZStack {
                        Circle().fill(.white.opacity(0.22))
                        Image(systemName: "person.fill")
                            .font(.system(size: 21))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .frame(width: 42, height: 42)
                    Text("Touch ID or Enter Password")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.bottom, 22)
                .opacity(locked)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    private var menuBar: some View {
        HStack(spacing: 11) {
            Spacer()
            Image(systemName: "faceid")
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Text("9:41")
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 12)
        .frame(height: 16)
        .background(.black.opacity(0.22))
    }
}

/// 1280 × 640 at 2×: GitHub's size for a repository's social preview.
private struct Banner: View {
    var body: some View {
        ZStack {
            Wallpaper()
            HStack(spacing: 46) {
                PosedCard(pose: welcome)
                    .scaleEffect(1.3)
                    .frame(width: 208, height: 195)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Gaze")
                        .font(.system(size: 76, weight: .bold, design: .rounded))
                    Text("Unlock your Mac by looking at it.")
                        .font(.system(size: 20, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.82))
                    HStack(spacing: 6) {
                        chip("Face ID-style")
                        chip("Runs on your Mac")
                        chip("Open source")
                    }
                    .padding(.top, 14)
                }
                .foregroundStyle(.white)
            }
        }
        .frame(width: 640, height: 320)
        .environment(\.colorScheme, .dark)
    }

    private var welcome: CardPose {
        var p = CardPose()
        p.ring = 1
        p.gap = 0
        p.success = 1
        p.check = 1
        p.label = "Welcome back"
        return p
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(0.12)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
    }
}
