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

    /// Sequential review intent for quit, window close, workspace close, and
    /// workspace switching (`#800–#801`, `#809`).
    public enum ReviewIntent: Equatable, Sendable {
        case quit
        case closeWindow
        case closeWorkspace
        case switchWorkspace(targetPath: String, kind: RecentWorkspace.Kind?)
    }

    // MARK: - Domain 14 Workspace Transitions

    /// Active in-flight workspace opening operation (`#805–806`).
    public struct WorkspaceOpeningSession: Sendable, Equatable {
        public let operationId: UUID
        public let targetName: String
        public let targetPath: String
        public let targetKind: RecentWorkspace.Kind?
        public var completedProjects: Int
        /// Known total project count. `nil` when the target's projects have not
        /// been enumerated yet so no fabricated completion ratio is shown.
        public let totalProjects: Int?

        public init(
            operationId: UUID = UUID(),
            targetName: String,
            targetPath: String,
            targetKind: RecentWorkspace.Kind? = nil,
            completedProjects: Int = 0,
            totalProjects: Int? = nil
        ) {
            self.operationId = operationId
            self.targetName = targetName
            self.targetPath = targetPath
            self.targetKind = targetKind
            if let totalProjects {
                let clampedTotal = max(0, totalProjects)
                self.totalProjects = clampedTotal
                self.completedProjects = max(0, min(completedProjects, clampedTotal))
            } else {
                self.totalProjects = nil
                self.completedProjects = max(0, completedProjects)
            }
        }

        /// Completion ratio when the total project count is known; `nil`
        /// when it has not been discovered so no fabricated percentage is shown.
        public var completionFraction: Double? {
            guard let totalProjects, totalProjects > 0 else { return nil }
            return min(1.0, max(0.0, Double(completedProjects) / Double(totalProjects)))
        }
    }

    /// Failed workspace switch preserving the current workspace and edits (`#807`, `#809`).
    public struct WorkspaceOpenFailure: Sendable, Equatable {
        public enum FailureReason: String, Sendable, Equatable, Hashable {
            case missing
            case volumeOffline
            case permissionDenied
        }

        public let targetName: String
        public let targetPath: String
        public let targetKind: RecentWorkspace.Kind?
        public let currentWorkspaceName: String
        public let folderDescription: String?
        public let reason: FailureReason

        public init(
            targetName: String,
            targetPath: String,
            targetKind: RecentWorkspace.Kind? = nil,
            currentWorkspaceName: String,
            folderDescription: String? = nil,
            reason: FailureReason = .missing
        ) {
            self.targetName = targetName
            self.targetPath = targetPath
            self.targetKind = targetKind
            self.currentWorkspaceName = currentWorkspaceName
            self.folderDescription = folderDescription
            self.reason = reason
        }
    }

    public private(set) var workspaceOpeningSession: WorkspaceOpeningSession?
    public private(set) var workspaceOpenFailure: WorkspaceOpenFailure?

    // MARK: - Sequential dirty-document review queue (#800–#801)

    public private(set) var activeReviewIntent: ReviewIntent?
    public private(set) var reviewQueueDocumentIds: [String] = []
    /// Documents saved during the current or any earlier review in this window.
    /// Cancelling a review preserves these saves while leaving later dirty
    /// documents untouched (`NsTa1` / `h5fz1`, `#801`).
    public private(set) var savedDocumentIds: Set<String> = []

    public var isReviewActive: Bool { activeReviewIntent != nil }
    public var reviewIntent: ReviewIntent? { activeReviewIntent }
    public var pendingReviewDocumentId: String? { reviewQueueDocumentIds.first }
    public var pendingReviewDocumentIds: [String] { reviewQueueDocumentIds }

    /// Recovery payload for a picker selection rejected after revalidation.
    public private(set) var fileAccessFailure: FileAccessFailure?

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
                totalProjects: session.totalProjects ?? 0
            )
        }
        if let review = reviewTransition {
            return review
        }
        return workbenchViewModel.pendingTransition
    }

    private var reviewTransition: WorkbenchTransitionState? {
        guard let intent = activeReviewIntent,
              let documentId = reviewQueueDocumentIds.first,
              let document = workbenchViewModel.documents[documentId] else {
            return nil
        }
        switch intent {
        case .quit:
            return .saveBeforeQuitting(
                documentId: document.id,
                documentName: document.fileName,
                relativePath: Self.relativePath(for: document),
                remainingDirtyCount: max(0, reviewQueueDocumentIds.count - 1),
                workspaceName: workbenchViewModel.workspaceTitle
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        case .closeWindow, .closeWorkspace, .switchWorkspace:
            return .saveBeforeClosing(
                documentId: document.id,
                documentName: document.fileName
            )
        }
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
        ShellCommandAvailability.make(
            surface: surface,
            workbench: workbenchViewModel,
            isFullScreen: isFullScreen
        )
    }

    // MARK: - Injection

    public let pickerService: any WorkspacePickerService
    public var onRequestWindowClose: (() -> Void)?
    public var onQuitConfirmed: (() -> Void)?
    public var onShowAbout: (() -> Void)?
    public var onShowSettings: (() -> Void)?
    public var onShowHelp: (() -> Void)?
    public var onShowKeyboardShortcuts: (() -> Void)?
    public var onReportIssue: (() -> Void)?
    public var onNewProject: (() -> Void)?
    public var onToggleFullScreen: (() -> Void)?
    public var onSaveDocument: ((WorkbenchDocument) -> Void)?
    public var onSaveDocumentAs: ((WorkbenchDocument) -> Void)?
    public var onSaveActiveDocument: (() -> Void)?
    public var onSaveActiveDocumentAs: (() -> Void)?
    public var onRetryHistoryLoad: (@MainActor () -> Void)?
    public var onRetryWorkspaceOpen: (@MainActor (WorkspaceOpenFailure) -> Void)?
    public var revealInFinder: @MainActor (URL) -> Void

    @ObservationIgnored private let visibleFrameProvider: @MainActor () -> CGRect
    @ObservationIgnored private let fileAccessChecker: @Sendable (URL) -> FileAccessStatus
    @ObservationIgnored private weak var attachedWindow: NSWindow?
    @ObservationIgnored private var lastLaunchRequest: LaunchRequest?
    @ObservationIgnored private var isDemoHarborSession = false
    @ObservationIgnored private var homeSnapshotBeforeOpening:
        (searchQuery: String, selectedWorkspaceID: RecentWorkspace.ID?)?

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
        onShowAbout: (() -> Void)? = nil,
        fileAccessChecker: @escaping @Sendable (URL) -> FileAccessStatus = { url in
            FileAccessChecker.defaultStatus(for: url)
        }
    ) {
        self.pickerService = pickerService
        self.homeViewModel = homeViewModel
        self.workbenchViewModel = workbenchViewModel
        self.visibleFrameProvider = visibleFrameProvider
        self.revealInFinder = revealInFinder
        self.onRequestWindowClose = onRequestWindowClose
        self.onShowAbout = onShowAbout
        self.fileAccessChecker = fileAccessChecker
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
        case let .standaloneFile(path):
            isDemoHarborSession = false
            let expandedPath = (path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expandedPath)
            let status = fileAccessChecker(url)
            if status == .accessible {
                fileAccessFailure = nil
                openStandaloneDocument(at: url)
                workbenchViewModel.focusedRegion = .editor
            } else {
                routeLaunchFailure(
                    url: url,
                    status: status,
                    recentKind: nil,
                    pickerKind: .file
                )
            }
        case let .workspace(path):
            isDemoHarborSession = false
            let expandedPath = (path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expandedPath)
            let status = fileAccessChecker(url)
            switch status {
            case .accessible:
                fileAccessFailure = nil
                openWorkspace(at: path, kind: nil)
            case .missing:
                let ext = url.pathExtension.lowercased()
                if ext == "sln" || ext == "csproj" {
                    fileAccessFailure = nil
                    openWorkspace(at: path, kind: nil)
                } else {
                    routeLaunchFailure(
                        url: url,
                        status: status,
                        recentKind: .folder,
                        pickerKind: .folder
                    )
                }
            case .volumeOffline, .permissionDenied:
                let ext = url.pathExtension.lowercased()
                let launchKind: RecentWorkspace.Kind?
                let launchPickerKind: WorkspacePickerKind
                if ext == "sln" {
                    launchKind = .solution
                    launchPickerKind = .projectOrSolution
                } else if ext == "csproj" {
                    launchKind = .project
                    launchPickerKind = .projectOrSolution
                } else {
                    launchKind = .folder
                    launchPickerKind = .folder
                }
                routeLaunchFailure(
                    url: url,
                    status: status,
                    recentKind: launchKind,
                    pickerKind: launchPickerKind
                )
            }
        }
    }

    private func routeLaunchFailure(
        url: URL,
        status: FileAccessStatus,
        recentKind: RecentWorkspace.Kind?,
        pickerKind: WorkspacePickerKind
    ) {
        workspaceOpeningSession = nil
        workspaceOpenFailure = nil
        activeReviewIntent = nil
        reviewQueueDocumentIds.removeAll()
        resetWorkbenchState()

        let resolvedKind = recentKind
            ?? Self.recentKind(for: url, pickerKind: pickerKind)
        var failureWorkspaceID: RecentWorkspace.ID?
        if let resolvedKind {
            let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            let displayPath: String
            if resolvedKind == .folder {
                displayPath = Self.abbreviatedPath(url.path)
            } else {
                displayPath = Self.abbreviatedPath(url.deletingLastPathComponent().path)
            }
            let existingIndex = homeViewModel.recents.firstIndex {
                Self.expandedPath($0.fullPath) == url.path
            }
            let availability = status.workspaceAvailability(for: url)
                ?? .missing(reason: status.recoveryMessage(for: url))
            if let existingIndex {
                homeViewModel.recents[existingIndex].availability = availability
                failureWorkspaceID = homeViewModel.recents[existingIndex].id
            } else {
                let previousSelection = homeViewModel.selectedWorkspaceID
                let recent = RecentWorkspace(
                    name: name,
                    displayPath: displayPath,
                    fullPath: Self.abbreviatedPath(url.path),
                    kind: resolvedKind,
                    lastOpenedLabel: "Just now",
                    availability: availability
                )
                homeViewModel.recents.insert(recent, at: 0)
                failureWorkspaceID = recent.id
                if previousSelection == nil {
                    homeViewModel.selectedWorkspaceID = recent.id
                } else {
                    homeViewModel.selectedWorkspaceID = previousSelection
                }
            }
        }
        fileAccessFailure = FileAccessFailure(
            url: url,
            status: status,
            kind: pickerKind,
            workspaceID: failureWorkspaceID
        )
        if surface != .home {
            surface = .home
        } else {
            refreshDesiredWindowSize()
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
        workbenchViewModel.focusedRegion = workbenchViewModel.hasOpenDocuments
            ? .editor
            : .sidebar
        homeSnapshotBeforeOpening = nil
        fileAccessFailure = nil

        // Commit the surface only after the workspace is fully configured.
        surface = .workbench
    }

    public func openWorkspace(at path: String, kind: RecentWorkspace.Kind? = nil) {
        captureHomeSnapshotIfNeeded()
        fileAccessFailure = nil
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
        workbenchViewModel.focusedRegion = workbenchViewModel.hasOpenDocuments
            ? .editor
            : .sidebar
        homeSnapshotBeforeOpening = nil

        // Commit the surface only after the workspace is fully configured.
        surface = .workbench
    }

    private func captureHomeSnapshotIfNeeded() {
        guard surface == .home, homeSnapshotBeforeOpening == nil else { return }
        homeSnapshotBeforeOpening = (
            searchQuery: homeViewModel.searchQuery,
            selectedWorkspaceID: homeViewModel.selectedWorkspaceID
        )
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
        fileAccessFailure = nil
        workbenchViewModel.windowMode = .standalone
        workbenchViewModel.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [docID: doc]
        )
        workbenchViewModel.openDocument(docID)
        workbenchViewModel.bottomPanelVisible = false
        workbenchViewModel.focusedRegion = .editor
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
    /// workspace starts clean (`#810`).
    public func closeWorkspace() {
        workspaceOpeningSession = nil
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        activeReviewIntent = nil
        reviewQueueDocumentIds.removeAll()
        homeSnapshotBeforeOpening = nil
        resetWorkbenchState()
        savedDocumentIds.removeAll()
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

    // MARK: - Sequential review flows (#800–#801, #809)

    /// Requests quitting. When no dirty documents block it, the pending quit
    /// action executes immediately and returns `true`; otherwise a FIFO review
    /// dialog is presented and `false` is returned until the review completes.
    @discardableResult
    public func requestQuit() -> Bool {
        requestReview(intent: .quit)
    }

    /// Requests closing the owning window with the same dirty-document review
    /// semantics as Quit (`B4sFoh`, `iz38g`, `NsTa1`, `#801`).
    @discardableResult
    public func requestCloseWindow() -> Bool {
        requestReview(intent: .closeWindow)
    }

    /// Guards returning to Home when the current workspace has dirty tabs
    /// (`#810`). Direct `closeWorkspace()` remains the immediate reset path.
    @discardableResult
    public func requestCloseWorkspace() -> Bool {
        requestReview(intent: .closeWorkspace)
    }

    /// Guards switching workspaces when the current workspace has dirty tabs
    /// (`#809`). Declined saves leave the original workspace and edits active;
    /// confirmed saves proceed to the destination.
    @discardableResult
    public func requestSwitchWorkspace(
        to path: String,
        kind: RecentWorkspace.Kind? = nil
    ) -> Bool {
        requestReview(intent: .switchWorkspace(targetPath: path, kind: kind))
    }

    private func requestReview(intent: ReviewIntent) -> Bool {
        guard !isReviewActive else { return false }
        guard !hasBlockingTransitionForReview else { return false }
        let dirtyIDs = dirtyDocumentIDsForReview()
        if dirtyIDs.isEmpty {
            executeReviewIntent(intent)
            return true
        }
        activeReviewIntent = intent
        reviewQueueDocumentIds = dirtyIDs
        return false
    }

    private var hasBlockingTransitionForReview: Bool {
        workspaceOpenFailure != nil
            || workspaceOpeningSession != nil
            || workbenchViewModel.pendingTransition != nil
    }

    private func dirtyDocumentIDsForReview() -> [String] {
        let openIDs = workbenchViewModel.openDocumentIds
        var ordered: [String] = []
        if let activeID = workbenchViewModel.activeDocumentId,
           openIDs.contains(activeID),
           workbenchViewModel.documents[activeID]?.isDirty == true {
            ordered.append(activeID)
        }
        for id in openIDs where !ordered.contains(id) {
            if workbenchViewModel.documents[id]?.isDirty == true {
                ordered.append(id)
            }
        }
        return ordered
    }

    /// Saves the current document in the active review queue and advances to
    /// the next dirty document or executes the pending action.
    public func confirmReviewSave() {
        guard isReviewActive else { return }
        advanceReview(save: true)
    }

    /// Discards the current document's pending edits and advances the review.
    public func confirmReviewDontSave() {
        guard isReviewActive else { return }
        advanceReview(save: false)
    }

    private func advanceReview(save: Bool) {
        guard isReviewActive, let documentID = reviewQueueDocumentIds.first else { return }
        let document = workbenchViewModel.documents[documentID]
        workbenchViewModel.markDocumentDirty(false, for: documentID)
        if save {
            savedDocumentIds.insert(documentID)
            if let document {
                onSaveDocument?(document)
            }
        }
        reviewQueueDocumentIds.removeFirst()
        guard reviewQueueDocumentIds.isEmpty else { return }
        let intent = activeReviewIntent
        activeReviewIntent = nil
        if let intent {
            executeReviewIntent(intent)
        }
    }

    private func executeReviewIntent(_ intent: ReviewIntent) {
        switch intent {
        case .quit:
            onQuitConfirmed?()
        case .closeWindow:
            if let onRequestWindowClose {
                onRequestWindowClose()
            } else if let attachedWindow {
                attachedWindow.performClose(nil)
            }
        case .closeWorkspace:
            closeWorkspace()
        case let .switchWorkspace(targetPath, kind):
            openWorkspace(at: targetPath, kind: kind)
        }
    }

    /// Aborts the active quit/close/switch review (`NsTa1` / `h5fz1`, `#801`).
    /// Earlier saved documents remain saved; later dirty documents stay dirty.
    public func cancelReview() {
        activeReviewIntent = nil
        reviewQueueDocumentIds.removeAll()
        if workbenchViewModel.pendingTransition != nil {
            workbenchViewModel.cancelPendingTransition()
        }
    }

    /// Escape dismisses the active sheet/dialog first before clearing shell
    /// recovery state or delegating to Home (`#801`).
    @discardableResult
    public func handleEscape() -> Bool {
        if isReviewActive || workbenchViewModel.pendingTransition != nil {
            cancelReview()
            return true
        }
        if workspaceOpeningSession != nil {
            cancelOpeningWorkspace()
            return true
        }
        if workspaceOpenFailure != nil {
            stayInCurrentWorkspace()
            return true
        }
        if fileAccessFailure != nil {
            dismissFileAccessFailure()
            return true
        }
        if surface == .home {
            return homeViewModel.handleEscape()
        }
        if workbenchViewModel.isOverflowMenuOpen {
            workbenchViewModel.dismissOverflowMenu()
            return true
        }
        if workbenchViewModel.isDocumentChooserOpen {
            workbenchViewModel.dismissDocumentChooser()
            return true
        }
        return false
    }

    private static func relativePath(for document: WorkbenchDocument) -> String? {
        let titles = document.breadcrumbs.map(\.title)
        if titles.count > 1 {
            let path = titles.dropFirst().joined(separator: "/")
            return path.isEmpty ? nil : path
        }
        return document.fileName
    }

    // MARK: - Save actions

    /// Saves the active document (or the current review dialog's document) and
    /// clears its dirty state (`#800–#801`).
    @discardableResult
    public func saveActiveDocument() -> Bool {
        if isReviewActive {
            advanceReview(save: true)
            return true
        }
        guard let document = workbenchViewModel.activeDocument else { return false }
        workbenchViewModel.markDocumentDirty(false, for: document.id)
        savedDocumentIds.insert(document.id)
        onSaveDocument?(document)
        onSaveActiveDocument?()
        return true
    }

    /// Presents/saves the active document as a new path and clears its dirty
    /// state (`#800–#801`).
    @discardableResult
    public func saveActiveDocumentAs() -> Bool {
        if isReviewActive {
            advanceReview(save: true)
            return true
        }
        guard let document = workbenchViewModel.activeDocument else { return false }
        workbenchViewModel.markDocumentDirty(false, for: document.id)
        savedDocumentIds.insert(document.id)
        onSaveDocumentAs?(document)
        onSaveActiveDocumentAs?()
        return true
    }

    // MARK: - Domain 14 Workspace Transition State Machine

    /// Begins opening a new workspace with bounded progress (`#805–806`),
    /// leaving the current workspace and edits intact until completion succeeds.
    @discardableResult
    public func beginOpeningWorkspace(
        name: String,
        path: String,
        kind: RecentWorkspace.Kind? = nil,
        totalProjects: Int? = nil,
        completedProjects: Int = 0
    ) -> UUID {
        workspaceOpenFailure = nil
        captureHomeSnapshotIfNeeded()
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
        if let total = session.totalProjects {
            session.completedProjects = max(0, min(completedProjects, total))
        } else {
            session.completedProjects = max(0, completedProjects)
        }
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
        homeSnapshotBeforeOpening = nil
        openWorkspace(at: session.targetPath, kind: session.targetKind)
        return true
    }

    /// Cancels an in-flight workspace switch, keeping the current workspace,
    /// active document, and pending edits completely intact (`#805–806`).
    /// When cancelled from Home, restores the originating search query and
    /// selected row (`#806`).
    public func cancelOpeningWorkspace() {
        workspaceOpeningSession = nil
        if let snapshot = homeSnapshotBeforeOpening {
            if surface == .home {
                if homeViewModel.searchQuery != snapshot.searchQuery {
                    homeViewModel.searchQuery = snapshot.searchQuery
                }
                if homeViewModel.selectedWorkspaceID != snapshot.selectedWorkspaceID {
                    homeViewModel.selectedWorkspaceID = snapshot.selectedWorkspaceID
                }
            }
            homeSnapshotBeforeOpening = nil
        }
    }

    /// Supersedes any in-flight workspace switch with a newer target so stale
    /// progress or completion callbacks from the older operation are ignored.
    @discardableResult
    public func supersedeOpeningWorkspace(
        name: String,
        path: String,
        kind: RecentWorkspace.Kind? = nil,
        totalProjects: Int? = nil,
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
        reason: WorkspaceOpenFailure.FailureReason = .missing,
        operationId: UUID? = nil
    ) {
        if let operationId {
            guard let session = workspaceOpeningSession,
                  session.operationId == operationId else {
                return
            }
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
            folderDescription: folderDescription,
            reason: reason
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
        let status = fileAccessChecker(url)
        guard status == .accessible else {
            workspaceOpenFailure = WorkspaceOpenFailure(
                targetName: url.lastPathComponent,
                targetPath: url.path,
                targetKind: expectedKind,
                currentWorkspaceName: failure.currentWorkspaceName,
                folderDescription: status.workspaceFailureReason == .missing
                    ? nil
                    : "\(url.lastPathComponent) \(status == .volumeOffline ? "volume" : "access")",
                reason: status.workspaceFailureReason
            )
            return
        }
        workspaceOpenFailure = nil
        openWorkspace(at: url.path, kind: expectedKind)
    }

    public func confirmCloseDirtyTab() {
        if isReviewActive {
            advanceReview(save: true)
            return
        }
        if case let .saveBeforeClosing(documentId, _) = workbenchViewModel.pendingTransition {
            savedDocumentIds.insert(documentId)
            if let document = workbenchViewModel.documents[documentId] {
                onSaveDocument?(document)
            }
        }
        workbenchViewModel.confirmSaveAndCloseTab()
    }

    public func discardDirtyTabAndClose() {
        if isReviewActive {
            advanceReview(save: false)
            return
        }
        workbenchViewModel.confirmDontSaveAndCloseTab()
    }

    public func cancelDirtyTabClose() {
        if isReviewActive {
            cancelReview()
            return
        }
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
        workbenchViewModel.cancelPendingTransition()
        workbenchViewModel.propertiesModel.cancelKeyboardResize()
        workbenchViewModel.setInspectorWidth(WorkbenchPropertiesModel.defaultWidth)
        workbenchViewModel.propertiesModel.filterQuery = ""
        workbenchViewModel.propertiesModel.collapsedGroups = []
        workbenchViewModel.propertiesModel.selectedEntryID = "build.action"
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
        workbenchViewModel.outputLines = []
        workbenchViewModel.issues = []
        workbenchViewModel.selectedIssueId = nil
        workbenchViewModel.appZoomPercent = 100
        workbenchViewModel.editorZoomPercent = 100
        workbenchViewModel.isZoomPopoverOpen = false
        workbenchViewModel.isStatusDetailOpen = false
        workbenchViewModel.statusDetailText =
            "UTF-8 without byte order mark · Unix line endings (LF)"
        workbenchViewModel.isWorkspaceTitleTooltipVisible = false
        workbenchViewModel.isRunAvailable = true
        workbenchViewModel.runUnavailableReason = nil
        workbenchViewModel.isRunUnavailablePopoverOpen = false
        workbenchViewModel.activeTabContextMenuDocumentId = nil
        workbenchViewModel.focusedTabContextCommandIndex = 0
        workbenchViewModel.keyboardFocusedCloseTabId = nil
        workbenchViewModel.keyboardFocusedTabId = nil
        workbenchViewModel.showsEditorCaret = false
        workbenchViewModel.showsActiveCleanTabCloseButton = true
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
        } else if let attachedWindow {
            attachedWindow.toggleFullScreen(nil)
        } else {
            setFullScreen(false)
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
        let status = fileAccessChecker(url)
        guard status == .accessible else {
            recordFileAccessFailure(status, url: url, kind: kind)
            return
        }
        fileAccessFailure = nil
        let resolvedKind = WorkspacePickerValidator.resolvedKind(for: url)
        if surface == .workbench {
            requestSwitchWorkspace(to: url.path, kind: resolvedKind)
        } else {
            openWorkspace(at: url.path, kind: resolvedKind)
        }
    }

    public func openFolder() async {
        let kind = WorkspacePickerKind.folder
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        let status = fileAccessChecker(url)
        guard status == .accessible else {
            recordFileAccessFailure(status, url: url, kind: kind)
            return
        }
        fileAccessFailure = nil
        if surface == .workbench {
            requestSwitchWorkspace(to: url.path, kind: .folder)
        } else {
            openWorkspace(at: url.path, kind: .folder)
        }
    }

    public func openFile() async {
        let kind = WorkspacePickerKind.file
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        let status = fileAccessChecker(url)
        guard status == .accessible else {
            recordFileAccessFailure(status, url: url, kind: kind)
            return
        }
        fileAccessFailure = nil
        openStandaloneDocument(at: url)
        workbenchViewModel.focusedRegion = .editor
    }

    public func locateWorkspace(_ workspace: RecentWorkspace) async {
        let kind = WorkspacePickerKind.locate(expectedKind: workspace.kind)
        guard let url = await pickLocation(for: kind) else { return }
        // Wrong replacement kinds are reported by HomeViewModel's own
        // validation so the original identity, path, and pin state persist.
        if !WorkspacePickerValidator.isAllowed(url: url, for: workspace.kind) {
            _ = homeViewModel.locateWorkspace(id: workspace.id, with: url)
            return
        }
        let status = fileAccessChecker(url)
        guard status == .accessible else {
            recordFileAccessFailure(
                status,
                url: url,
                kind: kind,
                workspaceID: workspace.id
            )
            return
        }
        fileAccessFailure = nil
        _ = homeViewModel.locateWorkspace(id: workspace.id, with: url)
    }

    public func showInFinder(for workspace: RecentWorkspace) {
        let expandedPath = (workspace.fullPath as NSString).expandingTildeInPath
        revealInFinder(URL(fileURLWithPath: expandedPath))
    }

    // MARK: - Post-picker failure recovery

    public func dismissFileAccessFailure() {
        fileAccessFailure = nil
    }

    /// Re-checks the failed location and opens it when access has been
    /// restored; otherwise refreshes the distinct recovery state.
    public func retryFileAccessFailure() {
        guard let failure = fileAccessFailure else { return }
        let status = fileAccessChecker(failure.url)
        guard status == .accessible else {
            recordFileAccessFailure(
                status,
                url: failure.url,
                kind: failure.kind,
                workspaceID: failure.workspaceID
            )
            return
        }
        fileAccessFailure = nil
        openRecoveredURL(
            failure.url,
            kind: failure.kind,
            workspaceID: failure.workspaceID
        )
    }

    /// Presents the native Locate picker from the Home recovery surface,
    /// revalidating the replacement before opening it.
    public func locateFileAccessFailure() async {
        guard let failure = fileAccessFailure else { return }
        let kind = failure.kind
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        let status = fileAccessChecker(url)
        guard status == .accessible else {
            recordFileAccessFailure(
                status,
                url: url,
                kind: kind,
                workspaceID: failure.workspaceID
            )
            return
        }
        fileAccessFailure = nil
        openRecoveredURL(url, kind: kind, workspaceID: failure.workspaceID)
    }

    private func openRecoveredURL(
        _ url: URL,
        kind: WorkspacePickerKind,
        workspaceID: RecentWorkspace.ID?
    ) {
        switch kind {
        case .projectOrSolution:
            openWorkspace(
                at: url.path,
                kind: WorkspacePickerValidator.resolvedKind(for: url)
            )
        case .folder:
            openWorkspace(at: url.path, kind: .folder)
        case .file:
            openStandaloneDocument(at: url)
            workbenchViewModel.focusedRegion = .editor
        case let .locate(expected):
            if let workspaceID,
               homeViewModel.recents.contains(where: { $0.id == workspaceID }) {
                _ = homeViewModel.locateWorkspace(id: workspaceID, with: url)
            } else {
                openWorkspace(at: url.path, kind: expected)
            }
        }
    }

    private func recordFileAccessFailure(
        _ status: FileAccessStatus,
        url: URL,
        kind: WorkspacePickerKind,
        workspaceID: RecentWorkspace.ID? = nil
    ) {
        var resolvedWorkspaceID = workspaceID
        if let recentKind = Self.recentKind(for: url, pickerKind: kind) {
            resolvedWorkspaceID = updateRecentAvailability(
                for: url,
                status: status,
                workspaceID: workspaceID
            )
            if surface == .home, resolvedWorkspaceID == nil {
                let previousSelection = homeViewModel.selectedWorkspaceID
                let availability = status.workspaceAvailability(for: url)
                    ?? .missing(reason: status.recoveryMessage(for: url))
                let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
                let displayPath = recentKind == .folder
                    ? Self.abbreviatedPath(url.path)
                    : Self.abbreviatedPath(url.deletingLastPathComponent().path)
                let recent = RecentWorkspace(
                    name: name,
                    displayPath: displayPath,
                    fullPath: Self.abbreviatedPath(url.path),
                    kind: recentKind,
                    lastOpenedLabel: "Just now",
                    availability: availability
                )
                homeViewModel.recents.insert(recent, at: 0)
                homeViewModel.selectedWorkspaceID = previousSelection
                resolvedWorkspaceID = recent.id
            }
            if surface == .workbench {
                let folderDescription: String?
                switch status {
                case .missing, .accessible:
                    folderDescription = nil
                case .volumeOffline:
                    folderDescription = "\(url.lastPathComponent) volume"
                case .permissionDenied:
                    folderDescription = "\(url.lastPathComponent) access"
                }
                handleWorkspaceOpenFailure(
                    targetName: url.lastPathComponent,
                    targetPath: url.path,
                    targetKind: recentKind,
                    folderDescription: folderDescription,
                    reason: status.workspaceFailureReason
                )
            }
        }
        fileAccessFailure = FileAccessFailure(
            url: url,
            status: status,
            kind: kind,
            workspaceID: resolvedWorkspaceID
        )
    }

    @discardableResult
    private func updateRecentAvailability(
        for url: URL,
        status: FileAccessStatus,
        workspaceID: RecentWorkspace.ID? = nil
    ) -> RecentWorkspace.ID? {
        guard let availability = status.workspaceAvailability(for: url) else {
            return workspaceID
        }
        if let workspaceID,
           let index = homeViewModel.recents.firstIndex(where: { $0.id == workspaceID }) {
            homeViewModel.recents[index].availability = availability
            return workspaceID
        }
        let expanded = Self.expandedPath(url.path)
        if let index = homeViewModel.recents.firstIndex(where: {
            Self.expandedPath($0.fullPath) == expanded
        }) {
            homeViewModel.recents[index].availability = availability
            return homeViewModel.recents[index].id
        }
        return nil
    }

    // MARK: - Command actions

    public func newProject() {
        onNewProject?()
    }

    public func showAbout() {
        onShowAbout?()
    }

    public func showSettings() {
        onShowSettings?()
    }

    public func showHelp() {
        onShowHelp?()
    }

    public func showKeyboardShortcuts() {
        onShowKeyboardShortcuts?()
    }

    public func reportIssue() {
        onReportIssue?()
    }

    public func toggleSidebar() {
        guard commandAvailability.canToggleSidebar else { return }
        workbenchViewModel.toggleSidebar()
    }

    public func toggleBottomPanel() {
        guard commandAvailability.canToggleBottomPanel else { return }
        workbenchViewModel.toggleBottomPanel()
    }

    public func toggleInspector() {
        guard commandAvailability.canToggleInspector else { return }
        workbenchViewModel.toggleInspector()
    }

    public func toggleOutputPanel() {
        guard commandAvailability.canShowOutput else { return }
        workbenchViewModel.toggleOutputPanel()
    }

    public func toggleTerminalPanel() {
        guard commandAvailability.canShowTerminal else { return }
        if workbenchViewModel.bottomPanelVisible
            && workbenchViewModel.activeBottomPanelTab == .terminal {
            workbenchViewModel.bottomPanelVisible = false
            if workbenchViewModel.focusedRegion == .bottomPanel {
                workbenchViewModel.returnFocusToEditor()
            }
        } else {
            workbenchViewModel.selectBottomPanelTab(.terminal)
            workbenchViewModel.bottomPanelVisible = true
        }
    }

    public func toggleFullScreen() {
        guard commandAvailability.canToggleFullScreen else { return }
        if isFullScreen {
            exitFullScreen()
        } else if let onToggleFullScreen {
            onToggleFullScreen()
        } else if let attachedWindow {
            attachedWindow.toggleFullScreen(nil)
        } else {
            setFullScreen(true)
        }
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

    private static func recentKind(
        for url: URL,
        pickerKind: WorkspacePickerKind
    ) -> RecentWorkspace.Kind? {
        switch pickerKind {
        case .file:
            return nil
        case .folder:
            return .folder
        case .projectOrSolution:
            return RecentWorkspace.Kind(fileExtension: url.pathExtension) ?? .solution
        case let .locate(expectedKind):
            return expectedKind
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
}

/// Convenience alias so callers can name the review intent either at the
/// module level or nested under `DesktopShellState`.
public typealias ReviewIntent = DesktopShellState.ReviewIntent
