import AppKit
import Foundation
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
@Suite("Home keyboard, pins, copy, composition, and compact layout (#770, #771, #783, #786, #787, #798)")
@MainActor
struct HomeInteractionTests {
    private let sample = RecentWorkspace.sampleHarborSet

    private func workspace(named name: String) throws -> RecentWorkspace {
        try #require(sample.first { $0.name == name })
    }

    private func makeViewModel(recents: [RecentWorkspace] = RecentWorkspace.sampleHarborSet) -> HomeViewModel {
        HomeViewModel(recents: recents)
    }

    // MARK: - Pin store and keyboard pinning (#783)

    @Test
    func unpinningLastDefaultSurvivesRelaunch() {
        let store = InMemoryHomePinStore()
        let home = HomeViewModel(recents: sample, pinStore: store)
        for row in home.pinnedWorkspaces { home.togglePin(for: row.id) }
        let relaunched = HomeViewModel(pinStore: store)
        relaunched.recents = sample
        #expect(relaunched.pinnedWorkspaces.isEmpty)
    }

    @Test("Pin store reconnects when recents arrive later and preserves pins across relaunch")
    func pinStoreReconnectsWithShellAssignedRecents() throws {
        let harbor = try workspace(named: "Harbor.sln")
        let mink = try workspace(named: "Mink.sln")
        let atlas = try workspace(named: "Atlas.Api.csproj")
        let store = InMemoryHomePinStore()

        let viewModel = HomeViewModel(pinStore: store)
        viewModel.recents = RecentWorkspace.sampleHarborSet
        #expect(store.loadPinnedPaths() == [harbor.fullPath, mink.fullPath])

        viewModel.togglePin(for: atlas.id)
        #expect(store.loadPinnedPaths() == [harbor.fullPath, mink.fullPath, atlas.fullPath])

        viewModel.setPinned(false, for: mink.id)
        #expect(store.loadPinnedPaths() == [harbor.fullPath, atlas.fullPath])

        let added = RecentWorkspace(
            name: "New.sln",
            displayPath: "~/Developer/New",
            fullPath: "~/Developer/New/New.sln",
            kind: .solution,
            lastOpenedLabel: "Just now"
        )
        viewModel.recents.insert(added, at: 0)
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln", "Atlas.Api.csproj"])
        #expect(viewModel.recents.first { $0.id == added.id }?.isPinned == false)
        #expect(store.loadPinnedPaths() == [harbor.fullPath, atlas.fullPath])

        let relaunched = HomeViewModel(recents: RecentWorkspace.sampleHarborSet, pinStore: store)
        #expect(relaunched.pinnedWorkspaces.map(\.name) == ["Harbor.sln", "Atlas.Api.csproj"])
        #expect(relaunched.recentlyOpenedWorkspaces.map(\.name).contains("Mink.sln"))
    }

    @Test("Stored pins apply to a newly inserted matching workspace")
    func storedPinsApplyToNewlyInsertedWorkspace() {
        let store = InMemoryHomePinStore(pinnedPaths: ["~/Developer/New/New.sln"])
        let viewModel = HomeViewModel(pinStore: store)
        let added = RecentWorkspace(
            name: "New.sln",
            displayPath: "~/Developer/New",
            fullPath: "~/Developer/New/New.sln",
            kind: .solution,
            lastOpenedLabel: "Just now"
        )
        viewModel.recents = [added]
        #expect(viewModel.pinnedWorkspaces.map(\.id) == [added.id])
        #expect(store.loadPinnedPaths() == [added.fullPath])
    }

    @Test("Keyboard pin toggle works on the focused or selected row and persists")
    func keyboardPinToggle() throws {
        let atlas = try workspace(named: "Atlas.Api.csproj")
        let store = InMemoryHomePinStore(pinnedPaths: ["~/Developer/Harbor/Harbor.sln", "~/Developer/oss/mink-native/Mink.sln"])
        let viewModel = HomeViewModel(recents: sample, pinStore: store)
        #expect(!viewModel.togglePinForFocusedOrSelectedWorkspace())

        viewModel.selectedWorkspaceID = atlas.id
        viewModel.focusedWorkspaceID = atlas.id
        #expect(viewModel.togglePinForFocusedOrSelectedWorkspace())
        #expect(viewModel.selectedWorkspaceID == atlas.id)
        #expect(viewModel.focusedWorkspaceID == atlas.id)
        #expect(viewModel.focusRequest?.target == .workspace(atlas.id))
        #expect(viewModel.pinnedWorkspaces.filter { $0.id == atlas.id }.count == 1)
        #expect(store.loadPinnedPaths().contains(atlas.fullPath))

        #expect(viewModel.togglePinForFocusedOrSelectedWorkspace())
        #expect(!viewModel.pinnedWorkspaces.contains { $0.id == atlas.id })
        #expect(!store.loadPinnedPaths().contains(atlas.fullPath))
        #expect(viewModel.selectedWorkspaceID == atlas.id)
    }

    // MARK: - Context menu keyboard focus and copy path (#770, #771, #786)

    @Test("Keyboard context menu navigation activates pin and restores focus to the row")
    func keyboardContextMenuActsAndRestoresFocus() throws {
        let atlas = try workspace(named: "Atlas.Api.csproj")
        let store = InMemoryHomePinStore(pinnedPaths: ["~/Developer/Harbor/Harbor.sln", "~/Developer/oss/mink-native/Mink.sln"])
        let viewModel = HomeViewModel(recents: sample, pinStore: store)
        viewModel.selectedWorkspaceID = atlas.id
        viewModel.focusedWorkspaceID = atlas.id

        #expect(viewModel.openContextMenuForFocusedOrSelectedWorkspace())
        #expect(viewModel.activeContextMenuWorkspaceID == atlas.id)
        #expect(viewModel.contextMenuHighlightedAction == .togglePin)
        #expect(viewModel.focusRequest?.target == .contextMenu)

        viewModel.moveContextMenuHighlightDown()
        #expect(viewModel.contextMenuHighlightedAction == .showInFinder)
        viewModel.moveContextMenuHighlightUp()
        #expect(viewModel.contextMenuHighlightedAction == .togglePin)

        #expect(viewModel.handleReturnKey())
        #expect(viewModel.activeContextMenuWorkspaceID == nil)
        #expect(viewModel.pinnedWorkspaces.contains { $0.id == atlas.id })
        #expect(viewModel.focusedWorkspaceID == atlas.id)
        #expect(viewModel.focusRequest?.target == .workspace(atlas.id))
        #expect(store.loadPinnedPaths().contains(atlas.fullPath))
    }

    @Test("Dismissed context menu returns focus to its invoker row")
    func dismissedContextMenuRestoresInvokerFocus() throws {
        let atlas = try workspace(named: "Atlas.Api.csproj")
        let viewModel = makeViewModel()
        viewModel.selectedWorkspaceID = atlas.id

        #expect(viewModel.openContextMenuForFocusedOrSelectedWorkspace())
        #expect(viewModel.focusedWorkspaceID == atlas.id)
        #expect(viewModel.focusRequest?.target == .contextMenu)

        #expect(viewModel.handleEscape())
        #expect(viewModel.activeContextMenuWorkspaceID == nil)
        #expect(viewModel.selectedWorkspaceID == atlas.id)
        #expect(viewModel.focusedWorkspaceID == atlas.id)
        #expect(viewModel.focusRequest?.target == .workspace(atlas.id))
    }

    @Test("Copy Path writes the full path through the clipboard fallback and returns focus")
    func copyPathFallbackAndFocus() throws {
        let ledger = try workspace(named: "Ledger.sln")
        var writtenPaths: [String] = []
        let viewModel = HomeViewModel(recents: sample, writeToPasteboard: { path in
            writtenPaths.append(path)
            return true
        })
        viewModel.selectedWorkspaceID = ledger.id
        viewModel.focusedWorkspaceID = ledger.id

        #expect(viewModel.openContextMenuForFocusedOrSelectedWorkspace())
        viewModel.moveContextMenuHighlightDown()
        viewModel.moveContextMenuHighlightDown()
        #expect(viewModel.contextMenuHighlightedAction == .copyPath)
        #expect(viewModel.handleReturnKey())

        #expect(writtenPaths == [ledger.fullPath])
        #expect(viewModel.activeContextMenuWorkspaceID == nil)
        #expect(viewModel.selectedWorkspaceID == ledger.id)
        #expect(viewModel.focusedWorkspaceID == ledger.id)
        #expect(viewModel.focusRequest?.target == .workspace(ledger.id))

        // An explicit shell callback takes precedence over the clipboard fallback.
        var callbacks: [RecentWorkspace.ID] = []
        viewModel.onCopyPath = { callbacks.append($0.id) }
        #expect(viewModel.copyPath(for: ledger.id))
        #expect(callbacks == [ledger.id])
        #expect(writtenPaths == [ledger.fullPath])
    }

    @Test("Removing from the context menu restores focus to the surviving row or primary action")
    func contextMenuRemovalRestoresFocus() throws {
        let harbor = try workspace(named: "Harbor.sln")
        let mink = try workspace(named: "Mink.sln")
        let viewModel = makeViewModel()
        viewModel.selectedWorkspaceID = harbor.id
        viewModel.focusedWorkspaceID = harbor.id

        #expect(viewModel.openContextMenuForFocusedOrSelectedWorkspace())
        viewModel.moveContextMenuHighlightDown()
        viewModel.moveContextMenuHighlightDown()
        viewModel.moveContextMenuHighlightDown()
        #expect(viewModel.contextMenuHighlightedAction == .removeFromRecents)
        #expect(viewModel.handleReturnKey())

        #expect(viewModel.activeContextMenuWorkspaceID == nil)
        #expect(!viewModel.recents.contains { $0.id == harbor.id })
        #expect(viewModel.selectedWorkspaceID == mink.id)
        #expect(viewModel.focusedWorkspaceID == mink.id)
        #expect(viewModel.focusRequest?.target == .workspace(mink.id))

        let sole = RecentWorkspace(
            name: "Sole.sln",
            displayPath: "~/Developer/Sole",
            fullPath: "~/Developer/Sole/Sole.sln",
            kind: .solution,
            lastOpenedLabel: "Today"
        )
        let soleViewModel = HomeViewModel(recents: [sole])
        soleViewModel.selectedWorkspaceID = sole.id
        soleViewModel.focusedWorkspaceID = sole.id
        #expect(soleViewModel.openContextMenuForFocusedOrSelectedWorkspace())
        soleViewModel.moveContextMenuHighlightDown()
        soleViewModel.moveContextMenuHighlightDown()
        soleViewModel.moveContextMenuHighlightDown()
        #expect(soleViewModel.handleReturnKey())
        #expect(soleViewModel.recents.isEmpty)
        #expect(soleViewModel.selectedWorkspaceID == nil)
        #expect(soleViewModel.focusedWorkspaceID == nil)
        #expect(soleViewModel.focusRequest?.target == .primaryAction)
    }

    // MARK: - Search clear, menus, and arrows (#770, #786)

    @Test("Clearing search keeps the field focused and clears composition state")
    func clearSearchKeepsFocus() throws {
        let harbor = try workspace(named: "Harbor.sln")
        let viewModel = makeViewModel()
        viewModel.selectedWorkspaceID = harbor.id
        viewModel.searchQuery = "Platform"
        viewModel.updateSearchComposition(
            HomeSearchComposition(hasMarkedText: true, markedRange: 0..<3, selectedText: "Pla")
        )

        viewModel.clearSearch()

        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.selectedWorkspaceID == harbor.id)
        #expect(viewModel.isSearchFocused)
        #expect(viewModel.focusRequest?.target == .searchField)
        #expect(!viewModel.hasMarkedSearchText)
        #expect(viewModel.markedSearchRange == nil)
        #expect(viewModel.selectedSearchText == nil)

        viewModel.requestFocus(.list)
        viewModel.searchQuery = "Platform"
        #expect(viewModel.handleEscape())
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.isSearchFocused)
        #expect(viewModel.focusRequest?.target == .searchField)
    }

    @Test("Type selector supports keyboard highlight, Return selection, and focus return")
    func typeSelectorKeyboardNavigationAndFocusReturn() {
        let viewModel = makeViewModel()

        viewModel.toggleTypeSelector()
        #expect(viewModel.isTypeSelectorOpen)
        #expect(viewModel.focusRequest?.target == .typeSelector)
        viewModel.moveTypeSelectorHighlightDown()
        #expect(viewModel.highlightedTypeFilter == .all)
        viewModel.moveTypeSelectorHighlightDown()
        #expect(viewModel.highlightedTypeFilter == .solutions)
        viewModel.moveTypeSelectorHighlightUp()
        #expect(viewModel.highlightedTypeFilter == .all)

        viewModel.moveTypeSelectorHighlightDown()
        #expect(viewModel.handleReturnKey())
        #expect(viewModel.typeFilter == .solutions)
        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.focusRequest?.target == .typeSelector)

        viewModel.toggleTypeSelector()
        viewModel.dismissTypeSelector()
        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.focusRequest?.target == .typeSelector)
    }

    @Test("Arrow keys move selection and keyboard focus without opening a workspace")
    func arrowsMoveSelectionAndFocus() {
        let viewModel = makeViewModel()
        var opened: [RecentWorkspace] = []
        viewModel.onOpenWorkspace = { opened.append($0) }
        let visible = viewModel.visibleWorkspaces

        #expect(viewModel.moveSelectionDown() == visible[0].id)
        #expect(viewModel.selectedWorkspaceID == visible[0].id)
        #expect(viewModel.focusedWorkspaceID == visible[0].id)
        #expect(viewModel.moveSelectionDown() == visible[1].id)
        #expect(viewModel.focusedWorkspaceID == visible[1].id)
        #expect(viewModel.moveSelectionUp() == visible[0].id)
        #expect(viewModel.focusedWorkspaceID == visible[0].id)
        #expect(opened.isEmpty)
    }

    // MARK: - Marked text and selection (#798)

    @Test("Search field composition reads real marked text and selection ranges")
    func realMarkedTextAndSelectionComposition() {
        _ = NSApplication.shared
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        textView.string = "Platform"
        textView.setSelectedRange(NSRange(location: 0, length: 4))

        let selected = HomeSearchComposition.read(from: textView)
        #expect(!selected.hasMarkedText)
        #expect(selected.markedRange == nil)
        #expect(selected.selectedText == "Plat")
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        textView.selectAll(nil)
        let types = textView.writablePasteboardTypes
        clipboard.declareTypes(types, owner: nil)
        #expect(textView.writeSelection(to: clipboard, types: types))
        #expect(clipboard.string(forType: .string) == "Platform")

        let markedView = NSTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        markedView.setMarkedText(
            "にほん",
            selectedRange: NSRange(location: 0, length: 3),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        let marked = HomeSearchComposition.read(from: markedView)
        #expect(marked.hasMarkedText)
        #expect(marked.markedRange == 0..<3)
        #expect(marked.selectedText == "にほん")

        markedView.unmarkText()
        let committed = HomeSearchComposition.read(from: markedView)
        #expect(!committed.hasMarkedText)
        #expect(committed.markedRange == nil)
        #expect(markedView.string == "にほん")
    }

    @Test("Marked search text commits on Return without opening the selection")
    func markedTextCommitsWithoutOpening() throws {
        let harbor = try workspace(named: "Harbor.sln")
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel()
        viewModel.onOpenWorkspace = { opened.append($0) }
        viewModel.selectedWorkspaceID = harbor.id
        viewModel.searchQuery = "Har"
        viewModel.isSearchFocused = true
        viewModel.updateSearchComposition(
            HomeSearchComposition(hasMarkedText: true, markedRange: 0..<3, selectedText: "Har")
        )

        #expect(viewModel.handleReturnKey())
        #expect(opened.isEmpty)
        #expect(!viewModel.hasMarkedSearchText)
        #expect(viewModel.markedSearchRange == nil)
        #expect(viewModel.searchQuery == "Har")
    }

    // MARK: - Compact layout and scrolling (#787)

    @Test("Compact missing card actions stay inside the window without overlapping")
    func compactMissingCardActionsDoNotOverlap() throws {
        AccessibilityAuditHelper.drainMainRunLoopStop()
        defer { AccessibilityAuditHelper.drainMainRunLoopStop() }

        let missing = RecentWorkspace(
            name: "Atlas.Api.csproj",
            displayPath: "~/Developer/Atlas/src/Atlas.Api",
            fullPath: "/Users/alex/Developer/Enterprise/Platform/Services/Atlas/src/Atlas.Api/Atlas.Api.csproj",
            kind: .project,
            lastOpenedLabel: "Yesterday",
            isPinned: true,
            availability: .missing(reason: RecentWorkspace.defaultMissingReason)
        )
        let available = RecentWorkspace(
            name: "Harbor.sln",
            displayPath: "~/Developer/Harbor",
            fullPath: "~/Developer/Harbor/Harbor.sln",
            kind: .solution,
            lastOpenedLabel: "2 min ago"
        )
        let viewModel = HomeViewModel(recents: [missing, available])
        let size = CGSize(width: 620, height: 480)

        let helper = AccessibilityAuditHelper(
            rootView: HomeView(viewModel: viewModel, showsWindowChrome: false),
            size: size
        )
        let windowFrame = helper.window.frame
        let elements = helper.snapshotElements()
        helper.window.orderOut(nil)
        helper.window.close()
        AccessibilityAuditHelper.drainMainRunLoopStop()

        let byID = Dictionary(
            elements.compactMap { element -> (String, AccessibleElementSnapshot)? in
                guard let id = element.identifier else { return nil }
                return (id, element)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let remove = try #require(byID["home.removeFromRecents.\(missing.id.uuidString)"])
        let retry = try #require(byID["home.tryAgain.\(missing.id.uuidString)"])
        let locate = try #require(byID["home.locate.\(missing.id.uuidString)"])
        let card = try #require(byID["home.missingCard.\(missing.id.uuidString)"])

        #expect(remove.frame.width > 0 && retry.frame.width > 0 && locate.frame.width > 0)
        #expect(!remove.frame.intersects(retry.frame))
        #expect(!remove.frame.intersects(locate.frame))
        #expect(!retry.frame.intersects(locate.frame))
        for frame in [remove.frame, retry.frame, locate.frame] {
            #expect(frame.minX >= windowFrame.minX - 2)
            #expect(frame.maxX <= windowFrame.maxX + 2)
            #expect(frame.minY >= windowFrame.minY - 2)
            #expect(frame.maxY <= windowFrame.maxY + 2)
        }
        // Unavailable locations offer recovery in place of the ordinary footer.
        #expect(byID["home.openSelected"] == nil)
        #expect(byID["home.showInFinder"] == nil)
        let cardLabel = card.label ?? card.title ?? ""
        #expect(cardLabel.contains(missing.fullPath))

        for identifier in [
            "home.openProjectOrSolution",
            "home.openFolder",
            "home.action.openFile",
            "home.action.newFile",
            "home.newProject",
            "home.cloneRepository",
            "home.settings",

        ] {
            #expect(byID[identifier] != nil, "Missing compact control \(identifier)")
        }
    }

    @Test("Selected row stays visible in a long filtered same-name compact list")
    func filteredLongListKeepsSelectionVisible() throws {
        AccessibilityAuditHelper.drainMainRunLoopStop()
        defer { AccessibilityAuditHelper.drainMainRunLoopStop() }

        let workspaces: [RecentWorkspace] = (0..<18).map { index in
            RecentWorkspace(
                id: UUID(uuidString: String(format: "C0000000-0000-4000-8000-%012d", index))!,
                name: "Harbor.sln",
                displayPath: "~/Developer/Workspace\(index)/Harbor",
                fullPath: "~/Developer/Workspace\(index)/Harbor/Harbor.sln",
                kind: .solution,
                lastOpenedLabel: "Today"
            )
        }
        let viewModel = HomeViewModel(recents: workspaces, searchQuery: "Harbor")
        let selected = try #require(workspaces.last)
        viewModel.selectedWorkspaceID = selected.id
        viewModel.focusedWorkspaceID = selected.id

        let helper = AccessibilityAuditHelper(
            rootView: HomeView(viewModel: viewModel, showsWindowChrome: false),
            size: CGSize(width: 620, height: 480)
        )
        let windowFrame = helper.window.frame
        let elements = helper.snapshotElements()
        helper.window.orderOut(nil)
        helper.window.close()
        AccessibilityAuditHelper.drainMainRunLoopStop()

        let byID = Dictionary(
            elements.compactMap { element -> (String, AccessibleElementSnapshot)? in
                guard let id = element.identifier else { return nil }
                return (id, element)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let selectedRow = try #require(byID["home.recentRow.\(selected.id.uuidString)"])
        let searchField = try #require(byID["home.searchField"])
        let openSelected = try #require(byID["home.openSelected"])

        #expect(selectedRow.frame.width > 0 && selectedRow.frame.height > 0)
        #expect(selectedRow.frame.minX >= windowFrame.minX - 2)
        #expect(selectedRow.frame.maxX <= windowFrame.maxX + 2)
        #expect(selectedRow.frame.minY >= openSelected.frame.maxY - 2)
        #expect(selectedRow.frame.maxY <= searchField.frame.minY + 2)
    }
}
}
