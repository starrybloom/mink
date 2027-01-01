import MinkDesignSystem
import MinkFeatures
import SwiftUI

/// Root desktop shell view hosting either the Home screen or the Workbench.
@MainActor
public struct RootView: View {
    @Bindable private var shellState: DesktopShellState

    public init(shellState: DesktopShellState) {
        self.shellState = shellState
    }

    private var surfaceBackgroundColor: Color {
        switch shellState.surface {
        case .home:
            return MinkPalette.homeWindowBackground.color
        case .workbench:
            return MinkPalette.canvas.color
        }
    }

    public var body: some View {
        let transition = shellState.saveFailure == nil && !shellState.isSaving ? shellState.activeTransition : nil
        let actions = shellState.makeTransitionActions()
        let usesCompactToolbar = shellState.surface == .workbench
            && !shellState.isFullScreen
            && shellState.workbenchViewModel.usesCompactToolbar
            && shellState.workbenchViewModel.windowMode != .standalone
            && shellState.workbenchViewModel.windowMode != .emptyWorkspace

        Group {
            switch shellState.surface {
            case .home:
                HomeView(
                    viewModel: shellState.homeViewModel,
                    showsWindowChrome: false,
                    isWindowActive: shellState.isWindowActive
                )
                .overlay {
                    if case .openingWorkspace = transition {
                        WorkbenchTransitionDialogHost(transition: transition, actions: actions)
                    } else if let failure = shellState.fileAccessFailure {
                        FileAccessRecoveryOverlay(
                            failure: failure,
                            onTryAgain: {
                                shellState.retryFileAccessFailure()
                            },
                            onLocate: {
                                Task { @MainActor in
                                    await shellState.locateFileAccessFailure()
                                }
                            },
                            onDismiss: {
                                shellState.dismissFileAccessFailure()
                            }
                        )
                    }
                }
            case .workbench:
                WorkbenchView(
                    viewModel: shellState.workbenchViewModel,
                    showsWindowChrome: false,
                    isWindowActive: shellState.isWindowActive,
                    isFullScreen: shellState.isFullScreen,
                    showsShellToggles: true,
                    showsCollapsedBottomStrip: false,
                    usesLiveResponsiveLayout: true,
                    statusStripHeight: MinkMetrics.checkpointStatusStripHeight,
                    transition: shellState.hasNativeSheetHost && transition?.requiresDecisionSheet == true
                        ? nil : transition,
                    transitionActions: actions,
                    onExitFullScreen: {
                        shellState.exitFullScreen()
                    },
                    onOpenProject: {
                        Task { @MainActor in
                            await shellState.openProjectOrSolution()
                        }
                    },
                    onOpenFile: {
                        Task { @MainActor in
                            await shellState.openFile()
                        }
                    },
                    onNewFile: {
                        shellState.newFile()
                    },
                    showsWorkspaceActionsOnEmpty: true,
                    onFocusNavigator: {
                        let model = shellState.workbenchViewModel
                        if !model.isSidebarVisible { model.toggleSidebar() }
                        model.focusRegion(.sidebar)
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.alignsTextToScreen, true)
        .ignoresSafeArea()
        .background(surfaceBackgroundColor.ignoresSafeArea())
        .background(WindowChromeConfigurator(shellState: shellState, isCompactToolbar: usesCompactToolbar))
        .background(
            WorkbenchTransitionSheetHost(
                transition: shellState.surface == .workbench ? transition : nil,
                actions: actions,
                backgroundActiveDocumentName: shellState.isReviewActive
                    ? nil
                    : shellState.workbenchViewModel.pendingCloseActiveDocumentName,
                restoreFallback: {
                    guard shellState.surface == .workbench else { return }
                    shellState.workbenchViewModel.returnFocusToEditor()
                }
            )
        )
        .background(
            DebuggerDiagnosticSheetHost(
                viewModel: shellState.workbenchViewModel,
                isOpen: shellState.surface == .workbench
                    && shellState.workbenchViewModel.debugController.isUnavailableDiagnosticOpen,
                zoomPercent: shellState.workbenchViewModel.appZoomPercent
            )
        )
        .disabled(shellState.isRecoveryReviewPresented)
        .overlay {
            if let item = shellState.activeRecoveryReviewItem {
                RecoveryReviewOverlay(
                    item: item,
                    onRestore: {
                        _ = shellState.restoreActiveRecoveryDraft()
                    },
                    onDismiss: {
                        shellState.dismissActiveRecoveryDraft()
                    },
                    onDiscard: {
                        shellState.discardActiveRecoveryDraft()
                    }
                )
            }
        }
        .alert("Couldn’t Update Recovery Drafts", isPresented: Binding(
            get: { shellState.recoveryReviewError != nil },
            set: { if !$0 { shellState.recoveryReviewError = nil } }
        )) {
            Button("OK") { shellState.recoveryReviewError = nil }
        } message: {
            Text(shellState.recoveryReviewError ?? "")
        }
        .alert("Some Tabs Couldn’t Be Restored", isPresented: Binding(
            get: { !shellState.sessionRestoreIssues.isEmpty && !shellState.isRecoveryReviewPresented },
            set: { if !$0 { shellState.dismissSessionRestoreIssues() } }
        )) {
            Button("OK") { shellState.dismissSessionRestoreIssues() }
        } message: {
            Text(shellState.sessionRestoreIssues.map { "\($0.fileName) — \($0.message)" }.joined(separator: "\n"))
        }
        .alert("Couldn’t Save Changes", isPresented: Binding(
            get: { shellState.saveFailure != nil },
            set: { if !$0 { shellState.dismissSaveFailure() } }
        )) {
            Button("OK") { shellState.dismissSaveFailure() }
        } message: {
            Text(shellState.saveFailure ?? "")
        }
        .task(id: [shellState.workbenchViewModel.activeDocumentId,
                   shellState.workbenchViewModel.activeDocument?.fileURL?.path,
                   String(shellState.isWindowActive)]) {
            if shellState.isWindowActive { await shellState.observeActiveFile() }
        }
        .focusedSceneValue(\.desktopShellState, shellState)
    }
}
