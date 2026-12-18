import Foundation
import MinkDesignSystem
import MinkFeatures
import Testing

@Suite("Workbench view model")
@MainActor
struct WorkbenchViewModelTests {
    @Test("Keyboard document navigation wraps and keeps tab identity and order (#790, #796)")
    func keyboardDocumentCycle() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let order = vm.openDocumentIds
        let first = try #require(order.first)
        vm.activateDocument(first)
        vm.focusRegion(.sidebar)
        vm.cycleDocument(backwards: true)
        #expect(vm.activeDocumentId == order.last)
        #expect(vm.focusedRegion == .editor)
        vm.cycleDocument(backwards: false)
        #expect(vm.activeDocumentId == first)
        #expect(vm.openDocumentIds == order)

        vm.focusRegion(.bottomPanel)
        for id in order { vm.closeTab(id) }
        #expect(vm.focusedRegion == .editor)
        #expect(!vm.bottomPanelVisible)
    }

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
        // Collapsing the selected file’s parent moves focus to the visible parent.
        #expect(vm.selectedNodeId(for: .fileView) == fileHarborApiID)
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

    // MARK: - Application Shell checkpoint (Boards 10–12)

    @Test("Zoom controls step App and Text editor scopes independently, clamp 50...200%, and Reset only their own row (#772–775)")
    func zoomIndependentSteppingAndReset() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        #expect(vm.appZoomPercent == 100)
        #expect(vm.editorZoomPercent == 100)
        #expect(vm.displayedZoomPercent == 100)
        #expect(vm.zoomScopeIsTextEditor)

        // Independent stepping
        vm.stepAppZoom(delta: 10)
        #expect(vm.appZoomPercent == 110)
        #expect(vm.editorZoomPercent == 100)
        // With a source document active the status strip displays editor zoom.
        #expect(vm.displayedZoomPercent == 100)

        vm.stepEditorZoom(delta: 25)
        #expect(vm.appZoomPercent == 110)
        #expect(vm.editorZoomPercent == 125)
        #expect(vm.displayedZoomPercent == 125)

        // Reset only restores its own row.
        vm.resetEditorZoom()
        #expect(vm.appZoomPercent == 110)
        #expect(vm.editorZoomPercent == 100)
        #expect(vm.displayedZoomPercent == 100)

        vm.stepEditorZoom(delta: 10)
        vm.resetAppZoom()
        #expect(vm.appZoomPercent == 100)
        #expect(vm.editorZoomPercent == 110)

        // Clamping
        vm.stepEditorZoom(delta: 10_000)
        #expect(vm.editorZoomPercent == WorkbenchViewModel.maximumZoomPercent)
        vm.stepEditorZoom(delta: -10_000)
        #expect(vm.editorZoomPercent == WorkbenchViewModel.minimumZoomPercent)
        vm.stepAppZoom(delta: -10_000)
        #expect(vm.appZoomPercent == WorkbenchViewModel.minimumZoomPercent)
        vm.stepAppZoom(delta: 10_000)
        #expect(vm.appZoomPercent == WorkbenchViewModel.maximumZoomPercent)

        // Generic scope helpers
        vm.resetAppZoom()
        vm.resetEditorZoom()
        vm.applyZoomStep(delta: 10, isTextEditorScope: false)
        vm.applyZoomStep(delta: -10, isTextEditorScope: true)
        #expect(vm.appZoomPercent == 110)
        #expect(vm.editorZoomPercent == 90)
        vm.resetZoom(isTextEditorScope: false)
        #expect(vm.appZoomPercent == 100)
        #expect(vm.editorZoomPercent == 90)
        vm.resetZoom(isTextEditorScope: true)
        #expect(vm.editorZoomPercent == 100)

        // No source document shows App zoom and the monitor scope icon.
        let empty = SampleHarborWorkspace.makeViewModel(for: .noFile)
        #expect(!empty.zoomScopeIsTextEditor)
        empty.stepAppZoom(delta: 10)
        empty.stepEditorZoom(delta: 20)
        #expect(empty.displayedZoomPercent == 110)
        #expect(empty.editorZoomPercent == 120)

        // Popover and status detail are mutually exclusive overlays.
        vm.toggleStatusDetail()
        #expect(vm.isStatusDetailOpen)
        vm.toggleZoomPopover()
        #expect(vm.isZoomPopoverOpen)
        #expect(!vm.isStatusDetailOpen)
        vm.toggleStatusDetail()
        #expect(vm.isStatusDetailOpen)
        #expect(!vm.isZoomPopoverOpen)
        vm.toggleStatusDetail()
        #expect(!vm.isStatusDetailOpen)
        #expect(vm.statusDetailText == "UTF-8 without byte order mark · Unix line endings (LF)")
    }

    @Test("Output panel toggles on the .build tab and collapses when Output is already showing (#774)")
    func outputPanelToggle() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .noFile)
        #expect(!vm.bottomPanelVisible)

        vm.outputLines = WorkbenchCheckpointFixtures.outputLines
        #expect(vm.outputLines.count == 5)
        #expect(vm.outputLines[0] == "Building Harbor.Api (Debug, net9.0)")

        vm.toggleOutputPanel()
        #expect(vm.bottomPanelVisible)
        #expect(vm.activeBottomPanelTab == .build)

        // Selecting another tab and toggling Output switches back to Output
        // without collapsing the panel.
        vm.selectBottomPanelTab(.terminal)
        #expect(vm.activeBottomPanelTab == .terminal)
        vm.toggleOutputPanel()
        #expect(vm.bottomPanelVisible)
        #expect(vm.activeBottomPanelTab == .build)

        // Toggling again while Output is visible collapses the panel.
        vm.toggleOutputPanel()
        #expect(!vm.bottomPanelVisible)
        #expect(vm.activeBottomPanelTab == .build)
    }

    @Test("Run unavailable state explains why Run is disabled and preserves state while unavailable (#775)")
    func runUnavailableState() {
        let vm = WorkbenchCheckpointFixtures.makeCompactViewModel()
        #expect(vm.isRunAvailable)
        #expect(!vm.isRunUnavailablePopoverOpen)
        #expect(vm.runUnavailableExplanation == "Select an executable project to build and run this target.")
        #expect(vm.runState == .ready)

        vm.setRunAvailable(false)
        #expect(!vm.isRunAvailable)
        #expect(vm.runUnavailableReason == nil)
        #expect(vm.runUnavailableExplanation == "Select an executable project to build and run this target.")

        // Attempting to run/build explains availability instead of transitioning.
        let logCountBefore = vm.consoleLogs.count
        vm.toggleRunPause()
        #expect(vm.runState == .ready)
        #expect(vm.isRunUnavailablePopoverOpen)
        vm.triggerBuild()
        #expect(vm.consoleLogs.count == logCountBefore)
        #expect(vm.isRunUnavailablePopoverOpen)

        vm.toggleRunUnavailablePopover()
        #expect(!vm.isRunUnavailablePopoverOpen)

        vm.setRunAvailable(false, reason: "No executable project in this solution.")
        #expect(vm.runUnavailableReason == "No executable project in this solution.")
        #expect(vm.runUnavailableExplanation == "No executable project in this solution.")
        // Empty / whitespace reason falls back to the canonical explanation.
        vm.runUnavailableReason = "   "
        #expect(vm.runUnavailableExplanation == "Select an executable project to build and run this target.")

        // Restoring a runnable target clears the explanation popover.
        vm.isRunUnavailablePopoverOpen = true
        vm.setRunAvailable(true)
        #expect(vm.isRunAvailable)
        #expect(vm.runUnavailableReason == nil)
        #expect(!vm.isRunUnavailablePopoverOpen)

        // Toolbar full-value tooltip state
        #expect(!vm.isWorkspaceTitleTooltipVisible)
        vm.isWorkspaceTitleTooltipVisible = true
        #expect(vm.isWorkspaceTitleTooltipVisible)
    }

    @Test("Preferred navigator and inspector widths are preserved across shrinking and widening (#795)")
    func preferredWidthsRestoreAfterResize() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        vm.setSidebarWidth(320)
        #expect(vm.preferredSidebarWidth == 320)

        // Wide window keeps the preferred width.
        #expect(vm.effectiveSidebarWidth(forAvailableWidth: 1000) == 320)
        // Narrow window clamps the rendered width without overwriting preference.
        #expect(vm.effectiveSidebarWidth(forAvailableWidth: 180) == 180)
        #expect(vm.preferredSidebarWidth == 320)
        // Widening restores the preferred width.
        #expect(vm.effectiveSidebarWidth(forAvailableWidth: 1000) == 320)
        #expect(vm.preferredSidebarWidth == 320)

        // Hiding the navigator reports zero; showing it restores the preference.
        vm.toggleSidebar()
        #expect(vm.effectiveSidebarWidth(forAvailableWidth: 1000) == 0)
        vm.toggleSidebar()
        #expect(vm.effectiveSidebarWidth(forAvailableWidth: 1000) == 320)

        // Inspector width preservation across shrink/widen.
        vm.isInspectorVisible = true
        vm.setInspectorWidth(336)
        #expect(vm.propertiesModel.inspectorWidth == 336)
        #expect(vm.effectiveInspectorWidth(forAvailableWidth: 800) == 336)
        #expect(vm.effectiveInspectorWidth(forAvailableWidth: 200) == 200)
        #expect(vm.propertiesModel.inspectorWidth == 336)
        #expect(vm.effectiveInspectorWidth(forAvailableWidth: 800) == 336)

        vm.isInspectorVisible = false
        #expect(vm.effectiveInspectorWidth(forAvailableWidth: 800) == 0)
        vm.isInspectorVisible = true
        #expect(vm.effectiveInspectorWidth(forAvailableWidth: 800) == 336)
    }

    // MARK: - Sections 26–28 & 31 interactions

    @Test("Closing the last tab preserves the navigator selection and returns to workspace actions (#788)")
    func closingLastTabPreservesNavigatorSelection() {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(tabSet: .standard)
        let selectionBefore = vm.selectedNodeId(for: .solutionView)
        #expect(selectionBefore == "solution.Models.Order.cs")
        vm.bottomPanelVisible = true
        let ids = Array(vm.openDocumentIds)
        #expect(ids.count == 5)

        for id in ids {
            vm.closeTab(id)
        }

        #expect(vm.openDocumentIds.isEmpty)
        #expect(vm.activeDocumentId == nil)
        #expect(!vm.hasOpenDocuments)
        #expect(!vm.bottomPanelVisible)
        #expect(vm.selectedNodeId(for: .solutionView) == selectionBefore)
    }

    @Test("Thirty open documents disambiguate duplicate names and filter deterministically (#789, #793)")
    func thirtyDocumentsFilteringAndDisambiguation() throws {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .thirtyDocumentsFind,
            pinnedOrderService: true
        )
        #expect(vm.openDocuments.count == 30)
        #expect(vm.openDocumentIds.first == "OrderService.cs")
        #expect(vm.documents["OrderService.cs"]?.isPinned == true)

        let layouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: vm.activeDocumentId
        )
        #expect(layouts.count == 30)
        #expect(layouts.first?.isPinnedBoundary == true)
        let byID = Dictionary(uniqueKeysWithValues: layouts.map { ($0.id, $0) })
        #expect(byID["OrderService.cs"]?.parentHint == nil)
        #expect(byID["Program.cs"]?.parentHint == "Api")
        #expect(byID[WorkbenchCheckpointFixtures.modelsOrderDocumentID]?.parentHint == "Models")
        #expect(byID[WorkbenchCheckpointFixtures.invoiceDocumentID]?.parentHint == nil)
        #expect(byID[WorkbenchCheckpointFixtures.testsProgramDocumentID]?.parentHint == "Tests")
        #expect(byID[WorkbenchCheckpointFixtures.contractsOrderDocumentID]?.parentHint == "Contracts")

        let activeBefore = vm.activeDocumentId
        #expect(activeBefore == WorkbenchCheckpointFixtures.modelsOrderDocumentID)

        vm.toggleDocumentChooser()
        #expect(vm.isDocumentChooserOpen)
        #expect(vm.documentChooserState.items.count == 30)

        vm.documentChooserState.filterQuery = "Order"
        let matches = vm.documentChooserState.filteredItems
        #expect(matches.map(\.fileName) == [
            "OrderService.cs",
            "Order.cs",
            "OrderItem.cs",
            "OrdersController.cs",
            "OrderTests.cs",
            "Order.cs",
        ])
        #expect(matches.map(\.contextLabel) == [
            "Services",
            "Models",
            "Models",
            "Controllers",
            "Harbor.Tests",
            "Contracts",
        ])
        #expect(matches.first(where: { $0.isPinned })?.fileName == "OrderService.cs")
        #expect(matches.first(where: { $0.isDirty && $0.contextLabel == "Models" })?.fileName == "Order.cs")

        // Highlight targets the last result; Escape leaves Models active.
        let last = try #require(matches.last)
        vm.documentChooserState.selectedDocumentId = last.id
        #expect(vm.documentChooserState.selectedDocumentId == WorkbenchCheckpointFixtures.contractsOrderDocumentID)
        vm.dismissDocumentChooser()
        #expect(!vm.isDocumentChooserOpen)
        #expect(vm.activeDocumentId == WorkbenchCheckpointFixtures.modelsOrderDocumentID)

        // Moving selection wraps through the filtered list; commit activates the choice.
        vm.toggleDocumentChooser()
        vm.documentChooserState.selectedDocumentId = matches[0].id
        vm.documentChooserState.moveSelection(delta: 1)
        #expect(vm.documentChooserState.selectedDocumentId == WorkbenchCheckpointFixtures.modelsOrderDocumentID)
        #expect(vm.documentChooserState.commitSelection() == WorkbenchCheckpointFixtures.modelsOrderDocumentID)
        vm.dismissDocumentChooser()
        #expect(vm.activeDocumentId == WorkbenchCheckpointFixtures.modelsOrderDocumentID)
    }

    @Test("Models and Contracts documents restore independent cursor and scroll positions (#789, #790)")
    func documentCaretAndScrollRestore() {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(tabSet: .standard)
        let modelsID = WorkbenchCheckpointFixtures.modelsOrderDocumentID
        let contractsID = WorkbenchCheckpointFixtures.contractsOrderDocumentID

        vm.updateScrollOffset(140, for: modelsID)
        #expect(vm.activeDocumentId == modelsID)
        #expect(vm.activeDocument?.cursorLine == 8)
        #expect(vm.activeDocument?.cursorColumn == 1)
        #expect(vm.activeDocument?.scrollOffset == 140)

        vm.activateDocument(contractsID)
        #expect(vm.activeDocumentId == contractsID)
        #expect(vm.activeDocument?.cursorLine == 10)
        #expect(vm.activeDocument?.cursorColumn == 10)
        #expect(vm.activeDocument?.codeLines.count == 12)
        #expect(vm.activeDocument?.codeLensLines.first?.leadingText == "5 references")
        #expect(vm.activeDocument?.codeLensLines.first?.testsPassedText == "2 tests passed")
        vm.updateScrollOffset(80, for: contractsID)

        vm.activateDocument(modelsID)
        #expect(vm.activeDocument?.cursorLine == 8)
        #expect(vm.activeDocument?.cursorColumn == 1)
        #expect(vm.activeDocument?.scrollOffset == 140)

        vm.activateDocument(contractsID)
        #expect(vm.activeDocument?.cursorLine == 10)
        #expect(vm.activeDocument?.cursorColumn == 10)
        #expect(vm.activeDocument?.scrollOffset == 80)
        #expect(vm.statusMetricsText.hasPrefix("Ln 10, Col 10     Spaces: 4"))
    }

    @Test("Pin and unpin preserve the active document and the pinned boundary (#792)")
    func pinUnpinPreservesActiveDocumentAndOrder() {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(tabSet: .standard)
        let activeID = vm.activeDocumentId
        let original = vm.openDocumentIds
        #expect(original == [
            "Program.cs",
            WorkbenchCheckpointFixtures.modelsOrderDocumentID,
            WorkbenchCheckpointFixtures.contractsOrderDocumentID,
            "OrderService.cs",
            WorkbenchCheckpointFixtures.testsProgramDocumentID,
        ])

        vm.togglePin(documentId: "OrderService.cs")
        #expect(vm.openDocumentIds == ["OrderService.cs"] + original.filter { $0 != "OrderService.cs" })
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.documents["OrderService.cs"]?.isPinned == true)

        // Pinned tab cannot move past the boundary or into the unpinned group.
        #expect(vm.moveTabLeft(documentId: "OrderService.cs") == false)
        #expect(vm.moveTabRight(documentId: "OrderService.cs") == false)
        #expect(vm.moveTabLeft(documentId: "Program.cs") == false)

        vm.togglePin(documentId: "OrderService.cs")
        #expect(vm.documents["OrderService.cs"]?.isPinned == false)
        #expect(Set(vm.openDocumentIds) == Set(original))
        #expect(vm.activeDocumentId == activeID)
    }

    @Test("Keyboard tab moves stay within the pinned or unpinned segment (#792)")
    func keyboardTabMoveRespectsPinnedBoundary() {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            pinnedOrderService: true
        )
        let modelsID = WorkbenchCheckpointFixtures.modelsOrderDocumentID
        #expect(vm.openDocumentIds == [
            "OrderService.cs",
            "Program.cs",
            modelsID,
            WorkbenchCheckpointFixtures.contractsOrderDocumentID,
            WorkbenchCheckpointFixtures.testsProgramDocumentID,
        ])

        #expect(vm.moveTabLeft(documentId: modelsID) == true)
        #expect(vm.openDocumentIds == [
            "OrderService.cs",
            modelsID,
            "Program.cs",
            WorkbenchCheckpointFixtures.contractsOrderDocumentID,
            WorkbenchCheckpointFixtures.testsProgramDocumentID,
        ])
        #expect(vm.activeDocumentId == modelsID)

        #expect(vm.moveTabRight(documentId: modelsID) == true)
        #expect(vm.openDocumentIds == [
            "OrderService.cs",
            "Program.cs",
            modelsID,
            WorkbenchCheckpointFixtures.contractsOrderDocumentID,
            WorkbenchCheckpointFixtures.testsProgramDocumentID,
        ])
        #expect(vm.moveTabRight(documentId: WorkbenchCheckpointFixtures.testsProgramDocumentID) == false)
        #expect(vm.moveTabLeft(documentId: "OrderService.cs") == false)
    }

    @Test("Close Other Tabs and Close Tabs to the Right route dirty tabs through confirmation (#791, #792)")
    func closeOtherTabsAndCloseTabsToRight() {
        let modelsID = WorkbenchCheckpointFixtures.modelsOrderDocumentID
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(tabSet: .standard)

        vm.closeOtherTabs(keeping: modelsID)
        #expect(vm.openDocumentIds == [modelsID, "OrderService.cs"])
        #expect(
            vm.pendingTransition
                == .saveBeforeClosing(documentId: "OrderService.cs", documentName: "OrderService.cs")
        )
        vm.cancelPendingTransition()
        #expect(vm.pendingTransition == nil)
        #expect(vm.openDocumentIds == [modelsID, "OrderService.cs"])
        #expect(vm.documents["OrderService.cs"]?.isDirty == true)

        vm.closeOtherTabs(keeping: modelsID)
        vm.confirmDontSaveAndCloseTab()
        #expect(vm.openDocumentIds == [modelsID])
        #expect(vm.pendingTransition == nil)
        #expect(vm.documents["OrderService.cs"]?.isDirty == false)

        let vm2 = WorkbenchCheckpointFixtures.makeInteractionViewModel(tabSet: .standard)
        vm2.closeTabsToRight(of: modelsID)
        #expect(vm2.openDocumentIds == ["Program.cs", modelsID, "OrderService.cs"])
        #expect(
            vm2.pendingTransition
                == .saveBeforeClosing(documentId: "OrderService.cs", documentName: "OrderService.cs")
        )
        vm2.confirmSaveAndCloseTab()
        #expect(vm2.openDocumentIds == ["Program.cs", modelsID])
        #expect(vm2.savedDocumentIds.contains("OrderService.cs"))
        #expect(vm2.activeDocumentId == modelsID)
    }

    @Test("Issues selection moves with arrows and persists across Issues and Output tabs (#794)")
    func issuesSelectionAndPanelPersistence() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        let samples = WorkbenchDiagnostic.harborSample
        #expect(samples.count == 2)
        #expect(samples[0].code == "IDE0005")
        #expect(samples[0].message == "Remove unnecessary using directive")
        #expect(samples[0].locationLabel == "Program.cs : 3")
        #expect(samples[0].detail == "Program.cs   ›   Line 3      Remove the unused import to keep the file clean.")
        #expect(samples[1].code == "IDE0300")
        #expect(samples[1].locationLabel == "OrderService.cs : 42")

        vm.issues = samples
        #expect(vm.selectedIssue == nil)
        vm.toggleIssuesPanel()
        #expect(vm.bottomPanelVisible)
        #expect(vm.activeBottomPanelTab == .issues)

        let first = try #require(samples.first)
        let second = samples[1]
        vm.selectIssue(first.id)
        #expect(vm.selectedIssueId == first.id)
        #expect(vm.selectedIssue?.id == first.id)
        vm.selectIssue("missing")
        #expect(vm.selectedIssueId == first.id)

        vm.moveIssueSelectionDown()
        #expect(vm.selectedIssueId == second.id)
        vm.moveIssueSelectionDown()
        #expect(vm.selectedIssueId == second.id)
        vm.moveIssueSelectionUp()
        #expect(vm.selectedIssueId == first.id)
        vm.moveIssueSelectionUp()
        #expect(vm.selectedIssueId == first.id)

        // Switching to Output and back preserves the selected diagnostic.
        vm.toggleOutputPanel()
        #expect(vm.bottomPanelVisible)
        #expect(vm.activeBottomPanelTab == .build)
        #expect(vm.selectedIssueId == first.id)
        vm.selectBottomPanelTab(.issues)
        #expect(vm.selectedIssueId == first.id)
        vm.toggleIssuesPanel()
        #expect(!vm.bottomPanelVisible)
        #expect(vm.selectedIssueId == first.id)
    }

    @Test("Properties keyboard resize adjusts width, commits, and restores on Escape cancel (#795)")
    func propertiesKeyboardResize() {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.isInspectorVisible = true
        vm.setInspectorWidth(336)
        let model = vm.propertiesModel

        #expect(model.isKeyboardResizing == false)
        #expect(model.keyboardResizeInitialWidth == nil)
        model.isFilterFocused = true
        #expect(model.isFilterFocused)
        model.isFilterFocused = false

        // Adjusting outside a session is ignored.
        model.adjustKeyboardResize(delta: 20)
        #expect(model.inspectorWidth == 336)

        model.beginKeyboardResize()
        #expect(model.isKeyboardResizing)
        #expect(model.keyboardResizeInitialWidth == 336)
        for _ in 0..<4 {
            model.adjustKeyboardResize(delta: WorkbenchPropertiesModel.keyboardResizeStep)
        }
        #expect(model.inspectorWidth == 376)

        // Escape restores the starting width.
        model.cancelKeyboardResize()
        #expect(!model.isKeyboardResizing)
        #expect(model.keyboardResizeInitialWidth == nil)
        #expect(model.inspectorWidth == 336)

        // Return applies the adjusted width.
        model.beginKeyboardResize()
        for _ in 0..<4 {
            model.adjustKeyboardResize(delta: WorkbenchPropertiesModel.keyboardResizeStep)
        }
        model.commitKeyboardResize()
        #expect(!model.isKeyboardResizing)
        #expect(model.keyboardResizeInitialWidth == nil)
        #expect(model.inspectorWidth == 376)

        // Clamps during adjustment and restores the committed width on cancel.
        model.beginKeyboardResize()
        model.adjustKeyboardResize(delta: 10_000)
        #expect(model.inspectorWidth == WorkbenchPropertiesModel.maximumWidth)
        model.cancelKeyboardResize()
        #expect(model.inspectorWidth == 376)

        // Cancel outside a session is a no-op.
        model.cancelKeyboardResize()
        #expect(model.inspectorWidth == 376)
    }

    @Test("Focus cycle includes the inspector, falls back on hide, and skips absent regions in standalone and empty modes (#794, #796)")
    func focusCycleAndHiddenRegionFallback() {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.isSidebarVisible = true
        vm.isInspectorVisible = true
        vm.bottomPanelVisible = true
        vm.windowMode = .windowed
        #expect(vm.visibleFocusRegions == [.toolbar, .sidebar, .editor, .inspector, .bottomPanel])

        vm.focusRegion(.toolbar)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .sidebar)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .editor)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .inspector)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .bottomPanel)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .toolbar)
        vm.focusPreviousRegion()
        #expect(vm.focusedRegion == .bottomPanel)

        // Hiding the focused region returns focus to the editor.
        vm.focusRegion(.inspector)
        vm.toggleInspector()
        #expect(!vm.isInspectorVisible)
        #expect(vm.focusedRegion == .editor)

        vm.focusRegion(.bottomPanel)
        vm.toggleBottomPanel()
        #expect(!vm.bottomPanelVisible)
        #expect(vm.focusedRegion == .editor)

        vm.focusRegion(.sidebar)
        vm.toggleSidebar()
        #expect(!vm.isSidebarVisible)
        #expect(vm.focusedRegion == .editor)

        // Standalone skips stale sidebar/inspector/bottom panel flags.
        vm.isSidebarVisible = true
        vm.isInspectorVisible = true
        vm.bottomPanelVisible = true
        vm.windowMode = .standalone
        #expect(vm.visibleFocusRegions == [.toolbar, .editor])
        vm.focusRegion(.editor)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .toolbar)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .editor)
        vm.focusPreviousRegion()
        #expect(vm.focusedRegion == .toolbar)
        vm.requestSearch()
        #expect(vm.focusedRegion == .toolbar)

        // Empty workspace uses the same reduced cycle.
        vm.windowMode = .emptyWorkspace
        #expect(vm.visibleFocusRegions == [.toolbar, .editor])
        vm.focusRegion(.editor)
        vm.focusNextRegion()
        #expect(vm.focusedRegion == .toolbar)
        vm.focusPreviousRegion()
        #expect(vm.focusedRegion == .editor)
    }

    @Test("Save before quitting transition names the document, path, and remaining unsaved files (#800, #801)")
    func saveBeforeQuittingTransitionState() {
        let active = WorkbenchTransitionState.saveBeforeQuitting(
            documentId: WorkbenchCheckpointFixtures.modelsOrderDocumentID,
            documentName: "Order.cs",
            relativePath: "Models/Order.cs",
            remainingDirtyCount: 1,
            workspaceName: "Harbor"
        )
        #expect(active.usesWindowScrim)
        #expect(
            active == .saveBeforeQuitting(
                documentId: WorkbenchCheckpointFixtures.modelsOrderDocumentID,
                documentName: "Order.cs",
                relativePath: "Models/Order.cs",
                remainingDirtyCount: 1,
                workspaceName: "Harbor"
            )
        )

        let next = WorkbenchTransitionState.saveBeforeQuitting(
            documentId: "OrderService.cs",
            documentName: "OrderService.cs",
            relativePath: "Services/OrderService.cs",
            remainingDirtyCount: 0,
            workspaceName: "Harbor"
        )
        #expect(next != active)
        #expect(next.usesWindowScrim)
    }

    // MARK: - Helpers

    private static func allNames(in nodes: [WorkspaceTreeNode]) -> [String] {
        nodes.flatMap { node in
            [node.name] + allNames(in: node.children)
        }
    }
}
