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
        let programDoc = try #require(state.workbenchViewModel.activeDocument)
        #expect(!programDoc.codeLines.isEmpty)
        #expect(programDoc.codeLines.map(\.text) == ["class Program {}"])
        #expect(programDoc.breadcrumbs.map(\.title) == [root.lastPathComponent, "Program.cs"])
    }

    @Test("Opening a real folder loads nested directories, UTF-8 syntax-tokenized content, breadcrumbs, and git branch")
    func openingFolderLoadsNestedDirectoriesAndSourceContents() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkShellNestedTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Fake git repo metadata at workspace root
        let gitDir = root.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feature/disk-loader\n".write(
            to: gitDir.appendingPathComponent("HEAD"),
            atomically: true,
            encoding: .utf8
        )

        // Ignored build/dependency directories
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try "ignored".write(to: binDir.appendingPathComponent("App.dll"), atomically: true, encoding: .utf8)

        let docsDir = root.appendingPathComponent("Docs", isDirectory: true)
        let nestedDir = docsDir.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let programSource = """
        // Entry point
        public class Program
        {
            public static void Main()
            {
                var count = 42;
                var name = "Mink";
            }
        }
        """
        try programSource.write(
            to: root.appendingPathComponent("Program.cs"),
            atomically: true,
            encoding: .utf8
        )
        try "# Harbor Guide\nUse `dotnet run` to start.\n".write(
            to: docsDir.appendingPathComponent("Guide.md"),
            atomically: true,
            encoding: .utf8
        )
        try "struct Deep {\n    let value = 7\n}\n".write(
            to: nestedDir.appendingPathComponent("Deep.swift"),
            atomically: true,
            encoding: .utf8
        )
        try "{\"enabled\": true, \"retries\": 3}\n".write(
            to: root.appendingPathComponent("settings.json"),
            atomically: true,
            encoding: .utf8
        )

        let state = makeState(visibleFrame: largeVisibleFrame)
        state.openWorkspace(at: root.path, kind: .folder)

        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.branchName == "feature/disk-loader")

        let rootNode = try #require(state.workbenchViewModel.solutionTree.first)
        #expect(!rootNode.children.contains { $0.name == ".git" || $0.name == "bin" })

        let docsNode = try #require(rootNode.children.first { $0.name == "Docs" })
        #expect(docsNode.id == "file.Docs")
        let guideNode = try #require(docsNode.children.first { $0.name == "Guide.md" })
        #expect(guideNode.id == "file.Docs/Guide.md")
        let nestedNode = try #require(docsNode.children.first { $0.name == "Nested" })
        let deepNode = try #require(nestedNode.children.first { $0.name == "Deep.swift" })
        #expect(deepNode.id == "file.Docs/Nested/Deep.swift")

        // Verify Program.cs tokenized content and breadcrumbs
        let programNode = try #require(rootNode.children.first { $0.name == "Program.cs" })
        let programDocID = try #require(programNode.documentId)
        let programDoc = try #require(state.workbenchViewModel.documents[programDocID])
        #expect(programDoc.language == "C#")
        #expect(programDoc.sdkLabel == ".NET 9.0")
        #expect(programDoc.breadcrumbs.map(\.title) == [root.lastPathComponent, "Program.cs"])
        #expect(programDoc.codeLines.count == 9)
        #expect(programDoc.codeLines.first?.text == "// Entry point")
        let allProgramTokens = programDoc.codeLines.flatMap(\.tokens)
        #expect(allProgramTokens.contains { $0.kind == .comment && $0.text == "// Entry point" })
        #expect(allProgramTokens.contains { $0.kind == .keyword && $0.text == "public" })
        #expect(allProgramTokens.contains { $0.kind == .type && $0.text == "Program" })
        #expect(allProgramTokens.contains { $0.kind == .number && $0.text == "42" })
        #expect(allProgramTokens.contains { $0.kind == .string && $0.text == "\"Mink\"" })

        // Verify nested Docs/Guide.md content and breadcrumbs
        let guideDocID = try #require(guideNode.documentId)
        let guideDoc = try #require(state.workbenchViewModel.documents[guideDocID])
        #expect(guideDoc.language == "Markdown")
        #expect(guideDoc.breadcrumbs.map(\.title) == [root.lastPathComponent, "Docs", "Guide.md"])
        #expect(guideDoc.codeLines.count == 2)
        #expect(guideDoc.codeLines[0].tokens.contains { $0.kind == .keyword && $0.text == "# Harbor Guide" })
        #expect(guideDoc.codeLines[1].tokens.contains { $0.kind == .string && $0.text == "`dotnet run`" })

        // Verify JSON and nested Swift documents
        let deepDocID = try #require(deepNode.documentId)
        let deepDoc = try #require(state.workbenchViewModel.documents[deepDocID])
        #expect(deepDoc.language == "Swift")
        #expect(deepDoc.breadcrumbs.map(\.title) == [root.lastPathComponent, "Docs", "Nested", "Deep.swift"])
        #expect(deepDoc.codeLines.flatMap(\.tokens).contains { $0.kind == .keyword && $0.text == "struct" })

        let jsonNode = try #require(rootNode.children.first { $0.name == "settings.json" })
        let jsonDocID = try #require(jsonNode.documentId)
        let jsonDoc = try #require(state.workbenchViewModel.documents[jsonDocID])
        #expect(jsonDoc.language == "JSON")
        let jsonTokens = jsonDoc.codeLines.flatMap(\.tokens)
        #expect(jsonTokens.contains { $0.kind == .symbol && $0.text == "\"enabled\"" })
        #expect(jsonTokens.contains { $0.kind == .keyword && $0.text == "true" })
        #expect(jsonTokens.contains { $0.kind == .number && $0.text == "3" })

        // Opening an existing .sln file on disk enumerates its parent directory.
        let solutionURL = root.appendingPathComponent("RealApp.sln")
        try "Microsoft Visual Studio Solution File\n".write(
            to: solutionURL,
            atomically: true,
            encoding: .utf8
        )
        let solutionState = makeState(visibleFrame: largeVisibleFrame)
        solutionState.openWorkspace(at: solutionURL.path, kind: .solution)
        #expect(solutionState.surface == .workbench)
        #expect(solutionState.workbenchViewModel.workspaceTitle == "RealApp")
        #expect(solutionState.workbenchViewModel.branchName == "feature/disk-loader")
        let slnRoot = try #require(solutionState.workbenchViewModel.solutionTree.first)
        #expect(slnRoot.children.contains { $0.name == "Program.cs" })
        #expect(slnRoot.children.contains { $0.name == "Docs" })
    }

    @Test("--demo-harbor opening Harbor.sln hydrates the designed Harbor Workbench while normal launches never leak Harbor fixtures")
    func demoHarborOpensDesignedHarborWorkbenchWithoutLeaking() throws {
        let demoState = makeState(visibleFrame: largeVisibleFrame)
        demoState.launch(request: .demoHarbor)

        let harborRecent = try #require(
            demoState.homeViewModel.recents.first { $0.fullPath == "~/Developer/Harbor/Harbor.sln" }
        )
        demoState.homeViewModel.openWorkspace(id: harborRecent.id)

        #expect(demoState.surface == .workbench)
        #expect(demoState.workbenchViewModel.workspaceTitle == SampleHarborWorkspace.workspaceTitle)
        #expect(demoState.workbenchViewModel.branchName == SampleHarborWorkspace.branchName)
        #expect(demoState.workbenchViewModel.targetName == SampleHarborWorkspace.targetName)
        #expect(demoState.workbenchViewModel.destinationName == SampleHarborWorkspace.destinationName)
        #expect(demoState.workbenchViewModel.activeDocumentId == "OrderService.cs")
        #expect(demoState.workbenchViewModel.activeDocument?.fileName == "OrderService.cs")
        #expect(!(demoState.workbenchViewModel.activeDocument?.codeLines.isEmpty ?? true))
        #expect(
            demoState.workbenchViewModel.openDocumentIds
                == ["Program.cs", "OrderService.cs", "Order.cs", "OrdersController.cs"]
        )
        #expect(
            demoState.workbenchViewModel.selectedNodeId(for: .solutionView)
                == SampleHarborWorkspace.orderServiceSolutionNodeID
        )
        #expect(
            demoState.workbenchViewModel.selectedNodeId(for: .fileView)
                == SampleHarborWorkspace.orderServiceFileNodeID
        )
        #expect(demoState.workbenchViewModel.consoleLogs == SampleHarborWorkspace.consoleLogs)
        #expect(demoState.workbenchViewModel.bottomPanelVisible)
        #expect(demoState.workbenchViewModel.runState == .paused)
        #expect(demoState.workbenchViewModel.hoveredRightRailTab == nil)

        // Normal cold launch stays completely free of Harbor fixtures, even if a
        // recent entry happens to share the Harbor path.
        let normalState = makeState(visibleFrame: largeVisibleFrame)
        normalState.launch(request: .empty)
        #expect(normalState.homeViewModel.recents.isEmpty)
        #expect(normalState.workbenchViewModel.documents.isEmpty)
        #expect(normalState.workbenchViewModel.consoleLogs.isEmpty)

        normalState.openWorkspace(harborRecent)
        #expect(normalState.surface == .workbench)
        #expect(normalState.workbenchViewModel.openDocumentIds.isEmpty)
        #expect(normalState.workbenchViewModel.documents.isEmpty)
        #expect(normalState.workbenchViewModel.consoleLogs.isEmpty)
        #expect(normalState.workbenchViewModel.branchName.isEmpty)
    }

    // MARK: - Home #780/#782 & Window Modes

    @Test("Home New File, Open File, Retry History, and Empty Workspace transitions wire cleanly (#775, #780, #782)")
    func homeFileActionsRetryHistoryAndWindowModes() async throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("Standalone-\(UUID().uuidString).cs")
        try "public record Invoice(decimal Total);\n".write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let picker = MockWorkspacePickerService(result: tempFile)
        let state = makeState(pickerService: picker)

        // #782 Retry history transitions from unavailable back to loaded
        state.homeViewModel.historyState = .unavailable(message: "Disk read failed")
        state.homeViewModel.retryLoadHistory()
        #expect(state.homeViewModel.historyState == .loaded)

        // #780 New File from Home opens standalone Untitled.cs without a solution tree
        state.homeViewModel.perform(.newFile)
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.windowMode == .standalone)
        #expect(state.workbenchViewModel.activeDocument?.fileName == "Untitled.cs")
        #expect(state.workbenchViewModel.solutionTree.isEmpty)
        #expect(state.activeWindowTitle == "Untitled.cs — Mink")

        // #780 Open File opens a single disk file in standalone mode
        state.closeWorkspace()
        await state.openFile()
        #expect(picker.requests.map(\.kind) == [.file])
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.windowMode == .standalone)
        #expect(state.workbenchViewModel.activeDocument?.fileName == tempFile.lastPathComponent)
        #expect(state.workbenchViewModel.activeDocument?.codeLines.first?.text == "public record Invoice(decimal Total);")

        // Empty workspace mode clears solution tree & opens targetless window
        state.openEmptyWorkspace()
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.windowMode == .emptyWorkspace)
        #expect(state.workbenchViewModel.solutionTree.isEmpty)
        #expect(!state.workbenchViewModel.hasOpenDocuments)
    }

    // MARK: - Domain 14 Workspace Transition State Machine

    @Test("Opening workspace progress cancel, supersede, and failure preserve current workspace and dirty edits (#805–807, #809)")
    func workspaceOpeningCancelSupersedeAndFailurePreserveCurrentWorkspace() async throws {
        let picker = MockWorkspacePickerService(result: nil)
        let state = makeState(pickerService: picker)
        state.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        state.workbenchViewModel.openDocument("Order.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")

        // Begin opening Atlas.sln (3 of 8): Harbor stays open and dirty edits remain intact
        let firstOp = state.beginOpeningWorkspace(
            name: "Atlas.sln",
            path: "/tmp/Atlas.sln",
            kind: .solution,
            totalProjects: 8,
            completedProjects: 0
        )
        state.updateOpeningProgress(completedProjects: 3, operationId: firstOp)
        #expect(
            state.activeTransition
                == .openingWorkspace(
                    operationId: firstOp,
                    targetName: "Atlas.sln",
                    completedProjects: 3,
                    totalProjects: 8
                )
        )
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        // Cancel leaves Harbor open and ignores stale completion
        state.cancelOpeningWorkspace()
        #expect(state.activeTransition == nil)
        #expect(state.completeOpeningWorkspace(operationId: firstOp) == false)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        // Supersede ignores stale progress/completion from earlier operation
        let secondOp = state.beginOpeningWorkspace(name: "Atlas.sln", path: "/tmp/Atlas.sln", kind: .solution, totalProjects: 8)
        let thirdOp = state.supersedeOpeningWorkspace(name: "Beacon.sln", path: "/tmp/Beacon.sln", kind: .solution, totalProjects: 4)
        state.updateOpeningProgress(completedProjects: 7, operationId: secondOp)
        #expect(state.workspaceOpeningSession?.targetName == "Beacon.sln")
        #expect(state.workspaceOpeningSession?.completedProjects == 0)
        #expect(state.completeOpeningWorkspace(operationId: secondOp) == false)

        // Failure preserves Harbor and dirty edits
        state.handleWorkspaceOpenFailure(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Missing/Atlas.sln",
            targetKind: .solution,
            operationId: thirdOp
        )
        #expect(
            state.activeTransition
                == .workspaceUnavailable(
                    targetName: "Atlas.sln",
                    targetPath: "/tmp/Missing/Atlas.sln",
                    currentWorkspaceName: "Harbor.sln"
                )
        )
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        // Cancelling Locate keeps failure alert and Harbor intact
        await state.locateFailedWorkspace()
        #expect(picker.requests.last?.kind == .locate(expectedKind: .solution))
        #expect(state.workspaceOpenFailure != nil)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")

        // Stay in Harbor dismisses failure alert and keeps Harbor intact
        state.stayInCurrentWorkspace()
        #expect(state.activeTransition == nil)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        // Dirty active tab close via Cmd+W intercepts instead of closing immediately
        state.closeActiveTabOrWindow()
        #expect(
            state.activeTransition
                == .saveBeforeClosing(documentId: "Order.cs", documentName: "Order.cs")
        )
        #expect(state.workbenchViewModel.openDocumentIds.contains("Order.cs"))
        state.confirmCloseDirtyTab()
        #expect(!state.workbenchViewModel.openDocumentIds.contains("Order.cs"))
        #expect(state.activeTransition == nil)
    }
}

private extension Array where Element == WorkspaceTreeNode {
    var containsHarborFixture: Bool {
        contains { node in
            node.name.localizedCaseInsensitiveContains("Harbor") || node.children.containsHarborFixture
        }
    }
}
