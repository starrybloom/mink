import AppKit
import Combine
import Foundation
import MinkRuntime
import MinkFeatures
import MinkShell

@MainActor
final class AppCoordinator: ObservableObject {
    let dependencies: DependencyContainer
    let shellState: DesktopShellState

    /// Diagnostic metadata from the Rust runtime, kept private to the app
    /// coordinator and never surfaced in the UI.
    private let runtimeDiagnostic: String
    private var didStart = false

    /// Set once termination has been approved so re-entering
    /// `applicationShouldTerminate(_:)` while tearing down returns
    /// `.terminateNow` and Dock reopen never redirects back to Home (`#801`).
    private(set) var isTerminating = false

    init(
        dependencies: DependencyContainer = .live,
        arguments: [String] = CommandLine.arguments
    ) {
        self.dependencies = dependencies
        self.runtimeDiagnostic = MinkRuntime.runtimeInit()

        let request = LaunchRequest.parse(arguments: arguments)
        let home = HomeViewModel(pinStore: UserDefaultsHomePinStore(
            key: request == .demoHarbor ? "mink.demo.pinnedWorkspacePaths" : UserDefaultsHomePinStore.defaultKey
        ))
        let shellState = DesktopShellState(
            pickerService: dependencies.workspacePickerService,
            homeViewModel: home,
            openingMode: .asynchronous
        )
        self.shellState = shellState

        shellState.onQuitConfirmed = { [weak self] in
            guard let self else { return }
            self.isTerminating = true
            NSApp.terminate(nil)
        }
        shellState.onShowAbout = {
            NSApp.orderFrontStandardAboutPanel(nil)
        }

        // Live launches resolve the first visible surface synchronously via the
        // shell's async opening engine and perform filesystem work off the
        // main actor (`#804–#809`).
        shellState.launch(request: request)
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        _ = runtimeDiagnostic
    }

    /// Called by `AppDelegate.applicationShouldTerminate(_:)`. Runs the shell's
    /// dirty-document review queue; returns `.terminateNow` only when no dirty
    /// documents remain or a review was not already in progress (`#801`).
    func applicationShouldTerminate() -> NSApplication.TerminateReply {
        if isTerminating {
            return .terminateNow
        }
        if shellState.requestQuit() {
            isTerminating = true
            return .terminateNow
        }
        return .terminateCancel
    }

    func markTerminating() {
        isTerminating = true
    }

    /// Called when the app is reopened from the Dock with no visible windows.
    func prepareHomeForReopen() {
        guard !isTerminating else { return }
        if shellState.surface != .home {
            shellState.closeWorkspace()
        } else {
            shellState.refreshDesiredWindowSize()
        }
    }
}
