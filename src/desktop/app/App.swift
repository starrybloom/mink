import MinkShell
import SwiftUI

@main
@MainActor
struct MinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // A document launch can omit the initial scene. Install the opener
        // before any window content has been mounted.
        let _ = appDelegate.onRequestHomeWindow = { [openWindow] in openWindow(id: "main") }
        WindowGroup(id: "main") {
            MinkWindow(delegate: appDelegate)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 866, height: 540)
        .commands {
            MinkCommands()
        }
    }
}

/// A scene owns its visit, pending work and dirty-document review.
private struct MinkWindow: View {
    @StateObject private var coordinator: AppCoordinator

    init(delegate: AppDelegate) {
        _coordinator = StateObject(wrappedValue: delegate.makeCoordinator())
    }

    var body: some View {
        RootView(shellState: coordinator.shellState)
            .onOpenURL { url in
                guard url.isFileURL else { return }
                let state = coordinator.shellState
                if case .workspace = LaunchRequest.parse(arguments: ["Mink", url.path]) {
                    _ = state.requestSwitchWorkspace(to: url.path)
                } else {
                    state.openStandaloneDocument(at: url)
                }
            }
    }
}
