import MinkFeatures
import SwiftUI

/// Root desktop shell view hosting either the Home screen or the Workbench.
@MainActor
public struct RootView: View {
    @Bindable private var shellState: DesktopShellState

    public init(shellState: DesktopShellState) {
        self.shellState = shellState
    }

    public var body: some View {
        let _ = shellState.surface
        let _ = shellState.activeWindowTitle
        let _ = shellState.desiredWindowSize

        Group {
            switch shellState.surface {
            case .home:
                HomeView(
                    viewModel: shellState.homeViewModel,
                    showsWindowChrome: false
                )
            case .workbench:
                WorkbenchView(viewModel: shellState.workbenchViewModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowChromeConfigurator(shellState: shellState))
        .focusedSceneValue(\.desktopShellState, shellState)
    }
}
