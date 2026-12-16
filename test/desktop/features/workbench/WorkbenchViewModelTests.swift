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

    // MARK: - Helpers

    private static func allNames(in nodes: [WorkspaceTreeNode]) -> [String] {
        nodes.flatMap { node in
            [node.name] + allNames(in: node.children)
        }
    }
}
