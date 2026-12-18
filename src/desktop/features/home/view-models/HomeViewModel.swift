import AppKit
import Foundation
import Observation

/// State and intents for the Home screen.
@Observable
@MainActor
public final class HomeViewModel {
    public enum FocusTarget: Hashable, Sendable {
        case primaryAction
        case launchAction(HomeLaunchAction)
        case searchField
        case workspace(UUID)
        case list
        case typeSelector
        case contextMenu
    }

    /// A one-shot request to move live keyboard focus to a control. The token
    /// makes repeated requests for the same target observable.
    public struct FocusRequest: Equatable, Sendable {
        public let id: UUID
        public let target: FocusTarget

        public init(id: UUID = UUID(), target: FocusTarget) {
            self.id = id
            self.target = target
        }
    }

    /// Actions available in the custom row context menu.
    public enum ContextMenuAction: String, CaseIterable, Hashable, Sendable {
        case open
        case togglePin
        case showInFinder
        case copyPath
        case removeFromRecents
    }

    /// Buttons in the Clear Recent History confirmation dialog.
    public enum ClearHistoryAction: String, Hashable, Sendable {
        case cancel
        case clearAll
    }

    private var storedRecents: [RecentWorkspace] = []
    public var recents: [RecentWorkspace] {
        get { storedRecents }
        set {
            let previous = storedRecents
            storedRecents = newValue
            guard let pinStore else { return }
            let oldIDs = Set(previous.map(\.id))
            if newValue.contains(where: { !oldIDs.contains($0.id) }) {
                synchronizePins(with: pinStore)
            }
        }
    }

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
    /// Latest live focus request, observed by `HomeView` to move real AppKit
    /// and SwiftUI keyboard focus.
    public var focusRequest: FocusRequest?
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
    /// Keyboard-highlighted dialog button. Destructive confirmation starts on
    /// Cancel so a stray Return never clears saved history.
    public var clearHistoryHighlightedAction: ClearHistoryAction = .cancel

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

    package var onRetryUnavailable: ((RecentWorkspace) -> Void)?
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
    /// Called with the entries removed from Home history by a single removal,
    /// missing-item cleanup, or a confirmed clear all.
    public var onHistoryRemoved: (([RecentWorkspace]) -> Void)?
    /// Called when the person explicitly confirms clearing the entire history,
    /// including pinned entries. Shell persistence can use either this or
    /// `onHistoryRemoved`, or both.
    public var onClearAllHistory: (() -> Void)?

    @ObservationIgnored private let fileExists: @Sendable (String) -> Bool
    @ObservationIgnored private let pinStore: (any HomePinStore)?
    @ObservationIgnored private let writeToPasteboard: @MainActor (String) -> Bool

    public init(
        recents: [RecentWorkspace] = [],
        searchQuery: String = "",
        typeFilter: WorkspaceTypeFilter = .all,
        selectedWorkspaceID: RecentWorkspace.ID? = nil,
        historyState: HomeHistoryState = .loaded,
        pinStore: (any HomePinStore)? = nil,
        fileExists: @escaping @Sendable (String) -> Bool = { path in
            FileManager.default.fileExists(atPath: path)
        },
        writeToPasteboard: @escaping @MainActor (String) -> Bool = { path in
            HomeClipboard.copy(path)
        }
    ) {
        self.storedRecents = recents
        self.searchQuery = searchQuery
        self.typeFilter = typeFilter
        self.selectedWorkspaceID = selectedWorkspaceID
        self.historyState = historyState
        self.pinStore = pinStore
        self.fileExists = fileExists
        self.writeToPasteboard = writeToPasteboard

        if !Self.isBlank(searchQuery) || typeFilter != .all {
            self.preFilterSelectedWorkspaceID = selectedWorkspaceID
        }

        if let pinStore { synchronizePins(with: pinStore) }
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

    /// Selects, focuses, and requests live focus for a row before a row-level
    /// context action so focus can return to a surviving row afterwards (#786).
    public func focusWorkspace(id: RecentWorkspace.ID) {
        guard visibleWorkspaces.contains(where: { $0.id == id }) else { return }
        selectedWorkspaceID = id
        focusedWorkspaceID = id
        requestFocus(.workspace(id))
    }

    @discardableResult
    public func moveSelectionDown() -> RecentWorkspace.ID? {
        let visible = visibleWorkspaces
        guard !visible.isEmpty else {
            selectedWorkspaceID = nil
            focusedWorkspaceID = nil
            return nil
        }
        guard let current = selectedWorkspaceID,
              let index = visible.firstIndex(where: { $0.id == current })
        else {
            selectedWorkspaceID = visible.first?.id
            focusedWorkspaceID = selectedWorkspaceID
            return selectedWorkspaceID
        }
        selectedWorkspaceID = visible[min(index + 1, visible.count - 1)].id
        focusedWorkspaceID = selectedWorkspaceID
        return selectedWorkspaceID
    }

    @discardableResult
    public func moveSelectionUp() -> RecentWorkspace.ID? {
        let visible = visibleWorkspaces
        guard !visible.isEmpty else {
            selectedWorkspaceID = nil
            focusedWorkspaceID = nil
            return nil
        }
        guard let current = selectedWorkspaceID,
              let index = visible.firstIndex(where: { $0.id == current })
        else {
            selectedWorkspaceID = visible.first?.id
            focusedWorkspaceID = selectedWorkspaceID
            return selectedWorkspaceID
        }
        selectedWorkspaceID = visible[max(index - 1, 0)].id
        focusedWorkspaceID = selectedWorkspaceID
        return selectedWorkspaceID
    }

    /// Handles the Return key: commits IME marked text or activates the
    /// highlighted menu/popover item before opening the selected workspace.
    @discardableResult
    public func handleReturnKey() -> Bool {
        if isClearHistoryConfirmationOpen {
            activateHighlightedClearHistoryAction()
            return true
        }
        if activeContextMenuWorkspaceID != nil {
            return performHighlightedContextMenuAction()
        }
        if isTypeSelectorOpen {
            selectTypeFilter(highlightedTypeFilter ?? typeFilter)
            return true
        }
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
        if workspace.isMissing {
            return retryWorkspace(id: workspace.id)
        }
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
            clearSearchComposition()
            requestSearchFocus()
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

    /// Mirrors the live field editor's marked text and selection into the view
    /// model without unnecessary observation churn (#798).
    public func updateSearchComposition(_ composition: HomeSearchComposition) {
        if hasMarkedSearchText != composition.hasMarkedText {
            hasMarkedSearchText = composition.hasMarkedText
        }
        if markedSearchRange != composition.markedRange {
            markedSearchRange = composition.markedRange
        }
        if selectedSearchText != composition.selectedText {
            selectedSearchText = composition.selectedText
        }
    }

    public func clearSearchComposition() {
        if hasMarkedSearchText {
            hasMarkedSearchText = false
        }
        if markedSearchRange != nil {
            markedSearchRange = nil
        }
        if selectedSearchText != nil {
            selectedSearchText = nil
        }
    }

    // MARK: - Type selector

    public func toggleTypeSelector() {
        isTypeSelectorOpen.toggle()
        highlightedTypeFilter = nil
        requestFocus(.typeSelector)
    }

    public func dismissTypeSelector() {
        dismissTypeSelector(requestingFocus: true)
    }

    private func dismissTypeSelector(requestingFocus: Bool) {
        isTypeSelectorOpen = false
        highlightedTypeFilter = nil
        if requestingFocus {
            requestFocus(.typeSelector)
        }
    }

    public func selectTypeFilter(_ filter: WorkspaceTypeFilter) {
        typeFilter = filter
        isTypeSelectorOpen = false
        highlightedTypeFilter = nil
        requestFocus(.typeSelector)
    }

    public func moveTypeSelectorHighlightDown() {
        guard isTypeSelectorOpen else { return }
        let filters = WorkspaceTypeFilter.allCases
        guard !filters.isEmpty else { return }
        if let current = highlightedTypeFilter, let index = filters.firstIndex(of: current) {
            highlightedTypeFilter = filters[min(index + 1, filters.count - 1)]
        } else {
            highlightedTypeFilter = filters.contains(typeFilter) ? typeFilter : filters.first
        }
    }

    public func moveTypeSelectorHighlightUp() {
        guard isTypeSelectorOpen else { return }
        let filters = WorkspaceTypeFilter.allCases
        guard !filters.isEmpty else { return }
        if let current = highlightedTypeFilter, let index = filters.firstIndex(of: current) {
            highlightedTypeFilter = filters[max(index - 1, 0)]
        } else {
            highlightedTypeFilter = filters.contains(typeFilter) ? typeFilter : filters.first
        }
    }

    /// Clears the active search query to restore matching workspaces (#784).
    /// If the current type filter still yields no matches, also resets the
    /// type filter to `.all`. Focus returns to the search field (#770).
    public func clearSearch() {
        if !searchQuery.isEmpty {
            searchQuery = ""
        }
        if filteredWorkspaces.isEmpty && typeFilter != .all {
            typeFilter = .all
        }
        restorePreFilterSelection()
        dismissTypeSelector(requestingFocus: false)
        clearSearchComposition()
        requestSearchFocus()
    }

    /// Resets search query and type filter to their default unfiltered state.
    public func resetFilters() {
        searchQuery = ""
        typeFilter = .all
        preFilterSelectedWorkspaceID = nil
        dismissTypeSelector(requestingFocus: false)
        clearSearchComposition()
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
        requestFocus(.contextMenu)
    }

    @discardableResult
    public func openContextMenuForFocusedOrSelectedWorkspace() -> Bool {
        let targetID = focusedWorkspaceID ?? selectedWorkspaceID
        guard let targetID, visibleWorkspaces.contains(where: { $0.id == targetID }) else {
            return false
        }
        focusedWorkspaceID = targetID
        openContextMenu(for: targetID)
        return true
    }

    public func dismissContextMenu() {
        let dismissedWorkspaceID = activeContextMenuWorkspaceID
        activeContextMenuWorkspaceID = nil
        contextMenuOrigin = nil
        contextMenuHighlightedAction = nil
        restoreFocusAfterMenuDismissal(dismissedWorkspaceID: dismissedWorkspaceID)
    }

    public func moveContextMenuHighlightDown() {
        guard activeContextMenuWorkspaceID != nil else { return }
        let actions = ContextMenuAction.allCases
        if let current = contextMenuHighlightedAction,
           let index = actions.firstIndex(of: current) {
            contextMenuHighlightedAction = actions[min(index + 1, actions.count - 1)]
        } else {
            contextMenuHighlightedAction = actions.first
        }
    }

    public func moveContextMenuHighlightUp() {
        guard activeContextMenuWorkspaceID != nil else { return }
        let actions = ContextMenuAction.allCases
        if let current = contextMenuHighlightedAction,
           let index = actions.firstIndex(of: current) {
            contextMenuHighlightedAction = actions[max(index - 1, 0)]
        } else {
            contextMenuHighlightedAction = actions.first
        }
    }

    @discardableResult
    public func performHighlightedContextMenuAction() -> Bool {
        guard let workspaceID = activeContextMenuWorkspaceID,
              let action = contextMenuHighlightedAction else { return false }
        return performContextMenuAction(action, for: workspaceID)
    }

    @discardableResult
    public func performContextMenuAction(
        _ action: ContextMenuAction,
        for id: RecentWorkspace.ID
    ) -> Bool {
        guard recents.contains(where: { $0.id == id }) else { return false }
        switch action {
        case .open:
            dismissContextMenu()
            openWorkspace(id: id)
        case .togglePin:
            togglePin(for: id)
            dismissContextMenu()
        case .showInFinder:
            _ = showInFinder(for: id)
            dismissContextMenu()
        case .copyPath:
            _ = copyPath(for: id)
        case .removeFromRecents:
            removeWorkspace(id: id)
        }
        return true
    }

    @discardableResult
    public func copyPath(for id: RecentWorkspace.ID) -> Bool {
        guard let workspace = recents.first(where: { $0.id == id }) else { return false }
        if let onCopyPath {
            onCopyPath(workspace)
        } else {
            _ = writeToPasteboard(workspace.fullPath)
        }
        if activeContextMenuWorkspaceID == id {
            dismissContextMenu()
        }
        return true
    }

    // MARK: - Live focus

    public func requestFocus(_ target: FocusTarget) {
        focusRequest = FocusRequest(target: target)
    }

    public func requestSearchFocus() {
        if !isSearchFocused {
            isSearchFocused = true
        }
        requestFocus(.searchField)
    }

    // MARK: - Clear Recent History confirmation

    public func requestClearRecentHistory() {
        activeContextMenuWorkspaceID = nil
        contextMenuOrigin = nil
        contextMenuHighlightedAction = nil
        clearHistoryHighlightedAction = .cancel
        isClearHistoryConfirmationOpen = true
    }

    public func moveClearHistoryHighlight(to action: ClearHistoryAction) {
        guard isClearHistoryConfirmationOpen else { return }
        clearHistoryHighlightedAction = action
    }

    public func moveClearHistoryHighlightLeft() {
        moveClearHistoryHighlight(to: .cancel)
    }

    public func moveClearHistoryHighlightRight() {
        moveClearHistoryHighlight(to: .clearAll)
    }

    @discardableResult
    public func activateHighlightedClearHistoryAction() -> Bool {
        guard isClearHistoryConfirmationOpen else { return false }
        switch clearHistoryHighlightedAction {
        case .cancel:
            cancelClearRecentHistory()
        case .clearAll:
            confirmClearRecentHistory()
        }
        return true
    }

    public func confirmClearRecentHistory() {
        let removed = recents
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
        clearHistoryHighlightedAction = .cancel
        persistPinnedPaths()
        if !removed.isEmpty {
            onHistoryRemoved?(removed)
        }
        onClearAllHistory?()
        requestFocus(.primaryAction)
    }

    public func cancelClearRecentHistory() {
        isClearHistoryConfirmationOpen = false
        clearHistoryHighlightedAction = .cancel
        if historyState.isLoaded, !visibleWorkspaces.isEmpty {
            requestFocus(.list)
        } else {
            requestFocus(.primaryAction)
        }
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

    /// Toggles the pin for the focused or selected row so pinning is reachable
    /// without a pointer (#783).
    @discardableResult
    public func togglePinForFocusedOrSelectedWorkspace() -> Bool {
        let targetID = focusedWorkspaceID ?? selectedWorkspaceID
        guard let targetID,
              visibleWorkspaces.contains(where: { $0.id == targetID }) else {
            return false
        }
        togglePin(for: targetID)
        selectedWorkspaceID = targetID
        focusedWorkspaceID = targetID
        requestFocus(.workspace(targetID))
        return true
    }

    // MARK: - Missing workspace recovery

    @discardableResult
    public func retryWorkspace(id: RecentWorkspace.ID) -> Bool {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return false }
        let workspace = recents[index]
        guard workspace.isMissing else { return false }

        if let onRetryUnavailable {
            recoveryError = nil
            onRetryUnavailable(workspace)
            return true
        }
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
        let wasContextMenuTarget = activeContextMenuWorkspaceID == id

        let removed = recents.remove(at: index)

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
        let shouldRestoreFocus = wasFocused || wasSelected || wasContextMenuTarget
        if shouldRestoreFocus {
            focusedWorkspaceID = selectedWorkspaceID
        }
        if highlightedWorkspaceID == id {
            highlightedWorkspaceID = nil
        }
        if activeContextMenuWorkspaceID == id {
            activeContextMenuWorkspaceID = nil
            contextMenuOrigin = nil
            contextMenuHighlightedAction = nil
        }
        if preFilterSelectedWorkspaceID == id {
            preFilterSelectedWorkspaceID = nil
        }
        if shouldRestoreFocus {
            if let selectedWorkspaceID,
               visibleWorkspaces.contains(where: { $0.id == selectedWorkspaceID }) {
                requestFocus(.workspace(selectedWorkspaceID))
            } else if visibleWorkspaces.isEmpty {
                requestFocus(.primaryAction)
            } else {
                requestFocus(.list)
            }
        }
        persistPinnedPaths()
        onHistoryRemoved?([removed])
    }

    /// Removes every workspace currently marked missing from recents.
    public func removeMissingWorkspaces() {
        let missingIDs = Set(recents.filter(\.isMissing).map(\.id))
        guard !missingIDs.isEmpty else { return }
        let removed = recents.filter { missingIDs.contains($0.id) }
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
        onHistoryRemoved?(removed)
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

    private func restoreFocusAfterMenuDismissal(dismissedWorkspaceID: RecentWorkspace.ID?) {
        if let dismissedWorkspaceID,
           visibleWorkspaces.contains(where: { $0.id == dismissedWorkspaceID }) {
            focusedWorkspaceID = dismissedWorkspaceID
            requestFocus(.workspace(dismissedWorkspaceID))
            return
        }
        if let selectedWorkspaceID,
           visibleWorkspaces.contains(where: { $0.id == selectedWorkspaceID }) {
            focusedWorkspaceID = selectedWorkspaceID
            requestFocus(.workspace(selectedWorkspaceID))
            return
        }
        if visibleWorkspaces.isEmpty {
            requestFocus(.primaryAction)
        } else {
            requestFocus(.list)
        }
    }

    private func persistPinnedPaths() {
        guard let pinStore else { return }
        pinStore.savePinnedPaths(Set(recents.filter(\.isPinned).map(\.fullPath)))
    }

    private func synchronizePins(with pinStore: any HomePinStore) {
        // An explicitly empty selection means the user unpinned the last default.
        guard let paths = pinStore.savedPinnedPaths else {
            if storedRecents.contains(where: \.isPinned) { persistPinnedPaths() }
            return
        }
        var updated = storedRecents
        for index in updated.indices {
            updated[index].isPinned = paths.contains(updated[index].fullPath)
        }
        if updated != storedRecents { storedRecents = updated }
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

/// Clipboard boundary used when Home copies a workspace path without a shell
/// provided handler (#771).
public enum HomeClipboard {
    @MainActor
    public static func copy(_ string: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(string, forType: .string)
    }
}

/// Snapshot of the live search field editor's IME composition and text
/// selection state (#798).
public struct HomeSearchComposition: Equatable, Sendable {
    public let hasMarkedText: Bool
    public let markedRange: Range<Int>?
    public let selectedText: String?

    public init(
        hasMarkedText: Bool,
        markedRange: Range<Int>?,
        selectedText: String?
    ) {
        self.hasMarkedText = hasMarkedText
        self.markedRange = markedRange
        self.selectedText = selectedText
    }

    @MainActor
    public static func read(from textView: NSTextView) -> HomeSearchComposition {
        let text = textView.string
        let length = (text as NSString).length
        let marked = textView.hasMarkedText()
        var range: Range<Int>?
        if marked {
            let nsRange = textView.markedRange()
            if nsRange.location != NSNotFound, nsRange.location >= 0, nsRange.length >= 0 {
                let start = min(nsRange.location, length)
                let end = min(max(nsRange.location + nsRange.length, start), length)
                range = start..<end
            }
        }

        let selection = textView.selectedRange()
        var selected: String?
        if selection.length > 0,
           selection.location >= 0,
           selection.location + selection.length <= length {
            selected = (text as NSString).substring(with: selection)
        }

        return HomeSearchComposition(
            hasMarkedText: marked,
            markedRange: range,
            selectedText: selected
        )
    }
}
