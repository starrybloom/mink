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
        try "class BeforeOpen {}\n".write(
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
        try "class Program {}\n".write(
            to: root.appendingPathComponent("Program.cs"), atomically: true, encoding: .utf8
        )
        state.workbenchViewModel.selectNode(programNode.id)
        #expect(state.workbenchViewModel.activeDocumentId == documentID)
        #expect(state.workbenchViewModel.activeDocument?.fileName == "Program.cs")
        let programDoc = try #require(state.workbenchViewModel.activeDocument)
        #expect(!programDoc.codeLines.isEmpty)
        #expect(programDoc.codeLines.map(\.text) == ["class Program {}"])
        #expect(programDoc.breadcrumbs.map(\.title) == [root.lastPathComponent, "Program.cs"])
    }

    @Test("Opening a real folder loads nested directories, UTF-8 syntax-tokenized content, breadcrumbs, and git branch")
    func openingFolderLoadsNestedDirectoriesAndSourceContents() async throws {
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

        let vm = state.workbenchViewModel
        for id in ["file.Docs", "file.Docs/Nested"] {
            vm.setNodeExpanded(true, nodeId: id)
            while vm.isExplorerLoading { await Task.yield() }
        }
        let docsNode = try #require(vm.solutionTree[0].children.first { $0.name == "Docs" })
        #expect(docsNode.id == "file.Docs")
        let guideNode = try #require(docsNode.children.first { $0.name == "Guide.md" })
        #expect(guideNode.id == "file.Docs/Guide.md")
        let nestedNode = try #require(docsNode.children.first { $0.name == "Nested" })
        let deepNode = try #require(nestedNode.children.first { $0.name == "Deep.swift" })
        #expect(deepNode.id == "file.Docs/Nested/Deep.swift")

        #expect(state.workbenchViewModel.documents.isEmpty)

        // Verify Program.cs tokenized content and breadcrumbs
        let programNode = try #require(rootNode.children.first { $0.name == "Program.cs" })
        let programDocID = try #require(programNode.documentId)
        state.workbenchViewModel.openDocument(programDocID)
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
        state.workbenchViewModel.openDocument(guideDocID)
        let guideDoc = try #require(state.workbenchViewModel.documents[guideDocID])
        #expect(guideDoc.language == "Markdown")
        #expect(guideDoc.breadcrumbs.map(\.title) == [root.lastPathComponent, "Docs", "Guide.md"])
        #expect(guideDoc.codeLines.count == 2)
        #expect(guideDoc.codeLines[0].tokens.contains { $0.kind == .keyword && $0.text == "# Harbor Guide" })
        #expect(guideDoc.codeLines[1].tokens.contains { $0.kind == .string && $0.text == "`dotnet run`" })

        // Verify JSON and nested Swift documents
        let deepDocID = try #require(deepNode.documentId)
        state.workbenchViewModel.openDocument(deepDocID)
        let deepDoc = try #require(state.workbenchViewModel.documents[deepDocID])
        #expect(deepDoc.language == "Swift")
        #expect(deepDoc.breadcrumbs.map(\.title) == [root.lastPathComponent, "Docs", "Nested", "Deep.swift"])
        #expect(deepDoc.codeLines.flatMap(\.tokens).contains { $0.kind == .keyword && $0.text == "struct" })

        let jsonNode = try #require(rootNode.children.first { $0.name == "settings.json" })
        let jsonDocID = try #require(jsonNode.documentId)
        state.workbenchViewModel.openDocument(jsonDocID)
        let jsonDoc = try #require(state.workbenchViewModel.documents[jsonDocID])
        #expect(jsonDoc.language == "JSON")
        let jsonTokens = jsonDoc.codeLines.flatMap(\.tokens)
        #expect(jsonTokens.contains { $0.kind == .symbol && $0.text == "\"enabled\"" })
        #expect(jsonTokens.contains { $0.kind == .keyword && $0.text == "true" })
        #expect(jsonTokens.contains { $0.kind == .number && $0.text == "3" })

        // The Folders view lists the parent independently of declared membership.
        let solutionURL = root.appendingPathComponent("RealApp.sln")
        try "Microsoft Visual Studio Solution File, Format Version 12.00\n".write(
            to: solutionURL,
            atomically: true,
            encoding: .utf8
        )
        let solutionState = makeState(visibleFrame: largeVisibleFrame)
        solutionState.openWorkspace(at: solutionURL.path, kind: .solution)
        #expect(solutionState.surface == .workbench)
        #expect(solutionState.workbenchViewModel.workspaceTitle == "RealApp")
        #expect(solutionState.workbenchViewModel.branchName == "feature/disk-loader")
        #expect(solutionState.workbenchViewModel.solutionTree.first?.children.isEmpty == true)
        let slnRoot = try #require(solutionState.workbenchViewModel.fileTree.first)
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

    @Test("Review queue sequences quit save/don't-save and cancel preserves earlier saves (#800–#801)")
    func reviewQueueSequentialQuitAndCancel() {
        let state = makeState()
        state.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        state.workbenchViewModel.openDocument("Program.cs")
        state.workbenchViewModel.openDocument("Order.cs")
        state.workbenchViewModel.openDocument("OrderService.cs")
        state.workbenchViewModel.openDocument("Invoice.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "OrderService.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "Invoice.cs")
        state.workbenchViewModel.activateDocument("OrderService.cs")

        var quitCalls = 0
        state.onQuitConfirmed = { quitCalls += 1 }

        // Active document is reviewed first, then remaining dirty tabs in strip order.
        #expect(state.requestQuit() == false)
        #expect(state.pendingReviewDocumentIds == ["OrderService.cs", "Order.cs", "Invoice.cs"])
        #expect(
            state.activeTransition
                == .saveBeforeQuitting(
                    documentId: "OrderService.cs",
                    documentName: "OrderService.cs",
                    relativePath: "OrderService.cs",
                    remainingDirtyCount: 2,
                    workspaceName: "Harbor"
                )
        )

        state.confirmReviewSave()
        #expect(state.workbenchViewModel.documents["OrderService.cs"]?.isDirty == false)
        #expect(state.savedDocumentIds.contains("OrderService.cs"))
        #expect(state.pendingReviewDocumentIds == ["Order.cs", "Invoice.cs"])
        #expect(
            state.activeTransition
                == .saveBeforeQuitting(
                    documentId: "Order.cs",
                    documentName: "Order.cs",
                    relativePath: "Order.cs",
                    remainingDirtyCount: 1,
                    workspaceName: "Harbor"
                )
        )

        state.confirmReviewDontSave()
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == false)
        #expect(!state.savedDocumentIds.contains("Order.cs"))
        #expect(state.pendingReviewDocumentIds == ["Invoice.cs"])
        #expect(
            state.activeTransition
                == .saveBeforeQuitting(
                    documentId: "Invoice.cs",
                    documentName: "Invoice.cs",
                    relativePath: "Invoice.cs",
                    remainingDirtyCount: 0,
                    workspaceName: "Harbor"
                )
        )

        // Cancel aborts quit, keeps the earlier save, and leaves later dirty docs dirty.
        state.cancelReview()
        #expect(quitCalls == 0)
        #expect(!state.isReviewActive)
        #expect(state.activeTransition == nil)
        #expect(state.savedDocumentIds.contains("OrderService.cs"))
        #expect(state.workbenchViewModel.documents["OrderService.cs"]?.isDirty == false)
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == false)
        #expect(state.workbenchViewModel.documents["Invoice.cs"]?.isDirty == true)
        #expect(state.workbenchViewModel.documents["Invoice.cs"]?.id == "Invoice.cs")

        // Re-requesting quit starts a fresh review containing only remaining dirty docs.
        #expect(state.requestQuit() == false)
        #expect(state.pendingReviewDocumentIds == ["Invoice.cs"])
        state.confirmReviewDontSave()
        #expect(!state.isReviewActive)
        #expect(state.activeTransition == nil)
        #expect(quitCalls == 1)
        #expect(state.workbenchViewModel.documents["Invoice.cs"]?.isDirty == false)

        // With no dirty documents remaining, quit executes immediately.
        #expect(state.requestQuit() == true)
        #expect(quitCalls == 2)
    }

    @Test("Review queue handles close window, close workspace, and guarded workspace switches (#800–#801, #809–#810)")
    func reviewQueueWindowWorkspaceAndSwitch() {
        // Close window clean doc executes immediately.
        let cleanState = makeState()
        var closeCalls = 0
        cleanState.onRequestWindowClose = { closeCalls += 1 }
        cleanState.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        cleanState.workbenchViewModel.openDocument("Order.cs")
        #expect(cleanState.requestCloseWindow() == true)
        #expect(closeCalls == 1)

        // Dirty close window presents one dialog and advances on save.
        cleanState.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        #expect(cleanState.requestCloseWindow() == false)
        #expect(
            cleanState.activeTransition
                == .saveBeforeClosing(documentId: "Order.cs", documentName: "Order.cs")
        )
        #expect(closeCalls == 1)
        cleanState.confirmCloseDirtyTab()
        #expect(closeCalls == 2)
        #expect(!cleanState.isReviewActive)
        #expect(cleanState.workbenchViewModel.documents["Order.cs"]?.isDirty == false)

        // Close workspace guards dirty tabs; cancel preserves workspace and edits.
        let workspaceState = makeState()
        workspaceState.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        workspaceState.workbenchViewModel.openDocument("Order.cs")
        workspaceState.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        workspaceState.workbenchViewModel.requestCloseWorkspace()
        #expect(
            workspaceState.activeTransition
                == .saveBeforeClosing(documentId: "Order.cs", documentName: "Order.cs")
        )
        workspaceState.cancelReview()
        #expect(workspaceState.surface == .workbench)
        #expect(workspaceState.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(workspaceState.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        #expect(workspaceState.requestCloseWorkspace() == false)
        workspaceState.confirmReviewSave()
        #expect(workspaceState.surface == .home)
        #expect(workspaceState.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(workspaceState.workbenchViewModel.openDocumentIds.isEmpty)
        #expect(!workspaceState.isReviewActive)
        #expect(workspaceState.savedDocumentIds.isEmpty)

        // Switch workspace guards dirty tabs (#809): cancel keeps Harbor + dirty edits.
        let switchState = makeState()
        switchState.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        switchState.workbenchViewModel.openDocument("Order.cs")
        switchState.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        #expect(
            switchState.requestSwitchWorkspace(to: "/tmp/Atlas.sln", kind: .solution) == false
        )
        #expect(
            switchState.activeTransition
                == .saveBeforeClosing(documentId: "Order.cs", documentName: "Order.cs")
        )
        switchState.cancelReview()
        #expect(switchState.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(switchState.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        #expect(
            switchState.requestSwitchWorkspace(to: "/tmp/Atlas.sln", kind: .solution) == false
        )
        switchState.confirmReviewSave()
        #expect(switchState.surface == .workbench)
        #expect(switchState.workbenchViewModel.workspaceTitle == "Atlas")
        #expect(switchState.workbenchViewModel.openDocumentIds.isEmpty)
    }

    @Test("Open project/solution picker from dirty Workbench uses the switch review (#809)")
    func pickerSwitchFromDirtyWorkbench() async {
        let picker = MockWorkspacePickerService(result: URL(fileURLWithPath: "/tmp/Switched.sln"))
        let stateWithAccess = DesktopShellState(
            pickerService: picker,
            visibleFrameProvider: { self.largeVisibleFrame },
            fileAccessChecker: { _ in .accessible }
        )
        stateWithAccess.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        stateWithAccess.workbenchViewModel.openDocument("Order.cs")
        stateWithAccess.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")

        await stateWithAccess.openProjectOrSolution()
        #expect(stateWithAccess.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(
            stateWithAccess.activeTransition
                == .saveBeforeClosing(documentId: "Order.cs", documentName: "Order.cs")
        )
        #expect(stateWithAccess.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        stateWithAccess.cancelReview()
        #expect(stateWithAccess.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(stateWithAccess.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        await stateWithAccess.openProjectOrSolution()
        stateWithAccess.confirmReviewSave()
        #expect(stateWithAccess.workbenchViewModel.workspaceTitle == "Switched")
    }

    @Test("Save actions clear dirty state and invoke callbacks, including during review")
    func saveActiveDocumentActions() {
        let state = makeState()
        state.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        #expect(!state.saveActiveDocument())
        #expect(!state.saveActiveDocumentAs())

        state.workbenchViewModel.openDocument("Order.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        var savedIDs: [String] = []
        var savedAsIDs: [String] = []
        state.onSaveDocument = { savedIDs.append($0.id) }
        state.onSaveDocumentAs = { savedAsIDs.append($0.id) }

        #expect(state.saveActiveDocument())
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == false)
        #expect(savedIDs == ["Order.cs"])
        #expect(state.savedDocumentIds.contains("Order.cs"))

        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        #expect(state.saveActiveDocumentAs())
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == false)
        #expect(savedAsIDs == ["Order.cs"])

        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        #expect(state.requestQuit() == false)
        #expect(state.saveActiveDocument())
        #expect(!state.isReviewActive)
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == false)
        #expect(savedIDs == ["Order.cs", "Order.cs"])

        // A blocking opening transition prevents starting a review.
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        state.beginOpeningWorkspace(name: "Atlas.sln", path: "/tmp/Atlas.sln", kind: .solution)
        #expect(state.requestQuit() == false)
        #expect(!state.isReviewActive)
    }

    @Test("Home clear-history confirmation does not block an independent window's review (#801)")
    func independentWindowReviewQueues() {
        let homeState = makeState()
        let homeRecent = workspace()
        homeState.homeViewModel.recents = [homeRecent]
        homeState.homeViewModel.requestClearRecentHistory()
        #expect(homeState.homeViewModel.isClearHistoryConfirmationOpen)

        // A second standalone/workspace window with no dirty docs quits immediately.
        let workbenchState = makeState()
        var quitCalls = 0
        workbenchState.onQuitConfirmed = { quitCalls += 1 }
        workbenchState.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        workbenchState.workbenchViewModel.openDocument("Order.cs")
        #expect(workbenchState.requestQuit() == true)
        #expect(quitCalls == 1)

        // With dirty docs, quit review is still independent of Home's dialog.
        workbenchState.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        #expect(workbenchState.requestQuit() == false)
        #expect(workbenchState.activeTransition == .saveBeforeQuitting(
            documentId: "Order.cs",
            documentName: "Order.cs",
            relativePath: "Order.cs",
            remainingDirtyCount: 0,
            workspaceName: "Harbor"
        ))
        #expect(homeState.homeViewModel.isClearHistoryConfirmationOpen)
        #expect(homeState.surface == .home)
        workbenchState.confirmReviewSave()
        #expect(quitCalls == 2)
        #expect(homeState.homeViewModel.isClearHistoryConfirmationOpen)
    }

    @Test("LaunchRequest routes existing standalone files directly and recovers unreadable workspaces (#804, #808)")
    func launchRoutingStandaloneAndRecovery() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkLaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceFile = root.appendingPathComponent("Note.cs")
        try "public class Note {}\n".write(to: sourceFile, atomically: true, encoding: .utf8)
        let solutionFile = root.appendingPathComponent("App.sln")
        try "Microsoft Visual Studio Solution File, Format Version 12.00\n".write(
            to: solutionFile,
            atomically: true,
            encoding: .utf8
        )
        let missingFile = root.appendingPathComponent("Missing.cs")

        #expect(
            LaunchRequest.parse(arguments: ["Mink", sourceFile.path])
                == .standaloneFile(path: sourceFile.path)
        )
        #expect(
            LaunchRequest.parse(arguments: ["Mink", solutionFile.path])
                == .workspace(path: solutionFile.path)
        )
        #expect(
            LaunchRequest.parse(arguments: ["Mink", root.path])
                == .workspace(path: root.path)
        )
        #expect(
            LaunchRequest.parse(arguments: ["Mink", missingFile.path])
                == .workspace(path: missingFile.path)
        )

        // Direct standalone launch lands on Workbench with editor focus and no Harbor data.
        let standaloneState = makeState()
        standaloneState.launch(request: LaunchRequest.parse(arguments: ["Mink", sourceFile.path]))
        #expect(standaloneState.surface == .workbench)
        #expect(standaloneState.workbenchViewModel.windowMode == .standalone)
        #expect(standaloneState.workbenchViewModel.activeDocument?.fileName == "Note.cs")
        #expect(standaloneState.workbenchViewModel.activeDocument?.codeLines.first?.text == "public class Note {}")
        #expect(standaloneState.workbenchViewModel.focusedRegion == .editor)
        #expect(standaloneState.workbenchViewModel.solutionTree.isEmpty)
        #expect(standaloneState.homeViewModel.recents.isEmpty)
        #expect(standaloneState.activeWindowTitle == "Note.cs — Mink")

        // Unreadable initial workspaces route to one recovery surface with no sample leakage.
        let statuses: [(FileAccessStatus, String, String)] = [
            (.volumeOffline, "Drive offline", "/Volumes/Offline/Atlas.sln"),
            (.permissionDenied, "No access", "/private/Secret/Atlas.sln"),
            (.missing, "Missing", "/tmp/MinkMissing-\(UUID().uuidString)"),
        ]
        for (status, badge, path) in statuses {
            let state = DesktopShellState(
                pickerService: MockWorkspacePickerService(),
                visibleFrameProvider: { self.largeVisibleFrame },
                fileAccessChecker: { _ in status }
            )
            state.launch(request: .workspace(path: path))

            #expect(state.surface == .home)
            #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
            #expect(state.workbenchViewModel.documents.isEmpty)
            #expect(state.workbenchViewModel.solutionTree.isEmpty)
            #expect(state.homeViewModel.recents.count == 1)
            #expect(state.homeViewModel.recents.first?.availability.badgeTitle == badge)
            #expect(state.homeViewModel.selectedWorkspaceID == state.homeViewModel.recents.first?.id)
            #expect(state.fileAccessFailure?.status == status)
            let labels = state.homeViewModel.recents.map(\.accessibilityLabel)
            #expect(!labels.contains { $0.localizedCaseInsensitiveContains("Harbor") })
        }
    }

    @Test("WorkspaceOpeningSession supports unknown totals and cancel/supersede ignore stale callbacks (#805–#806)")
    func workspaceOpeningSessionOptionalTotalsAndStaleCallbacks() {
        let unknown = DesktopShellState.WorkspaceOpeningSession(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Atlas.sln"
        )
        #expect(unknown.totalProjects == nil)
        #expect(unknown.completedProjects == 0)

        let unknownProgress = DesktopShellState.WorkspaceOpeningSession(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Atlas.sln",
            completedProjects: 3
        )
        #expect(unknownProgress.totalProjects == nil)
        #expect(unknownProgress.completedProjects == 3)

        let bounded = DesktopShellState.WorkspaceOpeningSession(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Atlas.sln",
            completedProjects: 12,
            totalProjects: 8
        )
        #expect(bounded.totalProjects == 8)
        #expect(bounded.completedProjects == 8)

        let state = makeState()
        state.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        #expect(state.workbenchViewModel.focusedRegion == .sidebar)
        state.workbenchViewModel.openDocument("Order.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")

        let firstOp = state.beginOpeningWorkspace(
            name: "Atlas.sln",
            path: "/tmp/Atlas.sln",
            kind: .solution
        )
        #expect(state.workspaceOpeningSession?.totalProjects == nil)
        state.updateOpeningProgress(completedProjects: 4, operationId: firstOp)
        #expect(state.workspaceOpeningSession?.completedProjects == 4)
        #expect(
            state.activeTransition
                == .openingWorkspace(
                    operationId: firstOp,
                    targetName: "Atlas.sln",
                    completedProjects: 4,
                    totalProjects: 0,
                    statusText: "Checking access"
                )
        )

        // Cancel then retry produces a fresh operation id and ignores stale callbacks.
        state.cancelOpeningWorkspace()
        let retryOp = state.beginOpeningWorkspace(
            name: "Atlas.sln",
            path: "/tmp/Atlas.sln",
            kind: .solution,
            totalProjects: 8,
            completedProjects: 2
        )
        #expect(retryOp != firstOp)
        #expect(state.completeOpeningWorkspace(operationId: firstOp) == false)
        state.handleWorkspaceOpenFailure(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Atlas.sln",
            targetKind: .solution,
            operationId: firstOp
        )
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.focusedRegion == .sidebar)

        // Superseding A with B ignores stale completion/failure from A.
        let supersededOp = state.supersedeOpeningWorkspace(
            name: "Beacon.sln",
            path: "/tmp/Beacon.sln",
            kind: .solution,
            totalProjects: 4
        )
        #expect(supersededOp != retryOp)
        state.updateOpeningProgress(completedProjects: 3, operationId: retryOp)
        #expect(state.workspaceOpeningSession?.completedProjects == 0)
        #expect(state.completeOpeningWorkspace(operationId: retryOp) == false)
        state.handleWorkspaceOpenFailure(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Atlas.sln",
            targetKind: .solution,
            reason: .permissionDenied,
            operationId: retryOp
        )
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.workspaceOpeningSession?.targetName == "Beacon.sln")
        #expect(state.completeOpeningWorkspace(operationId: supersededOp) == true)
        #expect(state.workbenchViewModel.workspaceTitle == "Beacon")
        #expect(state.workbenchViewModel.focusedRegion == .sidebar)
    }

    @Test("Cancelling an opening from Home restores search query and selected row (#806)")
    func cancelOpeningFromHomeRestoresHomeState() {
        let state = makeState()
        let alpha = workspace(name: "Alpha.sln", path: "/tmp/Alpha.sln")
        let beta = workspace(name: "Beta.sln", path: "/tmp/Beta.sln")
        state.homeViewModel.recents = [alpha, beta]
        state.homeViewModel.searchQuery = "Beta"
        state.homeViewModel.selectedWorkspaceID = beta.id

        state.beginOpeningWorkspace(
            name: "Atlas.sln",
            path: "/tmp/Atlas.sln",
            kind: .solution,
            totalProjects: 8
        )
        // Simulate intervening Home filtering/selection changes while opening.
        state.homeViewModel.searchQuery = ""
        state.homeViewModel.selectedWorkspaceID = alpha.id

        state.cancelOpeningWorkspace()
        #expect(state.surface == .home)
        #expect(state.homeViewModel.searchQuery == "Beta")
        #expect(state.homeViewModel.selectedWorkspaceID == beta.id)
        #expect(state.homeViewModel.recents.map(\.id) == [alpha.id, beta.id])
    }

    @Test("Opening an empty workspace focuses the sidebar and direct close resets all session state (#808, #810)")
    func emptyWorkspaceFocusAndCleanCloseReset() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkEmpty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let state = makeState()
        state.openWorkspace(at: root.path, kind: .folder)
        #expect(state.surface == .workbench)
        #expect(!state.workbenchViewModel.hasOpenDocuments)
        #expect(state.workbenchViewModel.focusedRegion == .sidebar)

        // Populate many surfaces with state that must not leak back to Home.
        state.workbenchViewModel.isInspectorVisible = true
        state.workbenchViewModel.setInspectorWidth(336)
        state.workbenchViewModel.isSidebarVisible = false
        state.workbenchViewModel.bottomPanelVisible = true
        state.workbenchViewModel.activeBottomPanelTab = .build
        state.workbenchViewModel.outputLines = ["line"]
        state.workbenchViewModel.issues = WorkbenchDiagnostic.harborSample
        state.workbenchViewModel.selectedIssueId = WorkbenchDiagnostic.harborSample.first?.id
        state.workbenchViewModel.appZoomPercent = 140
        state.workbenchViewModel.editorZoomPercent = 130
        state.workbenchViewModel.runState = .running
        state.workbenchViewModel.isRunAvailable = false
        state.workbenchViewModel.runUnavailableReason = "Unavailable"
        state.workbenchViewModel.showsEditorCaret = true

        state.closeWorkspace()
        #expect(state.surface == .home)
        #expect(state.activeWindowTitle == "Mink")
        #expect(state.desiredWindowSize == CGSize(width: 866, height: 540))
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.workbenchViewModel.branchName.isEmpty)
        #expect(state.workbenchViewModel.openDocumentIds.isEmpty)
        #expect(state.workbenchViewModel.documents.isEmpty)
        #expect(state.workbenchViewModel.solutionTree.isEmpty)
        #expect(state.workbenchViewModel.fileTree.isEmpty)
        #expect(!state.workbenchViewModel.isInspectorVisible)
        #expect(state.workbenchViewModel.isSidebarVisible)
        #expect(state.workbenchViewModel.propertiesModel.inspectorWidth == WorkbenchPropertiesModel.defaultWidth)
        #expect(!state.workbenchViewModel.bottomPanelVisible)
        #expect(state.workbenchViewModel.activeBottomPanelTab == .debugConsole)
        #expect(state.workbenchViewModel.outputLines.isEmpty)
        #expect(state.workbenchViewModel.issues.isEmpty)
        #expect(state.workbenchViewModel.selectedIssueId == nil)
        #expect(state.workbenchViewModel.appZoomPercent == 100)
        #expect(state.workbenchViewModel.editorZoomPercent == 100)
        #expect(state.workbenchViewModel.runState == .ready)
        #expect(state.workbenchViewModel.isRunAvailable)
        #expect(state.workbenchViewModel.runUnavailableReason == nil)
        #expect(!state.workbenchViewModel.showsEditorCaret)
        #expect(state.activeTransition == nil)
        #expect(!state.isReviewActive)
        #expect(state.commandAvailability == ShellCommandAvailability.make(
            surface: .home,
            workbench: state.workbenchViewModel
        ))
    }

    @Test("WorkspaceOpenFailure carries distinct failure reasons and preserves current workspace (#807)")
    func workspaceOpenFailureReasons() async {
        let picker = MockWorkspacePickerService(result: nil)
        let state = makeState(pickerService: picker)
        state.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        state.workbenchViewModel.openDocument("Order.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")

        let op = state.beginOpeningWorkspace(
            name: "Atlas.sln",
            path: "/tmp/Atlas.sln",
            kind: .solution,
            totalProjects: 8
        )
        state.handleWorkspaceOpenFailure(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Atlas.sln",
            targetKind: .solution,
            reason: .volumeOffline,
            operationId: op
        )
        #expect(state.workspaceOpenFailure?.reason == .volumeOffline)
        #expect(state.workspaceOpenFailure?.currentWorkspaceName == "Harbor.sln")
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        // Locate rejection due to permission preserves failure with distinct reason.
        let deniedURL = URL(fileURLWithPath: "/private/Other/Atlas.sln")
        picker.result = deniedURL
        let deniedState = DesktopShellState(
            pickerService: picker,
            visibleFrameProvider: { self.largeVisibleFrame },
            fileAccessChecker: { _ in .permissionDenied }
        )
        deniedState.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        deniedState.workbenchViewModel.openDocument("Order.cs")
        deniedState.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        let deniedOp = deniedState.beginOpeningWorkspace(
            name: "Atlas.sln",
            path: "/tmp/Atlas.sln",
            kind: .solution
        )
        deniedState.handleWorkspaceOpenFailure(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Atlas.sln",
            targetKind: .solution,
            operationId: deniedOp
        )
        await deniedState.locateFailedWorkspace()
        #expect(deniedState.workspaceOpenFailure?.reason == .permissionDenied)
        #expect(deniedState.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(deniedState.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        // Stale failure after cancel is ignored entirely.
        let staleState = makeState()
        staleState.openWorkspace(at: "/tmp/Harbor.sln", kind: .solution)
        let staleOp = staleState.beginOpeningWorkspace(
            name: "Atlas.sln",
            path: "/tmp/Atlas.sln",
            kind: .solution
        )
        staleState.cancelOpeningWorkspace()
        staleState.handleWorkspaceOpenFailure(
            targetName: "Atlas.sln",
            targetPath: "/tmp/Atlas.sln",
            targetKind: .solution,
            operationId: staleOp
        )
        #expect(staleState.workspaceOpenFailure == nil)
        #expect(staleState.activeTransition == nil)
    }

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
