import AppKit
import AVFoundation
import ServiceManagement

/// State behind the Gaze window.
final class SetupModel: ObservableObject {
    enum Mode: Equatable { case idle, enrolling, testing }

    @Published var cameraAllowed = Camera.isAuthorized
    @Published var accessibilityAllowed = PasswordTyper.isTrusted
    @Published var hasFace = Keychain.has(.face)
    @Published var hasPassword = Keychain.has(.password)
    @Published var status: String? = FaceUnlocker.shared.missing

    @Published var mode = Mode.idle
    @Published var hint = ""
    @Published var progress = 0.0
    @Published var faceVisible = false
    @Published var score: Float?
    @Published var matched = false
    @Published var blinked = false
    @Published var message: String?

    @Published var password = ""
    @Published var passwordMessage: String?
    @Published var savingPassword = false

    @Published var unlockEnabled = Settings.unlockEnabled { didSet { Settings.unlockEnabled = unlockEnabled; refresh() } }
    @Published var requireBlink = Settings.requireBlink { didSet { Settings.requireBlink = requireBlink } }
    @Published var autoScan = Settings.autoScan { didSet { Settings.autoScan = autoScan } }
    @Published var learn = Settings.learn { didSet { Settings.learn = learn } }
    @Published var lightInDark = Settings.lightInDark { didSet { Settings.lightInDark = lightInDark } }
    @Published var sounds = Settings.sounds { didSet { Settings.sounds = sounds } }
    @Published var soundName = Settings.soundName { didSet { Settings.soundName = soundName } }
    @Published var failSoundName = Settings.failSoundName { didSet { Settings.failSoundName = failSoundName } }
    @Published var soundVolume = Settings.soundVolume { didSet { Settings.soundVolume = soundVolume } }
    @Published var haptics = Settings.haptics { didSet { Settings.haptics = haptics } }
    @Published var hapticStrength = Settings.hapticStrength { didSet { Settings.hapticStrength = hapticStrength } }
    @Published var learnedCount = 0
    @Published var showPopup = Settings.showLockScreenPopup { didSet { Settings.showLockScreenPopup = showPopup } }
    @Published var strictness = Settings.strictness { didSet { Settings.strictness = strictness } }
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled

    private var enroller = Enroller()
    private var test: UnlockDecision?
    private var started = CACurrentMediaTime()
    private var lastPublish: CFTimeInterval = 0
    private var observer: NSObjectProtocol?
    private var poll: Timer?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .gazeStatusChanged, object: nil, queue: .main) { [weak self] _ in
            if LockState.isLocked { self?.stopCamera() }
            self?.refresh()
        }
        countLearned()
        // Permissions are granted in System Settings, so check again while the window is open.
        poll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    deinit {
        poll?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func refresh() {
        cameraAllowed = Camera.isAuthorized
        accessibilityAllowed = PasswordTyper.isTrusted
        hasFace = Keychain.has(.face)
        hasPassword = Keychain.has(.password)
        openAtLogin = SMAppService.mainApp.status == .enabled
        status = FaceUnlocker.shared.missing
    }

    // MARK: Learned looks

    /// Read from the keychain only when asked (opening the window, after setup or forgetting).
    func countLearned() {
        learnedCount = FaceTemplate.load()?.learned?.count ?? 0
    }

    func forgetLearned() {
        guard var saved = FaceTemplate.load() else { return }
        saved.learned = nil
        try? saved.save()
        Log.info("forgot learned looks")
        countLearned()
    }

    // MARK: Permissions

    func allowCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: Camera.requestAccess { [weak self] _ in self?.refresh() }
        default: open("x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
        }
    }

    func allowAccessibility() {
        PasswordTyper.promptForAccessibility()
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    // MARK: Face

    func startEnrolling() {
        guard cameraAllowed, FaceEngine.shared.model != nil else {
            message = FaceEngine.shared.loadError ?? "Allow the camera first"
            return
        }
        enroller = Enroller()
        progress = 0
        hint = "Look at the camera"
        message = nil
        mode = .enrolling
        var finished = false   // camera queue only: frames already in flight must not finish twice
        run { [weak self] reading, time in
            guard let self, !finished else { return }
            self.enroller.feed(reading, at: time)
            let progress = self.enroller.progress, hint = self.enroller.hint, done = self.enroller.done
            if done { finished = true }
            let visible = reading.faceCount == 1
            self.publish(force: done) {
                self.progress = progress
                self.hint = hint
                self.faceVisible = visible
                if done { self.finishEnrolling() }
            }
        }
    }

    private func finishEnrolling() {
        guard mode == .enrolling else { return }
        stopCamera()
        guard let template = enroller.template() else {
            message = "That didn't work. Try again in better light, with your whole face in view."
            return
        }
        do {
            try template.save()
            Log.info("face enrolled (\(template.samples.count) samples)")
            message = "Face saved. Try Test to see your match score."
        } catch {
            message = "Couldn't save your face: \(error)"
        }
        FaceUnlocker.shared.checkSecrets()
        countLearned()
        refresh()
    }

    func startTesting() {
        guard let template = FaceTemplate.load() else { message = "Set up your face first"; return }
        test = UnlockDecision(template: template, threshold: Settings.strictness.threshold, requireBlink: true)
        score = nil
        matched = false
        blinked = false
        message = nil
        mode = .testing
        run { [weak self] reading, time in
            guard let self, var test = self.test else { return }
            test.feed(reading, at: time)
            self.test = test
            let score = test.lastScore, matched = test.matched, blinked = test.blinked
            let visible = reading.faceCount == 1
            self.publish {
                self.score = score
                self.matched = matched
                self.blinked = blinked
                self.faceVisible = visible
            }
        }
    }

    func removeFace() {
        stopCamera()
        Keychain.delete(.face)
        message = "Face removed"
        FaceUnlocker.shared.checkSecrets()
        refresh()
    }

    /// Runs the camera and the face engine; `handle` gets each reading on the camera queue.
    private func run(_ handle: @escaping (FaceReading, TimeInterval) -> Void) {
        started = CACurrentMediaTime()
        Camera.shared.start({ [weak self] pixels in
            guard let self else { return }
            let reading = FaceEngine.shared.analyse(pixels, embed: true)
            handle(reading, CACurrentMediaTime() - self.started)
        }, failed: { [weak self] error in
            self?.mode = .idle
            self?.message = "\(error)"
        })
    }

    /// Hands UI updates to the main thread at most ~12 times a second.
    private func publish(force: Bool = false, _ update: @escaping () -> Void) {
        let now = CACurrentMediaTime()
        guard force || now - lastPublish > 0.08 else { return }
        lastPublish = now
        DispatchQueue.main.async(execute: update)
    }

    func stopCamera() {
        Camera.shared.stop()
        mode = .idle
        test = nil
    }

    // MARK: Password

    func savePassword() {
        let candidate = password
        guard !candidate.isEmpty else { return }
        savingPassword = true
        passwordMessage = "Checking…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = Keychain.isMacPassword(candidate)
            var saveError: String?
            if ok {
                do { try Keychain.save(Data(candidate.utf8), as: .password) } catch { saveError = "\(error)" }
            }
            let error = saveError
            DispatchQueue.main.async {
                guard let self else { return }
                self.savingPassword = false
                self.password = ""
                if !ok {
                    self.passwordMessage = "That's not your Mac password."
                } else if let error {
                    self.passwordMessage = "Couldn't save it: \(error)"
                } else {
                    self.passwordMessage = "Saved in your keychain."
                    Log.info("password saved")
                    FaceUnlocker.shared.passwordSaved()
                }
                self.refresh()
            }
        }
    }

    func removePassword() {
        Keychain.delete(.password)
        passwordMessage = "Password removed"
        FaceUnlocker.shared.checkSecrets()
        refresh()
    }

    // MARK: Login item

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "Couldn't change Open at Login: \(error.localizedDescription)"
        }
        refresh()
    }
}
