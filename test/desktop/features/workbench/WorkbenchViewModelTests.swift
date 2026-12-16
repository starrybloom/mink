import Foundation
import MinkDesignSystem
import MinkFeatures
import Testing

@Suite("Workbench view model")
@MainActor
struct WorkbenchViewModelTests {
    // MARK: - Sidebar

    @Test("Sidebar toggle preserves preferred width and tree selection (#776)")
    func sidebarTogglePreservesWidthAndSelection() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        vm.setSidebarWidth(320)
        #expect(vm.preferredSidebarWidth == 320)

        let selection = vm.selectedNodeId(for: .solutionView)
        #expect(selection == SampleHarborWorkspace.orderServiceSolutionNodeID)

        vm.toggleSidebar()
        #expect(vm.isSidebarVisible == false)
        #expect(vm.preferredSidebarWidth == 320)

        vm.toggleSidebar()
        #expect(vm.isSidebarVisible)
        #expect(vm.preferredSidebarWidth == 320)
        #expect(vm.selectedNodeId(for: .solutionView) == selection)

        // Width clamps to the supported range.
        vm.setSidebarWidth(10)
        #expect(vm.preferredSidebarWidth == WorkbenchViewModel.sidebarMinimumWidth)
        vm.setSidebarWidth(10_000)
        #expect(vm.preferredSidebarWidth == WorkbenchViewModel.sidebarMaximumWidth)
    }

    // MARK: - Explorer modes

    @Test("Switching Solution View and File View preserves each mode's expansion and selection (#794)")
    func explorerModeSwitchingPreservesModeState() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        #expect(vm.explorerMode == .solutionView)

        // Collapse Controllers in Solution View, which does not contain the selected file.
        let controllersID = "solution.Controllers"
        let controllersBefore = vm.isNodeExpanded(controllersID, in: .solutionView)
        #expect(controllersBefore)
        vm.toggleNodeExpansion(controllersID)
        #expect(!vm.isNodeExpanded(controllersID, in: .solutionView))
        #expect(vm.selectedNodeId(for: .solutionView) == SampleHarborWorkspace.orderServiceSolutionNodeID)

        // Switch to File View, collapse a folder and select a different file.
        vm.setExplorerMode(.fileView)
        #expect(vm.explorerMode == .fileView)
        let fileHarborApiID = SampleHarborWorkspace.fileHarborApiNodeID
        #expect(vm.isNodeExpanded(fileHarborApiID, in: .fileView))
        vm.toggleNodeExpansion(fileHarborApiID)
        #expect(!vm.isNodeExpanded(fileHarborApiID, in: .fileView))
        // Re-expand so Program.cs is visible, then select it.
        vm.toggleNodeExpansion(fileHarborApiID)
        let programNodeID = SampleHarborWorkspace.fileProgramNodeID
        vm.selectNode(programNodeID)
        #expect(vm.selectedNodeId(for: .fileView) == programNodeID)
        #expect(vm.activeDocumentId == "Program.cs")

        vm.toggleNodeExpansion(fileHarborApiID)
        #expect(!vm.isNodeExpanded(fileHarborApiID, in: .fileView))

        // Switch back to Solution View: its expansion and selection are intact.
        vm.setExplorerMode(.solutionView)
        #expect(vm.selectedNodeId(for: .solutionView) == SampleHarborWorkspace.orderServiceSolutionNodeID)
        #expect(!vm.isNodeExpanded(controllersID, in: .solutionView))
        #expect(vm.selectedNodeId(for: .fileView) == programNodeID)
        #expect(!vm.isNodeExpanded(fileHarborApiID, in: .fileView))
    }

    // MARK: - File filter

    @Test("File filter narrows tree nodes without mutating the workspace tree")
    func fileFilterNarrowsTreeWithoutMutation() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let originalSolutionTree = vm.tree(for: .solutionView)
        let originalFileTree = vm.tree(for: .fileView)

        vm.fileFilter = "Order"
        let filteredSolution = vm.filteredTree(for: .solutionView)
        let solutionNames = Set(Self.allNames(in: filteredSolution))

        #expect(solutionNames.contains("OrderService.cs"))
        #expect(solutionNames.contains("OrdersController.cs"))
        #expect(solutionNames.contains("Order.cs"))
        #expect(solutionNames.contains("OrderItem.cs"))
        #expect(solutionNames.contains("Services"))
        #expect(solutionNames.contains("Controllers"))
        #expect(solutionNames.contains("Models"))
        #expect(solutionNames.contains("Harbor.Api"))
        #expect(solutionNames.contains("Harbor"))
        #expect(!solutionNames.contains("UserService.cs"))
        #expect(!solutionNames.contains("Program.cs"))
        #expect(!solutionNames.contains("Dependencies"))
        #expect(!solutionNames.contains("README.md"))

        let filteredFile = vm.filteredTree(for: .fileView)
        let fileNames = Set(Self.allNames(in: filteredFile))
        #expect(fileNames.contains("OrderService.cs"))
        #expect(fileNames.contains("IOrderService.cs"))
        #expect(!fileNames.contains("Program.cs"))

        // Underlying trees are untouched.
        #expect(vm.tree(for: .solutionView) == originalSolutionTree)
        #expect(vm.tree(for: .fileView) == originalFileTree)

        // Filtering is case-insensitive and clearing restores the full tree.
        vm.fileFilter = "orderitem"
        #expect(Self.allNames(in: vm.filteredTree(for: .solutionView)).contains("OrderItem.cs"))
        vm.fileFilter = ""
        #expect(vm.tree(for: .solutionView) == originalSolutionTree)
        #expect(vm.filteredTree(for: .solutionView) == originalSolutionTree)
    }

    // MARK: - Empty document list

    @Test("Empty document list collapses tabs and hides document-specific status metrics (#777, #788)")
    func emptyDocumentListHidesDocumentChrome() {
        let empty = WorkbenchViewModel()
        // A fresh real workspace never injects Harbor sample content.
        #expect(!empty.hasOpenDocuments)
        #expect(empty.activeDocument == nil)
        #expect(empty.documents.isEmpty)
        #expect(!empty.showsDocumentMetrics)
        #expect(empty.statusDocumentMetrics.isEmpty)

        let noFile = SampleHarborWorkspace.makeViewModel(for: .noFile)
        #expect(!noFile.hasOpenDocuments)
        #expect(noFile.activeDocument == nil)
        #expect(noFile.openDocumentIds.isEmpty)
        #expect(!noFile.showsDocumentMetrics)
        #expect(noFile.statusDocumentMetrics.isEmpty)
        #expect(noFile.tree(for: .solutionView).isEmpty == false)

        let debug = SampleHarborWorkspace.makeViewModel(for: .debug)
        #expect(debug.hasOpenDocuments)
        #expect(debug.showsDocumentMetrics)
        #expect(debug.statusDocumentMetrics == [
            "Ln 25, Col 9",
            "Spaces: 4",
            "UTF-8",
            "LF",
            "C#",
            ".NET 9.0",
        ])
    }

    // MARK: - Tabs and per-document state

    @Test("Opening, activating, and closing tabs preserves per-document scroll and cursor (#789, #790, #791, #788)")
    func tabStatePreservationAndClosing() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let orderServiceID = "OrderService.cs"
        let programID = "Program.cs"

        vm.updateCursor(line: 31, column: 17, for: orderServiceID)
        vm.updateScrollOffset(140, for: orderServiceID)

        vm.activateDocument(programID)
        #expect(vm.activeDocumentId == programID)
        vm.updateCursor(line: 12, column: 3)
        vm.updateScrollOffset(42)
        #expect(vm.activeDocument?.cursorLine == 12)
        #expect(vm.activeDocument?.cursorColumn == 3)
        #expect(vm.activeDocument?.scrollOffset == 42)

        vm.activateDocument(orderServiceID)
        #expect(vm.activeDocument?.cursorLine == 31)
        #expect(vm.activeDocument?.cursorColumn == 17)
        #expect(vm.activeDocument?.scrollOffset == 140)

        vm.activateDocument(programID)
        #expect(vm.activeDocument?.cursorLine == 12)
        #expect(vm.activeDocument?.scrollOffset == 42)

        // Closing an inactive tab keeps the active editor unchanged.
        let activeBefore = vm.activeDocumentId
        vm.closeTab("Order.cs")
        #expect(vm.activeDocumentId == activeBefore)
        #expect(vm.activeDocument?.fileName == "Program.cs")
        #expect(!vm.openDocumentIds.contains("Order.cs"))
        #expect(vm.hasOpenDocuments)

        // Closing the last remaining tab restores the empty editor canvas without leaving.
        var closeWorkspaceCalled = false
        vm.onCloseWorkspace = { closeWorkspaceCalled = true }
        for id in Array(vm.openDocumentIds) {
            vm.closeTab(id)
        }
        #expect(!vm.hasOpenDocuments)
        #expect(vm.activeDocument == nil)
        #expect(vm.openDocumentIds.isEmpty)
        #expect(vm.workspaceTitle == "Harbor")
        #expect(!closeWorkspaceCalled)
        #expect(!vm.showsDocumentMetrics)
        #expect(vm.statusDocumentMetrics.isEmpty)
    }

    @Test("Opening a document from empty restores the tab chrome")
    func openingFromEmptyRestoresDocumentChrome() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .noFile)
        #expect(!vm.hasOpenDocuments)
        vm.openDocument("OrderService.cs")
        #expect(vm.hasOpenDocuments)
        #expect(vm.activeDocument?.fileName == "OrderService.cs")
        #expect(vm.showsDocumentMetrics)
    }

    // MARK: - Reordering and pinning

    @Test("Reordering and pinning tabs preserves tab identity and active document (#792)")
    func reorderAndPinPreserveIdentity() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let originalIDs = vm.openDocumentIds
        #expect(originalIDs == ["Program.cs", "OrderService.cs", "Order.cs", "OrdersController.cs"])
        let activeID = vm.activeDocumentId

        vm.moveTab(fromIndex: 0, toIndex: 2)
        #expect(vm.openDocumentIds == ["OrderService.cs", "Order.cs", "Program.cs", "OrdersController.cs"])
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.activeDocument?.fileName == "OrderService.cs")
        #expect(Set(vm.openDocumentIds) == Set(originalIDs))
        #expect(vm.documents["Program.cs"] != nil)

        vm.togglePin(documentId: "Order.cs")
        #expect(vm.documents["Order.cs"]?.isPinned == true)
        #expect(vm.openDocumentIds.first == "Order.cs")
        #expect(vm.openDocumentIds.count == originalIDs.count)
        #expect(Set(vm.openDocumentIds) == Set(originalIDs))
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.activeDocument?.fileName == "OrderService.cs")

        vm.togglePin(documentId: "Order.cs")
        #expect(vm.documents["Order.cs"]?.isPinned == false)
        #expect(Set(vm.openDocumentIds) == Set(originalIDs))
        #expect(vm.activeDocumentId == activeID)
    }

    // MARK: - Bottom panel

    @Test("Bottom panel tab switching, collapse/expand, and resize clamping preserve editor space (#794, #795)")
    func bottomPanelBehavior() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        #expect(vm.bottomPanelVisible)
        #expect(vm.bottomPanelHeight == 201)
        #expect(vm.editorHeight == 778)
        #expect(vm.activeBottomPanelTab == .debugConsole)
        #expect(vm.consoleLogs.isEmpty == false)

        for tab in BottomPanelTab.allCases {
            vm.selectBottomPanelTab(tab)
            #expect(vm.activeBottomPanelTab == tab)
        }
        vm.selectBottomPanelTab(.debugConsole)

        // Resizing within range updates editor height proportionally.
        vm.setBottomPanelHeight(400)
        #expect(vm.bottomPanelHeight == 400)
        #expect(vm.editorHeight == WorkbenchViewModel.editorAndPanelHeight - 400)
        #expect(vm.editorHeight >= WorkbenchViewModel.minimumEditorHeight)

        // Max clamp preserves the editor minimum height.
        vm.setBottomPanelHeight(10_000)
        #expect(vm.bottomPanelHeight == WorkbenchViewModel.maximumBottomPanelHeight)
        #expect(vm.editorHeight == WorkbenchViewModel.minimumEditorHeight)

        // Min clamp preserves the bottom panel minimum height.
        vm.setBottomPanelHeight(1)
        #expect(vm.bottomPanelHeight == WorkbenchViewModel.minimumBottomPanelHeight)
        #expect(vm.editorHeight == WorkbenchViewModel.editorAndPanelHeight - WorkbenchViewModel.minimumBottomPanelHeight)

        vm.setBottomPanelHeight(260)
        vm.toggleBottomPanel()
        #expect(!vm.bottomPanelVisible)
        #expect(vm.editorHeight == WorkbenchViewModel.editorAndPanelHeight)
        #expect(vm.bottomPanelHeight == 260)

        vm.toggleBottomPanel()
        #expect(vm.bottomPanelVisible)
        #expect(vm.bottomPanelHeight == 260)
        #expect(vm.editorHeight == WorkbenchViewModel.editorAndPanelHeight - 260)

        vm.clearConsoleLogs()
        #expect(vm.consoleLogs.isEmpty)

        // Short window clamping keeps a usable editor height even if bottomPanelHeight was large.
        vm.setBottomPanelHeight(600)
        #expect(vm.bottomPanelHeight == 600)
        let shortAvailable: CGFloat = 655 // 800pt window height minus chrome
        let clampedForShort = vm.clampedBottomPanelHeight(forAvailableHeight: shortAvailable)
        #expect(shortAvailable - clampedForShort >= WorkbenchViewModel.minimumEditorHeight)
        #expect(clampedForShort == shortAvailable - WorkbenchViewModel.minimumEditorHeight)

        // Very short window falls back to preserving 45% editor height.
        let tinyAvailable: CGFloat = 400
        let clampedForTiny = vm.clampedBottomPanelHeight(forAvailableHeight: tinyAvailable)
        #expect(tinyAvailable - clampedForTiny >= tinyAvailable * 0.45)

        // Evaluating an expression appends to the debug console.
        vm.evaluateExpression("items.Count")
        #expect(vm.consoleLogs.count == 1)
        #expect(vm.consoleLogs.first?.message == "> items.Count")
    }

    // MARK: - Focus cycling

    @Test("Keyboard focus cycling skips hidden panels (#796)")
    func focusCyclingSkipsHiddenPanels() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)

        vm.focusRegion(.toolbar)
        #expect(vm.focusedRegion == .toolbar)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .sidebar)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .editor)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .bottomPanel)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .toolbar)

        vm.focusNextRegion()
        #expect(vm.focusedRegion == .sidebar)

        // Hidden sidebar is skipped.
        vm.toggleSidebar()
        #expect(!vm.isSidebarVisible)
        vm.focusRegion(.toolbar)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .editor)
        vm.toggleSidebar()

        // Hidden bottom panel is skipped.
        vm.toggleBottomPanel()
        #expect(!vm.bottomPanelVisible)
        vm.focusRegion(.editor)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .toolbar)
        vm.focusPreviousRegion()
        #expect(vm.focusedRegion == .editor)

        // Returning from the bottom panel puts focus back in the editor.
        vm.toggleBottomPanel()
        vm.focusRegion(.bottomPanel)
        vm.returnFocusToEditor()
        #expect(vm.focusedRegion == .editor)

        // Previous cycle respects hidden panels too.
        vm.focusRegion(.editor)
        vm.focusPreviousRegion()
        #expect(vm.focusedRegion == .sidebar)
    }

    // MARK: - Toolbar state machine

    @Test("Toolbar run states and build configuration transition correctly (#775)")
    func toolbarRunStatesAndBuildConfiguration() {
        let vm = WorkbenchViewModel()
        #expect(vm.runState == .ready)
        #expect(vm.buildConfiguration == .debug)

        vm.pause()
        #expect(vm.runState == .ready)

        vm.run()
        #expect(vm.runState == .running)
        vm.pause()
        #expect(vm.runState == .paused)
        vm.continueExecution()
        #expect(vm.runState == .running)
        vm.stop()
        #expect(vm.runState == .ready)

        vm.setBuildConfiguration(.release)
        #expect(vm.buildConfiguration == .release)
        #expect(vm.buildConfigurationTitle == "Release")
        vm.toggleBuildConfiguration()
        #expect(vm.buildConfiguration == .debug)
        #expect(vm.buildConfigurationTitle == "Debug")

        let paused = SampleHarborWorkspace.makeViewModel(for: .debug)
        #expect(paused.runState == .paused)
        paused.stop()
        #expect(paused.runState == .ready)
        let noFile = SampleHarborWorkspace.makeViewModel(for: .noFile)
        #expect(noFile.runState == .ready)
    }

    // MARK: - Domain 13 & 14 live state

    @Test("Dirty tab close intercepts with Save before closing while clean tabs close immediately (#791, #800)")
    func dirtyTabCloseInterceptionAndRecovery() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        #expect(vm.openDocumentIds.contains("Order.cs"))
        #expect(vm.openDocumentIds.contains("Program.cs"))

        // Clean tab closes immediately without prompting.
        vm.requestCloseTab("Program.cs")
        #expect(!vm.openDocumentIds.contains("Program.cs"))
        #expect(vm.pendingTransition == nil)

        // Dirty tab prompts Save before closing and stays open.
        vm.markDocumentDirty(true, for: "Order.cs")
        #expect(vm.documents["Order.cs"]?.isDirty == true)
        vm.requestCloseTab("Order.cs")
        #expect(vm.openDocumentIds.contains("Order.cs"))
        #expect(
            vm.pendingTransition
                == .saveBeforeClosing(documentId: "Order.cs", documentName: "Order.cs")
        )

        // Cancel leaves tab open and dirty.
        vm.cancelPendingTransition()
        #expect(vm.pendingTransition == nil)
        #expect(vm.openDocumentIds.contains("Order.cs"))
        #expect(vm.documents["Order.cs"]?.isDirty == true)

        // Save records save and closes tab.
        vm.requestCloseTab("Order.cs")
        vm.confirmSaveAndCloseTab()
        #expect(vm.pendingTransition == nil)
        #expect(!vm.openDocumentIds.contains("Order.cs"))
        #expect(vm.savedDocumentIds.contains("Order.cs"))
        #expect(vm.documents["Order.cs"]?.isDirty == false)

        // Don't Save discards dirty state and closes tab without recording save.
        vm.markDocumentDirty(true, for: "OrderService.cs")
        vm.requestCloseTab("OrderService.cs")
        vm.confirmDontSaveAndCloseTab()
        #expect(!vm.openDocumentIds.contains("OrderService.cs"))
        #expect(!vm.savedDocumentIds.contains("OrderService.cs"))
        #expect(vm.documents["OrderService.cs"]?.isDirty == false)

        // Recover interrupted edits opens a separate copy without overwriting original.
        vm.openDocument("Order.cs")
        vm.presentRecoverEdits(documentId: "Order.cs", timestamp: "10:42 AM")
        #expect(
            vm.pendingTransition
                == .recoverUnsavedEdits(documentId: "Order.cs", documentName: "Order.cs", timestamp: "10:42 AM")
        )
        let copyID = try #require(vm.reviewRecoveredCopy())
        #expect(copyID == "Order.cs.recovered")
        #expect(vm.pendingTransition == nil)
        #expect(vm.activeDocumentId == copyID)
        #expect(vm.documents[copyID]?.fileName == "Order (Recovered).cs")
        #expect(vm.documents[copyID]?.isDirty == true)
        #expect(vm.documents["Order.cs"]?.isDirty == false)

        // Not Now defers recovery; Discard records discard.
        vm.presentRecoverEdits(documentId: "Order.cs")
        vm.deferRecoverEdits()
        #expect(vm.pendingTransition == nil)
        #expect(!vm.discardedRecoveryDocumentIds.contains("Order.cs"))

        vm.presentRecoverEdits(documentId: "Order.cs")
        vm.discardRecoveredEdits()
        #expect(vm.pendingTransition == nil)
        #expect(vm.discardedRecoveryDocumentIds.contains("Order.cs"))
    }

    @Test("Inspector toggle, live resize clamping 220...420pt, and Open Documents chooser sync without closing tabs (#774, #793–795)")
    func inspectorAndChooserLiveWiring() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        #expect(!vm.isInspectorVisible)
        #expect(vm.inspectorWidth == 264)

        vm.toggleInspector()
        #expect(vm.isInspectorVisible)
        #expect(vm.propertiesModel.documentFileName == "OrderService.cs")

        // Clamps to 220...420pt
        vm.setInspectorWidth(120)
        #expect(vm.inspectorWidth == 220)
        vm.setInspectorWidth(900)
        #expect(vm.inspectorWidth == 420)
        vm.setInspectorWidth(336)
        #expect(vm.inspectorWidth == 336)

        // Switching active document updates Properties Inspector
        vm.activateDocument("Order.cs")
        #expect(vm.propertiesModel.documentFileName == "Order.cs")

        // Open Documents chooser filters without closing documents
        let openCountBefore = vm.openDocumentIds.count
        vm.toggleDocumentChooser()
        #expect(vm.isDocumentChooserOpen)
        #expect(vm.documentChooserState.items.count == openCountBefore)
        vm.documentChooserState.filterQuery = "Program"
        #expect(vm.documentChooserState.filteredItems.map(\.id) == ["Program.cs"])
        #expect(vm.openDocumentIds.count == openCountBefore)
        vm.dismissDocumentChooser()
        #expect(!vm.isDocumentChooserOpen)
    }

    // MARK: - Helpers

    private static func allNames(in nodes: [WorkspaceTreeNode]) -> [String] {
        nodes.flatMap { node in
            [node.name] + allNames(in: node.children)
        }
    }
}
