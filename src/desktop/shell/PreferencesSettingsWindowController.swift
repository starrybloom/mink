import AppKit
import SwiftUI

/// Presents `PreferencesSettingsView` in a simple native Settings window for
/// environments that open settings through `DesktopShellState.onShowSettings`
/// (#35).
@MainActor
public final class PreferencesSettingsWindowController: NSWindowController {
    public let preferences: DesktopPreferencesStore

    public init(preferences: DesktopPreferencesStore) {
        self.preferences = preferences
        let contentView = PreferencesSettingsView(preferences: preferences)
        let hostingController = NSHostingController(rootView: contentView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 520, height: 460))
        window.minSize = NSSize(width: 460, height: 360)
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func present() {
        guard let window else { return }
        if !window.isVisible {
            window.center()
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
