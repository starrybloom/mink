import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published private(set) var needsLaunchWindow = false
    var onRequestHomeWindow: (() -> Void)?
    weak var coordinator: AppCoordinator?
    private(set) var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SwiftPM executables have no app bundle, so promote the process to a
        // regular foreground app and activate it to show the window.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: \.canBecomeMain) {
            window.makeKeyAndOrderFront(nil)
        } else {
            needsLaunchWindow = true
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing the last window keeps Mink active; Dock reopen returns Home.
        false
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        if isTerminating || coordinator?.isTerminating == true {
            isTerminating = true
            return .terminateNow
        }
        guard let coordinator else {
            isTerminating = true
            return .terminateNow
        }
        let reply = coordinator.applicationShouldTerminate()
        if reply == .terminateNow {
            isTerminating = true
        }
        return reply
    }

    func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
        coordinator?.markTerminating()
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        // Never redirect back to Home while a confirmed quit is tearing down.
        guard !isTerminating, coordinator?.isTerminating != true else {
            return true
        }
        guard !flag else { return true }
        onRequestHomeWindow?()
        if let window = sender.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }
}
