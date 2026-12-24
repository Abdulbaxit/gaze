import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var window: NSWindow?
    private var model: SetupModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "faceid", accessibilityDescription: "Gaze")
        // Click opens Settings; right-click (or ⌃-click) shows the quick menu.
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        menu.delegate = self

        _ = FaceEngine.shared   // compile the model now, not at the first lock
        FaceUnlocker.shared.start()
        Log.info("Gaze started (\(PasswordTyper.trustDescription))")

        if FaceUnlocker.shared.missing != nil || CommandLine.arguments.contains("--settings") { openWindow() }
    }

    // MARK: Menu

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            statusItem.menu = menu            // shown by the click below, then detached again so a
            statusItem.button?.performClick(nil)   // plain click keeps opening Settings
            statusItem.menu = nil
        } else {
            openWindow()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status: String
        if let missing = FaceUnlocker.shared.missing {
            status = missing
        } else {
            status = Settings.unlockEnabled ? "Ready to unlock with your face" : "Face unlock is off"
        }
        let statusLine = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        let toggle = NSMenuItem(title: "Unlock with Face", action: #selector(toggleUnlock), keyEquivalent: "")
        toggle.state = Settings.unlockEnabled ? .on : .off
        toggle.target = self
        menu.addItem(toggle)

        let lock = NSMenuItem(title: "Lock Screen", action: #selector(lockScreen), keyEquivalent: "")
        lock.target = self
        menu.addItem(lock)

        let open = NSMenuItem(title: "Settings…", action: #selector(openWindow), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Gaze", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func toggleUnlock() {
        Settings.unlockEnabled.toggle()
        model?.unlockEnabled = Settings.unlockEnabled
    }

    @objc private func lockScreen() { LockState.lockNow() }

    // MARK: Window

    @objc func openWindow() {
        if window == nil {
            let model = SetupModel()
            let window = SettingsWindow.make(model: model)
            window.delegate = self
            self.window = window
            self.model = model
        }
        model?.refresh()
        model?.countLearned()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model?.stopCamera()
    }
}
