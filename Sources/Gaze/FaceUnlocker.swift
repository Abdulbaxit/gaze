import AppKit
import IOKit.pwr_mgt

extension Notification.Name {
    /// Posted on the main thread when the screen locks or unlocks, or Gaze's readiness changes.
    static let gazeStatusChanged = Notification.Name("GazeStatusChanged")
}

/// Watches the lock screen and unlocks it when it sees you.
///
/// A scan starts when you come back to a locked Mac (the display wakes, the screen saver stops,
/// or you touch a key or the trackpad), but never in the first 3 seconds after you lock it on
/// purpose. A scan runs the camera for up to 10 seconds. After 5 scans that saw a face but not
/// yours, Gaze stops trying until the Mac is unlocked. If the saved password is refused twice,
/// Gaze pauses until you save it again.
///
/// With "Scan by itself" on, Gaze also watches between scans: the camera stays on, looking only for
/// whether a face is there. Once no face has been seen for 2 seconds (you left, or looked away),
/// the next face it sees starts a scan, waking the display if it was off. Needing that gap first
/// means locking while you sit there doesn't unlock again. To save battery, watching lasts at most
/// 2 minutes after the lock and starts at most 3 scans; then the camera turns off and the card
/// asks you to press a key.
final class FaceUnlocker {
    static let shared = FaceUnlocker()

    let overlay = LockOverlay()

    private let scanSeconds = 10.0
    private let lockGrace = 3.0
    private let maxFailedScans = 5
    private let maxRefusedPasswords = 2
    private let watchLimit = 120.0       // seconds after the lock
    private let maxAutoScans = 3
    private let awayToArm = 2.0          // seconds without a face before a face may start a scan

    private(set) var lockedAt: Date?
    private var scan: ScanSession?
    private var watch: WatchSession?
    private var autoScans = 0
    private var toLearn: [Float]?                         // from the scan that's unlocking
    private var nearMiss: (embedding: [Float], at: Date)? // from a scan that fell just short
    private let darkLevel = 0.12                          // frame brightness below which Gaze lights your face
    private var typing = false
    private var unlockingByGaze = false
    private var failedScans = 0
    private var refusedPasswords = 0
    private(set) var passwordRefused = false
    private var unreadable: Set<Keychain.Item> = []
    private var template: FaceTemplate?   // read once per lock
    private var lastInputAge: Double = .infinity
    private var pollTimer: Timer?
    private var activity: NSObjectProtocol?

    /// What Gaze needs before it can unlock, or nil when it's ready.
    var missing: String? {
        if FaceEngine.shared.model == nil { return FaceEngine.shared.loadError ?? "Face model not loaded" }
        if !Camera.isAuthorized { return "Allow the camera" }
        if !PasswordTyper.isTrusted { return "Allow Accessibility" }
        if !Keychain.has(.face) { return "Set up your face" }
        if !Keychain.has(.password) { return "Save your Mac password" }
        if unreadable.contains(.face) { return "Set up your face again (saved by an older build)" }
        if unreadable.contains(.password) { return "Save your Mac password again (saved by an older build)" }
        if passwordRefused { return "Paused: the saved password didn't work. Save it again." }
        return nil
    }

    /// Checks that the saved face and password can really be read. Run at launch, at every lock,
    /// and after either is saved.
    func checkSecrets() {
        unreadable = Set([Keychain.Item.face, .password].filter { Keychain.has($0) && !Keychain.canRead($0) })
        if !unreadable.isEmpty { Log.info("can't read: \(unreadable.map(\.rawValue).sorted())") }
        NotificationCenter.default.post(name: .gazeStatusChanged, object: nil)
    }

    func start() {
        overlay.prepare()
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked()
        }
        distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenUnlocked()
        }
        distributed.addObserver(forName: .init("com.apple.screensaver.didstop"), object: nil, queue: .main) { [weak self] _ in
            self?.trigger("screen saver stopped")
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.trigger("display woke")
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.trigger("Mac woke")
        }
        checkSecrets()
        if LockState.isLocked { screenLocked() }
    }

    /// Called after you save the password again.
    func passwordSaved() {
        passwordRefused = false
        refusedPasswords = 0
        checkSecrets()
    }

    // MARK: - Lock and unlock

    private func screenLocked() {
        // The notification can arrive a moment before the session reports the lock.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard LockState.isLocked, lockedAt == nil else { return }
            lockedAt = Date()
            failedScans = 0
            autoScans = 0
            toLearn = nil
            nearMiss = nil
            Camera.shared.stop()   // setup may have been using it
            checkSecrets()
            template = FaceTemplate.load()
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                             reason: "Watching for your face at the lock screen")
            overlay.attach()
            lastInputAge = LockState.secondsSinceInput
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.poll() }
            Log.info("screen locked")
            NotificationCenter.default.post(name: .gazeStatusChanged, object: nil)
            if !startWatching() { restIdle() }
        }
    }

    private func screenUnlocked() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard !LockState.isLocked, lockedAt != nil else { return }
            stopWatching()
            endScan()
            pollTimer?.invalidate()
            pollTimer = nil
            overlay.detach()
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            lockedAt = nil
            template = nil
            Log.info(unlockingByGaze ? "unlocked by Gaze" : "unlocked by you")
            if unlockingByGaze, let look = toLearn {
                learn(look, from: "this unlock")
            } else if !unlockingByGaze, let miss = nearMiss, Date().timeIntervalSince(miss.at) < 30 {
                learn(miss.embedding, from: "a near miss, then your password")   // as Face ID does
            }
            toLearn = nil
            nearMiss = nil
            if unlockingByGaze { refusedPasswords = 0 }
            unlockingByGaze = false
            NotificationCenter.default.post(name: .gazeStatusChanged, object: nil)
        }
    }

    /// While locked: catches a missed unlock notification, and notices you touching a key or the trackpad.
    private func poll() {
        guard lockedAt != nil else { return }
        if !LockState.isLocked { screenUnlocked(); return }
        let age = LockState.secondsSinceInput
        defer { lastInputAge = age }
        if age < lastInputAge && age < 1 { trigger("input at the lock screen") }
    }

    // MARK: - Scanning

    private func trigger(_ reason: String) {
        // Wake notifications arrive before the session settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard let lockedAt, LockState.isLocked, scan == nil, !typing, !unlockingByGaze, Settings.unlockEnabled
            else { return }   // Gaze's own keys count as input; they mustn't start another scan
            guard Date().timeIntervalSince(lockedAt) >= lockGrace else { return }   // you just locked it on purpose
            if let missing {
                Log.info("not scanning (\(reason)): \(missing)")
                if passwordRefused { flash("Gaze is paused. Use your password.") }
                return
            }
            guard failedScans < maxFailedScans, let template else { return }
            stopWatching(keepCamera: true)   // the scan takes the running camera over
            startScan(template, reason: reason)
        }
    }

    // MARK: - Watching

    /// Watches for a face between scans. Quiet: no popup until a scan starts. Returns whether it started.
    @discardableResult
    private func startWatching() -> Bool {
        guard Settings.autoScan, Settings.unlockEnabled, let lockedAt, LockState.isLocked, watch == nil, scan == nil,
              !typing, !unlockingByGaze, failedScans < maxFailedScans, autoScans < maxAutoScans,
              missing == nil, template != nil else { return false }
        let left = watchLimit - Date().timeIntervalSince(lockedAt)
        guard left > 0 else { return false }
        let session = WatchSession(until: CACurrentMediaTime() + left)
        watch = session
        Log.info("watching for you")
        Camera.shared.start({ [weak self, awayToArm] pixels in
            // Camera queue.
            guard !session.done else { return }
            let now = CACurrentMediaTime()
            guard now - session.lastLook >= 0.2 else { return }   // about 5 looks a second is plenty
            session.lastLook = now
            if now > session.until {
                session.done = true
                DispatchQueue.main.async { self?.watchEnded(session, why: "time's up, camera off") }
                return
            }
            guard FaceEngine.shared.countFaces(pixels) > 0 else {
                if now - session.lastFace >= awayToArm { session.armed = true }
                return
            }
            session.lastFace = now
            if session.armed {
                session.done = true
                DispatchQueue.main.async { self?.cameBack(session) }
            }
        }, failed: { [weak self] _ in
            self?.watchEnded(session, why: "camera unavailable")
        })
        return true
    }

    private func stopWatching(keepCamera: Bool = false) {
        guard let watch else { return }
        watch.done = true
        self.watch = nil
        if !keepCamera { Camera.shared.stop() }
    }

    private func watchEnded(_ session: WatchSession, why: String) {
        guard watch === session else { return }
        stopWatching()
        Log.info("stopped watching: \(why)")
        restIdle()
    }

    /// A face appeared after a while without one.
    private func cameBack(_ session: WatchSession) {
        guard watch === session, LockState.isLocked, let template else { return }
        stopWatching(keepCamera: true)
        wakeDisplay()
        autoScans += 1
        startScan(template, reason: "you came back, try \(autoScans) of \(maxAutoScans)")
    }

    /// After a scan that didn't unlock: watch again while tries and time are left (once the popup
    /// has had its moment), otherwise leave the camera off and the "press any key" card up.
    private func afterScan() {
        guard Settings.autoScan, autoScans < maxAutoScans, let lockedAt,
              Date().timeIntervalSince(lockedAt) < watchLimit else { restIdle(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, !self.startWatching() else { return }
            self.restIdle()
        }
    }

    /// The card left on the lock screen while the camera is off: it asks for a key press, or goes
    /// away if a key press wouldn't start a scan.
    private func restIdle() {
        guard lockedAt != nil, LockState.isLocked, watch == nil, scan == nil, !typing else { return }
        let ready = Settings.unlockEnabled && missing == nil && failedScans < maxFailedScans
        overlay.rest(ready ? .idle : nil)
    }

    private func wakeDisplay() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Gaze saw you come back" as CFString, kIOPMUserActiveLocal, &id)
    }

    private func startScan(_ template: FaceTemplate, reason: String) {
        let session = ScanSession(decision: UnlockDecision(template: template,
                                                          threshold: Settings.strictness.threshold,
                                                          requireBlink: Settings.requireBlink))
        scan = session
        overlay.show(.scanning)
        Log.info("scan started (\(reason))")

        Camera.shared.start({ [weak self] pixels in
            // Camera queue.
            guard !session.done else { return }
            session.frame += 1
            let embed = !session.decision.matched
            let reading = FaceEngine.shared.analyse(pixels, embed: embed)
            session.decision.feed(reading, at: CACurrentMediaTime() - session.started)
            if !session.lit, !session.decision.matched, session.frame >= 2, session.frame % 2 == 0, Settings.lightInDark,
               let darkLevel = self?.darkLevel {
                let level = FaceEngine.brightness(pixels)
                session.darkChecks = level < darkLevel ? session.darkChecks + 1 : 0
                if session.darkChecks >= 2 {   // dark twice in a row, not one odd frame
                    session.lit = true
                    DispatchQueue.main.async {
                        guard self?.scan === session else { return }
                        Log.info(String(format: "dark (%.2f): lighting your face", level))
                        self?.overlay.light(true)
                    }
                }
            }
            if session.decision.faceSeen && !session.toldFaceSeen && !session.decision.ready {
                session.toldFaceSeen = true   // the brackets turn into the spinner
                DispatchQueue.main.async { if self?.scan === session { self?.overlay.show(.checking) } }
            }
            if session.decision.ready {
                session.done = true
                let score = session.decision.lastScore ?? 0
                DispatchQueue.main.async { self?.matched(session, score: score) }
            } else if session.decision.matched && !session.askedToBlink {
                session.askedToBlink = true
                DispatchQueue.main.async { self?.overlay.show(.blink) }
            }
        }, failed: { [weak self] error in
            self?.scanFailed(session, message: "Camera unavailable")
        })

        DispatchQueue.main.asyncAfter(deadline: .now() + scanSeconds) { [weak self] in
            guard let self, self.scan === session else { return }
            self.timedOut(session)
        }
    }

    private func endScan() {
        overlay.light(false)
        Camera.shared.stop()
        scan?.done = true
        scan = nil
    }

    private func timedOut(_ session: ScanSession) {
        endScan()   // waits for the frame in progress, so `decision` is settled below
        let decision = session.decision
        if decision.matched {
            Log.info("scan ended: matched but no blink")
            flash("No blink seen. Try again.")
        } else if decision.faceSeen {
            failedScans += 1
            Log.info(String(format: "scan ended: not recognized (best %.2f, %d of %d)",
                            decision.lastScore ?? 0, failedScans, maxFailedScans))
            flash(failedScans >= maxFailedScans ? "Not recognized. Use your password." : "Not recognized")
            if let miss = decision.nearMiss { nearMiss = (miss, Date()) }
        } else {
            Log.info("scan ended: no face seen")
            overlay.hide(after: 0)
        }
        afterScan()
    }

    private func scanFailed(_ session: ScanSession, message: String) {
        guard scan === session else { return }
        endScan()
        flash(message)
        afterScan()
    }

    private func flash(_ message: String) {
        overlay.show(.failed(message))
        overlay.hide(after: 2.5)
    }

    // MARK: - Learning

    /// Adds a new look of you to the saved face, if learning is on and it's new enough to help.
    private func learn(_ look: [Float], from source: String) {
        guard Settings.learn, var saved = FaceTemplate.load(), saved.learn(look) else { return }
        do {
            try saved.save()
            Log.info("learned a new look from \(source) (\(saved.learned?.count ?? 0) of \(FaceTemplate.maxLearned))")
        } catch {
            Log.info("couldn't save a learned look: \(error)")
        }
    }

    // MARK: - Unlocking

    private func matched(_ session: ScanSession, score: Float) {
        guard scan === session else { return }
        endScan()
        toLearn = session.decision.learnable
        Log.info(String(format: "recognized (score %.2f, %.1f s, %d frames), unlocking", score,
                              CACurrentMediaTime() - session.started, session.frame))
        overlay.show(.unlocking)
        typing = true
        unlockingByGaze = true
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let outcome = PasswordTyper.typeIntoLockScreen()
            DispatchQueue.main.async { self?.typed(outcome) }
        }
    }

    private func typed(_ outcome: PasswordTyper.Outcome) {
        typing = false
        switch outcome {
        case .submitted:
            Log.info("password typed")
            // Still locked a few seconds later means macOS refused the password.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [self] in
                guard LockState.isLocked, lockedAt != nil, unlockingByGaze else { return }
                unlockingByGaze = false
                refusedPasswords += 1
                Log.info("macOS refused the saved password (\(refusedPasswords) of \(maxRefusedPasswords))")
                if refusedPasswords >= maxRefusedPasswords {
                    passwordRefused = true
                    flash("Saved password didn't work. Gaze paused.")
                    NotificationCenter.default.post(name: .gazeStatusChanged, object: nil)
                } else {
                    flash("Password didn't work")
                }
                afterScan()
            }
        case .skipped(let why):
            unlockingByGaze = false
            Log.info("didn't type: \(why)")
            if LockState.isLocked { flash("Type your password") }
            afterScan()
        }
    }
}

/// Watching's state. Touched on the camera queue while running; `done` stops it.
private final class WatchSession {
    let until: CFTimeInterval
    var lastLook: CFTimeInterval = 0
    var lastFace = CACurrentMediaTime()   // counts as a face at the start: you were just here
    var armed = false
    var done = false

    init(until: CFTimeInterval) { self.until = until }
}

/// One scan's state. Touched on the camera queue while running; `done` stops it.
private final class ScanSession {
    var decision: UnlockDecision
    var frame = 0
    var done = false
    var askedToBlink = false
    var toldFaceSeen = false
    var darkChecks = 0
    var lit = false
    let started = CACurrentMediaTime()

    init(decision: UnlockDecision) { self.decision = decision }
}
