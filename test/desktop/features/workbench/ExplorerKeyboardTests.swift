import CoreGraphics
import Foundation
@testable import MinkFeatures
import Testing

/// Keyboard navigation, typeahead, activation, refresh, and VoiceOver
/// coverage for the explorer tree (`#13`).
@Suite("Explorer keyboard navigation (#13)")
@MainActor
struct ExplorerKeyboardTests {
    private static let modelsPath = "solution.Models"
    private static let controllersPath = "solution.Controllers"

    // MARK: - Arrow navigation and collapse/expand

    @Test("Up and Down skip collapsed descendants and only highlight rows")
    func arrowKeysSkipCollapsedDescendantsWithoutActivating() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let activeBefore = vm.activeDocumentId
        let openBefore = vm.openDocumentIds

        vm.highlightExplorerNode(Self.controllersPath)
        #expect(vm.handleExplorerKeyboard(.moveDown)
            == .handled(announcement: "OrdersController.cs, level 4"))
        #expect(vm.selectedNodeId(for: .solutionView) == "solution.Controllers.OrdersController.cs")

        vm.highlightExplorerNode(Self.controllersPath)
        let collapsed = vm.handleExplorerKeyboard(.collapseOrParent)
        #expect(collapsed.isHandled)
        let collapseText = try #require(collapsed.announcement)
        #expect(collapseText.contains("Controllers"))
        #expect(collapseText.contains("level 3"))
        #expect(collapseText.contains("collapsed"))
        #expect(!vm.isNodeExpanded(Self.controllersPath, in: .solutionView))

        // Collapsed children are hidden, so Down lands on the next sibling.
        vm.highlightExplorerNode(Self.controllersPath)
        let down = vm.handleExplorerKeyboard(.moveDown)
        #expect(vm.selectedNodeId(for: .solutionView) == Self.modelsPath)
        #expect(down.announcement?.contains("Models") == true)

        // Moving and selecting never opens a document by itself.
        #expect(vm.activeDocumentId == activeBefore)
        #expect(vm.openDocumentIds == openBefore)
        #expect(vm.focusedRegion == .sidebar)
    }

    @Test("Left collapses or moves to the parent and Right expands")
    func leftAndRightNavigateAndToggleBranches() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let activeBefore = vm.activeDocumentId

        vm.highlightExplorerNode(Self.modelsPath)
        let upToParent = vm.handleExplorerKeyboard(.collapseOrParent)
        #expect(upToParent.isHandled)
        #expect(vm.selectedNodeId(for: .solutionView) == Self.modelsPath)
        // Models is expanded, so Left collapses it rather than moving up.
        #expect(!vm.isNodeExpanded(Self.modelsPath, in: .solutionView))
        #expect(upToParent.announcement?.contains("collapsed") == true)

        // Re-expanding makes the child visible again.
        vm.highlightExplorerNode(Self.modelsPath)
        let right = vm.handleExplorerKeyboard(.expand)
        #expect(right.isHandled)
        #expect(vm.isNodeExpanded(Self.modelsPath, in: .solutionView))
        #expect(right.announcement?.contains("expanded") == true)

        vm.highlightExplorerNode("solution.Models.Order.cs")
        let parent = vm.handleExplorerKeyboard(.collapseOrParent)
        #expect(vm.selectedNodeId(for: .solutionView) == Self.modelsPath)
        #expect(parent.announcement?.contains("Models") == true)
        #expect(parent.announcement?.contains("level 3") == true)

        vm.highlightExplorerNode("solution.Harbor.Core")
        let root = vm.handleExplorerKeyboard(.collapseOrParent)
        #expect(vm.selectedNodeId(for: .solutionView) == "solution.Harbor")
        #expect(root.announcement?.contains("Harbor") == true)
        #expect(vm.activeDocumentId == activeBefore)
    }

    @Test("Right expands a collapsed branch and Return activates a file")
    func rightExpandsAndReturnActivates() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let activeBefore = vm.activeDocumentId

        vm.highlightExplorerNode("solution.Properties")
        let expand = vm.handleExplorerKeyboard(.expand)
        #expect(vm.isNodeExpanded("solution.Properties", in: .solutionView))
        #expect(expand.announcement?.contains("expanded") == true)

        // Return on a folder toggles expansion without opening an editor document.
        vm.highlightExplorerNode("solution.Properties")
        let folderActivate = vm.handleExplorerKeyboard(.activate)
        #expect(folderActivate.isHandled)
        #expect(!vm.isNodeExpanded("solution.Properties", in: .solutionView))
        #expect(vm.activeDocumentId == activeBefore)
        #expect(vm.focusedRegion == .sidebar)

        // Return on a file opens it and returns focus to the editor.
        vm.highlightExplorerNode("solution.Program.cs")
        let fileActivate = vm.handleExplorerKeyboard(.activate)
        #expect(fileActivate.isHandled)
        #expect(vm.activeDocumentId == "Program.cs")
        #expect(vm.openDocumentIds.contains("Program.cs"))
        #expect(vm.focusedRegion == .editor)
    }

    // MARK: - Typeahead prefix

    @Test("Typing a prefix selects a match and Escape clears the prefix")
    func typeaheadPrefixAndEscape() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let activeBefore = vm.activeDocumentId
        let t0 = Date(timeIntervalSince1970: 1_000)

        let first = vm.handleExplorerKeyboard(.typeCharacter("p"), now: t0)
        #expect(first.isHandled)
        #expect(vm.explorerPrefix == "p")
        #expect(vm.selectedNodeId(for: .solutionView) == "solution.Properties")

        let second = vm.handleExplorerKeyboard(.typeCharacter("r"), now: t0.addingTimeInterval(0.2))
        #expect(second.isHandled)
        #expect(vm.explorerPrefix == "pr")
        #expect(vm.selectedNodeId(for: .solutionView) == "solution.Properties")
        #expect(vm.activeDocumentId == activeBefore)
        #expect(vm.focusedRegion == .sidebar)

        let clear = vm.handleExplorerKeyboard(.clearPrefix)
        #expect(clear.isHandled)
        #expect(vm.explorerPrefix.isEmpty)

        // Clearing an already-empty prefix is ignored.
        #expect(vm.handleExplorerKeyboard(.clearPrefix) == .ignored)
    }

    @Test("Typeahead is case-insensitive, resets after a pause, and falls back to a new match")
    func typeaheadCaseTimeoutAndFallback() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let t0 = Date(timeIntervalSince1970: 2_000)

        vm.handleExplorerKeyboard(.typeCharacter("M"), now: t0)
        vm.handleExplorerKeyboard(.typeCharacter("o"), now: t0.addingTimeInterval(0.1))
        #expect(vm.explorerPrefix == "Mo")
        #expect(vm.selectedNodeId(for: .solutionView) == Self.modelsPath)

        // After the reset interval, a new character starts a fresh prefix.
        let later = t0.addingTimeInterval(5)
        vm.handleExplorerKeyboard(.typeCharacter("o"), now: later)
        #expect(vm.explorerPrefix == "o")
        #expect(vm.selectedNodeId(for: .solutionView) == "solution.Controllers.OrdersController.cs")

        // Extending a prefix that no longer matches retries the latest character.
        let fresh = later.addingTimeInterval(0.1)
        vm.handleExplorerKeyboard(.typeCharacter("r"), now: fresh)
        vm.handleExplorerKeyboard(.typeCharacter("q"), now: fresh.addingTimeInterval(0.1))
        #expect(vm.explorerPrefix == "q")
    }

    // MARK: - Refresh

    @Test("Only printable characters feed the typeahead prefix")
    func typedCharacterFiltering() {
        #expect(ExplorerKeyboard.typedCharacter(from: "a") == Character("a"))
        #expect(ExplorerKeyboard.typedCharacter(from: "ن") == Character("ن"))
        #expect(ExplorerKeyboard.typedCharacter(from: " ") == nil)
        #expect(ExplorerKeyboard.typedCharacter(from: "\n") == nil)
        #expect(ExplorerKeyboard.typedCharacter(from: "\u{7F}") == nil)
        #expect(ExplorerKeyboard.typedCharacter(from: "") == nil)
    }

    @Test("Refresh is gated by availability and reloads the active explorer tree")
    func refreshWiring() async throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        #expect(!vm.canRefreshExplorer)
        #expect(vm.handleExplorerKeyboard(.refresh) == .ignored)

        let refreshedRoot = WorkspaceTreeNode(
            id: "refreshed.root",
            name: "Refreshed",
            iconKind: .folder,
            depth: 0
        )
        vm.explorerLoader = { _, parent in
            guard parent == nil else { return ([], [:]) }
            return ([refreshedRoot], [:])
        }
        #expect(vm.canRefreshExplorer)

        let outcome = vm.handleExplorerKeyboard(.refresh)
        #expect(outcome == .handled(announcement: nil))

        for _ in 0..<200 {
            if vm.tree(for: .solutionView).first?.name == "Refreshed" { break }
            await Task.yield()
        }
        #expect(vm.tree(for: .solutionView).first?.id == "refreshed.root")
    }

    // MARK: - VoiceOver

    @Test("Tree rows expose name, level, expansion state, and selection to VoiceOver")
    func rowAccessibilityLabels() throws {
        let expandedFolder = WorkspaceTreeNode(
            id: "expanded",
            name: "Controllers",
            iconKind: .folder,
            depth: 2,
            isExpanded: true
        )
        let collapsedFolder = WorkspaceTreeNode(
            id: "collapsed",
            name: "Models",
            iconKind: .folder,
            depth: 2,
            isExpanded: false
        )
        let selectedFile = WorkspaceTreeNode(
            id: "file",
            name: "Order.cs",
            iconKind: .csharp,
            badge: "M",
            depth: 3,
            documentId: "Order.cs"
        )

        let expandedLabel = WorkbenchTreeRowView.accessibilityLabel(
            for: expandedFolder,
            isSelected: false
        )
        #expect(expandedLabel.contains("Controllers"))
        #expect(expandedLabel.contains("level 3"))
        #expect(expandedLabel.contains("expanded"))
        #expect(!expandedLabel.contains("selected"))

        let collapsedLabel = WorkbenchTreeRowView.accessibilityLabel(
            for: collapsedFolder,
            isSelected: false
        )
        #expect(collapsedLabel.contains("level 3"))
        #expect(collapsedLabel.contains("collapsed"))

        let fileLabel = WorkbenchTreeRowView.accessibilityLabel(
            for: selectedFile,
            isSelected: true
        )
        #expect(fileLabel.contains("Order.cs"))
        #expect(fileLabel.contains("level 4"))
        #expect(fileLabel.contains("selected"))
        #expect(fileLabel.contains("modified"))

        // Render the live sidebar and verify the labels reach the accessibility tree.
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        let elements = AccessibilityAuditHelper.audit(
            WorkbenchNavigatorSidebarView(viewModel: vm),
            size: CGSize(width: 264, height: 760)
        )
        let byID = Dictionary(
            elements.compactMap { element in element.identifier.map { ($0, element) } },
            uniquingKeysWith: { first, _ in first }
        )
        let selectedRow = try #require(byID["workbench.tree.node.solution.Models.Order.cs"])
        let selectedLabel = selectedRow.label ?? ""
        #expect(selectedLabel.contains("Order.cs"))
        #expect(selectedLabel.contains("level 4"))
        #expect(selectedLabel.contains("selected"))

        let expandedRow = try #require(byID["workbench.tree.node.solution.Harbor.Api"])
        let expandedRowLabel = expandedRow.label ?? ""
        #expect(expandedRowLabel.contains("Harbor.Api"))
        #expect(expandedRowLabel.contains("level 2"))
        #expect(expandedRowLabel.contains("expanded"))

        let collapsedRow = try #require(byID["workbench.tree.node.solution.Properties"])
        let collapsedRowLabel = collapsedRow.label ?? ""
        #expect(collapsedRowLabel.contains("Properties"))
        #expect(collapsedRowLabel.contains("level 3"))
        #expect(collapsedRowLabel.contains("collapsed"))
    }
}
