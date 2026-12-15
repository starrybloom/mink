import MinkShell
import SwiftUI

@main
@MainActor
struct MinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        WindowGroup {
            RootView(
                backendStatus: coordinator.backendStatus,
                eventMessage: coordinator.latestEventMessage
            )
            .task { coordinator.start() }
        }
        .defaultSize(width: 960, height: 640)
    }
}
