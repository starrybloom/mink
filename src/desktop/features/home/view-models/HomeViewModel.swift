import Foundation
import Observation

/// State and intents for the Home screen.
@Observable
@MainActor
public final class HomeViewModel {
    public enum FocusTarget: Hashable, Sendable {
        case primaryAction
        case searchField
        case workspace(UUID)
    }

    /// Actions available in the custom row context menu.
    public enum ContextMenuAction: String, CaseIterable, Hashable, Sendable {
        case open
        case togglePin
        case showInFinder
        case copyPath
        case removeFromRecents
    }

    public var recents: [RecentWorkspace]
    public var searchQuery: String {
        didSet {
            guard searchQuery != oldValue else { return }
            handleSearchQueryChange(from: oldValue, to: searchQuery)
        }
    }
    public var typeFilter: WorkspaceTypeFilter {
        didSet {
            guard typeFilter != oldValue else { return }
            handleTypeFilterChange(from: oldValue, to: typeFilter)
        }
    }
    public var isTypeSelectorOpen: Bool = false
    public var highlightedTypeFilter: WorkspaceTypeFilter?
    public var highlightedWorkspaceID: RecentWorkspace.ID?
    public var selectedWorkspaceID: RecentWorkspace.ID?
    public var focusedWorkspaceID: RecentWorkspace.ID?
    public var historyState: HomeHistoryState
    public private(set) var recoveryError: String?

    /// Selection captured when filtering starts so clearing search restores it
    /// without opening a workspace.
    public var preFilterSelectedWorkspaceID: RecentWorkspace.ID?

    /// Section 21/22 keyboard focus and full-path disclosure state.
    public var showsFullPathTooltip: Bool = false

    /// Custom row context menu state.
    public var activeContextMenuWorkspaceID: RecentWorkspace.ID?
    public var contextMenuOrigin: CGPoint?
    public var contextMenuHighlightedAction: ContextMenuAction? = .togglePin

    /// Clear Recent History confirmation state.
    public var isClearHistoryConfirmationOpen: Bool = false

    /// Section 32 search field interaction state: IME marked text, active
    /// selection, focus chrome, and design variant text styling.
    @ObservationIgnored public var focusSearchOnAppearance = false
    public var isSearchFocused: Bool = false
    public var hasMarkedSearchText: Bool = false
    public var markedSearchRange: Range<Int>?
    public var selectedSearchText: String?
    public var usesMutedSelectedRowText: Bool = false
    public var usesCenteredRowFocusRing: Bool = false

    // MARK: - Callbacks for shell/root wiring

    public var onOpenWorkspace: ((RecentWorkspace) -> Void)?
    public var onNewProject: (() -> Void)?
    public var onNewFile: (() -> Void)?
    public var onOpenProjectPicker: (() -> Void)?
    public var onOpenFilePicker: (() -> Void)?
    public var onOpenFolderPicker: (() -> Void)?
    public var onCloneRepository: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onLocateWorkspace: ((RecentWorkspace) -> Void)?
    public var onShowInFinder: ((RecentWorkspace) -> Void)?
    public var onCopyPath: ((RecentWorkspace) -> Void)?
    public var onRetryHistory: (() -> Void)?

    @ObservationIgnored private let fileExists: @Sendable (String) -> Bool
    @ObservationIgnored private let pinStore: (any HomePinStore)?

    public init(
        recents: [RecentWorkspace] = [],
        searchQuery: String = "",
        typeFilter: WorkspaceTypeFilter = .all,
        selectedWorkspaceID: RecentWorkspace.ID? = nil,
        historyState: HomeHistoryState = .loaded,
        pinStore: (any HomePinStore)? = nil,
        fileExists: @escaping @Sendable (String) -> Bool = { path in
            FileManager.default.fileExists(atPath: path)
        }
    ) {
        self.recents = recents
        self.searchQuery = searchQuery
        self.typeFilter = typeFilter
        self.selectedWorkspaceID = selectedWorkspaceID
        self.historyState = historyState
        self.pinStore = pinStore
        self.fileExists = fileExists

        if !Self.isBlank(searchQuery) || typeFilter != .all {
            self.preFilterSelectedWorkspaceID = selectedWorkspaceID
        }

        if let pinStore {
            let storedPaths = pinStore.loadPinnedPaths()
            if storedPaths.isEmpty {
                let currentPaths = Set(recents.filter(\.isPinned).map(\.fullPath))
                if !currentPaths.isEmpty {
                    pinStore.savePinnedPaths(currentPaths)
                }
            } else {
                for index in self.recents.indices {
                    self.recents[index].isPinned = storedPaths.contains(self.recents[index].fullPath)
                }
            }
        }
    }

    // MARK: - Derived lists

    public var filteredWorkspaces: [RecentWorkspace] {
        let tokens = searchQuery.lowercased().split(whereSeparator: { $0.isWhitespace })
        return recents.filter { workspace in
            typeFilter.includes(workspace.kind) && workspace.matches(tokens: tokens)
        }
    }

    public var pinnedWorkspaces: [RecentWorkspace] {
        filteredWorkspaces.filter(\.isPinned)
    }

    public var recentlyOpenedWorkspaces: [RecentWorkspace] {
        filteredWorkspaces.filter { !$0.isPinned }
    }

    /// Workspaces in the order they are displayed: pinned first, then recents,
    /// both preserving the recency order of `recents`.
    public var visibleWorkspaces: [RecentWorkspace] {
        let sections = workspaceSections
        return sections.pinned + sections.recent
    }

    var workspaceSections: (pinned: [RecentWorkspace], recent: [RecentWorkspace]) {
        let filtered = filteredWorkspaces
        return (filtered.filter(\.isPinned), filtered.filter { !$0.isPinned })
    }

    public var hasMissingWorkspaces: Bool {
        recents.contains(where: \.isMissing)
    }

    public var hasActiveFilters: Bool {
        !searchQuery.isEmpty || typeFilter != .all
    }

    public var selectedWorkspace: RecentWorkspace? {
        guard let selectedWorkspaceID else { return nil }
        return visibleWorkspaces.first { $0.id == selectedWorkspaceID }
    }

    public var activeContextMenuWorkspace: RecentWorkspace? {
        guard let activeContextMenuWorkspaceID else { return nil }
        return recents.first { $0.id == activeContextMenuWorkspaceID }
    }

    public var initialFocusTarget: FocusTarget {
        if historyState.isLoaded, let first = visibleWorkspaces.first {
            return .workspace(first.id)
        }
        return .primaryAction
    }

    // MARK: - Selection and keyboard navigation

    public func selectWorkspace(id: RecentWorkspace.ID) {
        guard visibleWorkspaces.contains(where: { $0.id == id }) else { return }
        selectedWorkspaceID = id
    }

    @discardableResult
    public func moveSelectionDown() -> RecentWorkspace.ID? {
        let visible = visibleWorkspaces
        guard !visible.isEmpty else {
            selectedWorkspaceID = nil
            return nil
        }
        guard let current = selectedWorkspaceID,
              let index = visible.firstIndex(where: { $0.id == current })
        else {
            selectedWorkspaceID = visible.first?.id
            return selectedWorkspaceID
        }
        selectedWorkspaceID = visible[min(index + 1, visible.count - 1)].id
        return selectedWorkspaceID
    }

    @discardableResult
    public func moveSelectionUp() -> RecentWorkspace.ID? {
        let visible = visibleWorkspaces
        guard !visible.isEmpty else {
            selectedWorkspaceID = nil
            return nil
        }
        guard let current = selectedWorkspaceID,
              let index = visible.firstIndex(where: { $0.id == current })
        else {
            selectedWorkspaceID = visible.first?.id
            return selectedWorkspaceID
        }
        selectedWorkspaceID = visible[max(index - 1, 0)].id
        return selectedWorkspaceID
    }

    /// Handles the Return key: commits IME marked text when present instead of
    /// opening the selected workspace.
    @discardableResult
    public func handleReturnKey() -> Bool {
        if hasMarkedSearchText {
            commitMarkedSearchText()
            return true
        }
        return openSelectedWorkspace()
    }

    /// Opens the currently highlighted entry once. Returns whether an entry
    /// was opened.
    @discardableResult
    public func openSelectedWorkspace() -> Bool {
        if hasMarkedSearchText {
            commitMarkedSearchText()
            return false
        }
        guard let workspace = selectedWorkspace else { return false }
        onOpenWorkspace?(workspace)
        return true
    }

    /// Handles a row activation (for example a single click), selecting and
    /// opening an available workspace.
    public func openWorkspace(id: RecentWorkspace.ID) {
        guard let workspace = visibleWorkspaces.first(where: { $0.id == id }) else { return }
        selectedWorkspaceID = id
        if workspace.isMissing {
            _ = retryWorkspace(id: id)
        } else {
            onOpenWorkspace?(workspace)
        }
    }

    /// Escape dismisses the clear-history dialog, then the row context menu
    /// (retaining selection and focus), then the type selector, then clears
    /// the search query, then resets the type filter.
    @discardableResult
    public func handleEscape() -> Bool {
        if isClearHistoryConfirmationOpen {
            cancelClearRecentHistory()
            return true
        }
        if activeContextMenuWorkspaceID != nil {
            dismissContextMenu()
            return true
        }
        if isTypeSelectorOpen {
            dismissTypeSelector()
            return true
        }
        if !searchQuery.isEmpty {
            searchQuery = ""
            return true
        }
        if typeFilter != .all {
            typeFilter = .all
            return true
        }
        return false
    }

    // MARK: - IME marked text and search selection

    /// Commits in-progress IME marked search text without changing the query or
    /// opening any workspace.
    public func commitMarkedSearchText() {
        hasMarkedSearchText = false
        markedSearchRange = nil
    }

    // MARK: - Type selector

    public func toggleTypeSelector() {
        isTypeSelectorOpen.toggle()
        highlightedTypeFilter = nil
    }

    public func dismissTypeSelector() {
        isTypeSelectorOpen = false
        highlightedTypeFilter = nil
    }

    public func selectTypeFilter(_ filter: WorkspaceTypeFilter) {
        typeFilter = filter
        isTypeSelectorOpen = false
        highlightedTypeFilter = nil
    }

    /// Clears the active search query to restore matching workspaces (#784).
    /// If the current type filter still yields no matches, also resets the
    /// type filter to `.all`.
    public func clearSearch() {
        if !searchQuery.isEmpty {
            searchQuery = ""
        }
        if filteredWorkspaces.isEmpty && typeFilter != .all {
            typeFilter = .all
        }
        restorePreFilterSelection()
        dismissTypeSelector()
    }

    /// Resets search query and type filter to their default unfiltered state.
    public func resetFilters() {
        searchQuery = ""
        typeFilter = .all
        preFilterSelectedWorkspaceID = nil
        dismissTypeSelector()
    }

    // MARK: - History loading & retry (#782)

    /// Retries loading recent workspace history after a read failure.
    /// Transitions into `.loading` before notifying `onRetryHistory`.
    public func retryLoadHistory() {
        historyState = .loading
        onRetryHistory?()
    }

    // MARK: - Row context menu

    public func openContextMenu(for id: RecentWorkspace.ID) {
        guard recents.contains(where: { $0.id == id }) else { return }
        activeContextMenuWorkspaceID = id
        if visibleWorkspaces.contains(where: { $0.id == id }) {
            selectedWorkspaceID = id
        }
        contextMenuHighlightedAction = .togglePin
    }

    public func dismissContextMenu() {
        activeContextMenuWorkspaceID = nil
        contextMenuOrigin = nil
        contextMenuHighlightedAction = nil
    }

    @discardableResult
    public func copyPath(for id: RecentWorkspace.ID) -> Bool {
        guard let workspace = recents.first(where: { $0.id == id }) else { return false }
        onCopyPath?(workspace)
        if activeContextMenuWorkspaceID == id {
            dismissContextMenu()
        }
        return true
    }

    // MARK: - Clear Recent History confirmation

    public func requestClearRecentHistory() {
        activeContextMenuWorkspaceID = nil
        contextMenuOrigin = nil
        contextMenuHighlightedAction = nil
        isClearHistoryConfirmationOpen = true
    }

    public func confirmClearRecentHistory() {
        recents.removeAll()
        selectedWorkspaceID = nil
        highlightedWorkspaceID = nil
        focusedWorkspaceID = nil
        activeContextMenuWorkspaceID = nil
        contextMenuOrigin = nil
        contextMenuHighlightedAction = nil
        preFilterSelectedWorkspaceID = nil
        recoveryError = nil
        isClearHistoryConfirmationOpen = false
        persistPinnedPaths()
    }

    public func cancelClearRecentHistory() {
        isClearHistoryConfirmationOpen = false
    }

    // MARK: - Pinning

    public func togglePin(for id: RecentWorkspace.ID) {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return }
        recents[index].isPinned.toggle()
        persistPinnedPaths()
    }

    public func setPinned(_ isPinned: Bool, for id: RecentWorkspace.ID) {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return }
        recents[index].isPinned = isPinned
        persistPinnedPaths()
    }

    // MARK: - Missing workspace recovery

    @discardableResult
    public func retryWorkspace(id: RecentWorkspace.ID) -> Bool {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return false }
        let workspace = recents[index]
        guard workspace.isMissing else { return false }

        let resolvedPath = Self.expandedPath(workspace.fullPath)
        guard fileExists(resolvedPath) else {
            recoveryError = "Still unable to find \(workspace.name)."
            return false
        }

        recents[index].availability = .available
        recents[index].lastOpenedLabel = "Just now"
        recoveryError = nil
        persistPinnedPaths()
        onOpenWorkspace?(recents[index])
        return true
    }

    public func requestLocateWorkspace(for id: RecentWorkspace.ID) {
        guard let workspace = recents.first(where: { $0.id == id }) else { return }
        recoveryError = nil
        onLocateWorkspace?(workspace)
    }

    /// Applies a user-selected replacement file/folder for a missing
    /// workspace. The replacement's kind must match the original workspace
    /// kind, otherwise it is rejected without opening anything while keeping
    /// the original identity, path, and pin state intact.
    @discardableResult
    public func locateWorkspace(id: RecentWorkspace.ID, with url: URL) -> Bool {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return false }
        let workspace = recents[index]
        let replacementKind = Self.replacementKind(for: url)
        guard replacementKind == workspace.kind else {
            let message = Self.wrongReplacementMessage(
                expected: workspace.kind,
                received: replacementKind,
                originalName: workspace.name
            )
            var updated = workspace
            updated.availability = .wrongReplacementType(reason: message)
            recents[index] = updated
            recoveryError = message
            persistPinnedPaths()
            return false
        }

        var updated = workspace
        updated.name = url.lastPathComponent
        let abbreviatedURL = Self.abbreviatedPath(url.path)
        updated.fullPath = abbreviatedURL
        if workspace.kind == .folder {
            updated.displayPath = abbreviatedURL
        } else {
            updated.displayPath = Self.abbreviatedPath(url.deletingLastPathComponent().path)
        }
        updated.availability = .available
        updated.lastOpenedLabel = "Just now"

        recents[index] = updated
        recoveryError = nil
        persistPinnedPaths()
        onOpenWorkspace?(updated)
        return true
    }

    public func removeWorkspace(id: RecentWorkspace.ID) {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return }
        let visibleBefore = visibleWorkspaces
        let removedVisibleIndex = visibleBefore.firstIndex { $0.id == id }
        let wasSelected = selectedWorkspaceID == id
        let wasFocused = focusedWorkspaceID == id

        recents.remove(at: index)

        if wasSelected {
            let remainingVisible = visibleWorkspaces
            if remainingVisible.isEmpty {
                selectedWorkspaceID = nil
            } else if let removedVisibleIndex {
                let nextIndex = min(removedVisibleIndex, remainingVisible.count - 1)
                selectedWorkspaceID = remainingVisible[nextIndex].id
            } else {
                selectedWorkspaceID = remainingVisible.first?.id
            }
        }
        if wasFocused {
            focusedWorkspaceID = selectedWorkspaceID
        }
        if highlightedWorkspaceID == id {
            highlightedWorkspaceID = nil
        }
        if activeContextMenuWorkspaceID == id {
            dismissContextMenu()
        }
        if preFilterSelectedWorkspaceID == id {
            preFilterSelectedWorkspaceID = nil
        }
        persistPinnedPaths()
    }

    /// Removes every workspace currently marked missing from recents.
    public func removeMissingWorkspaces() {
        let missingIDs = Set(recents.filter(\.isMissing).map(\.id))
        guard !missingIDs.isEmpty else { return }
        recents.removeAll { missingIDs.contains($0.id) }
        if let selectedWorkspaceID, missingIDs.contains(selectedWorkspaceID) {
            self.selectedWorkspaceID = nil
        }
        if let focusedWorkspaceID, missingIDs.contains(focusedWorkspaceID) {
            self.focusedWorkspaceID = nil
        }
        if let highlightedWorkspaceID, missingIDs.contains(highlightedWorkspaceID) {
            self.highlightedWorkspaceID = nil
        }
        if let activeContextMenuWorkspaceID, missingIDs.contains(activeContextMenuWorkspaceID) {
            dismissContextMenu()
        }
        if let preFilterSelectedWorkspaceID, missingIDs.contains(preFilterSelectedWorkspaceID) {
            self.preFilterSelectedWorkspaceID = nil
        }
        persistPinnedPaths()
    }

    // MARK: - Single-request action intents

    public func perform(_ action: HomeLaunchAction) {
        switch action {
        case .newProject:
            onNewProject?()
        case .newFile:
            onNewFile?()
        case .openProjectOrSolution:
            onOpenProjectPicker?()
        case .openFile:
            onOpenFilePicker?()
        case .openFolder:
            onOpenFolderPicker?()
        case .cloneRepository:
            onCloneRepository?()
        case .settings:
            onOpenSettings?()
        }
    }

    @discardableResult
    public func showInFinder(for id: RecentWorkspace.ID) -> Bool {
        guard let workspace = recents.first(where: { $0.id == id }) else { return false }
        onShowInFinder?(workspace)
        return true
    }

    @discardableResult
    public func showSelectedInFinder() -> Bool {
        guard let workspace = selectedWorkspace ?? visibleWorkspaces.first else { return false }
        onShowInFinder?(workspace)
        return true
    }

    // MARK: - Helpers

    private func handleSearchQueryChange(from oldValue: String, to newValue: String) {
        let wasSearching = !Self.isBlank(oldValue)
        let isSearching = !Self.isBlank(newValue)
        let wasFiltering = wasSearching || typeFilter != .all
        let isFiltering = isSearching || typeFilter != .all

        if !wasFiltering && isFiltering {
            preFilterSelectedWorkspaceID = selectedWorkspaceID
        }

        reconcileSelection()

        if wasSearching && !isSearching {
            restorePreFilterSelection()
        }
    }

    private func handleTypeFilterChange(
        from oldValue: WorkspaceTypeFilter,
        to newValue: WorkspaceTypeFilter
    ) {
        let isSearching = !Self.isBlank(searchQuery)
        let wasFiltering = isSearching || oldValue != .all
        let isFiltering = isSearching || newValue != .all

        if !wasFiltering && isFiltering {
            preFilterSelectedWorkspaceID = selectedWorkspaceID
        }

        reconcileSelection()

        if wasFiltering && !isFiltering {
            restorePreFilterSelection()
        }
    }

    private func restorePreFilterSelection() {
        let saved = preFilterSelectedWorkspaceID
        if let saved, visibleWorkspaces.contains(where: { $0.id == saved }) {
            selectedWorkspaceID = saved
        }
        let isFullyUnfiltered = Self.isBlank(searchQuery) && typeFilter == .all
        if isFullyUnfiltered {
            preFilterSelectedWorkspaceID = nil
        }
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func reconcileSelection() {
        let filtered = filteredWorkspaces
        if let selectedWorkspaceID,
           !filtered.contains(where: { $0.id == selectedWorkspaceID }) {
            self.selectedWorkspaceID = nil
        }
        if let highlightedWorkspaceID,
           !filtered.contains(where: { $0.id == highlightedWorkspaceID }) {
            self.highlightedWorkspaceID = nil
        }
        if let focusedWorkspaceID,
           !filtered.contains(where: { $0.id == focusedWorkspaceID }) {
            self.focusedWorkspaceID = nil
        }
        if let activeContextMenuWorkspaceID,
           !filtered.contains(where: { $0.id == activeContextMenuWorkspaceID }) {
            dismissContextMenu()
        }
    }

    private func persistPinnedPaths() {
        guard let pinStore else { return }
        pinStore.savePinnedPaths(Set(recents.filter(\.isPinned).map(\.fullPath)))
    }

    private static func expandedPath(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    private static func abbreviatedPath(_ path: String) -> String {
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        if path == homePath {
            return "~"
        }
        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }
        return path
    }

    private static func replacementKind(for url: URL) -> RecentWorkspace.Kind {
        if let extensionKind = RecentWorkspace.Kind(fileExtension: url.pathExtension) {
            return extensionKind
        }
        if url.hasDirectoryPath {
            return .folder
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return .folder
        }
        return .folder
    }

    private static func wrongReplacementMessage(
        expected: RecentWorkspace.Kind,
        received: RecentWorkspace.Kind,
        originalName: String
    ) -> String {
        let baseName = (originalName as NSString).deletingPathExtension
        let expectedNoun: String
        switch expected {
        case .solution:
            expectedNoun = "a .sln file"
        case .project:
            expectedNoun = "a .csproj file"
        case .folder:
            expectedNoun = "a folder"
        }
        let receivedNoun: String
        switch received {
        case .solution:
            receivedNoun = "a solution"
        case .project:
            receivedNoun = "a project"
        case .folder:
            receivedNoun = "a folder"
        }
        let displayName = baseName.isEmpty ? originalName : baseName
        return "Choose \(expectedNoun) for \(displayName), not \(receivedNoun)."
    }
}
