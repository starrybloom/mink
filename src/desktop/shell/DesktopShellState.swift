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
    public var isFullScreen: Bool = false
    public var desiredWindowSize: CGSize

    // MARK: - Domain 14 Workspace Transitions

    /// Active in-flight workspace opening operation (`#805–806`).
    public struct WorkspaceOpeningSession: Sendable, Equatable {
        public let operationId: UUID
        public let targetName: String
        public let targetPath: String
        public let targetKind: RecentWorkspace.Kind?
        public var completedProjects: Int
        public let totalProjects: Int

        public init(
            operationId: UUID = UUID(),
            targetName: String,
            targetPath: String,
            targetKind: RecentWorkspace.Kind? = nil,
            completedProjects: Int = 0,
            totalProjects: Int = 8
        ) {
            self.operationId = operationId
            self.targetName = targetName
            self.targetPath = targetPath
            self.targetKind = targetKind
            self.completedProjects = max(0, min(completedProjects, max(0, totalProjects)))
            self.totalProjects = max(0, totalProjects)
        }
    }

    /// Failed workspace switch preserving the current workspace and edits (`#807`, `#809`).
    public struct WorkspaceOpenFailure: Sendable, Equatable {
        public let targetName: String
        public let targetPath: String
        public let targetKind: RecentWorkspace.Kind?
        public let currentWorkspaceName: String
        public let folderDescription: String?

        public init(
            targetName: String,
            targetPath: String,
            targetKind: RecentWorkspace.Kind? = nil,
            currentWorkspaceName: String,
            folderDescription: String? = nil
        ) {
            self.targetName = targetName
            self.targetPath = targetPath
            self.targetKind = targetKind
            self.currentWorkspaceName = currentWorkspaceName
            self.folderDescription = folderDescription
        }
    }

    public private(set) var workspaceOpeningSession: WorkspaceOpeningSession?
    public private(set) var workspaceOpenFailure: WorkspaceOpenFailure?

    /// Unified window-owned transition state rendered by `WorkbenchTransitionDialogHost`.
    public var activeTransition: WorkbenchTransitionState? {
        if let failure = workspaceOpenFailure {
            return .workspaceUnavailable(
                targetName: failure.targetName,
                targetPath: failure.targetPath,
                currentWorkspaceName: failure.currentWorkspaceName,
                folderDescription: failure.folderDescription
            )
        }
        if let session = workspaceOpeningSession {
            return .openingWorkspace(
                operationId: session.operationId,
                targetName: session.targetName,
                completedProjects: session.completedProjects,
                totalProjects: session.totalProjects
            )
        }
        return workbenchViewModel.pendingTransition
    }

    public var activeWindowTitle: String {
        switch surface {
        case .home:
            return "Mink"
        case .workbench:
            if workbenchViewModel.windowMode == .standalone,
               let doc = workbenchViewModel.activeDocument {
                return "\(doc.fileName) — Mink"
            }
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
    public var onToggleFullScreen: (() -> Void)?
    public var onRetryHistoryLoad: (@MainActor () -> Void)?
    public var onRetryWorkspaceOpen: (@MainActor (WorkspaceOpenFailure) -> Void)?
    public var revealInFinder: @MainActor (URL) -> Void

    @ObservationIgnored private let visibleFrameProvider: @MainActor () -> CGRect
    @ObservationIgnored private weak var attachedWindow: NSWindow?
    @ObservationIgnored private var lastLaunchRequest: LaunchRequest?
    @ObservationIgnored private var isDemoHarborSession = false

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
        homeViewModel.onNewFile = { [weak self] in
            self?.newFile()
        }
        homeViewModel.onOpenProjectPicker = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.openProjectOrSolution()
            }
        }
        homeViewModel.onOpenFilePicker = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.openFile()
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
        homeViewModel.onRetryHistory = { [weak self] in
            self?.retryHistoryLoad()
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
            isDemoHarborSession = false
            if surface != .home {
                surface = .home
            } else {
                refreshDesiredWindowSize()
            }
        case .demoHarbor:
            isDemoHarborSession = true
            homeViewModel.recents = RecentWorkspace.sampleHarborSet
            if surface != .home {
                surface = .home
            } else {
                refreshDesiredWindowSize()
            }
        case let .workspace(path):
            isDemoHarborSession = false
            openWorkspace(at: path, kind: nil)
        }
    }

    // MARK: - Workspace lifecycle

    public func openWorkspace(_ workspace: RecentWorkspace) {
        let expandedPath = (workspace.fullPath as NSString).expandingTildeInPath
        if isDemoHarborSession,
           workspace.fullPath == "~/Developer/Harbor/Harbor.sln",
           !FileManager.default.fileExists(atPath: expandedPath) {
            openDemoHarborWorkspace()
            return
        }
        openWorkspace(at: workspace.fullPath, kind: workspace.kind)
    }

    private func openDemoHarborWorkspace() {
        let demo = SampleHarborWorkspace.makeViewModel(for: .debug)

        resetWorkbenchState()
        workbenchViewModel.workspaceTitle = demo.workspaceTitle
        workbenchViewModel.branchName = demo.branchName
        workbenchViewModel.targetName = demo.targetName
        workbenchViewModel.destinationName = demo.destinationName
        workbenchViewModel.isSidebarVisible = demo.isSidebarVisible
        workbenchViewModel.preferredSidebarWidth = demo.preferredSidebarWidth
        workbenchViewModel.runState = demo.runState
        workbenchViewModel.buildConfiguration = demo.buildConfiguration
        workbenchViewModel.bottomPanelHeight = demo.bottomPanelHeight
        workbenchViewModel.activeBottomPanelTab = demo.activeBottomPanelTab
        workbenchViewModel.consoleLogs = demo.consoleLogs
        workbenchViewModel.configureWorkspace(
            solutionTree: demo.solutionTree,
            fileTree: demo.fileTree,
            documents: demo.documents
        )

        for documentID in demo.openDocumentIds {
            workbenchViewModel.openDocument(documentID)
        }
        workbenchViewModel.selectNode(
            SampleHarborWorkspace.orderServiceFileNodeID,
            in: .fileView
        )
        workbenchViewModel.selectNode(
            SampleHarborWorkspace.orderServiceSolutionNodeID,
            in: .solutionView
        )
        workbenchViewModel.activeDocumentId = demo.activeDocumentId ?? "OrderService.cs"
        workbenchViewModel.explorerMode = demo.explorerMode
        workbenchViewModel.bottomPanelVisible = demo.bottomPanelVisible
        workbenchViewModel.hoveredRightRailTab = nil

        // Commit the surface only after the workspace is fully configured.
        surface = .workbench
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

    /// Creates a new untitled standalone file (`#780`) or opens an empty
    /// standalone C# buffer when invoked from Home or an empty workspace.
    public func newFile() {
        let existingCount = workbenchViewModel.documents.keys.filter { $0.hasPrefix("untitled.") }.count
        let suffix = existingCount == 0 ? "" : " \(existingCount + 1)"
        let fileName = "Untitled\(suffix).cs"
        let docID = "untitled.\(existingCount + 1)"
        let doc = WorkbenchDocument(
            id: docID,
            fileName: fileName,
            iconKind: .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "\(docID)-file", icon: .fileCode, title: fileName, isCurrent: true),
            ],
            codeLines: [
                CodeLine(number: 1, tokens: [
                    SyntaxToken("// ", .comment),
                    SyntaxToken(fileName, .comment),
                ]),
            ],
            cursorLine: 1,
            cursorColumn: 1,
            encoding: "UTF-8",
            lineEnding: "LF",
            language: "C#",
            sdkLabel: ""
        )

        if surface == .home || workbenchViewModel.windowMode == .emptyWorkspace {
            resetWorkbenchState()
            workbenchViewModel.windowMode = .standalone
            workbenchViewModel.configureWorkspace(
                solutionTree: [],
                fileTree: [],
                documents: [docID: doc]
            )
            workbenchViewModel.openDocument(docID)
            workbenchViewModel.bottomPanelVisible = false
            surface = .workbench
        } else {
            var docs = workbenchViewModel.documents
            docs[docID] = doc
            workbenchViewModel.configureWorkspace(
                solutionTree: workbenchViewModel.solutionTree,
                fileTree: workbenchViewModel.fileTree,
                documents: docs
            )
            workbenchViewModel.openDocument(docID)
        }
    }

    /// Opens a single file without a solution (`#772`, `#777`, `#780`, `#804`).
    public func openStandaloneDocument(at url: URL) {
        let iconKind = Self.fileIconKind(for: url)
        let docID = "standalone.\(url.path)"
        let doc = Self.loadDocument(
            at: url,
            id: docID,
            workspaceTitle: url.deletingLastPathComponent().lastPathComponent,
            folderPath: [],
            iconKind: iconKind
        )

        resetWorkbenchState()
        workbenchViewModel.windowMode = .standalone
        workbenchViewModel.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [docID: doc]
        )
        workbenchViewModel.openDocument(docID)
        workbenchViewModel.bottomPanelVisible = false
        surface = .workbench
    }

    /// Opens a targetless empty workspace window (`#775–776`).
    public func openEmptyWorkspace() {
        resetWorkbenchState()
        workbenchViewModel.windowMode = .emptyWorkspace
        surface = .workbench
    }

    /// Retries loading recent workspace history from Home (`#782`).
    public func retryHistoryLoad() {
        if let onRetryHistoryLoad {
            onRetryHistoryLoad()
        } else {
            homeViewModel.historyState = .loaded
        }
    }

    /// Returns to Home and clears all Workbench session state so reopening a
    /// workspace starts clean.
    public func closeWorkspace() {
        workspaceOpeningSession = nil
        workspaceOpenFailure = nil
        resetWorkbenchState()
        if surface != .home {
            surface = .home
        } else {
            refreshDesiredWindowSize()
        }
    }

    public func closeActiveTabOrWindow() {
        if surface == .workbench, let activeID = workbenchViewModel.activeDocumentId {
            workbenchViewModel.requestCloseTab(activeID)
            return
        }
        if surface == .workbench, let firstID = workbenchViewModel.openDocumentIds.first {
            workbenchViewModel.requestCloseTab(firstID)
            return
        }
        onRequestWindowClose?()
    }

    // MARK: - Domain 14 Workspace Transition State Machine

    /// Begins opening a new workspace with bounded progress (`#805–806`),
    /// leaving the current workspace and edits intact until completion succeeds.
    @discardableResult
    public func beginOpeningWorkspace(
        name: String,
        path: String,
        kind: RecentWorkspace.Kind? = nil,
        totalProjects: Int = 8,
        completedProjects: Int = 0
    ) -> UUID {
        workspaceOpenFailure = nil
        let session = WorkspaceOpeningSession(
            targetName: name,
            targetPath: path,
            targetKind: kind,
            completedProjects: completedProjects,
            totalProjects: totalProjects
        )
        workspaceOpeningSession = session
        return session.operationId
    }

    /// Updates bounded progress for the active workspace-opening operation.
    /// Ignores updates belonging to cancelled or superseded operations.
    public func updateOpeningProgress(
        completedProjects: Int,
        operationId: UUID? = nil
    ) {
        guard var session = workspaceOpeningSession else { return }
        if let operationId, session.operationId != operationId { return }
        session.completedProjects = max(0, min(completedProjects, session.totalProjects))
        workspaceOpeningSession = session
    }

    /// Completes an in-flight workspace switch and replaces the active workspace
    /// ONLY if the operation is still current (not cancelled or superseded).
    @discardableResult
    public func completeOpeningWorkspace(operationId: UUID? = nil) -> Bool {
        guard let session = workspaceOpeningSession else { return false }
        if let operationId, session.operationId != operationId { return false }
        workspaceOpeningSession = nil
        workspaceOpenFailure = nil
        openWorkspace(at: session.targetPath, kind: session.targetKind)
        return true
    }

    /// Cancels an in-flight workspace switch, keeping the current workspace,
    /// active document, and pending edits completely intact (`#805–806`).
    public func cancelOpeningWorkspace() {
        workspaceOpeningSession = nil
    }

    /// Supersedes any in-flight workspace switch with a newer target so stale
    /// progress or completion callbacks from the older operation are ignored.
    @discardableResult
    public func supersedeOpeningWorkspace(
        name: String,
        path: String,
        kind: RecentWorkspace.Kind? = nil,
        totalProjects: Int = 8,
        completedProjects: Int = 0
    ) -> UUID {
        beginOpeningWorkspace(
            name: name,
            path: path,
            kind: kind,
            totalProjects: totalProjects,
            completedProjects: completedProjects
        )
    }

    /// Records a workspace-switch failure while preserving the current workspace
    /// and all pending edits intact (`#807`, `#809`).
    public func handleWorkspaceOpenFailure(
        targetName: String,
        targetPath: String,
        targetKind: RecentWorkspace.Kind? = nil,
        folderDescription: String? = nil,
        operationId: UUID? = nil
    ) {
        if let operationId,
           let session = workspaceOpeningSession,
           session.operationId != operationId {
            return
        }
        workspaceOpeningSession = nil
        let rawTitle = workbenchViewModel.workspaceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentName: String
        if rawTitle.isEmpty {
            currentName = "Current workspace"
        } else if rawTitle.hasSuffix(".sln") || rawTitle.hasSuffix(".csproj") {
            currentName = rawTitle
        } else {
            currentName = "\(rawTitle).sln"
        }
        workspaceOpenFailure = WorkspaceOpenFailure(
            targetName: targetName,
            targetPath: targetPath,
            targetKind: targetKind,
            currentWorkspaceName: currentName,
            folderDescription: folderDescription
        )
    }

    /// Dismisses a workspace-unavailable alert and stays in the current workspace.
    public func stayInCurrentWorkspace() {
        workspaceOpenFailure = nil
    }

    /// Retries opening the unavailable workspace.
    public func retryFailedWorkspaceOpen() {
        guard let failure = workspaceOpenFailure else { return }
        workspaceOpenFailure = nil
        if let onRetryWorkspaceOpen {
            onRetryWorkspaceOpen(failure)
        } else {
            beginOpeningWorkspace(
                name: failure.targetName,
                path: failure.targetPath,
                kind: failure.targetKind
            )
        }
    }

    /// Presents the native Locate picker for an unavailable workspace target.
    /// Preserves the current workspace and failure alert if cancelled or mismatched.
    public func locateFailedWorkspace() async {
        guard let failure = workspaceOpenFailure else { return }
        let expectedKind = failure.targetKind
            ?? RecentWorkspace.Kind(fileExtension: (failure.targetName as NSString).pathExtension)
            ?? .solution
        let kind = WorkspacePickerKind.locate(expectedKind: expectedKind)
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        workspaceOpenFailure = nil
        openWorkspace(at: url.path, kind: expectedKind)
    }

    public func confirmCloseDirtyTab() {
        workbenchViewModel.confirmSaveAndCloseTab()
    }

    public func discardDirtyTabAndClose() {
        workbenchViewModel.confirmDontSaveAndCloseTab()
    }

    public func cancelDirtyTabClose() {
        workbenchViewModel.cancelPendingTransition()
    }

    public func recoverInterruptedEdits(
        documentId: String,
        documentName: String? = nil,
        timestamp: String = "10:42 AM"
    ) {
        workbenchViewModel.presentRecoverEdits(
            documentId: documentId,
            documentName: documentName,
            timestamp: timestamp
        )
    }

    @discardableResult
    public func reviewRecoveredEditsCopy() -> String? {
        workbenchViewModel.reviewRecoveredCopy()
    }

    public func deferRecoveredEdits() {
        workbenchViewModel.deferRecoverEdits()
    }

    public func discardRecoveredEdits() {
        workbenchViewModel.discardRecoveredEdits()
    }

    public func makeTransitionActions() -> WorkbenchTransitionActions {
        WorkbenchTransitionActions(
            onDontSave: { [weak self] in
                self?.discardDirtyTabAndClose()
            },
            onCancelClose: { [weak self] in
                self?.cancelDirtyTabClose()
            },
            onSaveAndClose: { [weak self] in
                self?.confirmCloseDirtyTab()
            },
            onDiscardEdits: { [weak self] in
                self?.discardRecoveredEdits()
            },
            onNotNow: { [weak self] in
                self?.deferRecoveredEdits()
            },
            onReviewCopy: { [weak self] in
                _ = self?.reviewRecoveredEditsCopy()
            },
            onCancelOpening: { [weak self] in
                self?.cancelOpeningWorkspace()
            },
            onStayInWorkspace: { [weak self] in
                self?.stayInCurrentWorkspace()
            },
            onLocateWorkspace: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.locateFailedWorkspace()
                }
            },
            onTryAgainOpen: { [weak self] in
                self?.retryFailedWorkspaceOpen()
            }
        )
    }

    private func resetWorkbenchState() {
        for documentID in Array(workbenchViewModel.openDocumentIds) {
            workbenchViewModel.closeTab(documentID)
        }
        workbenchViewModel.windowMode = isFullScreen ? .fullScreen : .windowed
        workbenchViewModel.isInspectorVisible = false
        workbenchViewModel.isDocumentChooserOpen = false
        workbenchViewModel.isOverflowMenuOpen = false
        workbenchViewModel.pendingTransition = nil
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

    public func setFullScreen(_ fullScreen: Bool) {
        isFullScreen = fullScreen
        if surface == .workbench {
            if fullScreen && workbenchViewModel.windowMode == .windowed {
                workbenchViewModel.windowMode = .fullScreen
            } else if !fullScreen && workbenchViewModel.windowMode == .fullScreen {
                workbenchViewModel.windowMode = .windowed
            }
        }
    }

    public func exitFullScreen() {
        if let onToggleFullScreen {
            onToggleFullScreen()
        } else {
            attachedWindow?.toggleFullScreen(nil)
        }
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

    public func openFile() async {
        let kind = WorkspacePickerKind.file
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        openStandaloneDocument(at: url)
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
        workbenchViewModel.triggerBuild()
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
    private static let maximumDirectoryDepth = 3
    private static let maximumDocumentByteCount = 256 * 1024
    private static let skippedEntryNames: Set<String> = [
        ".git",
        ".build",
        "bin",
        "obj",
        "node_modules",
        ".DS_Store",
    ]
    private static let allowedDotfiles: Set<String> = [
        ".gitignore",
        ".editorconfig",
    ]

    private static func loadWorkspace(
        at url: URL,
        kind: RecentWorkspace.Kind?
    ) -> LoadedWorkspace {
        var isDirectoryFlag: ObjCBool = false
        let existsOnDisk = FileManager.default.fileExists(
            atPath: url.path,
            isDirectory: &isDirectoryFlag
        )
        let isDirectory = (existsOnDisk && isDirectoryFlag.boolValue)
            || (!existsOnDisk && url.hasDirectoryPath)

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
        let enumerationRoot: URL?
        if existsOnDisk {
            enumerationRoot = isDirectoryFlag.boolValue
                ? url
                : url.deletingLastPathComponent()
        } else {
            enumerationRoot = nil
        }

        let branch = enumerationRoot.map { gitBranch(startingAt: $0) } ?? ""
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

        if let enumerationRoot {
            var remainingEntries = maximumDirectoryEntries
            children = enumerateDirectory(
                at: enumerationRoot,
                workspaceTitle: title,
                folderPath: [],
                depth: 1,
                remainingEntries: &remainingEntries,
                documents: &documents
            )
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

    private static func enumerateDirectory(
        at directoryURL: URL,
        workspaceTitle: String,
        folderPath: [String],
        depth: Int,
        remainingEntries: inout Int,
        documents: inout [String: WorkbenchDocument]
    ) -> [WorkspaceTreeNode] {
        guard depth <= maximumDirectoryDepth, remainingEntries > 0 else { return [] }

        let entries = directoryEntries(at: directoryURL, limit: remainingEntries)
        guard !entries.isEmpty else { return [] }
        remainingEntries -= entries.count

        var nodes: [WorkspaceTreeNode] = []
        nodes.reserveCapacity(entries.count)

        for entry in entries {
            let name = entry.url.lastPathComponent
            let relativeComponents = folderPath + [name]
            let relativePath = relativeComponents.joined(separator: "/")
            let identifier = "file.\(relativePath)"

            if entry.isDirectory {
                let nestedChildren: [WorkspaceTreeNode]
                if !entry.isSymbolicLink && depth < maximumDirectoryDepth && remainingEntries > 0 {
                    nestedChildren = enumerateDirectory(
                        at: entry.url,
                        workspaceTitle: workspaceTitle,
                        folderPath: relativeComponents,
                        depth: depth + 1,
                        remainingEntries: &remainingEntries,
                        documents: &documents
                    )
                } else {
                    nestedChildren = []
                }
                nodes.append(
                    WorkspaceTreeNode(
                        id: identifier,
                        name: name,
                        iconKind: .folder,
                        tint: .project,
                        depth: depth,
                        children: nestedChildren
                    )
                )
            } else {
                let iconKind = fileIconKind(for: entry.url)
                let tint = fileTint(for: entry.url)
                let documentID = identifier
                documents[documentID] = loadDocument(
                    at: entry.url,
                    id: documentID,
                    workspaceTitle: workspaceTitle,
                    folderPath: folderPath,
                    iconKind: iconKind
                )
                nodes.append(
                    WorkspaceTreeNode(
                        id: identifier,
                        name: name,
                        iconKind: iconKind,
                        tint: tint,
                        depth: depth,
                        documentId: documentID
                    )
                )
            }
        }

        return nodes
    }

    private struct DirectoryEntry {
        let url: URL
        let isDirectory: Bool
        let isSymbolicLink: Bool
    }

    private static func directoryEntries(at url: URL, limit: Int) -> [DirectoryEntry] {
        guard limit > 0 else { return [] }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let rawEntries = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: []
        ) else {
            return []
        }

        let filtered: [DirectoryEntry] = rawEntries.compactMap { entryURL in
            let name = entryURL.lastPathComponent
            if skippedEntryNames.contains(name) {
                return nil
            }
            if name.hasPrefix("."), !allowedDotfiles.contains(name) {
                return nil
            }
            let values = try? entryURL.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory ?? WorkspacePickerValidator.isDirectory(entryURL)
            let isSymbolicLink = values?.isSymbolicLink ?? false
            return DirectoryEntry(
                url: entryURL,
                isDirectory: isDirectory,
                isSymbolicLink: isSymbolicLink
            )
        }

        let sorted = filtered.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let comparison = lhs.url.lastPathComponent.localizedCaseInsensitiveCompare(
                rhs.url.lastPathComponent
            )
            if comparison == .orderedSame {
                return lhs.url.lastPathComponent < rhs.url.lastPathComponent
            }
            return comparison == .orderedAscending
        }
        return Array(sorted.prefix(limit))
    }

    private static func loadDocument(
        at url: URL,
        id: String,
        workspaceTitle: String,
        folderPath: [String],
        iconKind: WorkspaceTreeIconKind
    ) -> WorkbenchDocument {
        let fileName = url.lastPathComponent
        let breadcrumbs = makeBreadcrumbs(
            documentID: id,
            workspaceTitle: workspaceTitle,
            folderPath: folderPath,
            fileName: fileName,
            fileURL: url
        )

        var codeLines: [CodeLine] = []
        var lineEnding = "LF"

        let resourceValues = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let isRegularFile = resourceValues?.isRegularFile ?? false
        let fileSize = resourceValues?.fileSize ?? (maximumDocumentByteCount + 1)

        if isRegularFile,
           fileSize <= maximumDocumentByteCount,
           let data = try? Data(contentsOf: url),
           data.count <= maximumDocumentByteCount,
           !data.contains(0),
           let text = String(data: data, encoding: .utf8) {
            if text.contains("\r\n") {
                lineEnding = "CRLF"
            }
            codeLines = SourceSyntaxTokenizer.tokenize(
                text: text,
                fileExtension: url.pathExtension
            )
        }

        return WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: iconKind,
            breadcrumbs: breadcrumbs,
            codeLines: codeLines,
            lineEnding: lineEnding,
            language: language(for: url),
            sdkLabel: sdkLabel(for: url)
        )
    }

    private static func makeBreadcrumbs(
        documentID: String,
        workspaceTitle: String,
        folderPath: [String],
        fileName: String,
        fileURL: URL
    ) -> [BreadcrumbSegment] {
        var segments: [BreadcrumbSegment] = [
            BreadcrumbSegment(
                id: "\(documentID)-bc-root",
                icon: .project,
                title: workspaceTitle,
                isCurrent: false
            ),
        ]

        for (index, folder) in folderPath.enumerated() {
            segments.append(
                BreadcrumbSegment(
                    id: "\(documentID)-bc-folder-\(index)",
                    icon: .folder,
                    title: folder,
                    isCurrent: false
                )
            )
        }

        let fileIcon: BreadcrumbSegment.Icon = fileURL.pathExtension.lowercased() == "json"
            ? .braces
            : .fileCode
        segments.append(
            BreadcrumbSegment(
                id: "\(documentID)-bc-file",
                icon: fileIcon,
                title: fileName,
                isCurrent: true
            )
        )
        return segments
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

    private static func gitBranch(startingAt directory: URL) -> String {
        var current = directory.standardizedFileURL
        while true {
            if let headURL = gitHeadURL(in: current),
               let data = try? Data(contentsOf: headURL),
               let contents = String(data: data, encoding: .utf8) {
                let trimmed = contents.trimmingCharacters(in: .whitespacesAndNewlines)
                let prefix = "ref: refs/heads/"
                if trimmed.hasPrefix(prefix) {
                    return String(trimmed.dropFirst(prefix.count))
                }
                if trimmed.count >= 7 {
                    return String(trimmed.prefix(7))
                }
            }

            if current.path == "/" || current.path.isEmpty {
                break
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path {
                break
            }
            current = parent
        }
        return ""
    }

    private static func gitHeadURL(in directory: URL) -> URL? {
        let dotGitURL = directory.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGitURL.path, isDirectory: &isDirectory) else {
            return nil
        }
        if isDirectory.boolValue {
            return dotGitURL.appendingPathComponent("HEAD")
        }
        // Worktree / submodule `.git` file containing `gitdir: <path>`.
        guard let data = try? Data(contentsOf: dotGitURL),
              let content = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "gitdir:"
        guard trimmed.hasPrefix(prefix) else { return nil }
        let rawPath = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else { return nil }
        let gitDirURL = rawPath.hasPrefix("/")
            ? URL(fileURLWithPath: rawPath, isDirectory: true)
            : directory.appendingPathComponent(rawPath, isDirectory: true).standardizedFileURL
        return gitDirURL.appendingPathComponent("HEAD")
    }

    private static func fileIconKind(for url: URL) -> WorkspaceTreeIconKind {
        let name = url.lastPathComponent.lowercased()
        if name == ".gitignore" || name == ".gitattributes" {
            return .gitBranch
        }
        if name == ".editorconfig" {
            return .sliders
        }
        switch url.pathExtension.lowercased() {
        case "sln":
            return .solution
        case "csproj":
            return .project
        case "cs":
            return .csharp
        case "swift", "rs":
            return .fileCode
        case "json":
            return .braces
        case "md", "markdown":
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
        let name = url.lastPathComponent.lowercased()
        if name == ".gitignore" || name == ".gitattributes" {
            return .git
        }
        if name == ".editorconfig" {
            return .config
        }
        switch url.pathExtension.lowercased() {
        case "sln", "csproj":
            return .solutionAccent
        case "cs":
            return .csharp
        case "swift":
            return .project
        case "rs":
            return .git
        case "json":
            return .json
        case "md", "markdown":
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
        let name = url.lastPathComponent.lowercased()
        if name == ".gitignore" || name == ".gitattributes" {
            return "Git"
        }
        if name == ".editorconfig" {
            return "EditorConfig"
        }
        switch url.pathExtension.lowercased() {
        case "cs":
            return "C#"
        case "swift":
            return "Swift"
        case "rs":
            return "Rust"
        case "json":
            return "JSON"
        case "md", "markdown":
            return "Markdown"
        case "yml", "yaml":
            return "YAML"
        case "sln":
            return "Solution"
        case "csproj":
            return "MSBuild"
        case "props", "targets", "config", "xml":
            return "XML"
        default:
            return "Plain Text"
        }
    }

    private static func sdkLabel(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "cs", "sln", "csproj", "props", "targets":
            return ".NET 9.0"
        case "swift":
            return "Swift"
        case "rs":
            return "Rust"
        default:
            return ""
        }
    }
}
