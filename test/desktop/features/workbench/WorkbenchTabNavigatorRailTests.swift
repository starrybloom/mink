import CoreGraphics
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

/// Acceptance coverage for the tab strip, navigator sidebar, tree rows, tool
/// rails, and empty workspace toolbar (`#767`, `#768`, `#769`, `#776`, `#791`).
@Suite("Workbench tabs, navigator and rails acceptance")
@MainActor
struct WorkbenchTabNavigatorRailTests {
    private static let orderServiceID = WorkbenchCheckpointFixtures.orderServiceDocumentID
    private static let modelsOrderID = WorkbenchCheckpointFixtures.modelsOrderDocumentID
    private static let contractsOrderID = WorkbenchCheckpointFixtures.contractsOrderDocumentID

    @Test("Enlarged duplicate tabs reserve space for parent hints and close controls")
    func enlargedDuplicateTabs() throws {
        let docs = ["a", "b"].map { WorkbenchDocument(id: $0, fileName: "Résumé📁.swift") }
        let layouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: docs, activeDocumentId: "a", parentHints: ["a": "مجلد", "b": "Tests"], textScale: 2
        )
        #expect(layouts[1].x == layouts[0].width)
        for tab in layouts {
            let hint = try #require(tab.parentHintOffsetX)
            #expect(hint > 35 && tab.width > hint + 46)
        }
    }

    // MARK: - #767 spacing and live metrics

    @Test("Reference layout stays 52/36/26 and live chrome keeps compact 28/24 metrics (#767)")
    func referenceMetricsPreservedAndLiveMetricsOptIn() {
        #expect(MinkMetrics.toolbarHeight == 52)
        #expect(MinkMetrics.tabStripHeight == 36)
        #expect(WorkbenchTabStripView.height == 36)
        #expect(WorkbenchTabStripView.liveHeight == 28)
        #expect(WorkbenchTreeRowView.referenceRowHeight == 26)
        #expect(WorkbenchTreeRowView.liveRowHeight == 24)
        #expect(WorkbenchEmptyWorkspaceView.liveToolbarHeight == 52)
        #expect(WorkbenchNavigatorSidebarView.liveToolbarHeight == 52)

        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        #expect(WorkbenchTabStripView(viewModel: vm).stripHeight == 36)
        #expect(
            WorkbenchTabStripView(
                viewModel: vm,
                height: WorkbenchTabStripView.liveHeight
            ).stripHeight == 28
        )

        let referenceNavigator = WorkbenchNavigatorSidebarView(viewModel: vm)
        #expect(referenceNavigator.toolbarHeight == 52)
        #expect(referenceNavigator.rowHeight == 26)
        let liveNavigator = WorkbenchNavigatorSidebarView(
            viewModel: vm,
            toolbarHeight: WorkbenchNavigatorSidebarView.liveToolbarHeight,
            rowHeight: WorkbenchTreeRowView.liveRowHeight
        )
        #expect(liveNavigator.toolbarHeight == 52)
        #expect(liveNavigator.rowHeight == 24)

        let referenceEmpty = WorkbenchEmptyWorkspaceView()
        #expect(referenceEmpty.toolbarHeight == 52)
        #expect(referenceEmpty.sidebarWidth == 0)
        let liveEmpty = WorkbenchEmptyWorkspaceView(
            sidebarWidth: 250,
            toolbarHeight: WorkbenchEmptyWorkspaceView.liveToolbarHeight
        )
        #expect(liveEmpty.toolbarHeight == 52)
        #expect(liveEmpty.sidebarWidth == 250)
    }

    @Test("Tab strip vertical metrics fit both the 36pt reference and 28pt live height (#767, #791)")
    func tabStripVerticalMetrics() {
        let reference = TabStripVerticalMetrics(height: 36)
        #expect(reference.activeFillHeight == 35)
        #expect(reference.actionControlHeight == 26)
        #expect(reference.actionControlY == 5)
        #expect(reference.iconY == 10)
        #expect(reference.labelY == 10)
        #expect(reference.hintY == 11)
        #expect(reference.csharpY == 11)
        #expect(reference.closePillY == 8)
        #expect(reference.closeIconY == 11)
        #expect(reference.dirtyDotY == 14)
        #expect(reference.closeButtonY == 7)
        #expect(reference.focusRingY == 6)
        #expect(reference.moveFocusRingHeight == 32)
        #expect(reference.dividerHeight == 26)
        #expect(reference.dividerY == 5)
        #expect(reference.standardControlY == 7)
        #expect(reference.standardIconY == 11)
        #expect(reference.standardLabelY == 10)
        #expect(reference.standardCloseIconY == 12)
        #expect(reference.standardCloseButtonY == 8)

        let live = TabStripVerticalMetrics(height: 28)
        #expect(live.activeFillHeight == 27)
        #expect(live.iconY == 6)
        #expect(live.labelY == 6)
        #expect(live.hintY == 7)
        #expect(live.csharpY == 7)
        #expect(live.closePillY == 4)
        #expect(live.closeIconY == 7)
        #expect(live.dirtyDotY == 10)
        #expect(live.closeButtonY == 3)
        #expect(live.moveFocusRingHeight == 24)
        #expect(live.actionControlY >= 0)
        #expect(live.actionControlY + live.actionControlHeight <= 28)
        #expect(live.standardControlY >= 0)
        #expect(live.standardControlY + 24 <= 28)
        #expect(live.closeButtonY >= 0)
        #expect(live.closeButtonY + 22 <= 28)
        #expect(live.focusRingY >= 0)
        #expect(live.focusRingY + 23 <= 28)
    }

    @Test("Empty workspace toolbar centers controls at 52pt and 40pt (#767, #776)")
    func emptyWorkspaceToolbarMetrics() {
        let reference = WorkbenchEmptyWorkspaceView.toolbarMetrics(toolbarHeight: 52)
        #expect(reference.controlY == 14)
        #expect(reference.iconY == 17)
        #expect(reference.titleY == 17)
        #expect(reference.hairlineY == 51)

        let live = WorkbenchEmptyWorkspaceView.toolbarMetrics(toolbarHeight: 40)
        #expect(live.controlY == 8)
        #expect(live.iconY == 11)
        #expect(live.titleY == 11)
        #expect(live.hairlineY == 39)
        #expect(live.controlY + 24 <= 40)
        #expect(live.iconY + 18 <= 40)
    }

    @Test("Navigator chrome shifts with the live toolbar and keeps the compact footer selector (#767, #776)")
    func navigatorChromeOffsets() {
        let reference = WorkbenchNavigatorSidebarView.chromeOffsets(
            toolbarHeight: 52,
            isCompact: false,
            height: 1_000
        )
        #expect(reference.headerY == 100)
        #expect(reference.segmentY == 59)
        #expect(reference.treeTop == 124)
        #expect(reference.bodyOffsetY == 52)
        #expect(reference.sidebarToggleY == 14)

        let live = WorkbenchNavigatorSidebarView.chromeOffsets(
            toolbarHeight: 40,
            isCompact: false,
            height: 1_000
        )
        #expect(live.headerY == 88)
        #expect(live.segmentY == 47)
        #expect(live.treeTop == 112)
        #expect(live.bodyOffsetY == 40)
        #expect(live.sidebarToggleY == 8)

        let compact = WorkbenchNavigatorSidebarView.chromeOffsets(
            toolbarHeight: 40,
            isCompact: true,
            height: 416
        )
        #expect(compact.headerY == 6)
        #expect(compact.segmentY == 370)
        #expect(compact.treeTop == 30)
        #expect(compact.bodyOffsetY == 0)
        #expect(compact.segmentY > compact.treeTop)
    }

    @Test("Tree row geometry centers 26pt, 24pt, and enlarged rows without overlap (#767, #769)")
    func treeRowGeometryAcrossHeights() {
        let reference = WorkbenchTreeRowView.RowGeometry(
            mode: .solutionView,
            depth: 0,
            rowWidth: 248,
            rowHeight: 26
        )
        #expect(reference.verticalInset == 5)
        #expect(reference.iconY == 5)
        #expect(reference.labelY == 5)
        #expect(reference.chevronY == 7)
        #expect(reference.csharpY == 6)
        #expect(reference.badgeY == 6)
        #expect(reference.selectionWidth == 246)

        let live = WorkbenchTreeRowView.RowGeometry(
            mode: .solutionView,
            depth: 1,
            rowWidth: 248,
            rowHeight: 24
        )
        #expect(live.verticalInset == 4)
        #expect(live.iconY == 4)
        #expect(live.labelY == 4)
        #expect(live.chevronY == 6)
        #expect(live.csharpY == 5)
        #expect(live.iconY + 16 <= 24)
        #expect(live.labelY + 16 <= 24)

        let liveFileView = WorkbenchTreeRowView.RowGeometry(
            mode: .fileView,
            depth: 0,
            rowWidth: 248,
            rowHeight: 24
        )
        #expect(liveFileView.chevronY == 5.5)
        #expect(liveFileView.csharpY == 4)
        #expect(liveFileView.selectionX == 0)
        #expect(liveFileView.selectionWidth == 248)

        // Larger text/host rows grow instead of squeezing neighboring controls.
        let enlarged = WorkbenchTreeRowView.RowGeometry(
            mode: .solutionView,
            depth: 0,
            rowWidth: 248,
            rowHeight: 34
        )
        #expect(enlarged.verticalInset == 9)
        #expect(enlarged.iconY == 9)
        #expect(enlarged.labelY == 9)
        #expect(enlarged.chevronY == 11)
        #expect(enlarged.iconY + 16 <= 34)
    }

    @Test("Sidebar divider snaps to standard and Retina pixel grids (#767)")
    func dividerPixelAlignment() {
        let standard = WorkbenchNavigatorSidebarView.pixelAlignedDividerX(
            containerWidth: 264,
            scale: 1
        )
        #expect(standard == 263)
        #expect((standard * 1).rounded() == standard)

        let retina = WorkbenchNavigatorSidebarView.pixelAlignedDividerX(
            containerWidth: 264,
            scale: 2
        )
        #expect(retina == 263)
        #expect((retina * 2).rounded() == retina * 2)

        let fractionalRetina = WorkbenchNavigatorSidebarView.pixelAlignedDividerX(
            containerWidth: 264.3,
            scale: 2
        )
        #expect(abs(fractionalRetina - 263) < 0.0001)
        #expect((fractionalRetina * 2).rounded() == fractionalRetina * 2)
        #expect(fractionalRetina + MinkMetrics.hairlineThickness <= 264.3)

        let fractionalStandard = WorkbenchNavigatorSidebarView.pixelAlignedDividerX(
            containerWidth: 264.7,
            scale: 1
        )
        #expect(fractionalStandard == 263)
        #expect((fractionalStandard * 1).rounded() == fractionalStandard)
    }

    // MARK: - #791 dirty tab affordances and safe close requests

    @Test("Dirty tabs stay distinguishable and reveal close on hover or keyboard focus (#791)")
    func dirtyTabAffordances() {
        let dirtyAtRest = WorkbenchTabStripView.affordanceVisibility(
            isActive: true,
            isDirty: true,
            isPinned: false,
            isHovered: false,
            isCloseHovered: false,
            isKeyboardCloseFocused: false,
            showsActiveCleanCloseButton: true
        )
        #expect(!dirtyAtRest.showsCloseButton)
        #expect(dirtyAtRest.showsDirtyDot)
        #expect(!dirtyAtRest.showsCloseFocusRing)

        let dirtyHover = WorkbenchTabStripView.affordanceVisibility(
            isActive: true,
            isDirty: true,
            isPinned: false,
            isHovered: true,
            isCloseHovered: false,
            isKeyboardCloseFocused: false,
            showsActiveCleanCloseButton: true
        )
        #expect(dirtyHover.showsCloseButton)
        #expect(!dirtyHover.showsDirtyDot)
        #expect(!dirtyHover.showsHoveredClosePill)

        let dirtyCloseHover = WorkbenchTabStripView.affordanceVisibility(
            isActive: false,
            isDirty: true,
            isPinned: false,
            isHovered: true,
            isCloseHovered: true,
            isKeyboardCloseFocused: false,
            showsActiveCleanCloseButton: true
        )
        #expect(dirtyCloseHover.showsCloseButton)
        #expect(dirtyCloseHover.showsHoveredClosePill)
        #expect(!dirtyCloseHover.showsDirtyDot)

        let dirtyKeyboardFocus = WorkbenchTabStripView.affordanceVisibility(
            isActive: false,
            isDirty: true,
            isPinned: false,
            isHovered: false,
            isCloseHovered: false,
            isKeyboardCloseFocused: true,
            showsActiveCleanCloseButton: true
        )
        #expect(dirtyKeyboardFocus.showsCloseButton)
        #expect(dirtyKeyboardFocus.showsCloseFocusRing)
        #expect(!dirtyKeyboardFocus.showsDirtyDot)
        #expect(!dirtyKeyboardFocus.showsHoveredClosePill)

        let cleanActive = WorkbenchTabStripView.affordanceVisibility(
            isActive: true,
            isDirty: false,
            isPinned: false,
            isHovered: false,
            isCloseHovered: false,
            isKeyboardCloseFocused: false,
            showsActiveCleanCloseButton: true
        )
        #expect(cleanActive.showsCloseButton)
        #expect(!cleanActive.showsDirtyDot)

        let cleanInactive = WorkbenchTabStripView.affordanceVisibility(
            isActive: false,
            isDirty: false,
            isPinned: false,
            isHovered: false,
            isCloseHovered: false,
            isKeyboardCloseFocused: false,
            showsActiveCleanCloseButton: true
        )
        #expect(!cleanInactive.showsCloseButton)
        #expect(!cleanInactive.showsDirtyDot)

        let pinnedDirtyHover = WorkbenchTabStripView.affordanceVisibility(
            isActive: true,
            isDirty: true,
            isPinned: true,
            isHovered: true,
            isCloseHovered: false,
            isKeyboardCloseFocused: false,
            showsActiveCleanCloseButton: true
        )
        #expect(pinnedDirtyHover.showsCloseButton)
        #expect(!pinnedDirtyHover.showsDirtyDot)
    }

    @Test("Dirty state never changes tab width or neighbor positions (#791)")
    func dirtyStateDoesNotShiftLayout() {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            modelsDirty: true,
            orderServiceDirty: false
        )
        let dirtyLayouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: vm.activeDocumentId
        )
        let cleanDocuments = vm.openDocuments.map { document in
            var copy = document
            copy.isDirty = false
            return copy
        }
        let cleanLayouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: cleanDocuments,
            activeDocumentId: vm.activeDocumentId
        )

        #expect(dirtyLayouts.map(\.id) == cleanLayouts.map(\.id))
        #expect(dirtyLayouts.map(\.x) == cleanLayouts.map(\.x))
        #expect(dirtyLayouts.map(\.width) == cleanLayouts.map(\.width))
        #expect(dirtyLayouts.map(\.closePillX) == cleanLayouts.map(\.closePillX))
        #expect(dirtyLayouts.first(where: { $0.id == Self.modelsOrderID })?.document.isDirty == true)
    }

    @Test("Closing a background tab preserves the active editor; cancel and pending keep state (#791)")
    func backgroundTabClosePreservesActiveEditor() throws {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            modelsDirty: true,
            orderServiceDirty: true
        )
        let activeID = try #require(vm.activeDocumentId)
        #expect(activeID == Self.modelsOrderID)
        #expect(vm.openDocumentIds.contains(Self.orderServiceID))
        vm.updateCursor(line: 12, column: 3, for: activeID)

        // Dirty background close queues a pending decision without changing tabs.
        vm.requestCloseTab(Self.orderServiceID)
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.pendingTransition != nil)
        #expect(vm.openDocumentIds.contains(Self.orderServiceID))
        #expect(vm.documents[Self.orderServiceID]?.isDirty == true)

        // Cancelling leaves the tab, its contents, and the active editor intact.
        vm.cancelPendingTransition()
        #expect(vm.pendingTransition == nil)
        #expect(vm.openDocumentIds.contains(Self.orderServiceID))
        #expect(vm.documents[Self.orderServiceID]?.isDirty == true)
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.documents[activeID]?.cursorLine == 12)
        #expect(vm.documents[activeID]?.cursorColumn == 3)

        // A clean background close removes only that document.
        #expect(vm.documents[Self.contractsOrderID]?.isDirty == false)
        vm.requestCloseTab(Self.contractsOrderID)
        #expect(!vm.openDocumentIds.contains(Self.contractsOrderID))
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.documents[activeID]?.cursorLine == 12)
    }

    @Test("Tab strip exposes close, new, and chooser labels at the live height (#768, #791)")
    func tabStripAccessibilityLabels() throws {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            modelsDirty: true,
            orderServiceDirty: true
        )
        let elements = AccessibilityAuditHelper.audit(
            WorkbenchTabStripView(
                viewModel: vm,
                presentationState: .enhanced(),
                height: WorkbenchTabStripView.liveHeight
            ),
            size: CGSize(width: 900, height: WorkbenchTabStripView.liveHeight)
        )
        let byID = Dictionary(
            elements.compactMap { element in
                element.identifier.map { ($0, element) }
            },
            uniquingKeysWith: { first, _ in first }
        )

        #expect(byID["workbench.tab.new"]?.label == "New file")
        #expect(byID["workbench.tab.chooser"]?.label == "Open documents chooser")
        #expect(
            byID["workbench.tab.close.\(Self.modelsOrderID)"]?.label
                == "Close Order.cs (unsaved changes)"
        )
        let activeTab = try #require(byID["workbench.tab.\(Self.modelsOrderID)"])
        #expect(abs(activeTab.frame.height - 28) < 1)
    }

    // MARK: - #769 focus, hover, and selection

    @Test("Tree hover preserves selection and focus ring follows sidebar keyboard focus (#769)")
    func treeRowSelectionAndFocusStates() {
        let selectedHovered = WorkbenchTreeRowView.visualState(
            isSelected: true,
            isWindowActive: true,
            isHovered: true,
            isKeyboardFocused: false
        )
        #expect(selectedHovered.showsSelection)
        #expect(!selectedHovered.showsInactiveSelection)
        #expect(!selectedHovered.showsHoverHighlight)
        #expect(!selectedHovered.showsFocusRing)

        let selectedFocused = WorkbenchTreeRowView.visualState(
            isSelected: true,
            isWindowActive: true,
            isHovered: false,
            isKeyboardFocused: true
        )
        #expect(selectedFocused.showsSelection)
        #expect(selectedFocused.showsFocusRing)

        let unfocusedSelection = WorkbenchTreeRowView.visualState(
            isSelected: true,
            isWindowActive: true,
            isHovered: false,
            isKeyboardFocused: false
        )
        #expect(unfocusedSelection.showsSelection)
        #expect(!unfocusedSelection.showsFocusRing)

        let inactiveSelection = WorkbenchTreeRowView.visualState(
            isSelected: true,
            isWindowActive: false,
            isHovered: false,
            isKeyboardFocused: true
        )
        #expect(inactiveSelection.showsSelection)
        #expect(inactiveSelection.showsInactiveSelection)
        #expect(!inactiveSelection.showsFocusRing)

        let hoveredUnselected = WorkbenchTreeRowView.visualState(
            isSelected: false,
            isWindowActive: true,
            isHovered: true,
            isKeyboardFocused: false
        )
        #expect(!hoveredUnselected.showsSelection)
        #expect(hoveredUnselected.showsHoverHighlight)
        #expect(!hoveredUnselected.showsFocusRing)
    }

    // MARK: - #776 navigator, compact selector, and empty workspace toggle

    @Test("Toggling the sidebar twice restores its width and selection (#776)")
    func sidebarToggleRestoresWidthAndSelection() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.setSidebarWidth(312)
        let selection = try #require(vm.selectedNodeId(for: vm.explorerMode))
        #expect(vm.preferredSidebarWidth == 312)

        vm.toggleSidebar()
        #expect(!vm.isSidebarVisible)
        #expect(vm.preferredSidebarWidth == 312)
        #expect(vm.selectedNodeId(for: vm.explorerMode) == selection)

        vm.toggleSidebar()
        #expect(vm.isSidebarVisible)
        #expect(vm.preferredSidebarWidth == 312)
        #expect(vm.selectedNodeId(for: vm.explorerMode) == selection)
    }

    @Test("Sidebar and empty workspace toggles report the next action (#776, #768)")
    func actionSpecificNavigatorToggleNames() throws {
        let emptyHidden = AccessibilityAuditHelper.audit(
            WorkbenchEmptyWorkspaceView(),
            size: CGSize(width: 940, height: 560)
        )
        let hiddenToggle = try #require(
            emptyHidden.first { $0.identifier == "workbench.emptyWorkspace.toggleSidebar" }
        )
        #expect(hiddenToggle.label == "Show Navigator")

        let emptyShown = AccessibilityAuditHelper.audit(
            WorkbenchEmptyWorkspaceView(sidebarWidth: 250),
            size: CGSize(width: 940, height: 560)
        )
        let shownToggle = try #require(
            emptyShown.first { $0.identifier == "workbench.emptyWorkspace.toggleSidebar" }
        )
        #expect(shownToggle.label == "Hide Navigator")

        let emptyActions = Set(emptyHidden.compactMap(\.identifier))
        #expect(emptyActions.contains("workbench.emptyWorkspace.search"))
        #expect(emptyActions.contains("workbench.emptyWorkspace.overflow"))
        #expect(emptyActions.contains("workbench.emptyWorkspace.openProject"))
        #expect(emptyActions.contains("workbench.emptyWorkspace.openFile"))
        #expect(emptyActions.contains("workbench.emptyWorkspace.newFile"))

        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        let navigator = AccessibilityAuditHelper.audit(
            WorkbenchNavigatorSidebarView(viewModel: vm),
            size: CGSize(width: 264, height: 760)
        )
        let navigatorByID = Dictionary(
            navigator.compactMap { element in
                element.identifier.map { ($0, element) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        #expect(navigatorByID["workbench.sidebar.toggle"]?.label == "Hide Sidebar")
        #expect(navigatorByID["workbench.sidebar.new"]?.label == "New file")
        #expect(navigatorByID["workbench.sidebar.collapse"]?.label == "Collapse all")
        #expect(navigatorByID["workbench.sidebar.filter.clear"] == nil)
    }

    @Test("View selector is reachable exactly once in standard and compact footer layouts (#776)")
    func viewSelectorReachableOnce() {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()

        let standard = AccessibilityAuditHelper.audit(
            WorkbenchNavigatorSidebarView(viewModel: vm),
            size: CGSize(width: 264, height: 760)
        )
        #expect(
            standard.filter { $0.identifier == "workbench.explorer.solutionView" }.count == 1
        )
        #expect(
            standard.filter { $0.identifier == "workbench.explorer.fileView" }.count == 1
        )

        let compact = AccessibilityAuditHelper.audit(
            WorkbenchNavigatorSidebarView(
                viewModel: vm,
                layoutStyle: .compactCheckpoint,
                toolbarHeight: WorkbenchNavigatorSidebarView.liveToolbarHeight,
                rowHeight: WorkbenchTreeRowView.liveRowHeight
            ),
            size: CGSize(width: 264, height: 416)
        )
        #expect(
            compact.filter { $0.identifier == "workbench.explorer.solutionView" }.count == 1
        )
        #expect(
            compact.filter { $0.identifier == "workbench.explorer.fileView" }.count == 1
        )
        #expect(!compact.contains { $0.identifier == "workbench.sidebar.filter" })
    }

    // MARK: - #768/#776/#769 rails

    @Test("Rails expose action-specific inspector control and purpose labels (#768, #769, #776)")
    func railsExposeLabelsAndActionSpecificToggle() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()

        let leftRail = AccessibilityAuditHelper.audit(
            WorkbenchLeftToolRailView(viewModel: vm),
            size: CGSize(width: 40, height: 600)
        )
        let leftByID = Dictionary(
            leftRail.compactMap { element in
                element.identifier.map { ($0, element) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        #expect(leftByID["workbench.rail.settings"]?.label == "Settings")
        #expect(leftByID["workbench.rail.explorer"]?.label == "Explorer")
        #expect(leftByID["workbench.rail.git"]?.label == "Git")
        #expect(leftByID["workbench.rail.pullRequests"]?.label == "Pull Requests")
        #expect(leftByID["workbench.rail.nuGetManager"]?.label == "NuGet Manager")
        #expect(leftByID["workbench.rail.debug"]?.label == "Debug")

        let rightHidden = AccessibilityAuditHelper.audit(
            WorkbenchRightToolRailView(viewModel: vm, selectedTab: nil),
            size: CGSize(width: 40, height: 760)
        )
        let rightHiddenDock = try #require(
            rightHidden.first { $0.identifier == "workbench.rail.dockToRight" }
        )
        #expect(rightHiddenDock.label == "Show Inspector")

        let rightShown = AccessibilityAuditHelper.audit(
            WorkbenchRightToolRailView(viewModel: vm, selectedTab: .properties),
            size: CGSize(width: 40, height: 760)
        )
        let rightShownDock = try #require(
            rightShown.first { $0.identifier == "workbench.rail.dockToRight" }
        )
        #expect(rightShownDock.label == "Hide Inspector")
        let rightByID = Set(rightShown.compactMap(\.identifier))
        #expect(rightByID.contains("workbench.rail.properties"))
        #expect(rightByID.contains("workbench.rail.tests"))
        #expect(rightByID.contains("workbench.rail.extensions"))
    }
}
