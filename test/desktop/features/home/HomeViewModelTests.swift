import Foundation
import MinkFeatures
import Testing

@Suite("Home view model")
@MainActor
struct HomeViewModelTests {
    // MARK: - Helpers

    private func makeViewModel(
        recents: [RecentWorkspace] = RecentWorkspace.sampleHarborSet,
        searchQuery: String = "",
        typeFilter: WorkspaceTypeFilter = .all,
        fileExists: @escaping @Sendable (String) -> Bool = { _ in false }
    ) -> HomeViewModel {
        HomeViewModel(
            recents: recents,
            searchQuery: searchQuery,
            typeFilter: typeFilter,
            fileExists: fileExists
        )
    }

    private func atlasID(in recents: [RecentWorkspace]) throws -> RecentWorkspace.ID {
        try #require(recents.first { $0.name == "Atlas.Api.csproj" }).id
    }

    private func missingAtlasRecents() throws -> [RecentWorkspace] {
        var recents = RecentWorkspace.sampleHarborSet
        let index = try #require(recents.firstIndex { $0.name == "Atlas.Api.csproj" })
        recents[index].availability = .missing(reason: RecentWorkspace.defaultMissingReason)
        return recents
    }

    // MARK: - Filtering

    @Test("Filters by project name case-insensitively")
    func filtersByProjectName() {
        let viewModel = makeViewModel()

        viewModel.searchQuery = "hArBoR"
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln"])
        #expect(viewModel.recentlyOpenedWorkspaces.isEmpty)

        viewModel.searchQuery = "  atlas  "
        #expect(viewModel.pinnedWorkspaces.isEmpty)
        #expect(viewModel.recentlyOpenedWorkspaces.map(\.name) == ["Atlas.Api.csproj"])
    }

    @Test("Filters by parent folder path segments and distinguishes same-named projects")
    func filtersByParentPathSegmentsAndDistinguishesSameNamedProjects() throws {
        let alpha = RecentWorkspace(
            name: "Api.csproj",
            displayPath: "~/Work/Alpha",
            fullPath: "~/Work/Alpha/Api.csproj",
            kind: .project,
            lastOpenedLabel: "Today",
            isPinned: false,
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
        let viewModel = makeViewModel(recents: [alpha, beta])

        // Both share the same file name, so only path segments distinguish them.
        viewModel.searchQuery = "Api"
        #expect(viewModel.visibleWorkspaces.map(\.id) == [alpha.id, beta.id])

        viewModel.searchQuery = "Alpha"
        #expect(viewModel.visibleWorkspaces.map(\.id) == [alpha.id])

        viewModel.searchQuery = "beta"
        #expect(viewModel.visibleWorkspaces.map(\.id) == [beta.id])

        // Multi-segment parent path queries match the correct entry only.
        viewModel.searchQuery = "~/Work/Beta"
        #expect(viewModel.visibleWorkspaces.map(\.id) == [beta.id])

        viewModel.searchQuery = "Work/Alpha"
        #expect(viewModel.visibleWorkspaces.map(\.id) == [alpha.id])

        // Whitespace separated tokens are ANDed.
        viewModel.searchQuery = "Work Api"
        #expect(viewModel.visibleWorkspaces.map(\.id) == [alpha.id, beta.id])
        viewModel.searchQuery = "Beta Api"
        #expect(viewModel.visibleWorkspaces.map(\.id) == [beta.id])
    }

    @Test("Filters Harbor set by parent folder segment such as Finance")
    func filtersHarborSetByPathSegment() {
        let viewModel = makeViewModel()

        viewModel.searchQuery = "Finance"
        #expect(viewModel.visibleWorkspaces.map(\.name) == ["Ledger.sln"])

        viewModel.searchQuery = "mink-native"
        #expect(viewModel.visibleWorkspaces.map(\.name) == ["Mink.sln"])
    }

    @Test("Filters by workspace type while preserving recency order")
    func filtersByWorkspaceType() {
        let viewModel = makeViewModel()

        viewModel.typeFilter = .all
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln", "Mink.sln"])
        #expect(
            viewModel.recentlyOpenedWorkspaces.map(\.name)
                == ["Atlas.Api.csproj", "Ledger.sln", "Northwind.Tests.csproj", "Meridian.sln"]
        )

        viewModel.typeFilter = .solutions
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln", "Mink.sln"])
        #expect(viewModel.recentlyOpenedWorkspaces.map(\.name) == ["Ledger.sln", "Meridian.sln"])
        #expect(viewModel.visibleWorkspaces.allSatisfy { $0.kind == .solution })

        viewModel.typeFilter = .projects
        #expect(viewModel.pinnedWorkspaces.isEmpty)
        #expect(viewModel.recentlyOpenedWorkspaces.map(\.name) == ["Atlas.Api.csproj", "Northwind.Tests.csproj"])
        #expect(viewModel.visibleWorkspaces.allSatisfy { $0.kind == .project })
    }

    @Test("Combines text query and type filter")
    func combinesQueryAndTypeFilter() {
        let viewModel = makeViewModel()

        viewModel.searchQuery = "Developer"
        viewModel.typeFilter = .projects
        #expect(viewModel.visibleWorkspaces.map(\.name) == ["Atlas.Api.csproj", "Northwind.Tests.csproj"])

        viewModel.searchQuery = "oss"
        viewModel.typeFilter = .solutions
        #expect(viewModel.visibleWorkspaces.map(\.name) == ["Mink.sln"])
    }

    @Test("Type filter labels match the designed popover")
    func typeFilterTitles() {
        #expect(WorkspaceTypeFilter.all.title == "All Types")
        #expect(WorkspaceTypeFilter.solutions.title == "Solutions (.sln)")
        #expect(WorkspaceTypeFilter.projects.title == "Projects (.csproj)")
        #expect(WorkspaceTypeFilter.allCases.map(\.title) == [
            "All Types",
            "Solutions (.sln)",
            "Projects (.csproj)",
        ])
    }

    // MARK: - Pin / unpin

    @Test("Pin and unpin preserve a single occurrence and recency order")
    func pinUnpinPreservesSingleOccurrenceAndRecencyOrder() throws {
        let viewModel = makeViewModel()
        let atlas = try #require(viewModel.recents.first { $0.name == "Atlas.Api.csproj" })

        viewModel.togglePin(for: atlas.id)

        #expect(viewModel.recents.count == 6)
        #expect(Set(viewModel.recents.map(\.id)).count == 6)
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln", "Mink.sln", "Atlas.Api.csproj"])
        #expect(viewModel.recentlyOpenedWorkspaces.map(\.name) == ["Ledger.sln", "Northwind.Tests.csproj", "Meridian.sln"])
        // Recency order in the backing array is untouched.
        #expect(
            viewModel.recents.map(\.name)
                == ["Harbor.sln", "Mink.sln", "Atlas.Api.csproj", "Ledger.sln", "Northwind.Tests.csproj", "Meridian.sln"]
        )

        viewModel.togglePin(for: atlas.id)

        #expect(viewModel.recents.count == 6)
        #expect(Set(viewModel.recents.map(\.id)).count == 6)
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln", "Mink.sln"])
        #expect(
            viewModel.recentlyOpenedWorkspaces.map(\.name)
                == ["Atlas.Api.csproj", "Ledger.sln", "Northwind.Tests.csproj", "Meridian.sln"]
        )
    }

    @Test("Unpinning the most recent workspace keeps it first in Recently Opened")
    func unpinningMostRecentKeepsRecencyOrder() throws {
        let viewModel = makeViewModel()
        let harbor = try #require(viewModel.recents.first { $0.name == "Harbor.sln" })

        viewModel.togglePin(for: harbor.id)

        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Mink.sln"])
        #expect(
            viewModel.recentlyOpenedWorkspaces.map(\.name)
                == ["Harbor.sln", "Atlas.Api.csproj", "Ledger.sln", "Northwind.Tests.csproj", "Meridian.sln"]
        )
        #expect(viewModel.recents.count == 6)
    }

    // MARK: - Missing workspace recovery

    @Test("Try Again reopens a workspace once it exists again")
    func retrySucceedsWhenWorkspaceExists() throws {
        let recents = try missingAtlasRecents()
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents, fileExists: { path in
            path.contains("Atlas.Api.csproj")
        })
        viewModel.onOpenWorkspace = { opened.append($0) }

        let recovered = viewModel.retryWorkspace(id: atlas.id)

        #expect(recovered)
        #expect(opened.count == 1)
        #expect(opened.first?.id == atlas.id)
        #expect(opened.first?.availability == .available)
        let updated = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(updated.availability == .available)
        #expect(viewModel.recoveryError == nil)
    }

    @Test("Try Again leaves the missing card in place when the file is still gone")
    func retryFailsWhenWorkspaceStillMissing() throws {
        let recents = try missingAtlasRecents()
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents, fileExists: { _ in false })
        viewModel.onOpenWorkspace = { opened.append($0) }

        let recovered = viewModel.retryWorkspace(id: atlas.id)

        #expect(!recovered)
        #expect(opened.isEmpty)
        let updated = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(updated.isMissing)
        #expect(viewModel.recoveryError != nil)
    }

    @Test("Locate… requests a picker for the selected missing workspace")
    func requestLocateInvokesCallbackOnce() throws {
        let recents = try missingAtlasRecents()
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        var located: [RecentWorkspace] = []
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents)
        viewModel.onLocateWorkspace = { located.append($0) }
        viewModel.onOpenWorkspace = { opened.append($0) }

        viewModel.requestLocateWorkspace(for: atlas.id)

        #expect(located.map(\.id) == [atlas.id])
        #expect(opened.isEmpty)
    }

    @Test("Locate… accepts a replacement with the same kind and opens it")
    func locateAcceptsMatchingKind() throws {
        let recents = try missingAtlasRecents()
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents)
        viewModel.onOpenWorkspace = { opened.append($0) }

        let replacement = URL(fileURLWithPath: "/tmp/Moved/Atlas.Api.csproj")
        let located = viewModel.locateWorkspace(id: atlas.id, with: replacement)

        #expect(located)
        #expect(viewModel.recoveryError == nil)
        #expect(opened.count == 1)
        let updated = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(updated.availability == .available)
        #expect(updated.kind == .project)
        #expect(updated.name == "Atlas.Api.csproj")
        #expect(updated.fullPath.hasSuffix("/tmp/Moved/Atlas.Api.csproj"))
        #expect(updated.displayPath.hasSuffix("/tmp/Moved"))
    }

    @Test("Locate… rejects a replacement whose kind mismatches without opening")
    func locateRejectsMismatchedKind() throws {
        let recents = try missingAtlasRecents()
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents)
        viewModel.onOpenWorkspace = { opened.append($0) }

        let wrongSolution = URL(fileURLWithPath: "/tmp/Moved/Atlas.sln")
        let locatedSolution = viewModel.locateWorkspace(id: atlas.id, with: wrongSolution)

        #expect(!locatedSolution)
        #expect(opened.isEmpty)
        #expect(viewModel.recoveryError != nil)
        let afterSolution = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(afterSolution.isMissing)
        #expect(afterSolution.fullPath == atlas.fullPath)

        let wrongFolder = URL(fileURLWithPath: "/tmp/Moved/Folder", isDirectory: true)
        let locatedFolder = viewModel.locateWorkspace(id: atlas.id, with: wrongFolder)

        #expect(!locatedFolder)
        #expect(opened.isEmpty)
        let afterFolder = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(afterFolder.isMissing)
        #expect(afterFolder.kind == .project)
    }

    @Test("Locate… rejects a solution file for a missing solution when given a project")
    func locateRejectsProjectForMissingSolution() throws {
        var recents = RecentWorkspace.sampleHarborSet
        let harborID = try #require(recents.first { $0.name == "Harbor.sln" }).id
        let index = try #require(recents.firstIndex { $0.id == harborID })
        recents[index].availability = .missing(reason: RecentWorkspace.defaultMissingReason)
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents)
        viewModel.onOpenWorkspace = { opened.append($0) }

        let wrong = viewModel.locateWorkspace(
            id: harborID,
            with: URL(fileURLWithPath: "/tmp/Harbor.csproj")
        )

        #expect(!wrong)
        #expect(opened.isEmpty)
        let updated = try #require(viewModel.recents.first { $0.id == harborID })
        #expect(updated.isMissing)
    }

    @Test("Locate… accepts a folder replacement for a missing folder workspace")
    func locateAcceptsFolderForFolderKind() {
        let folder = RecentWorkspace(
            name: "Scratch",
            displayPath: "~/Scratch",
            fullPath: "~/Scratch",
            kind: .folder,
            lastOpenedLabel: "Today",
            isPinned: false,
            availability: .missing(reason: RecentWorkspace.defaultMissingReason)
        )
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: [folder])
        viewModel.onOpenWorkspace = { opened.append($0) }

        let located = viewModel.locateWorkspace(
            id: folder.id,
            with: URL(fileURLWithPath: "/tmp/Scratch", isDirectory: true)
        )

        #expect(located)
        #expect(opened.count == 1)
        #expect(opened.first?.kind == .folder)
        #expect(opened.first?.isMissing == false)
    }

    @Test("Remove from Recents removes the workspace and moves selection to the next surviving row")
    func removeFromRecents() throws {
        let recents = try missingAtlasRecents()
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents)
        viewModel.onOpenWorkspace = { opened.append($0) }
        viewModel.selectedWorkspaceID = atlas.id

        viewModel.removeWorkspace(id: atlas.id)

        #expect(viewModel.recents.count == 5)
        #expect(!viewModel.recents.contains { $0.id == atlas.id })
        #expect(viewModel.selectedWorkspace?.name == "Ledger.sln")
        #expect(opened.isEmpty)
        #expect(viewModel.recents.map(\.name) == ["Harbor.sln", "Mink.sln", "Ledger.sln", "Northwind.Tests.csproj", "Meridian.sln"])
    }

    // MARK: - Keyboard navigation

    @Test("Initial focus targets the first populated row or the primary action when empty")
    func initialFocusTarget() throws {
        let populated = makeViewModel()
        let first = try #require(populated.visibleWorkspaces.first)
        #expect(populated.initialFocusTarget == .workspace(first.id))

        let empty = makeViewModel(recents: [])
        #expect(empty.initialFocusTarget == .primaryAction)

        let noMatches = makeViewModel()
        noMatches.searchQuery = "does-not-exist"
        #expect(noMatches.initialFocusTarget == .primaryAction)
    }

    @Test("Arrow up and down move selection without opening a workspace")
    func arrowKeysMoveSelectionWithoutOpening() throws {
        let viewModel = makeViewModel()
        var openCount = 0
        viewModel.onOpenWorkspace = { _ in openCount += 1 }
        let visible = viewModel.visibleWorkspaces
        #expect(visible.count == 6)

        #expect(viewModel.selectedWorkspaceID == nil)

        viewModel.moveSelectionDown()
        #expect(viewModel.selectedWorkspaceID == visible[0].id)

        viewModel.moveSelectionDown()
        #expect(viewModel.selectedWorkspaceID == visible[1].id)

        viewModel.moveSelectionUp()
        #expect(viewModel.selectedWorkspaceID == visible[0].id)

        // Clamps at the first entry.
        viewModel.moveSelectionUp()
        #expect(viewModel.selectedWorkspaceID == visible[0].id)

        #expect(openCount == 0)
    }

    @Test("Arrow navigation follows the filtered list order")
    func arrowNavigationFollowsFilteredOrder() {
        let viewModel = makeViewModel()
        viewModel.typeFilter = .projects

        viewModel.moveSelectionDown()
        #expect(viewModel.selectedWorkspaceID == viewModel.visibleWorkspaces[0].id)
        #expect(viewModel.selectedWorkspace?.name == "Atlas.Api.csproj")

        viewModel.moveSelectionDown()
        #expect(viewModel.selectedWorkspace?.name == "Northwind.Tests.csproj")

        // Clamps at the last entry.
        viewModel.moveSelectionDown()
        #expect(viewModel.selectedWorkspace?.name == "Northwind.Tests.csproj")
    }

    @Test("Return opens the highlighted entry exactly once")
    func returnOpensHighlightedEntryOnce() throws {
        let viewModel = makeViewModel()
        var opened: [RecentWorkspace] = []
        viewModel.onOpenWorkspace = { opened.append($0) }

        #expect(!viewModel.openSelectedWorkspace())
        #expect(opened.isEmpty)

        viewModel.moveSelectionDown()
        viewModel.moveSelectionDown()
        let expected = try #require(viewModel.selectedWorkspace)

        #expect(viewModel.openSelectedWorkspace())

        #expect(opened.count == 1)
        #expect(opened.first?.id == expected.id)
    }

    @Test("Escape closes the type selector popover before clearing the filter")
    func escapeClosesPopoverBeforeClearingFilter() {
        let viewModel = makeViewModel()
        viewModel.searchQuery = "harbor"
        viewModel.typeFilter = .solutions
        viewModel.isTypeSelectorOpen = true

        let firstHandled = viewModel.handleEscape()
        #expect(firstHandled)
        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.searchQuery == "harbor")
        #expect(viewModel.typeFilter == .solutions)

        let secondHandled = viewModel.handleEscape()
        #expect(secondHandled)
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.typeFilter == .solutions)

        let thirdHandled = viewModel.handleEscape()
        #expect(thirdHandled)
        #expect(viewModel.typeFilter == .all)

        let fourthHandled = viewModel.handleEscape()
        #expect(!fourthHandled)
    }

    @Test("Selecting a type filter closes the popover and updates the filter")
    func selectingTypeFilterClosesPopover() {
        let viewModel = makeViewModel()
        viewModel.toggleTypeSelector()
        #expect(viewModel.isTypeSelectorOpen)

        viewModel.selectTypeFilter(.solutions)

        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.typeFilter == .solutions)
        #expect(viewModel.visibleWorkspaces.allSatisfy { $0.kind == .solution })
    }

    @Test("Dismissing type selector closes popover and clears highlighted filter")
    func dismissingTypeSelectorClearsHighlight() {
        let viewModel = makeViewModel()
        viewModel.isTypeSelectorOpen = true
        viewModel.highlightedTypeFilter = .projects

        viewModel.dismissTypeSelector()

        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.highlightedTypeFilter == nil)
    }

    @Test("Reset filters clears search query, type filter, and popover state")
    func resetFiltersRestoresAllWorkspaces() {
        let viewModel = makeViewModel()
        #expect(!viewModel.hasActiveFilters)

        viewModel.searchQuery = "does-not-match-anything"
        viewModel.typeFilter = .projects
        viewModel.isTypeSelectorOpen = true
        viewModel.highlightedTypeFilter = .solutions

        #expect(viewModel.hasActiveFilters)
        #expect(viewModel.filteredWorkspaces.isEmpty)

        viewModel.resetFilters()

        #expect(!viewModel.hasActiveFilters)
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.typeFilter == .all)
        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.highlightedTypeFilter == nil)
        #expect(viewModel.filteredWorkspaces.count == viewModel.recents.count)
    }

    @Test("Remove missing workspaces removes only missing entries and reconciles selection")
    func removeMissingWorkspacesRemovesOnlyMissingEntries() throws {
        let recents = try missingAtlasRecents()
        let atlasID = try atlasID(in: recents)
        let viewModel = makeViewModel(recents: recents)
        viewModel.selectedWorkspaceID = atlasID
        viewModel.highlightedWorkspaceID = atlasID
        #expect(viewModel.hasMissingWorkspaces)

        viewModel.removeMissingWorkspaces()

        #expect(!viewModel.hasMissingWorkspaces)
        #expect(viewModel.recents.count == 5)
        #expect(!viewModel.recents.contains { $0.id == atlasID })
        #expect(viewModel.selectedWorkspaceID == nil)
        #expect(viewModel.highlightedWorkspaceID == nil)
    }

    // MARK: - Single-request action intents

    @Test("Each launch action dispatches exactly its own callback once")
    func launchActionsDispatchSingleIntent() {
        let viewModel = makeViewModel()
        var counts: [String: Int] = [
            "new": 0, "newFile": 0, "openProject": 0, "openFile": 0, "openFolder": 0, "clone": 0, "settings": 0,
            "openWorkspace": 0, "locate": 0, "finder": 0,
        ]
        viewModel.onNewProject = { counts["new", default: 0] += 1 }
        viewModel.onNewFile = { counts["newFile", default: 0] += 1 }
        viewModel.onOpenProjectPicker = { counts["openProject", default: 0] += 1 }
        viewModel.onOpenFilePicker = { counts["openFile", default: 0] += 1 }
        viewModel.onOpenFolderPicker = { counts["openFolder", default: 0] += 1 }
        viewModel.onCloneRepository = { counts["clone", default: 0] += 1 }
        viewModel.onOpenSettings = { counts["settings", default: 0] += 1 }
        viewModel.onOpenWorkspace = { _ in counts["openWorkspace", default: 0] += 1 }
        viewModel.onLocateWorkspace = { _ in counts["locate", default: 0] += 1 }
        viewModel.onShowInFinder = { _ in counts["finder", default: 0] += 1 }

        viewModel.perform(.newProject)
        #expect(counts["new"] == 1)
        #expect(counts.values.reduce(0, +) == 1)

        viewModel.perform(.newFile)
        #expect(counts["newFile"] == 1)
        #expect(counts.values.reduce(0, +) == 2)

        viewModel.perform(.openProjectOrSolution)
        #expect(counts["openProject"] == 1)
        #expect(counts.values.reduce(0, +) == 3)

        viewModel.perform(.openFile)
        #expect(counts["openFile"] == 1)
        #expect(counts.values.reduce(0, +) == 4)

        viewModel.perform(.openFolder)
        #expect(counts["openFolder"] == 1)
        #expect(counts.values.reduce(0, +) == 5)

        viewModel.perform(.cloneRepository)
        #expect(counts["clone"] == 1)
        #expect(counts.values.reduce(0, +) == 6)

        viewModel.perform(.settings)
        #expect(counts["settings"] == 1)
        #expect(counts.values.reduce(0, +) == 7)
    }

    @Test("New File and Open File action metadata match #780 spec")
    func fileActionMetadata() {
        #expect(HomeLaunchAction.newFile.title == "New File")
        #expect(HomeLaunchAction.newFile.shortcut == nil)
        #expect(HomeLaunchAction.openFile.title == "Open File…")
        #expect(HomeLaunchAction.openFile.shortcut == nil)
        #expect(HomeLaunchAction.openProjectOrSolution.title == "Open Solution or Project…")
        #expect(HomeLaunchAction.openProjectOrSolution.compactTitle == "Open Project or Solution…")
        #expect(HomeLaunchAction.openProjectOrSolution.shortcut == "⌘O")
        #expect(HomeLaunchAction.openFolder.title == "Open Folder…")
        #expect(HomeLaunchAction.openFolder.shortcut == "⇧⌘O")
        #expect(HomeLaunchAction.newProject.title == "New Project…")
        #expect(HomeLaunchAction.newProject.shortcut == "⌘N")
        #expect(HomeLaunchAction.allCases == [
            .openProjectOrSolution,
            .openFolder,
            .openFile,
            .newFile,
            .newProject,
            .cloneRepository,
            .settings,
        ])
    }

    // MARK: - History loading & unavailable states (#782)

    @Test("History state defaults to loaded and tracks loading/unavailable transitions and retry")
    func historyStateTransitionsAndRetry() {
        let viewModel = makeViewModel()
        #expect(viewModel.historyState == .loaded)
        #expect(viewModel.historyState.isLoaded)
        #expect(!viewModel.historyState.isLoading)
        #expect(!viewModel.historyState.isUnavailable)
        #expect(viewModel.historyState.unavailableMessage == nil)

        var retryCount = 0
        viewModel.onRetryHistory = { retryCount += 1 }

        viewModel.historyState = .loading
        #expect(viewModel.historyState.isLoading)
        #expect(viewModel.initialFocusTarget == .primaryAction)

        let customMessage = "Recent history file could not be read."
        viewModel.historyState = .unavailable(message: customMessage)
        #expect(viewModel.historyState.isUnavailable)
        #expect(viewModel.historyState.unavailableMessage == customMessage)
        #expect(viewModel.initialFocusTarget == .primaryAction)

        viewModel.retryLoadHistory()
        #expect(retryCount == 1)
        #expect(viewModel.historyState == .loading)

        // Default unavailable message matches Board 05 / Domain 11 copy.
        #expect(HomeHistoryState.unavailable.unavailableMessage == "You can still open a project directly.")

        // Callback can synchronously resolve back to loaded.
        viewModel.historyState = .unavailable
        viewModel.onRetryHistory = { [weak viewModel] in
            retryCount += 1
            viewModel?.historyState = .loaded
        }
        viewModel.retryLoadHistory()
        #expect(retryCount == 2)
        #expect(viewModel.historyState == .loaded)
    }

    // MARK: - Clear search (#784)

    @Test("Clear search restores recents and preserves compatible type filter")
    func clearSearchRestoresRecents() {
        let viewModel = makeViewModel()
        viewModel.searchQuery = "shipping"
        #expect(viewModel.filteredWorkspaces.isEmpty)

        viewModel.clearSearch()
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.typeFilter == .all)
        #expect(viewModel.filteredWorkspaces.count == viewModel.recents.count)

        // Compatible type filter is preserved when clearing search already restores items.
        viewModel.typeFilter = .solutions
        viewModel.searchQuery = "shipping"
        viewModel.isTypeSelectorOpen = true
        #expect(viewModel.filteredWorkspaces.isEmpty)

        viewModel.clearSearch()
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.typeFilter == .solutions)
        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.filteredWorkspaces.count == 4)

        // If the active type filter alone yields zero matches, clearSearch also resets typeFilter.
        let solutionsOnly = RecentWorkspace.sampleHarborSet.filter { $0.kind == .solution }
        let restricted = makeViewModel(recents: solutionsOnly)
        restricted.typeFilter = .projects
        restricted.searchQuery = "shipping"
        #expect(restricted.filteredWorkspaces.isEmpty)

        restricted.clearSearch()
        #expect(restricted.searchQuery.isEmpty)
        #expect(restricted.typeFilter == .all)
        #expect(restricted.filteredWorkspaces.count == solutionsOnly.count)
    }

    @Test("Show in Finder dispatches one request for the target workspace")
    func showInFinderDispatchesSingleRequest() throws {
        let viewModel = makeViewModel()
        var targets: [RecentWorkspace] = []
        viewModel.onShowInFinder = { targets.append($0) }
        let ledger = try #require(viewModel.recents.first { $0.name == "Ledger.sln" })

        viewModel.showInFinder(for: ledger.id)

        #expect(targets.map(\.id) == [ledger.id])
        #expect(viewModel.recents.map(\.name).contains("Ledger.sln"))
    }

    // MARK: - Sample data and accessibility labels

    @Test("Default production recents are empty while sample data matches the reference set")
    func defaultRecentsAreEmptyAndSampleMatchesReference() throws {
        let production = HomeViewModel()
        #expect(production.recents.isEmpty)

        let sample = RecentWorkspace.sampleHarborSet
        #expect(sample.map(\.name) == [
            "Harbor.sln",
            "Mink.sln",
            "Atlas.Api.csproj",
            "Ledger.sln",
            "Northwind.Tests.csproj",
            "Meridian.sln",
        ])
        #expect(sample.map(\.displayPath) == [
            "~/Developer/Harbor",
            "~/Developer/oss/mink-native",
            "~/Developer/Atlas/src/Atlas.Api",
            "~/Work/Finance/Ledger",
            "~/Developer/Northwind/tests",
            "~/Work/Meridian",
        ])
        #expect(sample.map(\.isPinned) == [true, true, false, false, false, false])
        let atlas = try #require(sample.first { $0.name == "Atlas.Api.csproj" })
        #expect(atlas.fullPath == "~/Developer/Atlas/src/Atlas.Api/Atlas.Api.csproj")
    }

    @Test("Accessibility labels include name, kind, distinguishing path, and pinned or missing status")
    func accessibilityLabelsAreDistinctAndDescriptive() throws {
        let sample = RecentWorkspace.sampleHarborSet
        let harbor = try #require(sample.first { $0.name == "Harbor.sln" })
        #expect(harbor.accessibilityLabel.contains("Harbor.sln"))
        #expect(harbor.accessibilityLabel.localizedCaseInsensitiveContains("solution"))
        #expect(harbor.accessibilityLabel.contains("~/Developer/Harbor"))
        #expect(harbor.accessibilityLabel.localizedCaseInsensitiveContains("pinned"))

        let recents = try missingAtlasRecents()
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        #expect(atlas.accessibilityLabel.contains("Atlas.Api.csproj"))
        #expect(atlas.accessibilityLabel.localizedCaseInsensitiveContains("project"))
        #expect(atlas.accessibilityLabel.contains("~/Developer/Atlas/src/Atlas.Api/Atlas.Api.csproj"))
        #expect(atlas.accessibilityLabel.localizedCaseInsensitiveContains("missing"))

        let duplicateA = RecentWorkspace(
            name: "Api.csproj",
            displayPath: "~/Work/Alpha",
            fullPath: "~/Work/Alpha/Api.csproj",
            kind: .project,
            lastOpenedLabel: "Today",
            isPinned: false,
            availability: .available
        )
        let duplicateB = RecentWorkspace(
            name: "Api.csproj",
            displayPath: "~/Work/Beta",
            fullPath: "~/Work/Beta/Api.csproj",
            kind: .project,
            lastOpenedLabel: "Today",
            isPinned: false,
            availability: .available
        )
        #expect(duplicateA.accessibilityLabel != duplicateB.accessibilityLabel)

        let labels = Set(sample.map(\.accessibilityLabel))
        #expect(labels.count == sample.count)
    }

    // MARK: - Availability states (#785)

    @Test("Availability badge titles, unavailable flags, and accessibility labels cover every state")
    func availabilityStates() {
        let cases: [(RecentWorkspace.Availability, String)] = [
            (.missing(reason: "gone"), "Missing"),
            (.volumeOffline(reason: "Connect the Work drive, then try again."), "Drive offline"),
            (.permissionDenied(reason: "Allow Mink to read this project, then try again."), "No access"),
            (.wrongReplacementType(reason: "Choose a .csproj file for Atlas.Api, not a solution."), "Wrong type"),
        ]
        for (availability, badge) in cases {
            let workspace = RecentWorkspace(
                name: "Atlas.Api.csproj",
                displayPath: "~/Developer/Atlas/src/Atlas.Api",
                fullPath: "/Volumes/Work/Atlas/src/Atlas.Api/Atlas.Api.csproj",
                kind: .project,
                lastOpenedLabel: "Yesterday",
                isPinned: true,
                availability: availability
            )
            #expect(workspace.isMissing)
            #expect(workspace.isUnavailable)
            #expect(workspace.availability.isMissing)
            #expect(workspace.availability.isUnavailable)
            #expect(workspace.availabilityBadgeTitle == badge)
            #expect(workspace.accessibilityLabel.contains("Atlas.Api.csproj"))
            #expect(workspace.accessibilityLabel.localizedCaseInsensitiveContains("project"))
            #expect(workspace.accessibilityLabel.contains("/Volumes/Work/Atlas/src/Atlas.Api/Atlas.Api.csproj"))
            #expect(workspace.accessibilityLabel.contains("Pinned"))
            #expect(workspace.accessibilityLabel.contains(badge))
        }

        let available = RecentWorkspace(
            name: "Harbor.sln",
            displayPath: "~/Developer/Harbor",
            fullPath: "~/Developer/Harbor/Harbor.sln",
            kind: .solution,
            lastOpenedLabel: "2 min ago"
        )
        #expect(!available.isMissing)
        #expect(!available.isUnavailable)
        #expect(available.availabilityBadgeTitle.isEmpty)
        #expect(available.accessibilityLabel.contains("2 min ago"))
    }

    // MARK: - Pin persistence (#783)

    @Test("Pin store persists and restores pinned paths across view models")
    func pinStorePersistsAcrossViewModels() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        let mink = try #require(recents.first { $0.name == "Mink.sln" })
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        let store = InMemoryHomePinStore(pinnedPaths: [harbor.fullPath])

        let viewModel = HomeViewModel(recents: recents, pinStore: store)
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln"])
        #expect(store.loadPinnedPaths() == [harbor.fullPath])

        viewModel.togglePin(for: mink.id)
        #expect(store.loadPinnedPaths() == [harbor.fullPath, mink.fullPath])
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln", "Mink.sln"])

        viewModel.setPinned(false, for: harbor.id)
        #expect(store.loadPinnedPaths() == [mink.fullPath])

        viewModel.togglePin(for: atlas.id)
        #expect(store.loadPinnedPaths() == [mink.fullPath, atlas.fullPath])

        let restored = HomeViewModel(recents: RecentWorkspace.sampleHarborSet, pinStore: store)
        #expect(restored.pinnedWorkspaces.map(\.name) == ["Mink.sln", "Atlas.Api.csproj"])
        #expect(restored.recentlyOpenedWorkspaces.map(\.name) == ["Harbor.sln", "Ledger.sln", "Northwind.Tests.csproj", "Meridian.sln"])
    }

    @Test("Fresh pin store seeds from initial pins and removing or clearing recents syncs it")
    func pinStoreSeedsAndSyncsRemovals() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        let mink = try #require(recents.first { $0.name == "Mink.sln" })
        let store = InMemoryHomePinStore()
        let viewModel = HomeViewModel(recents: recents, pinStore: store)
        #expect(store.loadPinnedPaths() == [harbor.fullPath, mink.fullPath])
        #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Harbor.sln", "Mink.sln"])

        viewModel.removeWorkspace(id: mink.id)
        #expect(store.loadPinnedPaths() == [harbor.fullPath])

        viewModel.requestClearRecentHistory()
        viewModel.confirmClearRecentHistory()
        #expect(store.loadPinnedPaths().isEmpty)
    }

    @Test("UserDefaults pin store round-trips pinned paths")
    func userDefaultsPinStoreRoundTrip() {
        let suiteName = "MinkHomePinStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsHomePinStore(defaults: defaults)
        #expect(store.loadPinnedPaths().isEmpty)

        let paths: Set<String> = ["~/Developer/Harbor/Harbor.sln", "/Volumes/Work/Atlas/Atlas.Api.csproj"]
        store.savePinnedPaths(paths)
        #expect(store.loadPinnedPaths() == paths)
        #expect(UserDefaultsHomePinStore(defaults: defaults).loadPinnedPaths() == paths)
    }

    // MARK: - Selection after remove & search clear (#784, #786)

    @Test("Removing a selected workspace moves selection to next, previous, or nil appropriately")
    func removeSelectionMovement() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        let mink = try #require(recents.first { $0.name == "Mink.sln" })
        let meridian = try #require(recents.first { $0.name == "Meridian.sln" })
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })

        // Remove selected middle row -> next surviving row in visible order.
        let middle = makeViewModel()
        middle.selectedWorkspaceID = mink.id
        middle.removeWorkspace(id: mink.id)
        #expect(middle.selectedWorkspace?.name == "Atlas.Api.csproj")

        // Remove selected last row -> previous surviving row.
        let last = makeViewModel()
        last.selectedWorkspaceID = meridian.id
        last.removeWorkspace(id: meridian.id)
        #expect(last.selectedWorkspace?.name == "Northwind.Tests.csproj")

        // Remove only row -> nil.
        let soleRecents = [harbor]
        let sole = makeViewModel(recents: soleRecents)
        sole.selectedWorkspaceID = harbor.id
        sole.removeWorkspace(id: harbor.id)
        #expect(sole.selectedWorkspaceID == nil)

        // Removing a non-selected row keeps selection.
        let other = makeViewModel()
        other.selectedWorkspaceID = harbor.id
        other.focusedWorkspaceID = harbor.id
        other.removeWorkspace(id: atlas.id)
        #expect(other.selectedWorkspaceID == harbor.id)
        #expect(other.focusedWorkspaceID == harbor.id)
    }

    @Test("Clearing search restores the preselected workspace without opening it")
    func clearSearchRestoresSelectionWithoutOpening() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        var opened: [RecentWorkspace] = []
        let viewModel = HomeViewModel(recents: recents)
        viewModel.onOpenWorkspace = { opened.append($0) }
        viewModel.selectedWorkspaceID = harbor.id

        viewModel.searchQuery = "Platform"
        #expect(viewModel.preFilterSelectedWorkspaceID == harbor.id)
        #expect(viewModel.selectedWorkspaceID == nil)

        viewModel.selectedWorkspaceID = atlas.id
        viewModel.clearSearch()
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.selectedWorkspaceID == harbor.id)
        #expect(opened.isEmpty)

        // Clearing the query directly (binding edit) also restores the selection.
        viewModel.selectedWorkspaceID = harbor.id
        viewModel.searchQuery = "Platform"
        viewModel.searchQuery = ""
        #expect(viewModel.selectedWorkspaceID == harbor.id)
        #expect(opened.isEmpty)

        // Clearing search via Escape follows the same restore path.
        viewModel.searchQuery = "Platform"
        viewModel.searchQuery = ""
        #expect(viewModel.selectedWorkspaceID == harbor.id)
        #expect(opened.isEmpty)
    }

    @Test("Clearing search after removing the preselected row does not select a stale id")
    func clearSearchSkipsRemovedPreselection() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        let viewModel = HomeViewModel(recents: recents)
        viewModel.selectedWorkspaceID = harbor.id
        viewModel.searchQuery = "Platform"
        #expect(viewModel.preFilterSelectedWorkspaceID == harbor.id)
        viewModel.removeWorkspace(id: harbor.id)
        #expect(viewModel.preFilterSelectedWorkspaceID == nil)
        viewModel.clearSearch()
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.selectedWorkspaceID == nil)
    }

    // MARK: - Context menu (#786)

    @Test("Context menu opens for a row, dismisses while retaining focus, and copies path once")
    func contextMenuLifecycleAndCopyPath() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
        var copied: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents)
        viewModel.onCopyPath = { copied.append($0) }
        viewModel.focusedWorkspaceID = atlas.id

        viewModel.openContextMenu(for: atlas.id)
        #expect(viewModel.activeContextMenuWorkspaceID == atlas.id)
        #expect(viewModel.selectedWorkspaceID == atlas.id)
        #expect(viewModel.contextMenuHighlightedAction == .togglePin)

        viewModel.dismissContextMenu()
        #expect(viewModel.activeContextMenuWorkspaceID == nil)
        #expect(viewModel.selectedWorkspaceID == atlas.id)
        #expect(viewModel.focusedWorkspaceID == atlas.id)

        #expect(viewModel.copyPath(for: atlas.id))
        #expect(copied.map(\.id) == [atlas.id])
        #expect(viewModel.activeContextMenuWorkspaceID == nil)
        #expect(!viewModel.copyPath(for: UUID()))
        #expect(copied.count == 1)

        // copyPath from an open menu dismisses it.
        viewModel.openContextMenu(for: harbor.id)
        #expect(viewModel.activeContextMenuWorkspaceID == harbor.id)
        _ = viewModel.copyPath(for: harbor.id)
        #expect(viewModel.activeContextMenuWorkspaceID == nil)
        #expect(copied.map(\.id) == [atlas.id, harbor.id])
    }

    @Test("Escape order handles dialog, context menu, type selector, search, then type filter")
    func escapeDismissalOrder() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        let viewModel = makeViewModel(recents: recents)
        viewModel.selectedWorkspaceID = harbor.id
        viewModel.focusedWorkspaceID = harbor.id
        viewModel.searchQuery = "harbor"
        viewModel.typeFilter = .solutions
        viewModel.isTypeSelectorOpen = true
        viewModel.openContextMenu(for: harbor.id)
        viewModel.isClearHistoryConfirmationOpen = true

        #expect(viewModel.handleEscape())
        #expect(!viewModel.isClearHistoryConfirmationOpen)
        #expect(viewModel.activeContextMenuWorkspaceID == harbor.id)

        #expect(viewModel.handleEscape())
        #expect(viewModel.activeContextMenuWorkspaceID == nil)
        #expect(viewModel.selectedWorkspaceID == harbor.id)
        #expect(viewModel.focusedWorkspaceID == harbor.id)
        #expect(viewModel.searchQuery == "harbor")

        #expect(viewModel.handleEscape())
        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.searchQuery == "harbor")

        #expect(viewModel.handleEscape())
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.typeFilter == .solutions)
        #expect(viewModel.selectedWorkspaceID == harbor.id)

        #expect(viewModel.handleEscape())
        #expect(viewModel.typeFilter == .all)

        #expect(!viewModel.handleEscape())
    }

    // MARK: - Clear Recent History (#6)

    @Test("Clear Recent History confirmation preserves selection on cancel and clears on confirm")
    func clearRecentHistoryConfirmation() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents)
        viewModel.onOpenWorkspace = { opened.append($0) }
        viewModel.selectedWorkspaceID = harbor.id
        viewModel.focusedWorkspaceID = harbor.id

        viewModel.requestClearRecentHistory()
        #expect(viewModel.isClearHistoryConfirmationOpen)
        #expect(viewModel.handleEscape())
        #expect(!viewModel.isClearHistoryConfirmationOpen)
        #expect(viewModel.recents.count == 6)
        #expect(viewModel.selectedWorkspaceID == harbor.id)
        #expect(viewModel.focusedWorkspaceID == harbor.id)

        viewModel.requestClearRecentHistory()
        viewModel.cancelClearRecentHistory()
        #expect(!viewModel.isClearHistoryConfirmationOpen)
        #expect(viewModel.recents.count == 6)
        #expect(viewModel.selectedWorkspaceID == harbor.id)

        viewModel.requestClearRecentHistory()
        viewModel.confirmClearRecentHistory()
        #expect(!viewModel.isClearHistoryConfirmationOpen)
        #expect(viewModel.recents.isEmpty)
        #expect(viewModel.selectedWorkspaceID == nil)
        #expect(viewModel.focusedWorkspaceID == nil)
        #expect(viewModel.visibleWorkspaces.isEmpty)
        #expect(viewModel.initialFocusTarget == .primaryAction)
        #expect(opened.isEmpty)
    }

    // MARK: - Uncategorized replacement kinds (#785)

    @Test("Wrong replacement type preserves identity, sets availability, and sends no open request")
    func wrongReplacementTypePreservesOriginalIdentity() throws {
        var recents = try missingAtlasRecents()
        let atlasIndex = try #require(recents.firstIndex { $0.name == "Atlas.Api.csproj" })
        recents[atlasIndex].isPinned = true
        let atlas = recents[atlasIndex]
        var opened: [RecentWorkspace] = []
        let viewModel = makeViewModel(recents: recents)
        viewModel.onOpenWorkspace = { opened.append($0) }

        let wrong = viewModel.locateWorkspace(
            id: atlas.id,
            with: URL(fileURLWithPath: "/tmp/Moved/Atlas.sln")
        )

        #expect(!wrong)
        #expect(opened.isEmpty)
        let expectedReason = "Choose a .csproj file for Atlas.Api, not a solution."
        #expect(viewModel.recoveryError == expectedReason)
        let updated = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(updated.availability == .wrongReplacementType(reason: expectedReason))
        #expect(updated.availabilityBadgeTitle == "Wrong type")
        #expect(updated.isMissing)
        #expect(updated.isUnavailable)
        #expect(updated.missingReason == expectedReason)
        #expect(updated.name == atlas.name)
        #expect(updated.fullPath == atlas.fullPath)
        #expect(updated.displayPath == atlas.displayPath)
        #expect(updated.isPinned == atlas.isPinned)
        #expect(updated.kind == .project)

        // A folder replacement for a project produces the folder explanation.
        _ = viewModel.locateWorkspace(
            id: atlas.id,
            with: URL(fileURLWithPath: "/tmp/Moved/AtlasFolder", isDirectory: true)
        )
        let afterFolder = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(afterFolder.availability == .wrongReplacementType(
            reason: "Choose a .csproj file for Atlas.Api, not a folder."
        ))
        #expect(afterFolder.fullPath == atlas.fullPath)
        #expect(opened.isEmpty)

        // A matching replacement recovers the workspace and clears the error.
        let located = viewModel.locateWorkspace(
            id: atlas.id,
            with: URL(fileURLWithPath: "/tmp/Moved/Atlas.Api.csproj")
        )
        #expect(located)
        #expect(opened.count == 1)
        let restored = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(restored.availability == .available)
        #expect(restored.isPinned)
        #expect(viewModel.recoveryError == nil)
    }

    @Test("Wrong replacement type for a missing solution reports the solution kind")
    func wrongReplacementTypeForSolution() throws {
        var recents = RecentWorkspace.sampleHarborSet
        let harborIndex = try #require(recents.firstIndex { $0.name == "Harbor.sln" })
        recents[harborIndex].availability = .missing(reason: RecentWorkspace.defaultMissingReason)
        let harbor = recents[harborIndex]
        let viewModel = makeViewModel(recents: recents)

        let located = viewModel.locateWorkspace(
            id: harbor.id,
            with: URL(fileURLWithPath: "/tmp/Harbor.csproj")
        )

        #expect(!located)
        let updated = try #require(viewModel.recents.first { $0.id == harbor.id })
        #expect(updated.availability == .wrongReplacementType(
            reason: "Choose a .sln file for Harbor, not a project."
        ))
        #expect(updated.fullPath == harbor.fullPath)
        #expect(updated.isPinned == harbor.isPinned)
    }

    @Test("Retry recovers unavailable volume and permission states once the path exists")
    func retryUnavailableStates() throws {
        var recents = RecentWorkspace.sampleHarborSet
        let atlasIndex = try #require(recents.firstIndex { $0.name == "Atlas.Api.csproj" })
        recents[atlasIndex].availability = .volumeOffline(reason: "Connect the Work drive, then try again.")
        let atlas = recents[atlasIndex]
        var opened: [RecentWorkspace] = []
        let viewModel = HomeViewModel(
            recents: recents,
            fileExists: { _ in true }
        )
        viewModel.onOpenWorkspace = { opened.append($0) }

        #expect(viewModel.retryWorkspace(id: atlas.id))
        #expect(opened.map(\.id) == [atlas.id])
        let updated = try #require(viewModel.recents.first { $0.id == atlas.id })
        #expect(updated.availability == .available)
        #expect(updated.lastOpenedLabel == "Just now")
        #expect(viewModel.recoveryError == nil)

        recents[atlasIndex].availability = .permissionDenied(reason: "Allow Mink to read this project, then try again.")
        let denied = recents[atlasIndex]
        let deniedVM = HomeViewModel(recents: recents, fileExists: { _ in true })
        #expect(deniedVM.retryWorkspace(id: denied.id))
        let recovered = try #require(deniedVM.recents.first { $0.id == denied.id })
        #expect(recovered.availability == .available)
    }

    // MARK: - IME, selection, focus, and tooltip state (#798)

    @Test("Return commits marked search text instead of opening the selected workspace")
    func markedTextCommitsOnReturn() throws {
        let recents = RecentWorkspace.sampleHarborSet
        let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
        let viewModel = makeViewModel(recents: recents)
        viewModel.selectedWorkspaceID = harbor.id
        var opened: [RecentWorkspace] = []
        viewModel.onOpenWorkspace = { opened.append($0) }

        viewModel.searchQuery = "Har"
        viewModel.isSearchFocused = true
        viewModel.selectedSearchText = "Har"
        viewModel.hasMarkedSearchText = true
        viewModel.markedSearchRange = 0..<3

        #expect(viewModel.handleReturnKey())
        #expect(opened.isEmpty)
        #expect(!viewModel.hasMarkedSearchText)
        #expect(viewModel.markedSearchRange == nil)
        #expect(viewModel.searchQuery == "Har")
        #expect(viewModel.selectedWorkspaceID == harbor.id)

        // openSelectedWorkspace also guards marked text directly.
        viewModel.hasMarkedSearchText = true
        viewModel.markedSearchRange = 0..<3
        #expect(!viewModel.openSelectedWorkspace())
        #expect(opened.isEmpty)
        #expect(!viewModel.hasMarkedSearchText)
        #expect(viewModel.markedSearchRange == nil)

        // Once marked text is committed, Return opens the selection.
        #expect(viewModel.handleReturnKey())
        #expect(opened.map(\.id) == [harbor.id])
    }

    @Test("Keyboard focus and full-path tooltip state are tracked independently of selection")
    func focusAndTooltipState() throws {
        let viewModel = makeViewModel()
        let first = try #require(viewModel.visibleWorkspaces.first)
        #expect(viewModel.focusedWorkspaceID == nil)
        #expect(!viewModel.showsFullPathTooltip)

        viewModel.selectedWorkspaceID = first.id
        viewModel.focusedWorkspaceID = first.id
        viewModel.showsFullPathTooltip = true
        #expect(viewModel.focusedWorkspaceID == first.id)
        #expect(viewModel.showsFullPathTooltip)
        #expect(viewModel.selectedWorkspaceID == first.id)

        // Filtering away the focused row clears focus but not the saved preselection.
        viewModel.searchQuery = "Platform"
        #expect(viewModel.focusedWorkspaceID == nil)
        #expect(viewModel.selectedWorkspaceID == nil)
    }
}
