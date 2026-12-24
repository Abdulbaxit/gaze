import AppKit
import AVFoundation
import SwiftUI

/// Gaze's Settings window: a toolbar of tabs, like macOS's own apps. Opened by clicking Gaze in the
/// menu bar.
enum SettingsWindow {
    static func make(model: SetupModel) -> NSWindow {
        let tabs = SettingsTabs()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = [.crossfade, .allowUserInteraction]
        // Each tab has a fixed size; the window resizes to it when you switch tabs.
        func add(_ title: String, _ symbol: String, height: CGFloat, _ view: some View) {
            let host = NSHostingController(rootView: view.frame(width: 500, height: height))
            host.sizingOptions = []
            host.preferredContentSize = NSSize(width: 500, height: height)
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        add("General", "gearshape", height: 640, GeneralTab(model: model))
        add("Face", "faceid", height: 640, FaceTab(model: model))
        add("Password", "key", height: 260, PasswordTab(model: model))
        add("Sounds", "speaker.wave.2", height: 460, SoundsTab(model: model))

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}

/// Resizes the window to each tab's size, keeping its top edge in place, as System Settings does.
private final class SettingsTabs: NSTabViewController {
    override func viewDidAppear() {
        super.viewDidAppear()
        fit(animated: false)
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        fit(animated: true)
    }

    private func fit(animated: Bool) {
        guard let window = view.window, let size = tabView.selectedTabViewItem?.viewController?.preferredContentSize,
              size != .zero else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        let target = NSRect(x: content.minX, y: content.maxY - size.height, width: size.width, height: size.height)
        window.setFrame(window.frameRect(forContentRect: target), display: true, animate: animated)
    }
}

// MARK: - General

private struct GeneralTab: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        Form {
            Section { status }

            Section {
                Toggle("Unlock with my face", isOn: $model.unlockEnabled)
                Toggle("Scan by itself when I come back", isOn: $model.autoScan)
                Picker("How strict", selection: $model.strictness) {
                    ForEach(Strictness.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Require a blink (stops photos)", isOn: $model.requireBlink)
            } header: {
                Text("Unlock")
            } footer: {
                if model.autoScan {
                    Text("After you lock, the camera watches for up to 2 minutes and tries up to 3 times (its green light shows), then turns off. Later, use Touch ID or press any key to scan.")
                }
            }

            Section("Lock screen") {
                Toggle("Show the Face ID card", isOn: $model.showPopup)
                Toggle("Light up my face in the dark", isOn: $model.lightInDark)
            }

            Section("Permissions") {
                permission("Camera", ok: model.cameraAllowed, detail: "To see your face", action: model.allowCamera)
                permission("Accessibility", ok: model.accessibilityAllowed,
                           detail: "To type your password at the lock screen", action: model.allowAccessibility)
            }

            Section {
                Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                HStack {
                    Button("Lock Screen Now", action: LockState.lockNow)
                    Spacer()
                    Button("Quit Gaze") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var status: some View {
        HStack(spacing: 12) {
            Image(systemName: "faceid")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Gaze").font(.headline)
                if let status = model.status {
                    Label(status, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                } else if !model.unlockEnabled {
                    Label("Face unlock is off", systemImage: "pause.circle").foregroundStyle(.secondary)
                } else {
                    Label("Ready. Lock your Mac and look at it.", systemImage: "checkmark.circle").foregroundStyle(.green)
                }
            }
            .font(.callout)
        }
    }

    private func permission(_ title: String, ok: Bool, detail: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ok ? .green : .secondary)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok { Button("Allow", action: action) }
        }
    }
}

// MARK: - Face

private struct FaceTab: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        Form {
            Section {
                ZStack {
                    if model.mode != .idle {
                        CameraPreview(session: Camera.shared.session)
                    } else {
                        Rectangle().fill(.quaternary)
                        Image(systemName: model.hasFace ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                            .font(.system(size: 54, weight: .light))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .bottom) { cameraCaption }

                HStack {
                    switch model.mode {
                    case .idle:
                        Button(model.hasFace ? "Set Up Again" : "Set Up Face", action: model.startEnrolling)
                            .buttonStyle(.borderedProminent)
                        Button("Test", action: model.startTesting).disabled(!model.hasFace)
                        Spacer()
                        if model.hasFace { Button("Remove", role: .destructive, action: model.removeFace) }
                    case .enrolling, .testing:
                        Button("Stop", action: model.stopCamera)
                        Spacer()
                    }
                }
                if let message = model.message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            } header: {
                Text("Your face")
            }

            Section {
                Toggle("Learn my look over time", isOn: $model.learn)
                LabeledContent("Looks learned", value: "\(model.learnedCount) of \(FaceTemplate.maxLearned)")
                Button("Forget Learned Looks", action: model.forgetLearned)
                    .disabled(model.learnedCount == 0)
            } header: {
                Text("Learning")
            } footer: {
                Text("After each unlock Gaze keeps a look of you it hadn't seen, like glasses or low light, so it keeps recognizing you. Your face from setup never changes.")
            }
        }
        .formStyle(.grouped)
        .onDisappear { model.stopCamera() }
    }

    @ViewBuilder private var cameraCaption: some View {
        switch model.mode {
        case .idle:
            EmptyView()
        case .enrolling:
            VStack(spacing: 6) {
                Text(model.hint).font(.callout.weight(.medium))
                ProgressView(value: model.progress).tint(.green)
            }
            .padding(10)
            .background(.ultraThinMaterial)
        case .testing:
            HStack(spacing: 14) {
                if let score = model.score {
                    Text(String(format: "Match %.2f", score)).monospacedDigit()
                } else {
                    Text(model.faceVisible ? "Reading…" : "No face")
                }
                Label("Recognized", systemImage: model.matched ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.matched ? .green : .secondary)
                Label("Blink", systemImage: model.blinked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.blinked ? .green : .secondary)
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial)
        }
    }
}

// MARK: - Password

private struct PasswordTab: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        Form {
            Section {
                HStack {
                    SecureField(model.hasPassword ? "Saved. Type to replace it" : "Mac password", text: $model.password)
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .onSubmit(model.savePassword)
                    Button("Save", action: model.savePassword)
                        .disabled(model.password.isEmpty || model.savingPassword)
                }
                HStack {
                    if let note = model.passwordMessage { Text(note).font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    if model.hasPassword { Button("Remove", role: .destructive, action: model.removePassword) }
                }
            } header: {
                Text("Your Mac password")
            } footer: {
                Text("Gaze types it into the lock screen when it recognizes you. It's checked against your account, then kept only in your keychain.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Sounds

private struct SoundsTab: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        Form {
            Section {
                Toggle("Play sounds", isOn: $model.sounds)
                Group {
                    Picker("When it recognizes me", selection: $model.soundName) {
                        ForEach(Sounds.choices, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("When it doesn't", selection: $model.failSoundName) {
                        Text(Sounds.none).tag(Sounds.none)
                        Divider()
                        ForEach(Sounds.choices, id: \.self) { Text($0).tag($0) }
                    }
                    LabeledContent("Volume") {
                        HStack(spacing: 8) {
                            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                            Slider(value: $model.soundVolume, in: 0...1) { editing in
                                if !editing { Sounds.play(model.soundName) }   // hear it when you let go
                            }
                            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                        }
                        .frame(width: 220)
                    }
                    HStack {
                        Spacer()
                        Button("Play") { Sounds.play(model.soundName) }
                    }
                }
                .disabled(!model.sounds)
            } header: {
                Text("Sound")
            }

            Section {
                Toggle("Tap the trackpad", isOn: $model.haptics)
                Picker("Strength", selection: $model.hapticStrength) {
                    ForEach(HapticStrength.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!model.haptics)
                HStack {
                    Spacer()
                    Button("Try It") { Haptics.shared.success() }.disabled(!model.haptics)
                }
            } header: {
                Text("Vibration")
            } footer: {
                Text("Felt with a finger on the trackpad: one tap when Gaze sees a face, two when it recognizes you, three when it doesn't.")
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.soundName) { _, name in Sounds.play(name) }
        .onChange(of: model.failSoundName) { _, name in Sounds.play(name) }
    }
}

// MARK: - Camera preview

/// Live, mirrored camera view for setup.
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.layer = layer
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
