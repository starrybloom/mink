import Foundation
import MinkFeatures

/// Pure snapshot of menu/command enablement and dynamic menu titles for the
/// current shell surface and Workbench state.
public struct ShellCommandAvailability: Equatable, Sendable {
    public var canNewProject: Bool
    public var canOpenProjectOrSolution: Bool
    public var canOpenFolder: Bool
    public var canCloseTab: Bool
    public var canCloseWindow: Bool
    public var canCloseWorkspace: Bool
    public var canToggleSidebar: Bool
    public var canToggleBottomPanel: Bool
    public var canSwitchExplorerMode: Bool
    public var canBuild: Bool
    public var canRun: Bool
    public var canStop: Bool
    public var canShowSolutionView: Bool
    public var canShowFileView: Bool
    public var toggleSidebarTitle: String
    public var toggleBottomPanelTitle: String
    public var runTitle: String
    public var stopTitle: String

    public init(
        canNewProject: Bool = true,
        canOpenProjectOrSolution: Bool = true,
        canOpenFolder: Bool = true,
        canCloseTab: Bool = false,
        canCloseWindow: Bool = true,
        canCloseWorkspace: Bool = false,
        canToggleSidebar: Bool = false,
        canToggleBottomPanel: Bool = false,
        canSwitchExplorerMode: Bool = false,
        canBuild: Bool = false,
        canRun: Bool = false,
        canStop: Bool = false,
        canShowSolutionView: Bool? = nil,
        canShowFileView: Bool? = nil,
        toggleSidebarTitle: String = "Hide Navigation Sidebar",
        toggleBottomPanelTitle: String = "Show Bottom Panel",
        runTitle: String = "Run",
        stopTitle: String = "Stop"
    ) {
        self.canNewProject = canNewProject
        self.canOpenProjectOrSolution = canOpenProjectOrSolution
        self.canOpenFolder = canOpenFolder
        self.canCloseTab = canCloseTab
        self.canCloseWindow = canCloseWindow
        self.canCloseWorkspace = canCloseWorkspace
        self.canToggleSidebar = canToggleSidebar
        self.canToggleBottomPanel = canToggleBottomPanel
        self.canSwitchExplorerMode = canSwitchExplorerMode
        self.canBuild = canBuild
        self.canRun = canRun
        self.canStop = canStop
        self.canShowSolutionView = canShowSolutionView ?? canSwitchExplorerMode
        self.canShowFileView = canShowFileView ?? canSwitchExplorerMode
        self.toggleSidebarTitle = toggleSidebarTitle
        self.toggleBottomPanelTitle = toggleBottomPanelTitle
        self.runTitle = runTitle
        self.stopTitle = stopTitle
    }

    @MainActor
    public static func make(
        surface: DesktopSurface,
        workbench: WorkbenchViewModel
    ) -> ShellCommandAvailability {
        let isWorkbench = surface == .workbench
        let runTitle: String
        switch workbench.runState {
        case .ready:
            runTitle = "Run"
        case .running:
            runTitle = "Pause"
        case .paused:
            runTitle = "Continue"
        }

        return ShellCommandAvailability(
            canNewProject: true,
            canOpenProjectOrSolution: true,
            canOpenFolder: true,
            canCloseTab: isWorkbench && workbench.hasOpenDocuments,
            canCloseWindow: true,
            canCloseWorkspace: isWorkbench,
            canToggleSidebar: isWorkbench,
            canToggleBottomPanel: isWorkbench,
            canSwitchExplorerMode: isWorkbench,
            canBuild: isWorkbench,
            canRun: isWorkbench && workbench.runState != .running,
            canStop: isWorkbench && workbench.runState != .ready,
            canShowSolutionView: isWorkbench,
            canShowFileView: isWorkbench,
            toggleSidebarTitle: workbench.isSidebarVisible
                ? "Hide Navigation Sidebar"
                : "Show Navigation Sidebar",
            toggleBottomPanelTitle: workbench.bottomPanelVisible
                ? "Hide Bottom Panel"
                : "Show Bottom Panel",
            runTitle: runTitle,
            stopTitle: "Stop"
        )
    }
}
