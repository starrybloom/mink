import AppKit
import Combine
import Foundation
import MinkRuntime
import MinkShell

@MainActor
final class AppCoordinator: ObservableObject {
    let dependencies: DependencyContainer
    let shellState: DesktopShellState

    /// Diagnostic metadata from the Rust runtime, kept private to the app
    /// coordinator and never surfaced in the UI.
    private let runtimeDiagnostic: String
    private var didStart = false

    init(
        dependencies: DependencyContainer = .live,
        arguments: [String] = CommandLine.arguments
    ) {
        self.dependencies = dependencies
        self.runtimeDiagnostic = MinkRuntime.runtimeInit()

        let shellState = DesktopShellState(
            pickerService: dependencies.workspacePickerService
        )
        self.shellState = shellState

        shellState.onRequestWindowClose = {
            if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                window.performClose(nil)
            } else if let window = NSApp.windows.first(where: { $0.isVisible }) {
                window.performClose(nil)
            }
        }
        shellState.onShowAbout = {
            NSApp.orderFrontStandardAboutPanel(nil)
        }

        shellState.launch(request: LaunchRequest.parse(arguments: arguments))
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        _ = runtimeDiagnostic
    }

    /// Called when the app is reopened from the Dock with no visible windows.
    func prepareHomeForReopen() {
        if shellState.surface != .home {
            shellState.closeWorkspace()
        }
    }
}
