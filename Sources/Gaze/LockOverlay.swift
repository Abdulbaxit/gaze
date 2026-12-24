import AppKit
import SwiftUI

/// The small Face ID-style panel shown at the top of the lock screen while Gaze looks for you.
///
/// An ordinary window can't appear above the lock screen at any level. Like Glance, FakeID and
/// louischarlesgendron-pixel/faceid (after Lakr233/SkyLightWindow, MIT), Gaze puts the panel in a
/// private SkyLight "space" raised to the level Notification Center uses on the lock screen. The
/// functions are looked up at run time, so if a macOS update removes them Gaze simply shows no panel.
final class LockOverlay {
    enum Phase: Equatable {
        case scanning, checking, blink, unlocking, failed(String)
        case idle   // camera off: use Touch ID, or press a key to scan
    }

    final class Model: ObservableObject {
        @Published var phase: Phase = .scanning
        @Published var visible = false   // nothing is drawn (or animated) while hidden
    }

    final class LightModel: ObservableObject {
        @Published var on = false
    }

    private let model = Model()
    private let lightModel = LightModel()
    private var panel: NSPanel?
    private var lightPanel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var detachWork: DispatchWorkItem?
    private var attached = false
    private var resting: Phase?   // what the panel settles on instead of hiding
    private var generation = 0    // bumped by every show, so an old hide can't take down a new card
    private var brightnessBefore: Float?

    /// Made at launch: windows created after the screen locks may be refused a place above it.
    func prepare() {
        guard panel == nil else { return }
        let lightPanel = Self.makePanel(size: NSScreen.main?.frame.size ?? NSSize(width: 1440, height: 900),
                                        content: EdgeLight(model: lightModel))
        let panel = Self.makePanel(size: NSSize(width: 180, height: 170), content: Badge(model: model))
        self.lightPanel = lightPanel
        self.panel = panel
    }

    private static func makePanel(size: NSSize, content: some View) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.canBecomeVisibleWithoutLogin = true
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: content)
        panel.orderFrontRegardless()   // it needs a window number before it can join the space
        panel.orderOut(nil)
        return panel
    }

    /// Joins the raised space. Only while locked, so the panel never floats over your apps.
    func attach() {
        detachWork?.cancel()
        detachWork = nil
        guard let panel, let lightPanel, !attached, LockScreenSpace.shared.add(lightPanel),
              LockScreenSpace.shared.add(panel) else { return }
        attached = true
    }

    /// Leaves the space once the card has zoomed away, so the goodbye plays over your desktop.
    func detach() {
        resting = nil
        light(false)
        hide(after: 0)
        guard let panel, let lightPanel, attached else { return }
        attached = false
        let work = DispatchWorkItem {
            LockScreenSpace.shared.remove(panel)
            LockScreenSpace.shared.remove(lightPanel)
        }
        detachWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// What the panel shows when nothing else is happening; nil hides it. A message already on
    /// screen keeps its moment and settles into this afterwards.
    func rest(_ phase: Phase?) {
        resting = phase
        guard hideWork == nil else { return }
        if let phase { show(phase) } else { hide(after: 0) }
    }

    func show(_ phase: Phase) {
        guard Settings.showLockScreenPopup, let panel, attached else { return }
        hideWork?.cancel()
        hideWork = nil
        generation += 1
        if phase != model.phase || !model.visible {
            switch phase {
            case .checking: Haptics.shared.noticed()
            case .unlocking:
                Haptics.shared.success()
                Sounds.success()
            case .failed:
                Haptics.shared.error()
                Sounds.failure()
            default: break
            }
        }
        model.phase = phase
        if let screen = NSScreen.main {
            let f = screen.frame
            panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.maxY - 64 - panel.frame.height))
        }
        if !panel.isVisible {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        model.visible = true   // the card springs in
    }

    func hide(after delay: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWork = nil
            if let resting = self.resting { self.show(resting); return }
            self.model.visible = false   // the card zooms away
            let generation = self.generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.generation == generation else { return }   // shown again meanwhile
                self.panel?.orderOut(nil)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Lights your face from the screen when the camera sees only darkness: a warm glow around the
    /// screen's edges, and full display brightness while it's on (put back afterwards).
    func light(_ on: Bool) {
        guard let lightPanel, on != lightModel.on else { return }
        if on {
            guard attached, Settings.lightInDark else { return }
            if let screen = NSScreen.main { lightPanel.setFrame(screen.frame, display: false) }
            lightPanel.orderFrontRegardless()
            panel?.orderFrontRegardless()   // the card stays on top
            lightModel.on = true
            if brightnessBefore == nil, let now = ScreenBrightness.get(), now < 1 {
                brightnessBefore = now
                ScreenBrightness.set(1)
            }
        } else {
            lightModel.on = false
            if let before = brightnessBefore { ScreenBrightness.set(before) }
            brightnessBefore = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, !self.lightModel.on else { return }
                lightPanel.orderOut(nil)
            }
        }
    }

    private struct Badge: View {
        @ObservedObject var model: Model

        var body: some View {
            ZStack {
                if model.visible {
                    FaceIDCard(phase: model.phase)
                        .transition(.asymmetric(
                            insertion: .modifier(active: FocusIn(amount: 1, scale: 0.68), identity: FocusIn(amount: 0, scale: 0.68)),
                            removal: .modifier(active: FocusIn(amount: 1, scale: 1.18), identity: FocusIn(amount: 0, scale: 1.18))))
                }
            }
            .frame(width: 180, height: 170)
            .animation(model.visible ? .spring(duration: 0.42, bounce: 0.35) : .easeIn(duration: 0.3), value: model.visible)
        }
    }

    /// A warm glow from the screen's edges, clear in the middle, like macOS's Edge Light.
    private struct EdgeLight: View {
        @ObservedObject var model: LightModel

        var body: some View {
            ZStack {
                if model.on {
                    Rectangle()
                        .fill(Color(red: 1, green: 0.97, blue: 0.92))
                        .mask(EllipticalGradient(colors: [.clear, .white], center: .center,
                                                 startRadiusFraction: 0.12, endRadiusFraction: 0.5))
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.35), value: model.on)
        }
    }
}

/// The built-in display's brightness, through the private DisplayServices functions. Does nothing
/// if they're missing.
private enum ScreenBrightness {
    private typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (UInt32, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Get.self) }
    private static let setter = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Set.self) }

    static func get() -> Float? {
        var value: Float = 0
        guard let getter, getter(CGMainDisplayID(), &value) == 0 else { return nil }
        return value
    }

    static func set(_ value: Float) {
        _ = setter?(CGMainDisplayID(), value)
    }
}

/// The sounds Gaze can play: Apple Pay's own chimes, and macOS's alert sounds.
enum Sounds {
    static let applePay = "Apple Pay"
    static let applePayFailed = "Apple Pay (failed)"
    static let none = "None"
    static let choices = [applePay, applePayFailed, "Glass", "Tink", "Pop", "Purr", "Ping", "Hero", "Bottle",
                          "Funk", "Blow", "Morse", "Submarine", "Frog", "Sosumi", "Basso"]

    private static let folder = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
    private static var playing: NSSound?   // kept until it finishes

    /// Plays a sound by its name in `choices` at your volume, even if sounds are off (for previews).
    static func play(_ name: String) {
        let sound: NSSound?
        switch name {
        case none: return
        case applePay: sound = NSSound(contentsOfFile: folder + "payment_success.aif", byReference: true)
        case applePayFailed: sound = NSSound(contentsOfFile: folder + "payment_failure.aif", byReference: true)
        default: sound = NSSound(named: name)
        }
        playing?.stop()
        sound?.volume = Float(Settings.soundVolume)
        sound?.play()
        playing = sound
    }

    static func success() { if Settings.sounds { play(Settings.soundName) } }
    static func failure() { if Settings.sounds { play(Settings.failSoundName) } }
}

// MARK: - Face ID-style card

/// The card on the lock screen, after iPhone's Face ID. Looking: four corner brackets around a still
/// face. A face seen: the brackets twist away into a spinning ring. Recognized: the ring closes, a
/// checkmark draws itself and the card pops. Failed: the face shakes its head and frowns. The
/// spinner runs off the display clock (`TimelineView`), only while it's on screen.
private struct FaceIDCard: View {
    let phase: LockOverlay.Phase
    @State private var shakes = 0
    @State private var pops = 0

    private let side: CGFloat = 66
    private var success: Bool { phase == .unlocking }
    private var failed: Bool { if case .failed = phase { true } else { false } }
    private var idle: Bool { phase == .idle }
    private var checking: Bool { phase == .checking }
    private var ring: Bool { checking || success }
    private var moving: Bool { phase == .blink || checking }   // the clock only runs for the spinner and the blink hint
    private var tint: Color { success ? Color(red: 0.24, green: 0.86, blue: 0.42) : .white }
    private var line: CGFloat { side * 0.06 }

    var body: some View {
        VStack(spacing: 14) {
            TimelineView(.animation(minimumInterval: nil, paused: !moving)) { context in
                glyph(time: context.date.timeIntervalSinceReferenceDate)
            }
            .frame(width: side, height: side)
            .keyframeAnimator(initialValue: CGFloat(0), trigger: shakes) { content, x in
                content.offset(x: x)
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(-12, duration: 0.06)
                    SpringKeyframe(11, duration: 0.08)
                    SpringKeyframe(-8, duration: 0.08)
                    SpringKeyframe(5, duration: 0.08)
                    SpringKeyframe(0, duration: 0.16)
                }
            }
            .keyframeAnimator(initialValue: CGFloat(1), trigger: pops) { content, scale in
                content.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(1.16, duration: 0.16, spring: .snappy)
                    SpringKeyframe(1, duration: 0.3, spring: .bouncy)
                }
            }
            VStack(spacing: 2) {
                Text(label)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .id(label)
                    .transition(.blurReplace)
                if idle {
                    Text("or press a key to scan")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                        .transition(.blurReplace)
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
        .animation(.spring(duration: 0.34, bounce: 0.22), value: phase)
        .onChange(of: failed) { _, now in if now { shakes += 1 } }
        .onChange(of: success) { _, now in if now { pops += 1 } }
    }

    private func glyph(time: Double) -> some View {
        ZStack {
            if idle {
                Image(systemName: "touchid")
                    .font(.system(size: side * 0.86, weight: .light))
                    .foregroundStyle(Color(red: 1, green: 0.3, blue: 0.4))
                    .symbolEffect(.pulse, options: .repeat(3))
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                faceGlyph(time: time)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .shadow(color: tint.opacity(success ? 0.65 : 0), radius: success ? 9 : 0)
    }

    /// The iPhone sequence: brackets around a still face; once it sees a face the
    /// brackets twist away into a spinning ring; recognized, the ring closes and a checkmark draws.
    private func faceGlyph(time: Double) -> some View {
        ZStack {
            Brackets(radius: 0.25, closed: 0)
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
                .rotationEffect(.degrees(ring ? 45 : 0))
                .scaleEffect(ring ? 0.7 : 1)
                .opacity(ring ? 0 : 1)

            Ring(gap: success ? 0 : 38)
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                // The four arcs repeat every 90°, so wrapping the angle is seamless.
                .rotationEffect(.degrees(checking ? (time * 420).truncatingRemainder(dividingBy: 90) : 90))
                .scaleEffect(ring ? 1 : 1.3)
                .opacity(ring ? 1 : 0)

            ZStack {
                Eyes()
                    .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .modifier(Blink(time: time, amount: phase == .blink ? 1 : 0))
                NoseAndMouth(smile: failed ? -0.55 : 1)
                    .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            }
            .opacity(ring ? 0 : (failed ? 0.6 : 1))
            .scaleEffect(ring ? 0.5 : 1)

            Checkmark()
                .trim(from: 0, to: success ? 1 : 0)
                .stroke(tint, style: StrokeStyle(lineWidth: line * 1.15, lineCap: .round, lineJoin: .round))
                .animation(success ? .easeOut(duration: 0.22).delay(0.14) : .easeOut(duration: 0.1), value: success)
        }
    }

    private var label: String {
        switch phase {
        case .scanning: "Looking for you"
        case .checking: "Checking"
        case .blink: "Blink to unlock"
        case .unlocking: "Welcome back"
        case .failed(let why): why
        case .idle: "Use your finger"
        }
    }
}

/// Four arcs on a circle with `gap` degrees between them: the spinner. A gap of 0 is a full circle.
struct Ring: Shape {
    var gap: Double
    var animatableData: Double {
        get { gap }
        set { gap = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        for i in 0..<4 {
            let start = Angle.degrees(Double(i) * 90 + gap / 2)
            let angle = CGFloat(start.radians)   // CGFloat, so cos and sin aren't ambiguous on Apple silicon
            p.move(to: CGPoint(x: centre.x + r * cos(angle), y: centre.y + r * sin(angle)))
            p.addRelativeArc(center: centre, radius: r, startAngle: start, delta: .degrees(90 - gap))
        }
        return p
    }
}

/// A quick blink every 1.3 seconds, as a hint.
private struct Blink: ViewModifier, Animatable {
    var time: Double
    var amount: Double
    var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    func body(content: Content) -> some View {
        let cycle = time.truncatingRemainder(dividingBy: 1.3) / 0.16
        let closing = cycle < 1 ? sin(cycle * .pi) : 0
        return content.scaleEffect(x: 1, y: 1 - 0.88 * closing * amount, anchor: UnitPoint(x: 0.5, y: 0.39))
    }
}

/// Blurred and resized while out of view: comes in small, leaves growing, like iPhone's lock screen.
private struct FocusIn: ViewModifier {
    let amount: Double   // 1 = gone, 0 = in place
    let scale: Double    // its size when gone
    func body(content: Content) -> some View {
        content
            .scaleEffect(1 + (scale - 1) * amount)
            .blur(radius: 10 * amount)
            .opacity(1 - amount)
    }
}

/// Four corner brackets. `radius` is the corner radius as a share of the side (0.5 makes a circle);
/// `closed` grows the brackets until they join, so 0.5 and 1 together draw one full circle.
struct Brackets: Shape {
    var radius: CGFloat
    var closed: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(radius, closed) }
        set { radius = newValue.first; closed = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height)
        let x0 = rect.midX - s / 2, y0 = rect.midY - s / 2, x1 = x0 + s, y1 = y0 + s
        let r = s * min(max(radius, 0), 0.5)
        let half = max(0, s - 2 * r) / 2
        let rest = min(s * 0.1, half)
        let lead = rest + (half - rest) * min(max(closed, 0), 1)
        var p = Path()
        // Top left, top right, bottom right, bottom left: lead in, quarter arc, lead out.
        p.move(to: CGPoint(x: x0, y: y0 + r + lead))
        p.addRelativeArc(center: CGPoint(x: x0 + r, y: y0 + r), radius: r, startAngle: .degrees(180), delta: .degrees(90))
        p.addLine(to: CGPoint(x: x0 + r + lead, y: y0))
        p.move(to: CGPoint(x: x1 - r - lead, y: y0))
        p.addRelativeArc(center: CGPoint(x: x1 - r, y: y0 + r), radius: r, startAngle: .degrees(270), delta: .degrees(90))
        p.addLine(to: CGPoint(x: x1, y: y0 + r + lead))
        p.move(to: CGPoint(x: x1, y: y1 - r - lead))
        p.addRelativeArc(center: CGPoint(x: x1 - r, y: y1 - r), radius: r, startAngle: .degrees(0), delta: .degrees(90))
        p.addLine(to: CGPoint(x: x1 - r - lead, y: y1))
        p.move(to: CGPoint(x: x0 + r + lead, y: y1))
        p.addRelativeArc(center: CGPoint(x: x0 + r, y: y1 - r), radius: r, startAngle: .degrees(90), delta: .degrees(90))
        p.addLine(to: CGPoint(x: x0, y: y1 - r - lead))
        return p
    }
}

struct Eyes: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height), x = rect.midX - s / 2, y = rect.midY - s / 2
        var p = Path()
        for ex in [0.34, 0.66] {
            p.move(to: CGPoint(x: x + s * ex, y: y + s * 0.34))
            p.addLine(to: CGPoint(x: x + s * ex, y: y + s * 0.44))
        }
        return p
    }
}

/// `smile` 1 is a smile, 0 a straight mouth, below 0 a frown.
struct NoseAndMouth: Shape {
    var smile: CGFloat
    var animatableData: CGFloat {
        get { smile }
        set { smile = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height), x = rect.midX - s / 2, y = rect.midY - s / 2
        var p = Path()
        p.move(to: CGPoint(x: x + s * 0.5, y: y + s * 0.34))
        p.addLine(to: CGPoint(x: x + s * 0.5, y: y + s * 0.56))
        p.addLine(to: CGPoint(x: x + s * 0.44, y: y + s * 0.56))
        let mouthY = y + s * (0.69 - 0.03 * smile)
        p.move(to: CGPoint(x: x + s * 0.34, y: mouthY))
        p.addQuadCurve(to: CGPoint(x: x + s * 0.66, y: mouthY),
                       control: CGPoint(x: x + s * 0.5, y: mouthY + s * 0.12 * smile))
        return p
    }
}

struct Checkmark: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height), x = rect.midX - s / 2, y = rect.midY - s / 2
        var p = Path()
        p.move(to: CGPoint(x: x + s * 0.29, y: y + s * 0.52))
        p.addLine(to: CGPoint(x: x + s * 0.44, y: y + s * 0.66))
        p.addLine(to: CGPoint(x: x + s * 0.72, y: y + s * 0.36))
        return p
    }
}

/// A private SkyLight space raised above the lock screen.
private final class LockScreenSpace {
    static let shared = LockScreenSpace()

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    private typealias RemoveWindows = @convention(c) (Int32, CFArray, CFArray) -> Int32

    private var connection: Int32 = 0
    private var space: UInt64 = 0
    private var addWindows: AddWindows?
    private var removeWindows: RemoveWindows?

    private init() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let main = dlsym(handle, "SLSMainConnectionID"), let create = dlsym(handle, "SLSSpaceCreate"),
              let level = dlsym(handle, "SLSSpaceSetAbsoluteLevel"), let show = dlsym(handle, "SLSShowSpaces"),
              let add = dlsym(handle, "SLSSpaceAddWindowsAndRemoveFromSpaces"),
              let remove = dlsym(handle, "SLSRemoveWindowsFromSpaces") else {
            Log.info("lock screen popup unavailable: SkyLight functions not found")
            return
        }
        connection = unsafeBitCast(main, to: MainConnection.self)()
        // The flag must be 1: other values make Finder draw desktop icons into the space.
        space = unsafeBitCast(create, to: SpaceCreate.self)(connection, 1, nil)
        _ = unsafeBitCast(level, to: SetLevel.self)(connection, space, 400)   // Notification Center's lock-screen level
        _ = unsafeBitCast(show, to: ShowSpaces.self)(connection, [NSNumber(value: space)] as CFArray)
        addWindows = unsafeBitCast(add, to: AddWindows.self)
        removeWindows = unsafeBitCast(remove, to: RemoveWindows.self)
    }

    func add(_ window: NSWindow) -> Bool {
        guard let addWindows, space != 0, window.windowNumber > 0 else { return false }
        _ = addWindows(connection, space, [NSNumber(value: window.windowNumber)] as CFArray, 7)
        return true
    }

    func remove(_ window: NSWindow) {
        guard let removeWindows, space != 0, window.windowNumber > 0 else { return }
        _ = removeWindows(connection, [NSNumber(value: window.windowNumber)] as CFArray,
                          [NSNumber(value: space)] as CFArray)
    }
}

/// `Gaze --render-card <folder>`: saves the lock-screen card in each state as a PNG, to check the
/// drawing without locking the Mac. Shows each state's resting frame, not the animation.
@MainActor
func renderCards(to folder: URL) -> Int32 {
    let phases: [(String, LockOverlay.Phase)] = [("scanning", .scanning), ("blink", .blink),
                                                  ("checking", .checking), ("unlocking", .unlocking), ("failed", .failed("Not recognized")),
                                                  ("idle", .idle)]
    for (name, phase) in phases {
        let renderer = ImageRenderer(content: FaceIDCard(phase: phase).padding(10).background(Color(white: 0.35)))
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return 1 }
        try? data.write(to: folder.appendingPathComponent("card-\(name).png"))
    }
    return 0
}
