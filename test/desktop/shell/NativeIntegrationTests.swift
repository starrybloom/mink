import AppKit
import Foundation
import MinkFeatures
import MinkShell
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

        // Workspace-only commands do not mutate Home.
        state.closeWorkspace()
        #expect(state.surface == .home)
        state.toggleSidebar()
        state.toggleBottomPanel()
        state.showSolutionView()
        state.showFileView()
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
}
