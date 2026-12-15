import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onRequestHomeWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SwiftPM executables have no app bundle, so promote the process to a
        // regular foreground app and activate it to show the window.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        guard !flag else { return true }
        onRequestHomeWindow?()
        if let window = sender.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }
}
