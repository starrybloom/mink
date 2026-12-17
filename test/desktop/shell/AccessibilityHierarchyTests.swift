import CoreFoundation
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Shell accessibility hierarchy")
    @MainActor
    struct AccessibilityHierarchyTests {
    /// Swift Testing drives tests from a main run-loop drain, and
    /// `AccessibilityAuditHelper` calls `NSApp.nextEvent`. Pump the stopped mode
    /// once so the process stays alive for the runner to report results.
    private func clearPendingMainRunLoopStop() {
        _ = CFRunLoopRunInMode(.defaultMode, 0.001, false)
    }

    private func audit<V: View>(_ view: V, size: CGSize) -> [AccessibleElementSnapshot] {
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }
        return AccessibilityAuditHelper.audit(view, size: size)
    }

    @Test("Home distinguishes same-named recents by path and exposes pinned status to VoiceOver (#803)")
    func homeAccessibilityDistinguishesRecentsAndPinnedStatus() throws {
        let alpha = RecentWorkspace(
            name: "Api.csproj",
            displayPath: "~/Work/Alpha",
            fullPath: "~/Work/Alpha/Api.csproj",
            kind: .project,
            lastOpenedLabel: "Today",
            isPinned: true,
            availability: .available
        )
        let beta = RecentWorkspace(
            name: "Api.csproj",
            displayPath: "~/Work/Beta",
            fullPath: "~/Work/Beta/Api.csproj",
            kind: .project,
            lastOpenedLabel: "Yesterday",
            isPinned: false,
            availability: .available
        )
        let home = HomeViewModel(recents: [alpha, beta])
        let state = DesktopShellState(homeViewModel: home)

        let elements = audit(RootView(shellState: state), size: MinkMetrics.homeWindowSize)

        let alphaID = "home.recentRow.\(alpha.id.uuidString)"
        let betaID = "home.recentRow.\(beta.id.uuidString)"
        let alphaElement = try #require(elements.first { $0.identifier == alphaID })
        let betaElement = try #require(elements.first { $0.identifier == betaID })
        let alphaLabel = alphaElement.label ?? alphaElement.title ?? ""
        let betaLabel = betaElement.label ?? betaElement.title ?? ""

        #expect(alphaLabel.contains("Api.csproj"))
        #expect(betaLabel.contains("Api.csproj"))
        #expect(alphaLabel.contains("~/Work/Alpha/Api.csproj"))
        #expect(betaLabel.contains("~/Work/Beta/Api.csproj"))
        #expect(alphaLabel != betaLabel)
        #expect(alphaLabel.localizedCaseInsensitiveContains("pinned"))
        #expect(!betaLabel.localizedCaseInsensitiveContains("pinned"))
        #expect(alphaElement.role == "AXButton")

        let allLabels = elements.compactMap(\.label) + elements.compactMap(\.title)
        #expect(!allLabels.contains { $0.localizedCaseInsensitiveContains("backend") })
        #expect(!allLabels.contains("Git"))
        clearPendingMainRunLoopStop()
    }

    @Test("Workbench exposes active tab, sidebar toggle, toolbar controls, and hides collapsed regions (#803)")
    func workbenchAccessibilityTree() throws {
        let viewModel = SampleHarborWorkspace.makeViewModel(for: .debug)
        let state = DesktopShellState(workbenchViewModel: viewModel)
        state.surface = .workbench

        let elements = audit(RootView(shellState: state), size: MinkMetrics.workbenchWindowSize)
        let identifiers = Set(elements.compactMap(\.identifier))

        #expect(identifiers.contains("workbench.tab.OrderService.cs"))
        #expect(identifiers.contains("workbench.sidebar.toggle"))
        #expect(identifiers.contains("workbench.toolbar.run"))
        #expect(identifiers.contains("workbench.toolbar.search"))
        #expect(identifiers.contains("workbench.bottomPanel.tab.debugConsole"))

        let activeTab = try #require(elements.first { $0.identifier == "workbench.tab.OrderService.cs" })
        let activeLabel = activeTab.label ?? activeTab.title ?? ""
        #expect(activeLabel.contains("OrderService.cs"))
        #expect(activeLabel.localizedCaseInsensitiveContains("active"))

        let sidebarToggle = try #require(elements.first { $0.identifier == "workbench.sidebar.toggle" })
        let sidebarLabel = sidebarToggle.label ?? sidebarToggle.title ?? ""
        #expect(sidebarLabel.localizedCaseInsensitiveContains("sidebar"))

        let runControl = try #require(elements.first { $0.identifier == "workbench.toolbar.run" })
        let runLabel = runControl.label ?? runControl.title ?? ""
        // The debug fixture starts paused, so the primary run control offers Continue.
        #expect(["Run", "Pause", "Continue"].contains(runLabel))

        let searchControl = try #require(elements.first { $0.identifier == "workbench.toolbar.search" })
        let searchLabel = searchControl.label ?? searchControl.title ?? ""
        #expect(searchLabel == "Search")

        // Collapse the sidebar and bottom panel; both disappear from the accessibility tree.
        viewModel.toggleSidebar()
        viewModel.toggleBottomPanel()
        #expect(!viewModel.isSidebarVisible)
        #expect(!viewModel.bottomPanelVisible)

        let collapsedElements = audit(RootView(shellState: state), size: MinkMetrics.workbenchWindowSize)
        let collapsedIdentifiers = Set(collapsedElements.compactMap(\.identifier))

        #expect(!collapsedIdentifiers.contains("workbench.sidebar.toggle"))
        #expect(!collapsedIdentifiers.contains("workbench.toolbar.toggleSidebar"))
        #expect(!collapsedIdentifiers.contains("workbench.toolbar.toggleInspector"))
        #expect(!collapsedIdentifiers.contains("workbench.sidebar.filter"))
        #expect(!collapsedIdentifiers.contains("workbench.bottomPanel.tab.debugConsole"))
        #expect(!collapsedIdentifiers.contains("workbench.bottomPanel.close"))

        // Editor chrome and toolbar controls remain exposed.
        #expect(collapsedIdentifiers.contains("workbench.tab.OrderService.cs"))
        #expect(collapsedIdentifiers.contains("workbench.toolbar.run"))
        #expect(collapsedIdentifiers.contains("workbench.toolbar.search"))
        clearPendingMainRunLoopStop()
    }

    @Test("Home distinguishes same-named Harbor solutions by parent path, kind, and pin state (#803)")
    func homeDistinguishesSameNamedHarborByPathKindAndPin() throws {
        let pinnedSolution = RecentWorkspace(
            name: "Harbor",
            displayPath: "~/Developer/Harbor",
            fullPath: "~/Developer/Harbor/Harbor.sln",
            kind: .solution,
            lastOpenedLabel: "2 min ago",
            isPinned: true
        )
        let recentSolution = RecentWorkspace(
            name: "Harbor",
            displayPath: "~/Work/Harbor",
            fullPath: "~/Work/Harbor/Harbor.sln",
            kind: .solution,
            lastOpenedLabel: "Yesterday",
            isPinned: false
        )
        let project = RecentWorkspace(
            name: "Harbor",
            displayPath: "~/Developer/Portable",
            fullPath: "~/Developer/Portable/Harbor.csproj",
            kind: .project,
            lastOpenedLabel: "Monday",
            isPinned: false
        )

        let state = DesktopShellState(
            homeViewModel: HomeViewModel(recents: [pinnedSolution, recentSolution, project])
        )
        let elements = audit(RootView(shellState: state), size: MinkMetrics.homeWindowSize)

        func label(for workspace: RecentWorkspace) throws -> String {
            let element = try #require(
                elements.first { $0.identifier == "home.recentRow.\(workspace.id.uuidString)" }
            )
            return element.label ?? element.title ?? ""
        }

        let pinnedLabel = try label(for: pinnedSolution)
        let recentLabel = try label(for: recentSolution)
        let projectLabel = try label(for: project)

        #expect(pinnedLabel.contains("~/Developer/Harbor/Harbor.sln"))
        #expect(recentLabel.contains("~/Work/Harbor/Harbor.sln"))
        #expect(projectLabel.contains("~/Developer/Portable/Harbor.csproj"))
        #expect(pinnedLabel.localizedCaseInsensitiveContains("solution"))
        #expect(projectLabel.localizedCaseInsensitiveContains("project"))
        #expect(pinnedLabel.localizedCaseInsensitiveContains("pinned"))
        #expect(!recentLabel.localizedCaseInsensitiveContains("pinned"))
        #expect(!projectLabel.localizedCaseInsensitiveContains("pinned"))
        #expect(Set([pinnedLabel, recentLabel, projectLabel]).count == 3)
        clearPendingMainRunLoopStop()
    }

    @Test("Picker cancel returns to Home with selection and focus state intact (#799, #803)")
    func pickerCancelReturnsFocusAndSelection() async throws {
        let workspace = RecentWorkspace(
            name: "Atlas.sln",
            displayPath: "~/Developer/Atlas",
            fullPath: "~/Developer/Atlas/Atlas.sln",
            kind: .solution,
            lastOpenedLabel: "Today"
        )
        let home = HomeViewModel(recents: [workspace], selectedWorkspaceID: workspace.id)
        home.focusedWorkspaceID = workspace.id
        home.isSearchFocused = true
        let picker = MockWorkspacePickerService(result: nil)
        let state = DesktopShellState(pickerService: picker, homeViewModel: home)

        await state.openProjectOrSolution()
        await state.openFolder()
        await state.openFile()

        #expect(picker.requests.count == 3)
        #expect(state.surface == .home)
        #expect(state.homeViewModel.selectedWorkspaceID == workspace.id)
        #expect(state.homeViewModel.focusedWorkspaceID == workspace.id)
        #expect(state.homeViewModel.isSearchFocused)

        let elements = audit(RootView(shellState: state), size: MinkMetrics.homeWindowSize)
        #expect(elements.contains { $0.identifier == "home.recentRow.\(workspace.id.uuidString)" })
        #expect(elements.contains { $0.identifier == "home.searchField" })
        #expect(!elements.contains { ($0.identifier ?? "").hasPrefix("workbench.") })
        clearPendingMainRunLoopStop()
    }

    @Test("Duplicate Order.cs tabs expose Models vs Contracts and active state to VoiceOver (#803)")
    func duplicateTabsDistinguishParentFolders() throws {
        let viewModel = WorkbenchCheckpointFixtures.makeViewModel()
        let state = DesktopShellState(workbenchViewModel: viewModel)
        state.surface = .workbench

        let elements = audit(RootView(shellState: state), size: MinkMetrics.workbenchWindowSize)
        let modelsID = "workbench.tab.\(WorkbenchCheckpointFixtures.modelsOrderDocumentID)"
        let contractsID = "workbench.tab.\(WorkbenchCheckpointFixtures.contractsOrderDocumentID)"
        let modelsTab = try #require(elements.first { $0.identifier == modelsID })
        let contractsTab = try #require(elements.first { $0.identifier == contractsID })
        let modelsLabel = modelsTab.label ?? modelsTab.title ?? ""
        let contractsLabel = contractsTab.label ?? contractsTab.title ?? ""

        #expect(modelsLabel.contains("Order.cs"))
        #expect(contractsLabel.contains("Order.cs"))
        #expect(modelsLabel.contains("Models"))
        #expect(contractsLabel.contains("Contracts"))
        #expect(modelsLabel.localizedCaseInsensitiveContains("active"))
        #expect(!contractsLabel.localizedCaseInsensitiveContains("active"))
        #expect(modelsLabel != contractsLabel)
        clearPendingMainRunLoopStop()
    }

    @Test("Toolbar exposes Hide Navigator toggle and More Toolbar Actions menu button (#775, #803)")
    func toolbarExposesNavigatorToggleAndOverflow() throws {
        let viewModel = WorkbenchCheckpointFixtures.makeViewModel()
        let state = DesktopShellState(workbenchViewModel: viewModel)
        state.surface = .workbench

        let elements = audit(RootView(shellState: state), size: MinkMetrics.workbenchWindowSize)
        let overflow = try #require(elements.first { $0.identifier == "workbench.toolbar.overflow" })
        let overflowLabel = overflow.label ?? overflow.title ?? ""
        #expect(overflowLabel.localizedCaseInsensitiveContains("More"))
        #expect(overflowLabel.localizedCaseInsensitiveContains("Actions"))

        // Compact toolbar exposes the Hide/Show Navigator toggle label.
        let hideNavigator = audit(
            WorkbenchCompactToolbarView(isSidebarVisible: true),
            size: CGSize(width: 720, height: 52)
        )
        let hideToggle = try #require(
            hideNavigator.first { $0.identifier == "workbench.compactToolbar.toggleSidebar" }
        )
        #expect((hideToggle.label ?? hideToggle.title ?? "").contains("Hide Navigator"))

        let showNavigator = audit(
            WorkbenchCompactToolbarView(isSidebarVisible: false),
            size: CGSize(width: 720, height: 52)
        )
        let showToggle = try #require(
            showNavigator.first { $0.identifier == "workbench.compactToolbar.toggleSidebar" }
        )
        #expect((showToggle.label ?? showToggle.title ?? "").contains("Show Navigator"))
        #expect(
            WorkbenchOverflowAction.toggleNavigator.title(isNavigatorVisible: true) == "Hide Navigator"
        )
        #expect(
            WorkbenchOverflowAction.toggleNavigator.title(isNavigatorVisible: false) == "Show Navigator"
        )
        clearPendingMainRunLoopStop()
    }

    @Test("Close sheet exposes Save, Don't Save, and Cancel; cancel aborts and leaves edits dirty (#803)")
    func closeSheetCancelKeepsEditsDirty() throws {
        let viewModel = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            pinnedOrderService: false,
            modelsDirty: true,
            orderServiceDirty: false
        )
        let state = DesktopShellState(workbenchViewModel: viewModel)
        state.surface = .workbench

        #expect(state.requestCloseWindow() == false)
        #expect(
            state.activeTransition
                == .saveBeforeClosing(
                    documentId: WorkbenchCheckpointFixtures.modelsOrderDocumentID,
                    documentName: "Order.cs"
                )
        )

        let elements = audit(RootView(shellState: state), size: MinkMetrics.workbenchWindowSize)
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("dialog.confirmClose.title"))
        #expect(identifiers.contains("dialog.confirmClose.save"))
        #expect(identifiers.contains("dialog.confirmClose.dontSave"))
        #expect(identifiers.contains("dialog.confirmClose.cancel"))

        let actions = state.makeTransitionActions()
        actions.onCancelClose()
        #expect(!state.isReviewActive)
        #expect(state.activeTransition == nil)
        #expect(
            state.workbenchViewModel.documents[WorkbenchCheckpointFixtures.modelsOrderDocumentID]?.isDirty == true
        )
        #expect(
            state.workbenchViewModel.openDocumentIds.contains(
                WorkbenchCheckpointFixtures.modelsOrderDocumentID
            )
        )
        clearPendingMainRunLoopStop()
    }

    @Test("Issues hide restores editor focus/caret and Issues/Output switching preserves selection (#794, #796, #803)")
    func issuesHideRestoresCaretAndSwitchesWithOutput() throws {
        let viewModel = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            pinnedOrderService: false,
            modelsDirty: false,
            orderServiceDirty: false
        )
        viewModel.issues = WorkbenchDiagnostic.harborSample
        let firstIssue = try #require(viewModel.issues.first)
        viewModel.selectedIssueId = firstIssue.id
        viewModel.bottomPanelVisible = true
        viewModel.activeBottomPanelTab = .issues
        viewModel.focusedRegion = .bottomPanel
        viewModel.showsEditorCaret = true

        let state = DesktopShellState(workbenchViewModel: viewModel)
        state.surface = .workbench

        let visibleElements = audit(RootView(shellState: state), size: MinkMetrics.workbenchWindowSize)
        let visibleIDs = Set(visibleElements.compactMap(\.identifier))
        #expect(visibleIDs.contains(BottomPanelTab.issues.accessibilityIdentifier))
        #expect(visibleIDs.contains("workbench.bottomPanel.close"))

        // Switch Issues -> Output -> Issues without losing issue selection.
        viewModel.toggleOutputPanel()
        #expect(viewModel.bottomPanelVisible)
        #expect(viewModel.activeBottomPanelTab == .build)
        #expect(viewModel.selectedIssueId == firstIssue.id)

        viewModel.toggleIssuesPanel()
        #expect(viewModel.bottomPanelVisible)
        #expect(viewModel.activeBottomPanelTab == .issues)
        #expect(viewModel.selectedIssueId == firstIssue.id)

        // Hiding Issues from keyboard focus returns focus and caret to the editor.
        viewModel.focusedRegion = .bottomPanel
        viewModel.toggleIssuesPanel()
        #expect(!viewModel.bottomPanelVisible)
        #expect(viewModel.focusedRegion == .editor)
        #expect(viewModel.showsEditorCaret)

        let hiddenElements = audit(RootView(shellState: state), size: MinkMetrics.workbenchWindowSize)
        let hiddenIDs = Set(hiddenElements.compactMap(\.identifier))
        #expect(!hiddenIDs.contains(BottomPanelTab.issues.accessibilityIdentifier))
        #expect(!hiddenIDs.contains("workbench.issues.detail"))
        #expect(hiddenIDs.contains("workbench.tab.Invoice.cs") || hiddenIDs.contains("workbench.tab.Program.cs"))
        clearPendingMainRunLoopStop()
    }

    @Test("Hidden panels and decorative glyphs are skipped in accessibility hierarchy (#803)")
    func hiddenPanelsAndDecorativeGlyphsSkipped() {
        let homeState = DesktopShellState(homeViewModel: HomeViewModel())
        let homeElements = audit(RootView(shellState: homeState), size: MinkMetrics.homeWindowSize)
        #expect(!homeElements.contains { ($0.identifier ?? "").hasPrefix("workbench.") })
        #expect(homeElements.contains { $0.identifier == "home.openProjectOrSolution" })
        // Decorative traffic lights / welcome artwork are hidden from VoiceOver.
        #expect(!homeElements.contains { element in
            let role = element.role ?? ""
            return role == "AXImage" && (element.label ?? "").isEmpty
        })
        clearPendingMainRunLoopStop()

        let viewModel = WorkbenchCheckpointFixtures.makeViewModel()
        viewModel.isInspectorVisible = false
        viewModel.bottomPanelVisible = false
        let state = DesktopShellState(workbenchViewModel: viewModel)
        state.surface = .workbench
        let elements = audit(RootView(shellState: state), size: MinkMetrics.workbenchWindowSize)
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(!identifiers.contains("workbench.properties.inspector"))
        #expect(!identifiers.contains("workbench.properties.title"))
        #expect(!identifiers.contains(where: { $0.contains("bottomPanel.tab") }))
        #expect(!identifiers.contains(where: { $0.contains("decorative") }))
        #expect(!elements.contains { element in
            let role = element.role ?? ""
            let label = element.label ?? element.title ?? ""
            return role == "AXImage" && label.isEmpty
        })
        clearPendingMainRunLoopStop()
    }
    }
}
