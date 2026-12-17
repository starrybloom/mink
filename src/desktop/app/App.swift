import MinkShell
import SwiftUI

@main
@MainActor
struct MinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView(shellState: coordinator.shellState)
                .task {
                    appDelegate.coordinator = coordinator
                    appDelegate.onRequestHomeWindow = { [weak coordinator, openWindow] in
                        coordinator?.prepareHomeForReopen()
                        openWindow(id: "main")
                    }
                    coordinator.start()
                }
        }
        .onChange(of: appDelegate.windowRequest) { _, _ in
            openWindow(id: "main")
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 866, height: 540)
        .commands {
            MinkCommands()
        }
    }
}
