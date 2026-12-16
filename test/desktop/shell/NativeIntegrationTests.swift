import AppKit
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import SwiftUI
import Testing

@MainActor
final class MockWorkspacePickerService: WorkspacePickerService {
    struct Request {
        let kind: WorkspacePickerKind
        let hostWindow: NSWindow?
    }

    private(set) var requests: [Request] = []
    var result: URL?

    init(result: URL? = nil) {
        self.result = result
    }

    func pickLocation(for kind: WorkspacePickerKind, hostWindow: NSWindow?) async -> URL? {
        requests.append(Request(kind: kind, hostWindow: hostWindow))
        return result
    }
}

extension DesktopAppKitTestSuite {
    @Suite("Native desktop integration")
    @MainActor
    struct NativeIntegrationTests {
    // MARK: - Picker validation

    @Test("WorkspacePickerValidator accepts supported project, solution, and folder kinds")
    func validatorAcceptsSupportedKinds() throws {
        let sln = URL(fileURLWithPath: "/tmp/MyWorkspace.sln")
        let csproj = URL(fileURLWithPath: "/tmp/MyWorkspace.csproj")
        let text = URL(fileURLWithPath: "/tmp/notes.txt")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkPicker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(WorkspacePickerValidator.isAllowed(url: sln, for: .projectOrSolution))
        #expect(WorkspacePickerValidator.isAllowed(url: csproj, for: .projectOrSolution))
        #expect(!WorkspacePickerValidator.isAllowed(url: text, for: .projectOrSolution))
        #expect(!WorkspacePickerValidator.isAllowed(url: directory, for: .projectOrSolution))

        #expect(WorkspacePickerValidator.isAllowed(url: directory, for: WorkspacePickerKind.folder))
        #expect(!WorkspacePickerValidator.isAllowed(url: sln, for: WorkspacePickerKind.folder))
        #expect(!WorkspacePickerValidator.isAllowed(url: csproj, for: WorkspacePickerKind.folder))

        #expect(WorkspacePickerValidator.isAllowed(url: sln, for: .locate(expectedKind: .solution)))
        #expect(!WorkspacePickerValidator.isAllowed(url: csproj, for: .locate(expectedKind: .solution)))
        #expect(WorkspacePickerValidator.isAllowed(url: csproj, for: .locate(expectedKind: .project)))
        #expect(!WorkspacePickerValidator.isAllowed(url: sln, for: .locate(expectedKind: .project)))
        #expect(WorkspacePickerValidator.isAllowed(url: directory, for: .locate(expectedKind: .folder)))
        #expect(!WorkspacePickerValidator.isAllowed(url: csproj, for: .locate(expectedKind: .folder)))
        #expect(!WorkspacePickerValidator.isAllowed(url: text, for: .locate(expectedKind: .folder)))

        #expect(WorkspacePickerValidator.isAllowed(url: text, for: .file))
        #expect(WorkspacePickerValidator.isAllowed(url: sln, for: .file))
        #expect(!WorkspacePickerValidator.isAllowed(url: directory, for: .file))
    }

    @Test("Project and folder pickers open accepted selections")
    func pickerOpensAcceptedSelections() async throws {
        let solutionPicker = MockWorkspacePickerService(result: URL(fileURLWithPath: "/tmp/Picked.sln"))
        let solutionState = DesktopShellState(
            pickerService: solutionPicker,
            visibleFrameProvider: { CGRect(x: 0, y: 0, width: 2200, height: 1400) }
        )

        await solutionState.openProjectOrSolution()

        #expect(solutionPicker.requests.count == 1)
        #expect(solutionPicker.requests.first?.kind == .projectOrSolution)
        #expect(solutionState.surface == .workbench)
        #expect(solutionState.workbenchViewModel.workspaceTitle == "Picked")

        let projectPicker = MockWorkspacePickerService(result: URL(fileURLWithPath: "/tmp/Picked.csproj"))
        let projectState = DesktopShellState(pickerService: projectPicker)
        await projectState.openProjectOrSolution()
        #expect(projectState.surface == .workbench)
        #expect(projectState.workbenchViewModel.workspaceTitle == "Picked")

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkPicked-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let folderPicker = MockWorkspacePickerService(result: folder)
        let folderState = DesktopShellState(pickerService: folderPicker)
        await folderState.openFolder()
        #expect(folderPicker.requests.map(\.kind) == [WorkspacePickerKind.folder])
        #expect(folderState.surface == .workbench)
        #expect(folderState.workbenchViewModel.workspaceTitle == folder.lastPathComponent)
    }

    @Test("Picker results with mismatched kinds are rejected without opening")
    func pickerRejectsMismatchedResults() async {
        let mock = MockWorkspacePickerService(result: URL(fileURLWithPath: "/tmp/notes.txt"))
        let state = DesktopShellState(pickerService: mock)

        await state.openProjectOrSolution()
        #expect(state.surface == .home)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)

        mock.result = URL(fileURLWithPath: "/tmp/NotAFolder.sln")
        await state.openFolder()
        #expect(state.surface == .home)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(
            mock.requests.map(\.kind) == [
                WorkspacePickerKind.projectOrSolution,
                WorkspacePickerKind.folder,
            ]
        )
    }

    @Test("Cancelling a picker preserves originating surface and selection (#799)")
    func cancellingPickerPreservesState() async {
        let mock = MockWorkspacePickerService(result: nil)
        let state = DesktopShellState(pickerService: mock)
        let recent = RecentWorkspace(
            name: "Alpha.sln",
            displayPath: "/tmp",
            fullPath: "/tmp/Alpha.sln",
            kind: .solution,
            lastOpenedLabel: "Today"
        )
        state.homeViewModel.recents = [recent]
        state.homeViewModel.selectedWorkspaceID = recent.id

        await state.openProjectOrSolution()
        await state.openFolder()

        #expect(mock.requests.count == 2)
        #expect(state.surface == .home)
        #expect(state.homeViewModel.selectedWorkspaceID == recent.id)
        #expect(state.homeViewModel.recents == [recent])
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)

        // Cancel while on Workbench preserves the active tab and surface.
        let workbenchMock = MockWorkspacePickerService(result: nil)
        let workbenchState = DesktopShellState(pickerService: workbenchMock)
        workbenchState.surface = .workbench
        workbenchState.workbenchViewModel.workspaceTitle = "Picked"
        workbenchState.workbenchViewModel.openDocument("OrderService.cs")
        workbenchState.workbenchViewModel.openDocument("Program.cs")
        let activeBefore = workbenchState.workbenchViewModel.activeDocumentId

        await workbenchState.openProjectOrSolution()

        #expect(workbenchMock.requests.count == 1)
        #expect(workbenchState.surface == .workbench)
        #expect(workbenchState.workbenchViewModel.activeDocumentId == activeBefore)
        #expect(workbenchState.workbenchViewModel.workspaceTitle == "Picked")
    }

    @Test("Locate rejects mismatched kinds without opening and opens matching replacements (#799)")
    func locateValidatesKindAndOpensMatching() async throws {
        let missing = RecentWorkspace(
            name: "Atlas.Api.csproj",
            displayPath: "/tmp/Missing",
            fullPath: "/tmp/Missing/Atlas.Api.csproj",
            kind: .project,
            lastOpenedLabel: "Yesterday",
            availability: .missing(reason: RecentWorkspace.defaultMissingReason)
        )
        let mock = MockWorkspacePickerService(result: URL(fileURLWithPath: "/tmp/Moved/Other.sln"))
        let state = DesktopShellState(pickerService: mock)
        state.homeViewModel.recents = [missing]
        state.homeViewModel.selectedWorkspaceID = missing.id

        await state.locateWorkspace(missing)

        #expect(mock.requests.count == 1)
        #expect(mock.requests.first?.kind == .locate(expectedKind: .project))
        #expect(state.surface == .home)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.homeViewModel.selectedWorkspaceID == missing.id)
        let stillMissing = try #require(state.homeViewModel.recents.first { $0.id == missing.id })
        #expect(stillMissing.isMissing)

        // Cancelling Locate leaves the missing entry untouched.
        mock.result = nil
        await state.locateWorkspace(stillMissing)
        #expect(state.surface == .home)
        #expect(state.homeViewModel.recents.first { $0.id == missing.id }?.isMissing == true)

        // Matching kind locates and opens the workspace.
        mock.result = URL(fileURLWithPath: "/tmp/Moved/Atlas.Api.csproj")
        await state.locateWorkspace(stillMissing)

        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "Atlas.Api")
        let updated = try #require(state.homeViewModel.recents.first { $0.id == missing.id })
        #expect(!updated.isMissing)
        #expect(updated.fullPath.hasSuffix("/tmp/Moved/Atlas.Api.csproj"))
    }

    // MARK: - Command availability

    @Test("Workspace commands are disabled on Home and enabled appropriately on Workbench (#797)")
    func commandAvailabilityFollowsSurface() {
        let state = DesktopShellState(pickerService: MockWorkspacePickerService())

        var availability = state.commandAvailability
        #expect(availability.canNewProject)
        #expect(availability.canOpenProjectOrSolution)
        #expect(availability.canOpenFolder)
        #expect(availability.canCloseWindow)
        #expect(!availability.canCloseTab)
        #expect(!availability.canCloseWorkspace)
        #expect(!availability.canToggleSidebar)
        #expect(!availability.canToggleBottomPanel)
        #expect(!availability.canSwitchExplorerMode)
        #expect(!availability.canShowSolutionView)
        #expect(!availability.canShowFileView)
        #expect(!availability.canBuild)
        #expect(!availability.canRun)
        #expect(!availability.canStop)

        state.openWorkspace(at: "/tmp/MyWorkspace.sln")
        availability = state.commandAvailability
        #expect(availability.canCloseWorkspace)
        #expect(availability.canToggleSidebar)
        #expect(availability.canToggleBottomPanel)
        #expect(availability.canSwitchExplorerMode)
        #expect(availability.canShowSolutionView)
        #expect(availability.canShowFileView)
        #expect(availability.canBuild)
        #expect(availability.canRun)
        #expect(!availability.canStop)
        #expect(!availability.canCloseTab)
        #expect(availability.toggleSidebarTitle == "Hide Navigation Sidebar")
        #expect(availability.toggleBottomPanelTitle == "Show Bottom Panel")

        state.toggleSidebar()
        #expect(state.commandAvailability.toggleSidebarTitle == "Show Navigation Sidebar")
        state.toggleSidebar()
        #expect(state.commandAvailability.toggleSidebarTitle == "Hide Navigation Sidebar")

        state.toggleBottomPanel()
        #expect(state.commandAvailability.toggleBottomPanelTitle == "Hide Bottom Panel")

        state.workbenchViewModel.openDocument("Order.cs")
        #expect(state.commandAvailability.canCloseTab)

        state.run()
        #expect(state.workbenchViewModel.runState == .running)
        #expect(state.commandAvailability.canStop)
        #expect(!state.commandAvailability.canRun)

        state.stop()
        #expect(state.workbenchViewModel.runState == .ready)
        #expect(!state.commandAvailability.canStop)
        #expect(state.commandAvailability.canRun)

        #expect(state.workbenchViewModel.consoleLogs.isEmpty)
        state.build()
        #expect(state.workbenchViewModel.consoleLogs.count == 1)
        #expect(state.workbenchViewModel.consoleLogs.first?.category == .build)

        // Workspace-only commands do not mutate Home.
        state.closeWorkspace()
        #expect(state.surface == .home)
        state.toggleSidebar()
        state.toggleBottomPanel()
        state.showSolutionView()
        state.showFileView()
        state.build()
        #expect(state.workbenchViewModel.consoleLogs.isEmpty)
        #expect(state.commandAvailability == ShellCommandAvailability.make(surface: .home, workbench: state.workbenchViewModel))
    }

    @Test("closeActiveTabOrWindow closes the active tab or requests closing the window (#798, #801)")
    func closeActiveTabOrWindowFallsBackToWindowClose() {
        let state = DesktopShellState(pickerService: MockWorkspacePickerService())
        var closeRequests = 0
        state.onRequestWindowClose = { closeRequests += 1 }

        state.closeActiveTabOrWindow()
        #expect(closeRequests == 1)

        state.openWorkspace(at: "/tmp/MyWorkspace.sln")
        state.workbenchViewModel.openDocument("Order.cs")
        state.workbenchViewModel.openDocument("Program.cs")
        #expect(state.workbenchViewModel.activeDocumentId == "Program.cs")

        state.closeActiveTabOrWindow()
        #expect(state.workbenchViewModel.activeDocumentId == "Order.cs")
        #expect(!state.workbenchViewModel.openDocumentIds.contains("Program.cs"))
        #expect(closeRequests == 1)

        state.closeActiveTabOrWindow()
        #expect(!state.workbenchViewModel.hasOpenDocuments)
        #expect(state.surface == .workbench)
        #expect(closeRequests == 1)

        state.closeActiveTabOrWindow()
        #expect(closeRequests == 2)
    }

    // MARK: - Window activation

    @Test("Window resign and activation preserve selection and explorer mode without firing commands (#802)")
    func windowActivationPreservesState() throws {
        let mock = MockWorkspacePickerService(result: URL(fileURLWithPath: "/tmp/Picked.sln"))
        let state = DesktopShellState(pickerService: mock)
        var closeRequests = 0
        state.onRequestWindowClose = { closeRequests += 1 }

        let alpha = RecentWorkspace(
            name: "Alpha.sln",
            displayPath: "/tmp",
            fullPath: "/tmp/Alpha.sln",
            kind: .solution,
            lastOpenedLabel: "Today"
        )
        let beta = RecentWorkspace(
            name: "Beta.sln",
            displayPath: "/tmp",
            fullPath: "/tmp/Beta.sln",
            kind: .solution,
            lastOpenedLabel: "Yesterday"
        )
        state.homeViewModel.recents = [alpha, beta]
        state.homeViewModel.selectedWorkspaceID = alpha.id

        #expect(state.isWindowActive)
        state.setWindowActive(false)
        #expect(!state.isWindowActive)
        #expect(state.surface == .home)
        #expect(state.homeViewModel.selectedWorkspaceID == alpha.id)
        state.setWindowActive(true)
        #expect(state.isWindowActive)
        #expect(state.homeViewModel.selectedWorkspaceID == alpha.id)

        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let workbenchState = DesktopShellState(pickerService: mock, workbenchViewModel: vm)
        workbenchState.surface = .workbench
        workbenchState.workbenchViewModel.activateDocument("Program.cs")
        workbenchState.workbenchViewModel.setExplorerMode(.fileView)
        let activeBefore = workbenchState.workbenchViewModel.activeDocumentId
        let fileSelectionBefore = workbenchState.workbenchViewModel.selectedNodeId(for: .fileView)

        workbenchState.setWindowActive(false)
        workbenchState.setWindowActive(true)

        #expect(workbenchState.isWindowActive)
        #expect(workbenchState.workbenchViewModel.activeDocumentId == activeBefore)
        #expect(workbenchState.workbenchViewModel.explorerMode == .fileView)
        #expect(workbenchState.workbenchViewModel.selectedNodeId(for: .fileView) == fileSelectionBefore)
        #expect(workbenchState.surface == .workbench)
        #expect(mock.requests.isEmpty)
        #expect(closeRequests == 0)
    }

    // MARK: - Window chrome configurator

    @Test("WindowChromeConfigurator preserves user-resized/moved frames and updates minSize across surface transitions")
    func windowChromeConfiguratorPreservesUserResizeAndTransitionsSurfaces() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let visibleFrame = screen.visibleFrame

        let state = DesktopShellState(
            pickerService: MockWorkspacePickerService(),
            visibleFrameProvider: { visibleFrame }
        )
        let window = NSWindow(
            contentRect: NSRect(x: visibleFrame.minX + 20, y: visibleFrame.minY + 20, width: 866, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let coordinator = WindowChromeConfigurator.Coordinator()

        // Initial Home attachment configures chrome, minSize, and centered frame.
        coordinator.sync(
            window: window,
            shellState: state,
            title: state.activeWindowTitle,
            surface: .home,
            desiredSize: state.desiredWindowSize
        )

        #expect(window.toolbar != nil)
        #expect(window.toolbarStyle == .unified)
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(window.titlebarAppearsTransparent)
        #expect(window.titleVisibility == .hidden)
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.isMovableByWindowBackground)
        #expect(window.isOpaque)
        #expect(window.minSize == CGSize(width: 866, height: 540))
        #expect(window.backgroundColor === WindowChromeConfigurator.backgroundColor(for: .home))

        // Simulate user resizing and moving the Home window; repeated syncs on
        // the same surface must NEVER snap the window back to center/default size.
        let userHomeFrame = NSRect(
            x: visibleFrame.minX + 42,
            y: visibleFrame.minY + 38,
            width: min(940, visibleFrame.width),
            height: min(600, visibleFrame.height)
        )
        window.setFrame(userHomeFrame, display: false)
        let settledHomeFrame = window.frame

        coordinator.sync(
            window: window,
            shellState: state,
            title: "Mink",
            surface: .home,
            desiredSize: state.desiredWindowSize
        )
        #expect(window.frame == settledHomeFrame)

        // Transitioning to Workbench updates minSize, background color, and resizes.
        state.openWorkspace(at: "/tmp/ResizeTest.sln")
        coordinator.sync(
            window: window,
            shellState: state,
            title: state.activeWindowTitle,
            surface: .workbench,
            desiredSize: state.desiredWindowSize
        )

        #expect(window.title == "ResizeTest — Mink")
        #expect(window.minSize == CGSize(width: 960, height: 640))
        #expect(window.backgroundColor === WindowChromeConfigurator.backgroundColor(for: .workbench))
        let expectedWorkbenchWidth = min(state.desiredWindowSize.width, visibleFrame.width)
        let expectedWorkbenchHeight = min(state.desiredWindowSize.height, visibleFrame.height)
        #expect(window.frame.size == CGSize(width: expectedWorkbenchWidth, height: expectedWorkbenchHeight))

        // Simulate user resizing and moving the Workbench window; title updates
        // and repeated syncs must keep the user's chosen frame intact.
        let userWorkbenchFrame = NSRect(
            x: visibleFrame.minX + 64,
            y: visibleFrame.minY + 52,
            width: min(1040, visibleFrame.width),
            height: min(700, visibleFrame.height)
        )
        window.setFrame(userWorkbenchFrame, display: false)
        let settledWorkbenchFrame = window.frame

        coordinator.sync(
            window: window,
            shellState: state,
            title: "Updated Title — Mink",
            surface: .workbench,
            desiredSize: state.desiredWindowSize
        )
        #expect(window.title == "Updated Title — Mink")
        #expect(window.frame == settledWorkbenchFrame)

        // Closing the workspace shrinks minSize back to Home BEFORE resizing so
        // the window shrinks cleanly to 866×540 (clamped to visibleFrame).
        state.closeWorkspace()
        coordinator.sync(
            window: window,
            shellState: state,
            title: state.activeWindowTitle,
            surface: .home,
            desiredSize: state.desiredWindowSize
        )
        #expect(window.minSize == CGSize(width: 866, height: 540))
        #expect(window.backgroundColor === WindowChromeConfigurator.backgroundColor(for: .home))
        let expectedHomeWidth = min(state.desiredWindowSize.width, visibleFrame.width)
        let expectedHomeHeight = min(state.desiredWindowSize.height, visibleFrame.height)
        #expect(window.frame.size == CGSize(width: expectedHomeWidth, height: expectedHomeHeight))
    }

    @Test("WindowChromeConfigurator sets unified toolbar and RootView extends full-bleed from minY 0 through full window height")
    func unifiedToolbarAndFullBleedRootView() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let visibleFrame = screen.visibleFrame
        let targetSize = MinkMetrics.homeWindowSize

        let state = DesktopShellState(
            pickerService: MockWorkspacePickerService(),
            visibleFrameProvider: { visibleFrame }
        )

        let window = NSWindow(
            contentRect: NSRect(origin: visibleFrame.origin, size: targetSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let hostingView = NSHostingView(
            rootView: RootView(shellState: state)
                .environment(\.colorScheme, .light)
        )
        hostingView.frame = NSRect(origin: .zero, size: targetSize)
        window.contentView = hostingView
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        hostingView.displayIfNeeded()

        #expect(window.toolbar != nil)
        #expect(window.toolbar?.identifier == "MinkUnifiedToolbar")
        #expect(window.toolbarStyle == .unified)
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarAppearsTransparent)
        #expect(window.titleVisibility == .hidden)
        #expect(window.minSize == targetSize)
        #expect(window.contentLayoutRect.height < targetSize.height)
        #expect(hostingView.safeAreaInsets.top > 0)
        #expect(hostingView.bounds.size == targetSize)

        // Render the hosted RootView and verify Home's left sidebar fills
        // full-bleed from the very top (y = 6pt, inside the titlebar safe-area
        // inset) down to the bottom (y = 534pt) of the 540pt window.
        let bitmap = try #require(
            hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds)
        )
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)

        let scaleX = CGFloat(bitmap.pixelsWide) / hostingView.bounds.width
        let scaleY = CGFloat(bitmap.pixelsHigh) / hostingView.bounds.height
        let sidebarX = Int((100 * scaleX).rounded())
        let rightPaneX = Int((500 * scaleX).rounded())
        let topBandY = Int((6 * scaleY).rounded())
        let bottomBandY = Int((534 * scaleY).rounded())

        let expectedSidebar = try #require(
            MinkPalette.homeSidebarBackground.nsColor(for: .aqua).usingColorSpace(.sRGB)
        )
        let expectedRightPane = try #require(
            MinkPalette.homeWindowBackground.nsColor(for: .aqua).usingColorSpace(.sRGB)
        )

        let topSidebarPixel = try #require(
            bitmap.colorAt(x: sidebarX, y: topBandY)?.usingColorSpace(.sRGB)
        )
        let bottomSidebarPixel = try #require(
            bitmap.colorAt(x: sidebarX, y: bottomBandY)?.usingColorSpace(.sRGB)
        )
        let topRightPixel = try #require(
            bitmap.colorAt(x: rightPaneX, y: topBandY)?.usingColorSpace(.sRGB)
        )

        func matches(_ lhs: NSColor, _ rhs: NSColor, tolerance: CGFloat = 0.03) -> Bool {
            abs(lhs.redComponent - rhs.redComponent) <= tolerance
                && abs(lhs.greenComponent - rhs.greenComponent) <= tolerance
                && abs(lhs.blueComponent - rhs.blueComponent) <= tolerance
        }

        #expect(
            matches(topSidebarPixel, expectedSidebar),
            "Top safe-area band should render Home sidebar fill (minY == 0), got \(topSidebarPixel.hexString()) vs \(expectedSidebar.hexString())"
        )
        #expect(
            matches(bottomSidebarPixel, expectedSidebar),
            "Bottom edge should render Home sidebar fill (height == 540), got \(bottomSidebarPixel.hexString()) vs \(expectedSidebar.hexString())"
        )
        #expect(
            matches(topRightPixel, expectedRightPane),
            "Top safe-area band on right pane should render Home window fill, got \(topRightPixel.hexString()) vs \(expectedRightPane.hexString())"
        )
    }

    @Test("WindowChromeConfigurator tracks full-screen notifications and Exit Full Screen callback (#772, #777)")
    func fullScreenNotificationsAndExitAction() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let visibleFrame = screen.visibleFrame

        let state = DesktopShellState(
            pickerService: MockWorkspacePickerService(),
            visibleFrameProvider: { visibleFrame }
        )
        state.openWorkspace(at: "/tmp/FullScreenTest.sln")
        #expect(!state.isFullScreen)
        #expect(state.workbenchViewModel.windowMode == .windowed)

        let window = NSWindow(
            contentRect: NSRect(x: visibleFrame.minX + 20, y: visibleFrame.minY + 20, width: 1024, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let coordinator = WindowChromeConfigurator.Coordinator()
        coordinator.sync(
            window: window,
            shellState: state,
            title: state.activeWindowTitle,
            surface: .workbench,
            desiredSize: state.desiredWindowSize
        )

        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        #expect(state.isFullScreen)
        #expect(state.workbenchViewModel.windowMode == .fullScreen)

        var exitCalls = 0
        state.onToggleFullScreen = { exitCalls += 1 }
        state.exitFullScreen()
        #expect(exitCalls == 1)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        #expect(!state.isFullScreen)
        #expect(state.workbenchViewModel.windowMode == .windowed)
    }
    }
}
