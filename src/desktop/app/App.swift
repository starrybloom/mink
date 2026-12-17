import MinkShell
import SwiftUI

@main
@MainActor
struct MinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        WindowGroup {
            RootView(shellState: coordinator.shellState)
                .task {
                    appDelegate.coordinator = coordinator
                    appDelegate.onRequestHomeWindow = { [weak coordinator] in
                        coordinator?.prepareHomeForReopen()
                    }
                    coordinator.start()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 866, height: 540)
        .commands {
            MinkCommands()
        }
    }
}
