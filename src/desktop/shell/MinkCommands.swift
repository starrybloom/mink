import SwiftUI

private struct DesktopShellStateFocusedValueKey: FocusedValueKey {
    typealias Value = DesktopShellState
}

public extension FocusedValues {
    var desktopShellState: DesktopShellState? {
        get { self[DesktopShellStateFocusedValueKey.self] }
        set { self[DesktopShellStateFocusedValueKey.self] = newValue }
    }
}

/// Native macOS menu bar commands wired through `DesktopShellState` and
/// `ShellCommandAvailability`.
@MainActor
public struct MinkCommands: Commands {
    @FocusedValue(\.desktopShellState) private var shellState

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project…") {
                shellState?.newProject()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canNewProject ?? false))

            Button("Open Project or Solution…") {
                requestOpenProjectOrSolution()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canOpenProjectOrSolution ?? false))

            Button("Open Folder…") {
                requestOpenFolder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!(shellState?.commandAvailability.canOpenFolder ?? false))

            Divider()

            Button("Close Tab") {
                shellState?.closeActiveTabOrWindow()
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(!canCloseActiveOrWindow)

            Button("Close Workspace") {
                shellState?.closeWorkspace()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(!(shellState?.commandAvailability.canCloseWorkspace ?? false))
        }

        CommandGroup(replacing: .appInfo) {
            Button("About Mink") {
                shellState?.showAbout()
            }
        }

        CommandGroup(after: .sidebar) {
            Button(toggleSidebarTitle) {
                shellState?.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .disabled(!(shellState?.commandAvailability.canToggleSidebar ?? false))

            Button(toggleBottomPanelTitle) {
                shellState?.toggleBottomPanel()
            }
            .keyboardShortcut("j", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canToggleBottomPanel ?? false))

            Divider()

            Button("Solution View") {
                shellState?.showSolutionView()
            }
            .disabled(!(shellState?.commandAvailability.canShowSolutionView ?? false))

            Button("File View") {
                shellState?.showFileView()
            }
            .disabled(!(shellState?.commandAvailability.canShowFileView ?? false))
        }

        CommandMenu("Run") {
            Button("Build") {
                shellState?.build()
            }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canBuild ?? false))

            Button("Run") {
                shellState?.run()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canRun ?? false))

            Button("Stop") {
                shellState?.stop()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canStop ?? false))
        }
    }

    private var canCloseActiveOrWindow: Bool {
        guard let availability = shellState?.commandAvailability else { return false }
        return availability.canCloseTab || availability.canCloseWindow
    }

    private var toggleSidebarTitle: String {
        shellState?.commandAvailability.toggleSidebarTitle ?? "Hide Navigation Sidebar"
    }

    private var toggleBottomPanelTitle: String {
        shellState?.commandAvailability.toggleBottomPanelTitle ?? "Show Bottom Panel"
    }

    private func requestOpenProjectOrSolution() {
        guard let shellState else { return }
        Task { @MainActor in
            await shellState.openProjectOrSolution()
        }
    }

    private func requestOpenFolder() {
        guard let shellState else { return }
        Task { @MainActor in
            await shellState.openFolder()
        }
    }
}
