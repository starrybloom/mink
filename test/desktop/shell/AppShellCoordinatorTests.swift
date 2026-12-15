import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import Testing

@Suite("Desktop app shell coordinator")
@MainActor
struct AppShellCoordinatorTests {
    private let largeVisibleFrame = CGRect(x: 0, y: 0, width: 2200, height: 1400)
    private let smallVisibleFrame = CGRect(x: 0, y: 0, width: 1000, height: 700)

    private func makeState(
        visibleFrame: CGRect? = nil,
        pickerService: MockWorkspacePickerService = MockWorkspacePickerService()
    ) -> DesktopShellState {
        let frame = visibleFrame ?? largeVisibleFrame
        return DesktopShellState(
            pickerService: pickerService,
            visibleFrameProvider: { frame }
        )
    }

    private func workspace(
        name: String = "MyWorkspace.sln",
        path: String = "/tmp/MyWorkspace.sln",
        kind: RecentWorkspace.Kind = .solution
    ) -> RecentWorkspace {
        RecentWorkspace(
            name: name,
            displayPath: (path as NSString).deletingLastPathComponent,
            fullPath: path,
            kind: kind,
            lastOpenedLabel: "Just now"
        )
    }

    // MARK: - Launch

    @Test("Cold launch starts on an empty Home screen with no Harbor sample data (#772, #779, #804, #811)")
    func coldLaunchStartsOnEmptyHome() {
        #expect(LaunchRequest.parse(arguments: ["Mink"]) == .empty)

        let state = makeState()
        state.launch(request: LaunchRequest.parse(arguments: ["Mink"]))

        #expect(state.surface == .home)
        #expect(state.homeViewModel.recents.isEmpty)
        #expect(state.homeViewModel.visibleWorkspaces.isEmpty)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.workbenchViewModel.branchName.isEmpty)
        #expect(state.workbenchViewModel.solutionTree.isEmpty)
        #expect(state.workbenchViewModel.fileTree.isEmpty)
        #expect(state.workbenchViewModel.documents.isEmpty)
        #expect(state.workbenchViewModel.openDocumentIds.isEmpty)
        #expect(!state.workbenchViewModel.hasOpenDocuments)
        #expect(state.workbenchViewModel.consoleLogs.isEmpty)
        #expect(state.activeWindowTitle == "Mink")
        #expect(state.desiredWindowSize == CGSize(width: 866, height: 540))
        #expect(state.commandAvailability.canCloseWorkspace == false)
        #expect(state.commandAvailability.canToggleSidebar == false)
    }

    @Test("Direct workspace launch resolves to Workbench and deduplicates repeated initial requests (#804)")
    func directWorkspaceLaunchOpensWorkbenchAndDeduplicates() {
        let request = LaunchRequest.parse(arguments: ["Mink", "/tmp/MyWorkspace.sln"])
        #expect(request == .workspace(path: "/tmp/MyWorkspace.sln"))

        let state = makeState()
        state.launch(request: request)

        #expect(state.surface == .workbench)
        #expect(state.homeViewModel.recents.isEmpty)
        #expect(state.workbenchViewModel.workspaceTitle == "MyWorkspace")
        #expect(state.workbenchViewModel.solutionTree.count == 1)
        #expect(state.workbenchViewModel.solutionTree.first?.name == "MyWorkspace")
        #expect(state.workbenchViewModel.solutionTree.first?.iconKind == .solution)
        #expect(state.workbenchViewModel.fileTree.count == 1)
        #expect(state.workbenchViewModel.openDocumentIds.isEmpty)
        #expect(state.workbenchViewModel.consoleLogs.isEmpty)
        #expect(!state.workbenchViewModel.solutionTree.containsHarborFixture)
        #expect(state.activeWindowTitle == "MyWorkspace — Mink")

        // A second identical initial launch must not reopen or reset the workspace.
        state.workbenchViewModel.workspaceTitle = "Edited in session"
        state.launch(request: request)

        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "Edited in session")
        #expect(state.workbenchViewModel.solutionTree.count == 1)
    }

    @Test("--demo-harbor populates Harbor recents on Home without leaking into normal launches (#811)")
    func demoHarborLaunchPopulatesHomeRecents() {
        let request = LaunchRequest.parse(arguments: ["Mink", "--demo-harbor"])
        #expect(request == .demoHarbor)

        let state = makeState()
        state.launch(request: request)

        #expect(state.surface == .home)
        #expect(state.homeViewModel.recents == RecentWorkspace.sampleHarborSet)

        // Repeated demo launch does not duplicate entries.
        state.launch(request: request)
        #expect(state.homeViewModel.recents.count == RecentWorkspace.sampleHarborSet.count)

        let normal = makeState()
        normal.launch(request: LaunchRequest.parse(arguments: ["Mink"]))
        #expect(normal.homeViewModel.recents.isEmpty)
    }

    // MARK: - Workspace transitions

    @Test("Opening a workspace from Home commits Workbench in one step and clamps window size (#808)")
    func openingWorkspaceCommitsWorkbenchAndResizesWindow() {
        let state = makeState(visibleFrame: largeVisibleFrame)
        let recent = workspace()
        state.homeViewModel.recents = [recent]
        state.homeViewModel.selectedWorkspaceID = recent.id

        state.homeViewModel.openWorkspace(id: recent.id)

        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "MyWorkspace")
        #expect(state.desiredWindowSize == CGSize(width: 1440, height: 1124))
        #expect(state.activeWindowTitle == "MyWorkspace — Mink")

        let small = makeState(visibleFrame: smallVisibleFrame)
        small.homeViewModel.recents = [recent]
        small.homeViewModel.openWorkspace(id: recent.id)

        #expect(small.surface == .workbench)
        #expect(small.desiredWindowSize == CGSize(width: 1000, height: 700))

        #expect(
            DesktopShellState.clampedWindowSize(for: .home, visibleFrame: largeVisibleFrame)
                == CGSize(width: 866, height: 540)
        )
        #expect(
            DesktopShellState.clampedWindowSize(for: .workbench, visibleFrame: largeVisibleFrame)
                == CGSize(width: 1440, height: 1124)
        )
        #expect(
            DesktopShellState.clampedWindowSize(for: .home, visibleFrame: smallVisibleFrame)
                == CGSize(width: 866, height: 540)
        )
        #expect(
            DesktopShellState.clampedWindowSize(
                for: .workbench,
                visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 500)
            ) == CGSize(width: 800, height: 500)
        )
    }

    @Test("Closing the last tab stays in Workbench, closeWorkspace resets to Home, reopening has no duplicates (#810)")
    func closingLastTabAndClosingWorkspace() throws {
        let state = makeState(visibleFrame: largeVisibleFrame)
        let recent = workspace()
        state.openWorkspace(recent)
        state.workbenchViewModel.openDocument("Order.cs")

        let activeID = try #require(state.workbenchViewModel.activeDocumentId)
        #expect(state.workbenchViewModel.hasOpenDocuments)

        // Closing the last tab keeps the Workbench surface on its empty canvas.
        state.workbenchViewModel.closeTab(activeID)
        #expect(state.surface == .workbench)
        #expect(!state.workbenchViewModel.hasOpenDocuments)
        #expect(state.workbenchViewModel.activeDocument == nil)
        #expect(state.workbenchViewModel.workspaceTitle == "MyWorkspace")

        // Workbench's close-workspace request returns cleanly to Home.
        state.workbenchViewModel.requestCloseWorkspace()
        #expect(state.surface == .home)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.workbenchViewModel.branchName.isEmpty)
        #expect(state.workbenchViewModel.targetName.isEmpty)
        #expect(state.workbenchViewModel.solutionTree.isEmpty)
        #expect(state.workbenchViewModel.fileTree.isEmpty)
        #expect(state.workbenchViewModel.documents.isEmpty)
        #expect(state.workbenchViewModel.openDocumentIds.isEmpty)
        #expect(state.workbenchViewModel.consoleLogs.isEmpty)
        #expect(!state.workbenchViewModel.bottomPanelVisible)
        #expect(!state.workbenchViewModel.hasOpenDocuments)
        #expect(state.desiredWindowSize == CGSize(width: 866, height: 540))
        #expect(state.activeWindowTitle == "Mink")

        // Open session state then close and reopen: no stale tabs, docs, logs, or duplicate nodes.
        state.openWorkspace(recent)
        state.workbenchViewModel.openDocument("Order.cs")
        state.workbenchViewModel.openDocument("Program.cs")
        state.closeWorkspace()
        #expect(state.surface == .home)

        state.openWorkspace(recent)
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.openDocumentIds.isEmpty)
        #expect(state.workbenchViewModel.documents.isEmpty)
        #expect(state.workbenchViewModel.consoleLogs.isEmpty)
        #expect(state.workbenchViewModel.solutionTree.count == 1)
        #expect(state.workbenchViewModel.fileTree.count == 1)
        #expect(!state.workbenchViewModel.solutionTree.containsHarborFixture)
    }

    @Test("Opening a real folder lists FileManager contents without fabricating Harbor data")
    func openingFolderLoadsRealListing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkShellFolderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Docs", isDirectory: true),
            withIntermediateDirectories: true
        )
        try "class Program {}\n".write(
            to: root.appendingPathComponent("Program.cs"),
            atomically: true,
            encoding: .utf8
        )

        let state = makeState(visibleFrame: largeVisibleFrame)
        state.openWorkspace(at: root.path, kind: .folder)

        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == root.lastPathComponent)
        let rootNode = try #require(state.workbenchViewModel.solutionTree.first)
        #expect(rootNode.name == root.lastPathComponent)
        #expect(rootNode.iconKind == .folderOpen)
        #expect(rootNode.children.map(\.name).sorted() == ["Docs", "Program.cs"])

        let programNode = try #require(rootNode.children.first { $0.name == "Program.cs" })
        let documentID = try #require(programNode.documentId)
        state.workbenchViewModel.selectNode(programNode.id)
        #expect(state.workbenchViewModel.activeDocumentId == documentID)
        #expect(state.workbenchViewModel.activeDocument?.fileName == "Program.cs")
    }
}

private extension Array where Element == WorkspaceTreeNode {
    var containsHarborFixture: Bool {
        contains { node in
            node.name.localizedCaseInsensitiveContains("Harbor") || node.children.containsHarborFixture
        }
    }
}
