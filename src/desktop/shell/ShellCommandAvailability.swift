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
    public var canRestore: Bool
    public var canCheck: Bool
    public var canRun: Bool
    public var canStop: Bool
    public var canShowSolutionView: Bool
    public var canShowFileView: Bool
    public var toggleSidebarTitle: String
    public var toggleBottomPanelTitle: String
    public var runTitle: String
    public var stopTitle: String

    // MARK: - Native menu additions (#797, #801)

    public var canNewFile: Bool
    public var canOpenFile: Bool
    public var canSave: Bool
    public var canSaveAs: Bool
    public var canToggleInspector: Bool
    public var canShowOutput: Bool
    public var canShowTerminal: Bool
    public var canToggleFullScreen: Bool
    public var toggleInspectorTitle: String
    public var toggleOutputTitle: String
    public var toggleTerminalTitle: String
    public var toggleFullScreenTitle: String

    // #53: Display-only editor toggles.
    public var canToggleSoftWrap: Bool
    public var canToggleShowWhitespace: Bool

    /// Preset used when Mink has zero open windows: creation/opening commands
    /// stay available from the menu bar while close, save, View, and Run
    /// commands are disabled.
    public static let noWindow = ShellCommandAvailability(
        canNewProject: true,
        canOpenProjectOrSolution: true,
        canOpenFolder: true,
        canCloseTab: false,
        canCloseWindow: false,
        canCloseWorkspace: false,
        canToggleSidebar: false,
        canToggleBottomPanel: false,
        canSwitchExplorerMode: false,
        canBuild: false,
        canRestore: false,
        canRun: false,
        canStop: false,
        canShowSolutionView: false,
        canShowFileView: false,
        toggleSidebarTitle: "Show Navigation Sidebar",
        toggleBottomPanelTitle: "Show Bottom Panel",
        runTitle: "Run",
        stopTitle: "Stop",
        canNewFile: true,
        canOpenFile: true,
        canSave: false,
        canSaveAs: false,
        canToggleInspector: false,
        canShowOutput: false,
        canShowTerminal: false,
        canToggleFullScreen: false,
        toggleInspectorTitle: "Show Properties",
        toggleOutputTitle: "Show Output",
        toggleTerminalTitle: "Show Terminal",
        toggleFullScreenTitle: "Enter Full Screen",
        canToggleSoftWrap: false,
        canToggleShowWhitespace: false
    )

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
        canRestore: Bool = false,
        canCheck: Bool = false,
        canRun: Bool = false,
        canStop: Bool = false,
        canShowSolutionView: Bool? = nil,
        canShowFileView: Bool? = nil,
        toggleSidebarTitle: String = "Hide Navigation Sidebar",
        toggleBottomPanelTitle: String = "Show Bottom Panel",
        runTitle: String = "Run",
        stopTitle: String = "Stop",
        canNewFile: Bool = true,
        canOpenFile: Bool = true,
        canSave: Bool = false,
        canSaveAs: Bool = false,
        canToggleInspector: Bool = false,
        canShowOutput: Bool? = nil,
        canShowTerminal: Bool? = nil,
        canToggleFullScreen: Bool = true,
        toggleInspectorTitle: String = "Show Properties",
        toggleOutputTitle: String = "Show Output",
        toggleTerminalTitle: String = "Show Terminal",
        toggleFullScreenTitle: String = "Enter Full Screen",
        canToggleSoftWrap: Bool = false,
        canToggleShowWhitespace: Bool = false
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
        self.canRestore = canRestore
        self.canCheck = canCheck
        self.canRun = canRun
        self.canStop = canStop
        self.canShowSolutionView = canShowSolutionView ?? canSwitchExplorerMode
        self.canShowFileView = canShowFileView ?? canSwitchExplorerMode
        self.toggleSidebarTitle = toggleSidebarTitle
        self.toggleBottomPanelTitle = toggleBottomPanelTitle
        self.runTitle = runTitle
        self.stopTitle = stopTitle
        self.canNewFile = canNewFile
        self.canOpenFile = canOpenFile
        self.canSave = canSave
        self.canSaveAs = canSaveAs
        self.canToggleInspector = canToggleInspector
        self.canShowOutput = canShowOutput ?? canToggleBottomPanel
        self.canShowTerminal = canShowTerminal ?? canToggleBottomPanel
        self.canToggleFullScreen = canToggleFullScreen
        self.toggleInspectorTitle = toggleInspectorTitle
        self.toggleOutputTitle = toggleOutputTitle
        self.toggleTerminalTitle = toggleTerminalTitle
        self.toggleFullScreenTitle = toggleFullScreenTitle
        self.canToggleSoftWrap = canToggleSoftWrap
        self.canToggleShowWhitespace = canToggleShowWhitespace
    }

    @MainActor
    public static func make(
        surface: DesktopSurface,
        workbench: WorkbenchViewModel,
        hasWindow: Bool = true,
        isFullScreen: Bool = false
    ) -> ShellCommandAvailability {
        let isWorkbench = surface == .workbench
        let hasActiveDocument = isWorkbench && workbench.activeDocument != nil
        let runTitle: String
        switch workbench.runState {
        case .ready:
            runTitle = "Run"
        case .running:
            runTitle = "Pause"
        case .paused:
            runTitle = "Continue"
        }

        let outputVisible = workbench.bottomPanelVisible
            && workbench.activeBottomPanelTab == .build
        let terminalVisible = workbench.bottomPanelVisible
            && workbench.activeBottomPanelTab == .terminal
        let fullScreenActive = isFullScreen
            || (isWorkbench && workbench.windowMode == .fullScreen)

        let buildRun = workbench.buildRun
        let canBuild = buildRun.map { isWorkbench && $0.selectedTarget != nil }
            ?? (isWorkbench && (workbench.isRunAvailable || workbench.managesWorkspaceTools))
        let canRestore = buildRun != nil && isWorkbench
        let canRun = buildRun.map { isWorkbench && $0.canRunSelectedTarget }
            ?? (isWorkbench && workbench.isRunAvailable && workbench.runState != .running)
        let canStop = buildRun.map {
            isWorkbench && ($0.activeRunOperation != nil
                || $0.activeBuildOperation != nil
                || $0.activeRestoreOperation != nil)
        } ?? (isWorkbench && workbench.runState != .ready)

        return ShellCommandAvailability(
            canNewProject: true,
            canOpenProjectOrSolution: true,
            canOpenFolder: true,
            canCloseTab: isWorkbench && workbench.hasOpenDocuments,
            canCloseWindow: hasWindow,
            canCloseWorkspace: isWorkbench && hasWindow,
            canToggleSidebar: isWorkbench,
            canToggleBottomPanel: isWorkbench,
            canSwitchExplorerMode: isWorkbench,
            canBuild: canBuild,
            canRestore: canRestore,
            canCheck: isWorkbench && workbench.managesWorkspaceTools,
            canRun: canRun,
            canStop: canStop,
            canShowSolutionView: isWorkbench,
            canShowFileView: isWorkbench,
            toggleSidebarTitle: workbench.isSidebarVisible
                ? "Hide Navigation Sidebar"
                : "Show Navigation Sidebar",
            toggleBottomPanelTitle: workbench.bottomPanelVisible
                ? "Hide Bottom Panel"
                : "Show Bottom Panel",
            runTitle: runTitle,
            stopTitle: "Stop",
            canNewFile: true,
            canOpenFile: true,
            canSave: hasActiveDocument,
            canSaveAs: hasActiveDocument,
            canToggleInspector: isWorkbench,
            canShowOutput: isWorkbench,
            canShowTerminal: isWorkbench,
            canToggleFullScreen: hasWindow,
            toggleInspectorTitle: workbench.isInspectorVisible
                ? "Hide Properties"
                : "Show Properties",
            toggleOutputTitle: outputVisible ? "Hide Output" : "Show Output",
            toggleTerminalTitle: terminalVisible ? "Hide Terminal" : "Show Terminal",
            toggleFullScreenTitle: fullScreenActive
                ? "Exit Full Screen"
                : "Enter Full Screen",
            canToggleSoftWrap: hasActiveDocument,
            canToggleShowWhitespace: hasActiveDocument
        )
    }
}
