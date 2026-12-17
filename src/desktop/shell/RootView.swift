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
        let _ = shellState.surface
        let _ = shellState.activeWindowTitle
        let _ = shellState.desiredWindowSize
        let _ = shellState.isWindowActive
        let _ = shellState.isFullScreen
        let _ = shellState.activeTransition
        let _ = shellState.fileAccessFailure

        Group {
            switch shellState.surface {
            case .home:
                HomeView(
                    viewModel: shellState.homeViewModel,
                    showsWindowChrome: false,
                    isWindowActive: shellState.isWindowActive
                )
                .overlay {
                    if let failure = shellState.fileAccessFailure {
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
                    showsCollapsedBottomStrip: true,
                    usesLiveResponsiveLayout: true,
                    statusStripHeight: MinkMetrics.checkpointStatusStripHeight,
                    transition: shellState.activeTransition,
                    transitionActions: shellState.makeTransitionActions(),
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
                        shellState.workbenchViewModel.focusRegion(.sidebar)
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background(surfaceBackgroundColor.ignoresSafeArea())
        .background(WindowChromeConfigurator(shellState: shellState))
        .focusedSceneValue(\.desktopShellState, shellState)
    }
}
