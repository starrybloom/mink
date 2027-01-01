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
    private var restartObserver: AnyCancellable?

    private static let runtimeDiagnostic = MinkRuntime.runtimeInit()
    private static let defaults = ProcessInfo.processInfo.environment["MINK_TEST_DEFAULTS_SUITE"]
        .flatMap { UserDefaults(suiteName: $0) } ?? .standard
    private static let preferences = DesktopPreferencesStore(defaults: defaults)
    private static let settings = PreferencesSettingsWindowController(
        preferences: preferences,
        availability: [
            .csharp: RoslynLspService.isAvailable
                ? .available : .unavailable(reason: "Roslyn could not be found."),
            .typescript: CompanionLspService.isTypeScriptAvailable
                ? .available : .unavailable(reason: "tsgo could not be found."),
        ]
    )

    init(
        dependencies: DependencyContainer = .live,
        arguments: [String] = CommandLine.arguments,
        reviewDrafts: Bool = true,
        typeScriptLifecycle: TypeScriptLifecycleRegistry? = nil,
        typeScriptWindow: UUID? = nil
    ) {
        self.dependencies = dependencies
        _ = Self.runtimeDiagnostic

        let request = LaunchRequest.parse(arguments: arguments)
        let defaults = Self.defaults
        let home = HomeViewModel(pinStore: UserDefaultsHomePinStore(
            defaults: defaults,
            key: request == .demoHarbor ? "mink.demo.pinnedWorkspacePaths" : UserDefaultsHomePinStore.defaultKey
        ))
        // #56: Issues filters are personal choices stored outside project
        // settings and workspace sessions so they survive reopening.
        let workbench = WorkbenchViewModel(
            issuesFilterStore: IssuesFilterStore(defaults: defaults)
        )
        let shellState = DesktopShellState(
            pickerService: dependencies.workspacePickerService,
            homeViewModel: home,
            workbenchViewModel: workbench,
            openingMode: .asynchronous,
            history: request == .demoHarbor ? nil : WorkspaceHistory(defaults: defaults),
            preferences: request == .demoHarbor ? nil : Self.preferences,
            sessionStore: WorkspaceSessionStore(defaults: defaults),
            workspaceToolsProvider: request == .demoHarbor ? nil : WorkspaceToolsRuntime.defaultProvider
        )
        self.shellState = shellState

        shellState.onQuitConfirmed = { NSApp.terminate(nil) }
        if request != .demoHarbor {
            RoslynLspService.prepareRunnableDirectory()
            _ = Self.settings
            Self.settings.debuggerAdapterResolutionProvider = { [weak shellState] in
                shellState?.workbenchViewModel.debugController.adapterResolution
            }
            Self.settings.onRetryDebuggerAdapterCheck = { [weak shellState] in
                await shellState?.workbenchViewModel.debugController.retryAdapterCheck()
            }
            shellState.onShowSettings = { Self.settings.present() }
            restartObserver = NotificationCenter.default.publisher(for: .minkRestartRoslyn)
                .receive(on: DispatchQueue.main)
                .sink { [weak shellState] _ in shellState?.workbenchViewModel.retryLanguageService() }
        }
        shellState.onShowAbout = {
            NSApp.orderFrontStandardAboutPanel(nil)
        }

        // Live launches resolve the first visible surface synchronously via the
        // shell's async opening engine and perform filesystem work off the
        // main actor (`#804–#809`).
        if let typeScriptLifecycle, let typeScriptWindow {
            shellState.attachTypeScriptLifecycle(typeScriptLifecycle, window: typeScriptWindow)
        }
        shellState.launch(request: request, reviewDrafts: reviewDrafts)
    }
}
