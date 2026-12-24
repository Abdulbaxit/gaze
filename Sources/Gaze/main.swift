import AppKit

if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--selftest" {
    exit(SelfTest.run(Array(CommandLine.arguments.dropFirst(2))))
}
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--render-icon" {
    exit(MainActor.assumeIsolated { DocsArt.renderIcon(to: URL(fileURLWithPath: CommandLine.arguments[2])) })
}
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--render-docs" {
    exit(MainActor.assumeIsolated { DocsArt.render(to: URL(fileURLWithPath: CommandLine.arguments[2])) })
}
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--render-card" {
    exit(MainActor.assumeIsolated { renderCards(to: URL(fileURLWithPath: CommandLine.arguments[2])) })
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)

// `pkill` sends SIGTERM; quit cleanly so the camera and the lock-screen panel are released.
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler { NSApp.terminate(nil) }
termination.resume()

app.run()
