import AppKit
import MinkFeatures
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
/// `ShellCommandAvailability`, aligned with Board 12 (`#797`, `#801`).
@MainActor
public struct MinkCommands: Commands {
    @FocusedValue(\.desktopShellState) private var shellState

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Mink") {
                shellState?.showAbout()
            }
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                shellState?.showSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(shellState?.onShowSettings == nil)
        }

        CommandGroup(replacing: .newItem) {
            Button("New File") {
                shellState?.newFile()
            }
            .disabled(!(shellState?.commandAvailability.canNewFile ?? false))

            Button("New Project…") {
                shellState?.newProject()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(shellState?.onNewProject == nil || shellState?.commandAvailability.canNewProject != true)

            Button("Open Solution or Project…") {
                requestOpenProjectOrSolution()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canOpenProjectOrSolution ?? false))

            Button("Open Folder…") {
                requestOpenFolder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!(shellState?.commandAvailability.canOpenFolder ?? false))

            Button("Open File…") {
                requestOpenFile()
            }
            .disabled(!(shellState?.commandAvailability.canOpenFile ?? false))

            Divider()

            Button("Close Tab") {
                shellState?.closeActiveTabOrWindow()
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canCloseTab ?? false))

            Button("Close Window") {
                shellState?.requestCloseWindow()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(!(shellState?.commandAvailability.canCloseWindow ?? false))

            Button("Close Workspace") {
                shellState?.requestCloseWorkspace()
            }
            .keyboardShortcut("w", modifiers: [.command, .option, .shift])
            .disabled(!(shellState?.commandAvailability.canCloseWorkspace ?? false))
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save") {
                shellState?.saveActiveDocument()
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(shellState?.commandAvailability.canSave != true || shellState?.isSaving == true)

            Button("Save As…") {
                shellState?.saveActiveDocumentAs()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(shellState?.commandAvailability.canSaveAs != true || shellState?.isSaving == true)
        }

        // #50 #51 #52: editor interaction commands, routed to the active
        // native document text view as single undoable edits.
        CommandGroup(after: .pasteboard) {
            Button("Toggle Line Comment") {
                shellState?.workbenchViewModel.toggleLineComment()
            }
            .keyboardShortcut("/", modifiers: .command)
            .disabled(!canEditActiveDocument)

            Button("Move Line Up") {
                shellState?.workbenchViewModel.moveLineUp()
            }
            .keyboardShortcut(.upArrow, modifiers: .option)
            .disabled(!canEditActiveDocument)

            Button("Move Line Down") {
                shellState?.workbenchViewModel.moveLineDown()
            }
            .keyboardShortcut(.downArrow, modifiers: .option)
            .disabled(!canEditActiveDocument)

            Button("Duplicate Line") {
                shellState?.workbenchViewModel.duplicateLine()
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(!canEditActiveDocument)
        }

        CommandMenu("Code") {
            let enabled = canEditActiveDocument && shellState?.workbenchViewModel.canUseSourceCommands == true
            let model = shellState?.workbenchViewModel
            let navigationActive = canEditActiveDocument
                && model?.activeDocument.map { model?.supportsLanguageIntelligence(for: $0) == true } == true
            Button("Go to Definition") { model?.requestSymbolNavigation(.definition) }
                .disabled(!navigationActive)
                .keyboardShortcut(KeyEquivalent("\u{F70F}"), modifiers: [])
            Button("Peek Definition") { model?.peekDefinition() }
                .disabled(!navigationActive)
                .keyboardShortcut(KeyEquivalent("\u{F70F}"), modifiers: [.option])
            Button("Go to Implementation") { model?.requestSymbolNavigation(.implementation) }
                .disabled(!navigationActive)
                .keyboardShortcut(KeyEquivalent("\u{F70F}"), modifiers: [.command])
            Button("Go to Type Definition") { model?.requestSymbolNavigation(.typeDefinition) }
                .disabled(!navigationActive)
                .keyboardShortcut(KeyEquivalent("\u{F70F}"), modifiers: [.control])
            Button("Find All References") {
                model?.findReferencesFromEditor()
            }
                .disabled(!navigationActive)
                .keyboardShortcut(KeyEquivalent("\u{F70F}"), modifiers: [.shift])
            Divider()
            Button("Back") {
                if let model { Task { await model.goBack() } }
            }
                .disabled(model?.canGoBack != true)
                .keyboardShortcut("[", modifiers: .command)
            Button("Forward") {
                if let model { Task { await model.goForward() } }
            }
                .disabled(model?.canGoForward != true)
                .keyboardShortcut("]", modifiers: .command)
            Divider()
            Button("Quick Actions…") { shellState?.workbenchViewModel.performSourceCommand(.quickActions) }
                .disabled(!enabled)
                .keyboardShortcut(.return, modifiers: .command)
            Button("Rename Symbol…") { shellState?.workbenchViewModel.performSourceCommand(.rename) }
                .disabled(!enabled)
            Button("Format Document") { shellState?.workbenchViewModel.performSourceCommand(.format) }
                .disabled(!enabled)
                .keyboardShortcut("f", modifiers: [.option, .shift])
            Button("Format Selection    ⌘K ⌘F") { shellState?.workbenchViewModel.performSourceCommand(.formatSelection) }
                .disabled(!enabled || (shellState?.workbenchViewModel.activeDocument?.selection?.length ?? 0) == 0)
        }

        CommandGroup(after: .sidebar) {
            Button("Reveal in Explorer") { shellState?.workbenchViewModel.revealActiveDocument() }
                .disabled(shellState?.workbenchViewModel.activeDocument?.fileURL == nil ||
                          shellState?.workbenchViewModel.windowMode == .standalone)

            Button(toggleSidebarTitle) {
                shellState?.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .disabled(!(shellState?.commandAvailability.canToggleSidebar ?? false))

            Button(toggleInspectorTitle) {
                shellState?.toggleInspector()
            }
            .disabled(!(shellState?.commandAvailability.canToggleInspector ?? false))

            Button(toggleOutputTitle) {
                shellState?.toggleOutputPanel()
            }
            .keyboardShortcut("j", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canShowOutput ?? false))

            Button(toggleTerminalTitle) {
                shellState?.toggleTerminalPanel()
            }
            .disabled(!(shellState?.commandAvailability.canShowTerminal ?? false))

            Button(toggleIssuesTitle) {
                shellState?.toggleIssuesPanel()
            }
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .disabled(!(shellState?.commandAvailability.canShowOutput ?? false))

            Divider()

            Group {
                Button("Next Issue") { shellState?.selectNextIssue() }
                    .keyboardShortcut(KeyEquivalent("\u{F70B}"), modifiers: [])
                Button("Previous Issue") { shellState?.selectPreviousIssue() }
                    .keyboardShortcut(KeyEquivalent("\u{F70B}"), modifiers: [.shift])
            }
            .disabled(!canNavigateIssues)

            Divider()

            Button("Solution View") {
                shellState?.showSolutionView()
            }
            .disabled(!(shellState?.commandAvailability.canShowSolutionView ?? false))

            Button("File View") {
                shellState?.showFileView()
            }
            .disabled(!(shellState?.commandAvailability.canShowFileView ?? false))

            Divider()

            Group {
                Button("Focus Next Region") { shellState?.workbenchViewModel.focusNextRegion() }
                    .keyboardShortcut(KeyEquivalent("\u{F709}"), modifiers: [])
                Button("Focus Previous Region") { shellState?.workbenchViewModel.focusPreviousRegion() }
                    .keyboardShortcut(KeyEquivalent("\u{F709}"), modifiers: .shift)
                Button("Focus Editor") { shellState?.workbenchViewModel.returnFocusToEditor() }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Previous Document") { shellState?.workbenchViewModel.cycleDocument(backwards: true) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                    .disabled((shellState?.workbenchViewModel.openDocumentIds.count ?? 0) < 2)
                Button("Next Document") { shellState?.workbenchViewModel.cycleDocument(backwards: false) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                    .disabled((shellState?.workbenchViewModel.openDocumentIds.count ?? 0) < 2)
            }
            .disabled(shellState?.surface != .workbench || shellState?.activeTransition != nil)

            Divider()

            // #53: Display-only editor toggles; neither edits nor dirties files.
            Toggle("Soft Wrap", isOn: Binding(
                get: { shellState?.workbenchViewModel.editorSoftWrap ?? false },
                set: { shellState?.setEditorSoftWrap($0) }
            ))
            .disabled(!(shellState?.commandAvailability.canToggleSoftWrap ?? false))

            Toggle("Show Whitespace", isOn: Binding(
                get: { shellState?.workbenchViewModel.editorShowWhitespace ?? false },
                set: { shellState?.setEditorShowWhitespace($0) }
            ))
            .disabled(!(shellState?.commandAvailability.canToggleShowWhitespace ?? false))

            Divider()

            let model = shellState?.workbenchViewModel
            let activeID = model?.activeDocumentId
            Group {
                Button(model?.activeDocument?.isPinned == true ? "Unpin Tab" : "Pin Tab") {
                    if let activeID { model?.togglePin(documentId: activeID) }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Move Tab Left") {
                    if let activeID { model?.moveTabLeft(documentId: activeID) }
                }
                .keyboardShortcut("[", modifiers: [.command, .option, .shift])
                .disabled(model?.canMoveTabLeft(documentId: activeID ?? "") != true)
                Button("Move Tab Right") {
                    if let activeID { model?.moveTabRight(documentId: activeID) }
                }
                .keyboardShortcut("]", modifiers: [.command, .option, .shift])
                .disabled(model?.canMoveTabRight(documentId: activeID ?? "") != true)
                Button("Open Documents…") { model?.toggleDocumentChooser() }
                    .keyboardShortcut("o", modifiers: [.control, .command])
            }
            .disabled(activeID == nil || model?.windowMode == .standalone || shellState?.activeTransition != nil)
            Divider()

            Button(toggleFullScreenTitle) {
                shellState?.toggleFullScreen()
            }
            .keyboardShortcut("f", modifiers: [.control, .command])
            .disabled(!(shellState?.commandAvailability.canToggleFullScreen ?? false))
        }

        CommandMenu("Run") {
            Button("Build") {
                shellState?.build()
            }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!(shellState?.commandAvailability.canBuild ?? false))

            Button("Check") {
                shellState?.check()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(!(shellState?.commandAvailability.canCheck ?? false))

            Button("Restore Dependencies") {
                shellState?.restore()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!(shellState?.commandAvailability.canRestore ?? false))

            Button("Launch Profiles…") {
                shellState?.workbenchViewModel.buildRun?.toggleLaunchProfilePopover()
            }
            .disabled(shellState?.workbenchViewModel.buildRun?.selectedTarget?.isRunnable != true)

            if let tools = shellState?.workbenchViewModel.workspaceTools, !tools.isTrusted {
                Button("Review Workspace Trust…") { tools.requestWorkspaceTrust() }
                    .disabled(!tools.hasLoadedTrust || shellState?.workspaceOpeningSession != nil)
            }

            Button(runTitle) {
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

        CommandMenu("Debug") {
            let debug = shellState?.workbenchViewModel.debugController
            let activeSession = debug?.activeSession
            let isPaused = activeSession?.stage == .paused && debug?.isHistoricalMode != true
            let isRunning = activeSession?.stage == .running
            let hasActiveSession = debug?.hasLiveSession == true
            let hasAttachedSession = debug?.sessions.contains {
                $0.ownership == .attached && !$0.stage.isTerminal
            } == true
            let isTransitioning = debug?.toolbarDisplayState == .starting
                || debug?.toolbarDisplayState == .stopping
                || debug?.toolbarDisplayState == .stepping
            let activeDoc = shellState?.workbenchViewModel.activeDocument
            let activeDocPath: String? = {
                guard let activeDoc else { return nil }
                let path = activeDoc.fileURL?.path
                return (path?.isEmpty == false) ? path : activeDoc.id
            }()
            let caretLine = UInt32(max(1, activeDoc?.cursorLine ?? 1))
            let breakpointAtCaret: SessionBreakpoint? = {
                guard let debug, let path = activeDocPath else { return nil }
                return debug.breakpointsForFile(path).first {
                    $0.requestedLine == caretLine || $0.boundLine == caretLine
                }
            }()
            let canStartOrContinue = !hasActiveSession || debug?.canContinueDebugging == true
            let canStop = debug?.canStopDebugging == true
            let canRestart = debug?.canRestartDebugging == true
            let canStep = isPaused && !isTransitioning
            let canRunToCursor = activeDocPath != nil
                && (isPaused || !hasActiveSession)
                && !isTransitioning
            let canStepBackward = debug?.canStepBackward == true
            let canStepForward = debug?.canStepForward == true
            let canHotReload = hasActiveSession
                && activeSession?.hotReloadSupported == true
                && (isPaused || isRunning)
                && debug?.isHistoricalMode != true
            let canShowNextStatement = isPaused || debug?.isHistoricalMode == true
            let canQuickWatch = isPaused
            let workbenchActive = shellState?.surface == .workbench
                && shellState?.activeTransition == nil

            Button(isPaused ? "Continue" : "Start Debugging") {
                shellState?.startDebuggingOrContinue()
            }
            .keyboardShortcut(KeyEquivalent("\u{F708}"), modifiers: [])
            .disabled(!canStartOrContinue || !workbenchActive)

            Button("Stop Debugging") {
                shellState?.stopDebugging()
            }
            .keyboardShortcut(KeyEquivalent("\u{F708}"), modifiers: [.shift])
            .disabled(!canStop)

            Button("Detach All") {
                shellState?.detachAllDebugSessions()
            }
            .disabled(!hasAttachedSession)

            Button("Restart") {
                shellState?.restartDebugging()
            }
            .keyboardShortcut(KeyEquivalent("\u{F708}"), modifiers: [.command, .shift])
            .disabled(!canRestart)

            Button("Break All") {
                shellState?.breakAllDebugExecution()
            }
            .keyboardShortcut(".", modifiers: [.control, .command])
            .disabled(debug?.canPause != true)

            Divider()

            Button("Step Into") {
                shellState?.stepIntoOrLaunchAtEntry()
            }
            .keyboardShortcut(KeyEquivalent("\u{F70E}"), modifiers: [])
            .disabled(!(canStep || (!hasActiveSession && !isTransitioning)) || !workbenchActive)

            Button("Step Over") {
                shellState?.stepOverDebugExecution()
            }
            .keyboardShortcut(KeyEquivalent("\u{F70D}"), modifiers: [])
            .disabled(!canStep)

            Button("Step Out") {
                shellState?.stepOutDebugExecution()
            }
            .keyboardShortcut(KeyEquivalent("\u{F70E}"), modifiers: [.shift])
            .disabled(!canStep)

            Button("Run to Cursor") {
                shellState?.runToCursorAtCaret()
            }
            .keyboardShortcut(KeyEquivalent("\u{F70D}"), modifiers: [.control])
            .disabled(!canRunToCursor)

            Button("Show Next Statement") {
                shellState?.showNextDebugStatement()
            }
            .disabled(!canShowNextStatement)

            Button("Step Backward") {
                if !routeOptionBracketShortcutToTextSystemIfNeeded() {
                    shellState?.stepBackwardDebugExecution()
                }
            }
            .keyboardShortcut("[", modifiers: [.option])
            .disabled(!workbenchActive || !canStepBackward)

            Button("Step Forward") {
                if !routeOptionBracketShortcutToTextSystemIfNeeded() {
                    shellState?.stepForwardDebugExecution()
                }
            }
            .keyboardShortcut("]", modifiers: [.option])
            .disabled(!workbenchActive || !canStepForward)

            Divider()

            Button("Apply Code Changes (Hot Reload)") {
                shellState?.applyHotReloadChanges()
            }
            .keyboardShortcut(KeyEquivalent("\u{F70D}"), modifiers: [.option])
            .disabled(!canHotReload)

            Button("Attach to Process…") {
                shellState?.openAttachProcessDialog()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(!workbenchActive)

            Divider()

            Button("Toggle Breakpoint") {
                shellState?.toggleBreakpointAtCaret()
            }
            .keyboardShortcut(KeyEquivalent("\u{F70C}"), modifiers: [])
            .disabled(activeDocPath == nil)

            Button(breakpointAtCaret?.enabled == true
                ? "Disable Breakpoint"
                : "Enable Breakpoint") {
                shellState?.enableOrDisableBreakpointAtCaret()
            }
            .disabled(breakpointAtCaret == nil)

            Menu("New Breakpoint") {
                Button("Function Breakpoint…") {
                    shellState?.openNewFunctionBreakpointSheet()
                }
                .keyboardShortcut("b", modifiers: [.control, .command])
                .disabled(!workbenchActive)
            }

            Button("Delete All Breakpoints") {
                shellState?.deleteAllBreakpoints()
            }
            .disabled((debug?.breakpoints.isEmpty ?? true))

            Button("QuickWatch…") {
                shellState?.openQuickWatchAtCaret()
            }
            .keyboardShortcut(KeyEquivalent("\u{F70C}"), modifiers: [.shift])
            .disabled(!canQuickWatch)

            Divider()

            Menu("Windows") {
                Button("Breakpoints") {
                    shellState?.openDebugToolWindow(.breakpoints)
                }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(!workbenchActive)

                Button("Call Stack") {
                    shellState?.openDebugToolWindow(.callStack)
                }
                .disabled(!workbenchActive)

                Button("Threads") {
                    shellState?.openDebugToolWindow(.threads)
                }
                .disabled(!workbenchActive)

                Button("Autos") {
                    shellState?.openDebugToolWindow(.autos)
                }
                .disabled(!workbenchActive)

                Button("Locals") {
                    shellState?.openDebugToolWindow(.locals)
                }
                .disabled(!workbenchActive)

                Button("Watch") {
                    shellState?.openDebugToolWindow(.watch)
                }
                .disabled(!workbenchActive)

                Button("Exception Settings") {
                    shellState?.openDebugToolWindow(.exceptionSettings)
                }
                .disabled(!workbenchActive)

                Button("Debug Console") {
                    shellState?.openDebugConsole()
                }
                .disabled(!workbenchActive)

                Button("Show Diagnostic Tools") {
                    shellState?.openDebugToolWindow(.diagnosticTools)
                }
                .disabled(!workbenchActive)
            }
        }

        CommandGroup(replacing: .help) {
            Button("Mink Help") {
                shellState?.showHelp()
            }
            .disabled(shellState?.onShowHelp == nil)

            Button("Keyboard Shortcuts") {
                shellState?.showKeyboardShortcuts()
            }
            .disabled(shellState?.onShowKeyboardShortcuts == nil)

            Button("Report an Issue…") {
                shellState?.reportIssue()
            }
            .disabled(shellState?.onReportIssue == nil)
        }
    }

    private var toggleSidebarTitle: String {
        shellState?.commandAvailability.toggleSidebarTitle ?? "Hide Navigation Sidebar"
    }

    private var toggleInspectorTitle: String {
        shellState?.commandAvailability.toggleInspectorTitle ?? "Show Properties"
    }

    private var toggleOutputTitle: String {
        shellState?.commandAvailability.toggleOutputTitle ?? "Show Output"
    }

    private var toggleTerminalTitle: String {
        shellState?.commandAvailability.toggleTerminalTitle ?? "Show Terminal"
    }

    private var toggleIssuesTitle: String {
        let model = shellState?.workbenchViewModel
        let visible = model?.bottomPanelVisible == true
            && model?.activeBottomPanelTab == .issues
        return visible ? "Hide Issues" : "Show Issues"
    }

    private var canNavigateIssues: Bool {
        guard let shellState,
              shellState.surface == .workbench,
              shellState.activeTransition == nil else {
            return false
        }
        return !shellState.workbenchViewModel.filteredIssues.isEmpty
    }

    private var toggleFullScreenTitle: String {
        shellState?.commandAvailability.toggleFullScreenTitle ?? "Enter Full Screen"
    }

    private var canEditActiveDocument: Bool {
        guard let shellState, shellState.surface == .workbench else { return false }
        return shellState.workbenchViewModel.canUseEditorEditingCommands
    }

    /// While a text field owns focus, Option-[ and Option-] belong to the text system (#856).
    private func routeOptionBracketShortcutToTextSystemIfNeeded() -> Bool {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let responder = window.firstResponder,
              isTextEntryFieldResponder(responder),
              let event = NSApp.currentEvent,
              event.type == .keyDown else {
            return false
        }
        responder.keyDown(with: event)
        return true
    }

    private var runTitle: String {
        shellState?.commandAvailability.runTitle ?? "Run"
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

    private func requestOpenFile() {
        guard let shellState else { return }
        Task { @MainActor in
            await shellState.openFile()
        }
    }
}
