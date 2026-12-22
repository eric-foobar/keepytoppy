import AppKit
import KeepyToppyCore

@MainActor
private func runKeepyToppy() {
    let app = NSApplication.shared
    // Run as a menu bar utility (no Dock icon, stays out of Cmd+Tab)
    app.setActivationPolicy(.accessory)

    let delegate = KeepyToppyAppDelegate()
    app.delegate = delegate

    withExtendedLifetime(delegate) {
        app.run()
    }
}

MainActor.assumeIsolated {
    runKeepyToppy()
}
