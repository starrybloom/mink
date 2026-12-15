import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import Observation

/// Owns the desktop shell surface, Home/Workbench view models, window
/// presentation metadata, native picker coordination, and command enablement.
@Observable
@MainActor
public final class DesktopShellState {
    // MARK: - Surfaces and view models

    public var surface: DesktopSurface = .home {
        didSet {
            guard surface != oldValue else { return }
            refreshDesiredWindowSize()
        }
    }

    public let homeViewModel: HomeViewModel
    public let workbenchViewModel: WorkbenchViewModel

    // MARK: - Window presentation

    public var isWindowActive: Bool = true
    public var desiredWindowSize: CGSize

    public var activeWindowTitle: String {
        switch surface {
        case .home:
            return "Mink"
        case .workbench:
            let title = workbenchViewModel.workspaceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? "Mink" : "\(title) — Mink"
        }
    }

    public var commandAvailability: ShellCommandAvailability {
        ShellCommandAvailability.make(surface: surface, workbench: workbenchViewModel)
    }

    // MARK: - Injection

    public let pickerService: any WorkspacePickerService
    public var onRequestWindowClose: (() -> Void)?
    public var onShowAbout: (() -> Void)?
    public var onNewProject: (() -> Void)?
    public var revealInFinder: @MainActor (URL) -> Void

    @ObservationIgnored private let visibleFrameProvider: @MainActor () -> CGRect
    @ObservationIgnored private weak var attachedWindow: NSWindow?
    @ObservationIgnored private var lastLaunchRequest: LaunchRequest?

    // MARK: - Init

    public init(
        pickerService: any WorkspacePickerService = LiveWorkspacePickerService(),
        homeViewModel: HomeViewModel = HomeViewModel(),
        workbenchViewModel: WorkbenchViewModel = WorkbenchViewModel(),
        visibleFrameProvider: @escaping @MainActor () -> CGRect = {
            NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        },
        revealInFinder: @escaping @MainActor (URL) -> Void = { url in
            LiveWorkspacePickerService.revealInFinder(url: url)
        },
        onRequestWindowClose: (() -> Void)? = nil,
        onShowAbout: (() -> Void)? = nil
    ) {
        self.pickerService = pickerService
        self.homeViewModel = homeViewModel
        self.workbenchViewModel = workbenchViewModel
        self.visibleFrameProvider = visibleFrameProvider
        self.revealInFinder = revealInFinder
        self.onRequestWindowClose = onRequestWindowClose
        self.onShowAbout = onShowAbout
        self.desiredWindowSize = Self.clampedWindowSize(
            for: .home,
            visibleFrame: visibleFrameProvider()
        )
        wireCallbacks()
    }

    private func wireCallbacks() {
        homeViewModel.onOpenWorkspace = { [weak self] workspace in
            self?.openWorkspace(workspace)
        }
        homeViewModel.onNewProject = { [weak self] in
            self?.newProject()
        }
        homeViewModel.onOpenProjectPicker = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.openProjectOrSolution()
            }
        }
        homeViewModel.onOpenFolderPicker = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.openFolder()
            }
        }
        homeViewModel.onLocateWorkspace = { [weak self] workspace in
            Task { @MainActor [weak self] in
                await self?.locateWorkspace(workspace)
            }
        }
        homeViewModel.onShowInFinder = { [weak self] workspace in
            self?.showInFinder(for: workspace)
        }
        workbenchViewModel.onCloseWorkspace = { [weak self] in
            self?.closeWorkspace()
        }
    }

    // MARK: - Launch

    /// Applies the initial launch request. Repeated identical requests are
    /// deduplicated so a workspace is opened once.
    public func launch(request: LaunchRequest) {
        if lastLaunchRequest == request {
            return
        }
        lastLaunchRequest = request

        switch request {
        case .empty:
            if surface != .home {
                surface = .home
            } else {
                refreshDesiredWindowSize()
            }
        case .demoHarbor:
            homeViewModel.recents = RecentWorkspace.sampleHarborSet
            if surface != .home {
                surface = .home
            } else {
                refreshDesiredWindowSize()
            }
        case let .workspace(path):
            openWorkspace(at: path, kind: nil)
        }
    }

    // MARK: - Workspace lifecycle

    public func openWorkspace(_ workspace: RecentWorkspace) {
        openWorkspace(at: workspace.fullPath, kind: workspace.kind)
    }

    public func openWorkspace(at path: String, kind: RecentWorkspace.Kind? = nil) {
        let expandedPath = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)
        let loaded = Self.loadWorkspace(at: url, kind: kind)

        resetWorkbenchState()
        workbenchViewModel.workspaceTitle = loaded.title
        workbenchViewModel.branchName = loaded.branchName
        workbenchViewModel.targetName = loaded.targetName
        workbenchViewModel.destinationName = loaded.destinationName
        workbenchViewModel.configureWorkspace(
            solutionTree: loaded.solutionTree,
            fileTree: loaded.fileTree,
            documents: loaded.documents
        )

        // Commit the surface only after the workspace is fully configured.
        surface = .workbench
    }

    /// Returns to Home and clears all Workbench session state so reopening a
    /// workspace starts clean.
    public func closeWorkspace() {
        resetWorkbenchState()
        if surface != .home {
            surface = .home
        } else {
            refreshDesiredWindowSize()
        }
    }

    public func closeActiveTabOrWindow() {
        if surface == .workbench, let activeID = workbenchViewModel.activeDocumentId {
            workbenchViewModel.closeTab(activeID)
            return
        }
        if surface == .workbench, let firstID = workbenchViewModel.openDocumentIds.first {
            workbenchViewModel.closeTab(firstID)
            return
        }
        onRequestWindowClose?()
    }

    private func resetWorkbenchState() {
        for documentID in Array(workbenchViewModel.openDocumentIds) {
            workbenchViewModel.closeTab(documentID)
        }
        workbenchViewModel.workspaceTitle = ""
        workbenchViewModel.branchName = ""
        workbenchViewModel.targetName = ""
        workbenchViewModel.destinationName = ""
        workbenchViewModel.runState = .ready
        workbenchViewModel.buildConfiguration = .debug
        workbenchViewModel.explorerMode = .solutionView
        workbenchViewModel.isSidebarVisible = true
        workbenchViewModel.preferredSidebarWidth = MinkMetrics.navigatorWidth
        workbenchViewModel.selectedLeftRailTab = .explorer
        workbenchViewModel.hoveredRightRailTab = nil
        workbenchViewModel.fileFilter = ""
        workbenchViewModel.focusedRegion = .editor
        workbenchViewModel.bottomPanelVisible = false
        workbenchViewModel.bottomPanelHeight = WorkbenchViewModel.defaultBottomPanelHeight
        workbenchViewModel.activeBottomPanelTab = .debugConsole
        workbenchViewModel.clearConsoleLogs()
        workbenchViewModel.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [:]
        )
    }

    // MARK: - Window state

    public func setWindowActive(_ isActive: Bool) {
        isWindowActive = isActive
    }

    public func attachWindow(_ window: NSWindow?) {
        attachedWindow = window
    }

    public func refreshDesiredWindowSize() {
        desiredWindowSize = Self.clampedWindowSize(
            for: surface,
            visibleFrame: visibleFrameProvider()
        )
    }

    public static func clampedWindowSize(
        for surface: DesktopSurface,
        visibleFrame: CGRect
    ) -> CGSize {
        let preferred: CGSize
        switch surface {
        case .home:
            preferred = MinkMetrics.homeWindowSize
        case .workbench:
            preferred = MinkMetrics.workbenchWindowSize
        }
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return preferred
        }
        return CGSize(
            width: min(preferred.width, visibleFrame.width),
            height: min(preferred.height, visibleFrame.height)
        )
    }

    public func clampedWindowSize(
        for surface: DesktopSurface,
        visibleFrame: CGRect
    ) -> CGSize {
        Self.clampedWindowSize(for: surface, visibleFrame: visibleFrame)
    }

    // MARK: - Picker flows

    public func pickLocation(for kind: WorkspacePickerKind) async -> URL? {
        await pickerService.pickLocation(for: kind, hostWindow: attachedWindow)
    }

    public func openProjectOrSolution() async {
        let kind = WorkspacePickerKind.projectOrSolution
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        openWorkspace(at: url.path, kind: WorkspacePickerValidator.resolvedKind(for: url))
    }

    public func openFolder() async {
        let kind = WorkspacePickerKind.folder
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        openWorkspace(at: url.path, kind: .folder)
    }

    public func locateWorkspace(_ workspace: RecentWorkspace) async {
        let kind = WorkspacePickerKind.locate(expectedKind: workspace.kind)
        guard let url = await pickLocation(for: kind) else { return }
        // HomeViewModel validates the replacement kind and invokes
        // onOpenWorkspace only when it matches.
        _ = homeViewModel.locateWorkspace(id: workspace.id, with: url)
    }

    public func showInFinder(for workspace: RecentWorkspace) {
        let expandedPath = (workspace.fullPath as NSString).expandingTildeInPath
        revealInFinder(URL(fileURLWithPath: expandedPath))
    }

    // MARK: - Command actions

    public func newProject() {
        onNewProject?()
    }

    public func showAbout() {
        onShowAbout?()
    }

    public func toggleSidebar() {
        guard commandAvailability.canToggleSidebar else { return }
        workbenchViewModel.toggleSidebar()
    }

    public func toggleBottomPanel() {
        guard commandAvailability.canToggleBottomPanel else { return }
        workbenchViewModel.toggleBottomPanel()
    }

    public func showSolutionView() {
        guard commandAvailability.canShowSolutionView else { return }
        workbenchViewModel.setExplorerMode(.solutionView)
    }

    public func showFileView() {
        guard commandAvailability.canShowFileView else { return }
        workbenchViewModel.setExplorerMode(.fileView)
    }

    public func build() {
        guard commandAvailability.canBuild else { return }
    }

    public func run() {
        guard commandAvailability.canRun else { return }
        switch workbenchViewModel.runState {
        case .ready:
            workbenchViewModel.run()
        case .paused:
            workbenchViewModel.continueExecution()
        case .running:
            break
        }
    }

    public func stop() {
        guard commandAvailability.canStop else { return }
        workbenchViewModel.stop()
    }

    // MARK: - Workspace loading

    private struct LoadedWorkspace {
        let title: String
        let branchName: String
        let targetName: String
        let destinationName: String
        let solutionTree: [WorkspaceTreeNode]
        let fileTree: [WorkspaceTreeNode]
        let documents: [String: WorkbenchDocument]
    }

    private static let maximumDirectoryEntries = 200

    private static func loadWorkspace(
        at url: URL,
        kind: RecentWorkspace.Kind?
    ) -> LoadedWorkspace {
        let isDirectory = WorkspacePickerValidator.isDirectory(url)
        let resolvedKind: RecentWorkspace.Kind
        if isDirectory {
            resolvedKind = .folder
        } else if let kind {
            resolvedKind = kind
        } else if let inferred = WorkspacePickerValidator.resolvedKind(for: url) {
            resolvedKind = inferred
        } else {
            resolvedKind = .folder
        }

        let title = workspaceTitle(for: url, kind: resolvedKind)
        let branch = gitBranch(for: url, isDirectory: isDirectory)
        let rootIconKind: WorkspaceTreeIconKind
        let rootTint: WorkspaceTreeTint
        switch resolvedKind {
        case .solution:
            rootIconKind = .solution
            rootTint = .solution
        case .project:
            rootIconKind = .project
            rootTint = .project
        case .folder:
            rootIconKind = isDirectory ? .folderOpen : .folder
            rootTint = .project
        }

        var documents: [String: WorkbenchDocument] = [:]
        var children: [WorkspaceTreeNode] = []

        if isDirectory {
            let entries = directoryEntries(at: url)
            for entry in entries {
                let entryIsDirectory = WorkspacePickerValidator.isDirectory(entry)
                let name = entry.lastPathComponent
                let identifier = "file.\(name)"
                if entryIsDirectory {
                    children.append(
                        WorkspaceTreeNode(
                            id: identifier,
                            name: name,
                            iconKind: .folder,
                            tint: .project,
                            depth: 1
                        )
                    )
                } else {
                    let iconKind = fileIconKind(for: entry)
                    let tint = fileTint(for: entry)
                    let documentID = "file.\(name)"
                    documents[documentID] = WorkbenchDocument(
                        id: documentID,
                        fileName: name,
                        iconKind: iconKind,
                        language: language(for: entry)
                    )
                    children.append(
                        WorkspaceTreeNode(
                            id: identifier,
                            name: name,
                            iconKind: iconKind,
                            tint: tint,
                            depth: 1,
                            documentId: documentID
                        )
                    )
                }
            }
        }

        let root = WorkspaceTreeNode(
            id: "workspace.root",
            name: title,
            iconKind: rootIconKind,
            tint: rootTint,
            depth: 0,
            isExpanded: true,
            isBold: true,
            children: children
        )
        let tree = [root]

        return LoadedWorkspace(
            title: title,
            branchName: branch,
            targetName: "",
            destinationName: "",
            solutionTree: tree,
            fileTree: tree,
            documents: documents
        )
    }

    private static func workspaceTitle(
        for url: URL,
        kind: RecentWorkspace.Kind
    ) -> String {
        if kind == .folder {
            let name = url.lastPathComponent
            return name.isEmpty ? "Workspace" : name
        }
        let base = url.deletingPathExtension().lastPathComponent
        if !base.isEmpty {
            return base
        }
        let fallback = url.lastPathComponent
        return fallback.isEmpty ? "Workspace" : fallback
    }

    private static func directoryEntries(at url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let sorted = entries.sorted { lhs, rhs in
            let comparison = lhs.lastPathComponent.localizedCaseInsensitiveCompare(
                rhs.lastPathComponent
            )
            if comparison == .orderedSame {
                return lhs.lastPathComponent < rhs.lastPathComponent
            }
            return comparison == .orderedAscending
        }
        return Array(sorted.prefix(maximumDirectoryEntries))
    }

    private static func gitBranch(for url: URL, isDirectory: Bool) -> String {
        let directory = isDirectory ? url : url.deletingLastPathComponent()
        let headURL = directory.appendingPathComponent(".git/HEAD")
        guard let data = try? Data(contentsOf: headURL),
              let contents = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        let trimmed = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        if trimmed.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count))
        }
        return trimmed.count >= 7 ? String(trimmed.prefix(7)) : ""
    }

    private static func fileIconKind(for url: URL) -> WorkspaceTreeIconKind {
        switch url.pathExtension.lowercased() {
        case "sln":
            return .solution
        case "csproj":
            return .project
        case "cs":
            return .csharp
        case "json":
            return .braces
        case "md":
            return .fileText
        case "yml", "yaml":
            return .fileCode
        case "props", "targets", "config", "xml":
            return .fileCog
        default:
            return .fileText
        }
    }

    private static func fileTint(for url: URL) -> WorkspaceTreeTint {
        switch url.pathExtension.lowercased() {
        case "sln", "csproj":
            return .solutionAccent
        case "cs":
            return .csharp
        case "json":
            return .json
        case "md":
            return .readme
        case "yml", "yaml":
            return .git
        case "props", "targets", "config", "xml":
            return .config
        default:
            return .project
        }
    }

    private static func language(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "cs":
            return "C#"
        case "json":
            return "JSON"
        case "md":
            return "Markdown"
        case "yml", "yaml":
            return "YAML"
        default:
            return "Plain Text"
        }
    }
}
