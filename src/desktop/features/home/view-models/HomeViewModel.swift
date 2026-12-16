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

    public var recents: [RecentWorkspace]
    public var searchQuery: String {
        didSet {
            if searchQuery != oldValue {
                reconcileSelection()
            }
        }
    }
    public var typeFilter: WorkspaceTypeFilter {
        didSet {
            if typeFilter != oldValue {
                reconcileSelection()
            }
        }
    }
    public var isTypeSelectorOpen: Bool = false
    public var highlightedTypeFilter: WorkspaceTypeFilter?
    public var highlightedWorkspaceID: RecentWorkspace.ID?
    public var selectedWorkspaceID: RecentWorkspace.ID?
    public var historyState: HomeHistoryState
    public private(set) var recoveryError: String?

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
    public var onRetryHistory: (() -> Void)?

    @ObservationIgnored private let fileExists: @Sendable (String) -> Bool

    public init(
        recents: [RecentWorkspace] = [],
        searchQuery: String = "",
        typeFilter: WorkspaceTypeFilter = .all,
        selectedWorkspaceID: RecentWorkspace.ID? = nil,
        historyState: HomeHistoryState = .loaded,
        fileExists: @escaping @Sendable (String) -> Bool = { path in
            FileManager.default.fileExists(atPath: path)
        }
    ) {
        self.recents = recents
        self.searchQuery = searchQuery
        self.typeFilter = typeFilter
        self.selectedWorkspaceID = selectedWorkspaceID
        self.historyState = historyState
        self.fileExists = fileExists
    }

    // MARK: - Derived lists

    public var filteredWorkspaces: [RecentWorkspace] {
        recents.filter { workspace in
            typeFilter.includes(workspace.kind) && workspace.matches(query: searchQuery)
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
        pinnedWorkspaces + recentlyOpenedWorkspaces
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

    /// Opens the currently highlighted entry once. Returns whether an entry
    /// was opened.
    @discardableResult
    public func openSelectedWorkspace() -> Bool {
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

    /// Escape closes the type selector popover first, then clears the search
    /// query, then resets the type filter.
    @discardableResult
    public func handleEscape() -> Bool {
        if isTypeSelectorOpen {
            isTypeSelectorOpen = false
            highlightedTypeFilter = nil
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
        searchQuery = ""
        if filteredWorkspaces.isEmpty && typeFilter != .all {
            typeFilter = .all
        }
        dismissTypeSelector()
    }

    /// Resets search query and type filter to their default unfiltered state.
    public func resetFilters() {
        searchQuery = ""
        typeFilter = .all
        dismissTypeSelector()
    }

    // MARK: - History loading & retry (#782)

    /// Retries loading recent workspace history after a read failure.
    /// Transitions into `.loading` before notifying `onRetryHistory`.
    public func retryLoadHistory() {
        historyState = .loading
        onRetryHistory?()
    }

    // MARK: - Pinning

    public func togglePin(for id: RecentWorkspace.ID) {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return }
        recents[index].isPinned.toggle()
    }

    public func setPinned(_ isPinned: Bool, for id: RecentWorkspace.ID) {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return }
        recents[index].isPinned = isPinned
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
    /// kind, otherwise it is rejected without opening anything.
    @discardableResult
    public func locateWorkspace(id: RecentWorkspace.ID, with url: URL) -> Bool {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return false }
        let workspace = recents[index]
        let replacementKind = Self.replacementKind(for: url)
        guard replacementKind == workspace.kind else {
            recoveryError = "Choose a \(workspace.kind.displayName.lowercased()) matching \(workspace.name)."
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
        onOpenWorkspace?(updated)
        return true
    }

    public func removeWorkspace(id: RecentWorkspace.ID) {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return }
        recents.remove(at: index)
        if selectedWorkspaceID == id {
            selectedWorkspaceID = nil
        }
        if highlightedWorkspaceID == id {
            highlightedWorkspaceID = nil
        }
    }

    /// Removes every workspace currently marked missing from recents.
    public func removeMissingWorkspaces() {
        let missingIDs = Set(recents.filter(\.isMissing).map(\.id))
        guard !missingIDs.isEmpty else { return }
        recents.removeAll { missingIDs.contains($0.id) }
        if let selectedWorkspaceID, missingIDs.contains(selectedWorkspaceID) {
            self.selectedWorkspaceID = nil
        }
        if let highlightedWorkspaceID, missingIDs.contains(highlightedWorkspaceID) {
            self.highlightedWorkspaceID = nil
        }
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

    private func reconcileSelection() {
        if let selectedWorkspaceID,
           !visibleWorkspaces.contains(where: { $0.id == selectedWorkspaceID }) {
            self.selectedWorkspaceID = nil
        }
        if let highlightedWorkspaceID,
           !visibleWorkspaces.contains(where: { $0.id == highlightedWorkspaceID }) {
            self.highlightedWorkspaceID = nil
        }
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
}
