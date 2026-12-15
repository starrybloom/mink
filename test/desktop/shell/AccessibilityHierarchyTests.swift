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
        #expect(!collapsedIdentifiers.contains("workbench.sidebar.filter"))
        #expect(!collapsedIdentifiers.contains("workbench.bottomPanel.tab.debugConsole"))
        #expect(!collapsedIdentifiers.contains("workbench.bottomPanel.close"))

        // Editor chrome and toolbar controls remain exposed.
        #expect(collapsedIdentifiers.contains("workbench.tab.OrderService.cs"))
        #expect(collapsedIdentifiers.contains("workbench.toolbar.run"))
        #expect(collapsedIdentifiers.contains("workbench.toolbar.search"))
        clearPendingMainRunLoopStop()
    }
    }
}
