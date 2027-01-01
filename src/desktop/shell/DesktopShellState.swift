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

    /// Selects how existing entry points open workspaces and documents.
    /// `.synchronousFixture` preserves deterministic fixture/test behavior;
    /// `.asynchronous` is used by the live application so filesystem work
    /// never blocks the main actor (`#804–#809`).
    public enum OpeningMode: Sendable, Equatable {
        case synchronousFixture
        case asynchronous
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
        /// Current confirmed opening stage (`#805`). Never a fabricated
        /// percentage; views may render indeterminate progress from this.
        public var stage: WorkspaceOpeningStage
        /// Whether this operation prepares a standalone document rather than
        /// a workspace (`#804`).
        public var isStandaloneDocument: Bool

        public init(
            operationId: UUID = UUID(),
            targetName: String,
            targetPath: String,
            targetKind: RecentWorkspace.Kind? = nil,
            completedProjects: Int = 0,
            totalProjects: Int? = nil,
            stage: WorkspaceOpeningStage = .checkingAccess,
            isStandaloneDocument: Bool = false
        ) {
            self.operationId = operationId
            self.targetName = targetName
            self.targetPath = targetPath
            self.targetKind = targetKind
            self.stage = stage
            self.isStandaloneDocument = isStandaloneDocument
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

        /// Whether the progress surface must render indeterminate progress.
        public var isIndeterminate: Bool { totalProjects == nil }
    }

    /// Failed workspace switch preserving the current workspace and edits (`#807`, `#809`).
    public struct WorkspaceOpenFailure: Sendable, Equatable {
        public enum FailureReason: String, Sendable, Equatable, Hashable {
            case missing
            case volumeOffline
            case permissionDenied
            /// The path exists, but its workspace description could not be
            /// read (`#807`). Kept distinct from missing and access failures.
            case unreadable
        }

        public let targetName: String
        public let targetPath: String
        public let targetKind: RecentWorkspace.Kind?
        public let currentWorkspaceName: String
        public let folderDescription: String?
        public let reason: FailureReason
        /// Secondary diagnostic detail kept out of the primary recovery copy
        /// while remaining accessible (`#807`).
        public let diagnosticDetail: String?
        /// Distinguishes a failed standalone document switch from a workspace
        /// switch when routing retry and locate actions (`#807`, `#809`).
        public let isStandaloneDocument: Bool

        public init(
            targetName: String,
            targetPath: String,
            targetKind: RecentWorkspace.Kind? = nil,
            currentWorkspaceName: String,
            folderDescription: String? = nil,
            reason: FailureReason = .missing,
            diagnosticDetail: String? = nil,
            isStandaloneDocument: Bool = false
        ) {
            self.targetName = targetName
            self.targetPath = targetPath
            self.targetKind = targetKind
            self.currentWorkspaceName = currentWorkspaceName
            self.folderDescription = folderDescription
            self.reason = reason
            self.diagnosticDetail = diagnosticDetail
            self.isStandaloneDocument = isStandaloneDocument
        }
    }

    public private(set) var workspaceOpeningSession: WorkspaceOpeningSession?
    public private(set) var workspaceOpenFailure: WorkspaceOpenFailure?

    /// Whether a workspace or standalone opening request currently owns the
    /// progress surface (`#805–#806`).
    public var isOpeningWorkspace: Bool { workspaceOpeningSession != nil }

    /// Confirmed stage shown while opening, or `nil` when idle (`#805`).
    public var workspaceOpeningStage: WorkspaceOpeningStage? {
        workspaceOpeningSession?.stage
    }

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

    // MARK: - Recovered-draft review (#25)

    /// Drafts found on relaunch, ordered as the store returns them. The first
    /// item is the draft currently being reviewed.
    public internal(set) var recoveryReviewItems: [RecoveryReviewItem] = []
    public internal(set) var recoveryReviewError: String?
    @ObservationIgnored var recoveryReviewLoadTask: Task<Void, Never>?
    @ObservationIgnored package var recoveryReviewDiscardTask: Task<Void, Never>?
    @ObservationIgnored var didStartRecoveryReview = false

    /// Unified window-owned transition state rendered by `WorkbenchTransitionDialogHost`.
    public var activeTransition: WorkbenchTransitionState? {
        if let failure = workspaceOpenFailure {
            return .workspaceUnavailable(
                targetName: failure.targetName,
                targetPath: failure.targetPath,
                currentWorkspaceName: failure.currentWorkspaceName,
                folderDescription: failure.folderDescription,
                recoveryMessage: fileAccessFailure?.message,
                diagnosticDetail: failure.diagnosticDetail,
                locateTitle: failure.reason == .permissionDenied ? "Choose Accessible Location…" : "Locate…"
            )
        }
        if let session = workspaceOpeningSession {
            return .openingWorkspace(
                operationId: session.operationId,
                targetName: session.targetName,
                completedProjects: session.completedProjects,
                totalProjects: session.totalProjects ?? 0,
                statusText: session.isIndeterminate ? session.stage.displayName : nil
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
    public var onShowSettings: (() -> Void)? {
        didSet { homeViewModel.onOpenSettings = onShowSettings }
    }
    public var onShowHelp: (() -> Void)?
    public var onShowKeyboardShortcuts: (() -> Void)?
    public var onReportIssue: (() -> Void)?
    public var onNewProject: (() -> Void)? {
        didSet { homeViewModel.onNewProject = onNewProject }
    }
    public var onToggleFullScreen: (() -> Void)?
    public var onSaveDocument: ((WorkbenchDocument) throws -> Void)?
    public var requestToolStop: (() -> Bool)?
    public private(set) var saveFailure: String?
    var chooseEncoding = DocumentDialogs.chooseWindows1252
    var chooseDestination = DocumentDialogs.destination
    var resolveConflict = DocumentDialogs.conflict
    var writeBytes: @Sendable (Data, URL, Data?) throws -> Void = DocumentFile.write
    public private(set) var isSaving = false
    @ObservationIgnored var savingTask: Task<Void, Never>?

    private var queuedReviews: [ReviewIntent] = []
    public var onSaveDocumentAs: ((WorkbenchDocument) -> Void)?
    public var onSaveActiveDocument: (() -> Void)?
    public var onSaveActiveDocumentAs: (() -> Void)?
    public var onRetryHistoryLoad: (@MainActor () -> Void)?
    public var onRetryWorkspaceOpen: (@MainActor (WorkspaceOpenFailure) -> Void)?
    public var revealInFinder: @MainActor (URL) -> Void

    @ObservationIgnored private let visibleFrameProvider: @MainActor () -> CGRect
    @ObservationIgnored private let fileAccessChecker: @Sendable (URL) -> FileAccessStatus
    @ObservationIgnored public let openingMode: OpeningMode
    @ObservationIgnored private let preferences: DesktopPreferencesStore?
    @ObservationIgnored private let history: WorkspaceHistory?
    @ObservationIgnored var sessionWrite: Task<Void, Never>?
    @ObservationIgnored let sessionStore: WorkspaceSessionStore
    @ObservationIgnored private let workspaceLoader: any WorkspaceContentLoading
    @ObservationIgnored private weak var attachedWindow: NSWindow?
    @ObservationIgnored private var lastLaunchRequest: LaunchRequest?
    @ObservationIgnored private var isDemoHarborSession = false
    @ObservationIgnored private var homeSnapshotBeforeOpening:
        (searchQuery: String, selectedWorkspaceID: RecentWorkspace.ID?)?
    @ObservationIgnored private var activeOpeningTask: Task<Bool, Never>?
    @ObservationIgnored private var openingContext: OpeningContext?
    @ObservationIgnored private var typeScriptLifecycle: TypeScriptLifecycleRegistry?
    @ObservationIgnored private var typeScriptWindow: UUID?
    @ObservationIgnored private var typeScriptOpening: TypeScriptLifecycleRegistry.Revision?

    public func attachTypeScriptLifecycle(_ registry: TypeScriptLifecycleRegistry, window: UUID) {
        typeScriptLifecycle = registry
        typeScriptWindow = window
        registry.registerModel(workbenchViewModel, window: window)
        registry.accountStandalone(window)
        workbenchViewModel.onTypeScriptDocumentChange = { [weak self] document in
            guard let self else { return }
            let old = self.workbenchViewModel.documents[document.id]
            let sameLocation = old?.fileURL != nil && old?.fileURL == document.fileURL
                && old?.documentLanguage == document.documentLanguage && document.editableText != nil
            self.workbenchViewModel.clearTypeScriptPermit(for: document.id, preservingOwner: sameLocation)
            guard let view = registry.beginView(window: window, tab: document.id) else { return }
            Task { [weak self] in
                let permit = await registry.publishDocument(document, view: view)
                guard let self, registry.isCurrent(view), let owner = registry.ownerModel(for: view) else { return }
                self.workbenchViewModel.installTypeScriptPermit(permit, for: document, owner: owner)
            }
        }
        workbenchViewModel.onTypeScriptDocumentClose = { [weak self] tab in
            self?.workbenchViewModel.clearTypeScriptPermit(for: tab)
            registry.retireView(window: window, tab: tab)
        }
        workbenchViewModel.onTypeScriptOwnerPolicyChange = { [weak registry] in registry?.policyChanged(window: window) }
        registry.onOwnerPolicyChanged[window] = { [weak self] tabs in
            guard let self else { return }
            for id in tabs {
                if let document = self.workbenchViewModel.documents[id] {
                    self.workbenchViewModel.onTypeScriptDocumentChange?(document)
                }
            }
        }
        registry.onRoutingInvalidated[window] = { [weak self] in
            self?.workbenchViewModel.denyTypeScriptRouting()
        }
        registry.onRoutingReady[window] = { [weak self] in
            guard let self else { return }
            for document in self.workbenchViewModel.openDocuments {
                self.workbenchViewModel.onTypeScriptDocumentChange?(document)
            }
        }

    }

    private func beginTypeScriptOpening(_ operation: UUID) {
        guard let registry = typeScriptLifecycle, let window = typeScriptWindow else { return }
        typeScriptOpening = registry.begin(window, operation: operation)
    }

    private func cancelTypeScriptOpening() {
        if let revision = typeScriptOpening { typeScriptLifecycle?.cancel(revision) }
        typeScriptOpening = nil
    }

    private func commitTypeScriptOwner(root: String?) {
        guard let registry = typeScriptLifecycle, let window = typeScriptWindow else { return }
        let revision = typeScriptOpening ?? registry.begin(window, operation: UUID())
        typeScriptOpening = nil
        guard let revision else { return }
        Task { [weak self] in
            await registry.commit(revision, root: root)
            guard let self, registry.didCommit(revision) else { return }
            for document in self.workbenchViewModel.openDocuments {
                self.workbenchViewModel.onTypeScriptDocumentChange?(document)
            }
        }
    }

    @ObservationIgnored private let workspaceToolsProvider: (any WorkspaceToolsProviding)?
    @ObservationIgnored private let workspaceToolsStorageDirectory: String

    private struct OpeningContext {
        var sourceSurface: DesktopSurface
        var snapshot: (searchQuery: String, selectedWorkspaceID: RecentWorkspace.ID?)?
        var didPresentPlaceholder: Bool
    }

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
        },
        openingMode: OpeningMode = .synchronousFixture,
        history: WorkspaceHistory? = nil,
        preferences: DesktopPreferencesStore? = nil,
        sessionStore: WorkspaceSessionStore? = nil,
        workspaceLoader: any WorkspaceContentLoading = FileSystemWorkspaceLoader(),
        draftStore: DraftStore = .shared,
        workspaceToolsProvider: (any WorkspaceToolsProviding)? = nil,
        workspaceToolsStorageDirectory: String = WorkspaceToolsEnvironment.defaultStorageDirectory
    ) {
        self.pickerService = pickerService
        self.homeViewModel = homeViewModel
        self.workbenchViewModel = workbenchViewModel
        workbenchViewModel.configureDraftAutosaver(DraftAutosaver(store: draftStore))
        self.visibleFrameProvider = visibleFrameProvider
        self.revealInFinder = revealInFinder
        self.onRequestWindowClose = onRequestWindowClose
        self.onShowAbout = onShowAbout
        self.fileAccessChecker = fileAccessChecker
        self.openingMode = openingMode
        self.workspaceLoader = workspaceLoader
        self.history = history
        self.preferences = preferences
        self.sessionStore = sessionStore ?? WorkspaceSessionStore(defaults: .standard)
        self.workspaceToolsProvider = workspaceToolsProvider
        self.workspaceToolsStorageDirectory = workspaceToolsStorageDirectory
        self.desiredWindowSize = Self.clampedWindowSize(
            for: .home,
            visibleFrame: visibleFrameProvider()
        )
        workbenchViewModel.issueFileLoader = { url, title in
            try FileSystemWorkspaceLoader.loadDocumentSync(
                at: url, id: url.path, workspaceTitle: title, folderPath: [],
                iconKind: FileSystemWorkspaceLoader.fileIconKind(for: url)
            )
        }
        workbenchViewModel.onDocumentReadFailure = { [weak self] _, error in
            guard let self else { return }
            if let ambiguous = error as? AmbiguousDocument {
                self.openStandaloneDocument(at: ambiguous.url)
            } else {
                DocumentDialogs.error(error.localizedDescription)
            }
        }
        wireCallbacks()
        history?.restore(into: homeViewModel)
    }

    private func wireCallbacks() {
        workbenchViewModel.onSessionStateChange = { [weak self] in
            guard let self, self.sessionWrite == nil,
                  !self.workbenchViewModel.workspaceLocationPath.isEmpty else { return }
            self.sessionWrite = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                self?.persistCurrentSession()
            }
        }
        if let preferences {
            preferences.bind(workbenchViewModel)
            workbenchViewModel.onAppZoomCommit = { _ = preferences.setAppZoomPercent($0) }
            workbenchViewModel.onEditorZoomCommit = { _ = preferences.setEditorZoomPercent($0) }
            workbenchViewModel.onSidebarCommit = { _ = preferences.setSidebarWidth($0) }
            // #53: display-only editor options persist independently.
            workbenchViewModel.onEditorSoftWrapCommit = { _ = preferences.setEditorSoftWrap($0) }
            workbenchViewModel.onEditorShowWhitespaceCommit = { _ = preferences.setEditorShowWhitespace($0) }
        }
        if let history {
            homeViewModel.onRetryUnavailable = { [weak self] in self?.openWorkspace($0) }
            homeViewModel.onHistoryRemoved = { history.remove($0) }
            homeViewModel.onClearAllHistory = { history.clear() }
            onRetryHistoryLoad = { [weak self] in
                guard let self else { return }
                history.restore(into: self.homeViewModel)
            }
        }
        homeViewModel.onOpenWorkspace = { [weak self] workspace in
            self?.openWorkspace(workspace)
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
            self?.requestCloseWorkspace()
        }
        wireDebugCallbacks()
    }

    private func wireDebugCallbacks() {
        let debug = workbenchViewModel.debugController
        debug.onRequestBuildForLaunch = { [weak self] projectPath, targetPath, framework, completion in
            guard let self else {
                completion(false, "The window closed before building.")
                return
            }
            if let buildRun = self.workbenchViewModel.buildRun {
                buildRun.requestBuildForDebugLaunch(
                    projectPath: projectPath,
                    targetPath: targetPath,
                    framework: framework,
                    completion: completion
                )
            } else {
                completion(true, nil)
            }
        }
        debug.onCancelBuildForLaunch = { [weak self] in
            self?.workbenchViewModel.buildRun?.cancelDebugLaunchBuild()
        }
        debug.onRequestStartDebugging = { [weak self] stopAtEntry in
            self?.launchDebugSession(stopAtEntry: stopAtEntry)
        }
        debug.onRefreshLaunchRequest = { [weak self] remembered in
            guard let self else { return remembered }
            guard self.workbenchViewModel.buildRun?.reloadLaunchProfiles() != false else { return nil }
            return self.makeDebugLaunchRequest() ?? remembered
        }
        debug.onResolveLaunchProgramPath = { request in
            Self.resolveDebugProgramPath(
                targetPath: request.targetPath,
                configuration: request.configuration,
                framework: request.framework,
                assemblyName: URL(fileURLWithPath: request.programPath).deletingPathExtension().lastPathComponent
            )
        }
        syncDebugDefaultLaunchRequest()
    }

    /// Mirrors the current Build/Run target, configuration, framework, and
    /// launch profile into `DebugController.defaultLaunchRequest`.
    public func syncDebugDefaultLaunchRequest() {
        guard let request = makeDebugLaunchRequest() else { return }
        workbenchViewModel.debugController.defaultLaunchRequest = request
    }

    func makeDebugLaunchRequest() -> DebugLaunchRequest? {
        guard let buildRun = workbenchViewModel.buildRun else { return nil }
        let target: BuildRunTarget?
        if let selected = buildRun.selectedTarget, selected.kind == .project, selected.isRunnable {
            target = selected
        } else if let fallback = buildRun.targets.first(where: { $0.kind == .project && $0.isRunnable }) {
            target = fallback
        } else if let selected = buildRun.selectedTarget, selected.kind == .project {
            target = selected
        } else {
            target = nil
        }
        guard let target else { return nil }
        let configuration = (buildRun.selection?.configuration
            ?? workbenchViewModel.buildConfiguration).title
        let framework = buildRun.selection?.framework ?? target.frameworks.first
        let profile = buildRun.selectedProfile
        let targetDir = URL(fileURLWithPath: target.path).deletingLastPathComponent().path
        let trimmedWorkingDir = profile?.workingDirectory
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let workingDir = trimmedWorkingDir.isEmpty ? targetDir : trimmedWorkingDir
        let assembly = target.assemblyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAssembly = assembly.isEmpty ? target.name : assembly
        let programPath = Self.resolveDebugProgramPath(
            targetPath: target.path,
            configuration: configuration,
            framework: framework,
            assemblyName: resolvedAssembly
        )
        let env = (profile?.environment ?? []).map {
            DebugEnvVar(key: $0.key, value: $0.displayValue)
        }
        return DebugLaunchRequest(
            projectPath: target.path,
            targetPath: target.path,
            programPath: programPath,
            workingDir: workingDir,
            args: profile?.args ?? [],
            env: env,
            configuration: configuration,
            framework: framework,
            profileName: buildRun.selectedProfileName,
            stopAtEntry: false,
            justMyCode: workbenchViewModel.debugController.justMyCode,
            stepOverPropertiesAndOperators: workbenchViewModel.debugController.stepOverPropertiesAndOperators,
            hotReloadEnabled: true,
            diagnosticToolsEnabled: workbenchViewModel.debugController.diagnosticToolsEnabled,
            bundledDebuggerDir: nil,
            bundledHotReloadDir: nil,
            applicationInput: Self.readsConsoleInput(target),
            applicationUrl: profile?.applicationUrl,
            launchBrowser: profile?.launchBrowser ?? false,
            launchUrl: profile?.launchUrl
        )
    }

    /// Web and windowed projects do not read a console.
    static func readsConsoleInput(_ target: BuildRunTarget) -> Bool {
        target.outputType?.lowercased() != "winexe"
            && target.sdk?.localizedCaseInsensitiveContains(".web") != true
            && target.sdk?.localizedCaseInsensitiveContains("blazor") != true
    }

    private static func resolveDebugProgramPath(
        targetPath: String,
        configuration: String,
        framework: String?,
        assemblyName: String
    ) -> String {
        let targetDir = URL(fileURLWithPath: targetPath).deletingLastPathComponent()
        let fileManager = FileManager.default
        var candidates: [String] = []
        if let framework, !framework.isEmpty {
            candidates.append(
                targetDir.appendingPathComponent("bin/\(configuration)/\(framework)/\(assemblyName).dll").path
            )
            candidates.append(
                targetDir.appendingPathComponent("bin/\(configuration)/\(framework)/osx-arm64/\(assemblyName).dll").path
            )
        }
        candidates.append(
            targetDir.appendingPathComponent("bin/\(configuration)/\(assemblyName).dll").path
        )
        if let existing = candidates.first(where: { fileManager.fileExists(atPath: $0) }) {
            return existing
        }
        return candidates[0]
    }

    // MARK: - Launch

    /// Applies the initial launch request. Repeated identical requests are
    /// deduplicated so a workspace is opened once. In live `.asynchronous`
    /// mode the first visible surface is resolved without showing Home first
    /// and filesystem work happens off the main actor (`#804`).
    public func launch(request: LaunchRequest, reviewDrafts: Bool = true) {
        if openingMode == .asynchronous {
            startAsyncLaunchIfNeeded(request: request)
        } else {
            launchSynchronously(request: request)
        }
        if reviewDrafts && request != .demoHarbor {
            _ = beginRecoveryReviewIfNeeded(after: activeOpeningTask)
        }
    }

    /// Awaits the asynchronous launch path. Returns whether the request was
    /// accepted (deduplicated repeats return `false`). Dedicated tests use
    /// this to await controlled outcomes; live `launch(request:)` starts the
    /// same work without blocking the caller.
    @discardableResult
    public func launchAsync(request: LaunchRequest) async -> Bool {
        if lastLaunchRequest == request {
            return false
        }
        lastLaunchRequest = request
        var accepted = true
        if let task = prepareAsyncLaunch(request: request) {
            accepted = await task.value
        }
        if request != .demoHarbor {
            await beginRecoveryReviewIfNeeded()?.value
        }
        return accepted
    }

    private func startAsyncLaunchIfNeeded(request: LaunchRequest) {
        if lastLaunchRequest == request {
            return
        }
        lastLaunchRequest = request
        _ = prepareAsyncLaunch(request: request)
    }

    private func prepareAsyncLaunch(request: LaunchRequest) -> Task<Bool, Never>? {
        switch request {
        case .empty:
            isDemoHarborSession = false
            if surface != .home {
                surface = .home
            } else {
                refreshDesiredWindowSize()
            }
            return nil
        case .demoHarbor:
            isDemoHarborSession = true
            homeViewModel.recents = RecentWorkspace.sampleHarborSet
            if surface != .home {
                surface = .home
            } else {
                refreshDesiredWindowSize()
            }
            return nil
        case let .standaloneFile(path):
            isDemoHarborSession = false
            let expandedPath = (path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expandedPath)
            return startAsyncStandaloneOpen(at: url, isLaunch: true)
        case let .workspace(path):
            isDemoHarborSession = false
            let expandedPath = (path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expandedPath)
            let ext = url.pathExtension.lowercased()
            let launchKind: RecentWorkspace.Kind?
            let launchPickerKind: WorkspacePickerKind
            let launchRecentKind: RecentWorkspace.Kind?
            if RecentWorkspace.Kind(fileExtension: ext) == .solution {
                launchKind = .solution
                launchPickerKind = .projectOrSolution
                launchRecentKind = .solution
            } else if RecentWorkspace.Kind(fileExtension: ext) == .project {
                launchKind = .project
                launchPickerKind = .projectOrSolution
                launchRecentKind = .project
            } else {
                launchKind = nil
                launchPickerKind = .folder
                launchRecentKind = .folder
            }
            let name = Self.openingDisplayName(for: url, kind: launchKind)
            return startAsyncWorkspaceOpen(
                name: name,
                path: path,
                kind: launchKind,
                pickerKind: launchPickerKind,
                recentKind: launchRecentKind,
                isLaunch: true
            )
        }
    }

    private func launchSynchronously(request: LaunchRequest) {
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
                if RecentWorkspace.Kind(fileExtension: ext) != nil {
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
            case .volumeOffline, .permissionDenied, .unreadable:
                let ext = url.pathExtension.lowercased()
                let launchKind: RecentWorkspace.Kind?
                let launchPickerKind: WorkspacePickerKind
                if RecentWorkspace.Kind(fileExtension: ext) == .solution {
                    launchKind = .solution
                    launchPickerKind = .projectOrSolution
                } else if RecentWorkspace.Kind(fileExtension: ext) == .project {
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
        pickerKind: WorkspacePickerKind,
        diagnosticDetail: String? = nil
    ) {
        activeOpeningTask = nil
        openingContext = nil
        homeSnapshotBeforeOpening = nil
        workspaceOpeningSession = nil
        workspaceOpenFailure = nil
        activeReviewIntent = nil
        queuedReviews.removeAll()
        saveFailure = nil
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
            } else if history == nil {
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
            workspaceID: failureWorkspaceID,
            diagnosticDetail: diagnosticDetail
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
        if openingMode == .asynchronous {
            let pickerKind: WorkspacePickerKind = workspace.kind == .folder
                ? .folder
                : .projectOrSolution
            _ = startAsyncWorkspaceOpen(
                name: workspace.name,
                path: workspace.fullPath,
                kind: workspace.kind,
                pickerKind: pickerKind,
                recentKind: workspace.kind,
                isLaunch: false
            )
            return
        }
        openWorkspace(at: workspace.fullPath, kind: workspace.kind)
    }

    /// Opens a workspace without blocking the main actor (`#805–#809`).
    /// Returns `true` only when this operation becomes the active workspace;
    /// cancelled, failed, or stale operations return `false`.
    @discardableResult
    public func openWorkspaceAsync(
        at path: String,
        kind: RecentWorkspace.Kind? = nil
    ) async -> Bool {
        if workbenchViewModel.openDocuments.contains(where: { $0.isDirty && $0.editableText != nil }) {
            _ = requestSwitchWorkspace(to: path, kind: kind)
            return false
        }
        let expandedPath = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)
        let pickerKind = Self.pickerKind(for: url, kind: kind)
        let recentKind = kind ?? Self.recentKind(for: url, pickerKind: pickerKind)
        let name = Self.openingDisplayName(for: url, kind: kind)
        let task = startAsyncWorkspaceOpen(
            name: name,
            path: path,
            kind: kind,
            pickerKind: pickerKind,
            recentKind: recentKind,
            isLaunch: false
        )
        return await task.value
    }

    /// Opens a standalone document without blocking the main actor (`#804`,
    /// `#807–#809`). Returns `true` only when this operation commits the
    /// document presentation.
    @discardableResult
    public func openStandaloneDocumentAsync(at url: URL) async -> Bool {
        let expandedPath = (url.path as NSString).expandingTildeInPath
        let resolvedURL = URL(fileURLWithPath: expandedPath)
        let task = startAsyncStandaloneOpen(at: resolvedURL, isLaunch: false)
        return await task.value
    }

    private func openDemoHarborWorkspace() {
        let demo = SampleHarborWorkspace.makeViewModel(for: .debug)

        persistCurrentSession()
        resetWorkbenchState()
        workbenchViewModel.workspaceTitle = demo.workspaceTitle
        workbenchViewModel.workspaceDisplayName = "Harbor.sln"
        workbenchViewModel.setRunAvailable(true)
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
        if openingMode == .asynchronous {
            let expandedPath = (path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expandedPath)
            let pickerKind = Self.pickerKind(for: url, kind: kind)
            let recentKind = kind ?? Self.recentKind(for: url, pickerKind: pickerKind)
            _ = startAsyncWorkspaceOpen(
                name: Self.openingDisplayName(for: url, kind: kind),
                path: path,
                kind: kind,
                pickerKind: pickerKind,
                recentKind: recentKind,
                isLaunch: false
            )
            return
        }
        captureHomeSnapshotIfNeeded()
        fileAccessFailure = nil
        let expandedPath = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)
        guard let payload = try? FileSystemWorkspaceLoader.loadWorkspaceSync(at: url, kind: kind) else {
            homeSnapshotBeforeOpening = nil
            return
        }
        homeSnapshotBeforeOpening = nil
        installWorkspace(
            payload,
            displayName: url.lastPathComponent,
            sessionPath: payload.locationPath.isEmpty
                ? url.standardizedFileURL.path
                : payload.locationPath
        )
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
        var number = 1
        while workbenchViewModel.documents["untitled.\(number)"] != nil { number += 1 }
        let name = number == 1 ? "Untitled.cs" : "Untitled \(number).cs"
        var document = WorkbenchDocument(id: "untitled.\(number)", fileName: name,
            breadcrumbs: [BreadcrumbSegment(id: "name", icon: .fileCode, title: name, isCurrent: true)])
        document.baseline = try? DocumentFile(data: Data())
        document.editableText = ""
        presentFile(document)
    }

    private func presentFile(_ document: WorkbenchDocument) {
        if surface == .home || workbenchViewModel.windowMode == .emptyWorkspace {
            commitTypeScriptOwner(root: nil)
        }
        if surface == .home || workbenchViewModel.windowMode == .emptyWorkspace {
            resetWorkbenchState()
            workbenchViewModel.windowMode = .standalone
            workbenchViewModel.bottomPanelVisible = false
        }
        configureStandaloneLsp(for: document)
        workbenchViewModel.presentDocument(document)
        surface = .workbench
    }

    func configureStandaloneLsp(for document: WorkbenchDocument) {
        if workspaceToolsProvider != nil,
           !workbenchViewModel.hasWorkspaceLsp,
           let directory = document.fileURL?.deletingLastPathComponent().path,
           !directory.isEmpty {
            workbenchViewModel.configureWorkspaceLsp(workspaceRoot: directory, selectedPath: nil)
        }
    }

    /// Opens a single file without a solution (`#772`, `#777`, `#780`, `#804`).
    public func openStandaloneDocument(at url: URL) {
        if openingMode == .asynchronous {
            _ = startAsyncStandaloneOpen(at: url, isLaunch: false)
            return
        }
        let iconKind = FileSystemWorkspaceLoader.fileIconKind(for: url)
        let docID = "standalone.\(url.path)"
        guard let doc = try? FileSystemWorkspaceLoader.loadDocumentSync(
            at: url,
            id: docID,
            workspaceTitle: url.deletingLastPathComponent().lastPathComponent,
            folderPath: [],
            iconKind: iconKind
        ) else { return }

        fileAccessFailure = nil
        presentFile(doc)
    }

    /// Opens a targetless empty workspace window (`#775–776`).
    public func openEmptyWorkspace() {
        cancelTypeScriptOpening()
        if let window = typeScriptWindow { typeScriptLifecycle?.accountStandalone(window) }
        persistCurrentSession()
        resetWorkbenchState()
        workbenchViewModel.windowMode = .emptyWorkspace
        workbenchViewModel.isSidebarVisible = false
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
        cancelTypeScriptOpening()
        if let window = typeScriptWindow { typeScriptLifecycle?.accountStandalone(window) }
        activeOpeningTask?.cancel()
        activeOpeningTask = nil
        openingContext = nil
        workspaceOpeningSession = nil
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        activeReviewIntent = nil
        queuedReviews.removeAll()
        saveFailure = nil
        reviewQueueDocumentIds.removeAll()
        homeSnapshotBeforeOpening = nil
        persistCurrentSession()
        resetWorkbenchState()
        savedDocumentIds.removeAll()
        if surface != .home {
            homeViewModel.focusSearchOnAppearance = true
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
        requestCloseWindow()
    }

    // MARK: - Sequential review flows (#800–#801, #809)

    public var canQuitImmediately: Bool {
        !isReviewActive && !hasBlockingTransitionForReview && dirtyDocumentIDsForReview().isEmpty
    }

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
        if let current = activeReviewIntent {
            if current != intent && !queuedReviews.contains(intent) { queuedReviews.append(intent) }
            return false
        }
        guard !hasBlockingTransitionForReview else { return false }
        if case .switchWorkspace = intent, workbenchViewModel.runState != .ready {
            guard requestToolStop?() ?? true else { return false }
            workbenchViewModel.stop()
        }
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
        isSaving || workspaceOpenFailure != nil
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
        guard !isSaving else { return }
        if save {
            guard let document = workbenchViewModel.documents[documentID] else { return }
            if usesFilePersistence(document) {
                _ = startSave(document) { [weak self] in
                    guard let self, self.pendingReviewDocumentId == documentID else { return }
                    self.advanceReview(save: false)
                }
                return
            }
            guard saveDocument(document) else { return }
        } else if case .switchWorkspace = activeReviewIntent {
            // Keep edits and drafts intact until the destination actually opens.
        } else if workbenchViewModel.documents[documentID]?.editableText == nil {
            workbenchViewModel.markDocumentDirty(false, for: documentID)
        }
        reviewQueueDocumentIds.removeFirst()
        guard reviewQueueDocumentIds.isEmpty else { return }
        let intent = activeReviewIntent
        if intent == .quit || intent == .closeWindow || intent == .closeWorkspace {
            discardReviewedDrafts()
        }
        if intent == .quit || intent == .closeWindow {
            for id in dirtyDocumentIDsForReview() { workbenchViewModel.markDocumentDirty(false, for: id) }
        }
        // A successful close or switch retires requests for this same workspace.
        queuedReviews.removeAll()
        activeReviewIntent = nil
        if let intent {
            executeReviewIntent(intent)
        }
    }

    @ObservationIgnored private var reviewedSwitchRevisions: [String: Int] = [:]

    private func discardReviewedDrafts() {
        for document in workbenchViewModel.openDocuments where document.isDirty {
            workbenchViewModel.recoveryDidDiscard(document)
        }
    }

    private func executeReviewIntent(_ intent: ReviewIntent) {
        switch intent {
        case .quit:
            persistCurrentSession()
            onQuitConfirmed?()
        case .closeWindow:
            persistCurrentSession()
            workbenchViewModel.closeWorkspaceTools()
            if let onRequestWindowClose {
                onRequestWindowClose()
            } else if let attachedWindow {
                attachedWindow.close()
            }
        case .closeWorkspace:
            closeWorkspace()
        case let .switchWorkspace(targetPath, kind):
            reviewedSwitchRevisions = Dictionary(uniqueKeysWithValues:
                workbenchViewModel.openDocuments.filter(\.isDirty).map { ($0.recoveryID, $0.recoveryRevision) })
            if openingMode == .asynchronous {
                let expandedPath = (targetPath as NSString).expandingTildeInPath
                let url = URL(fileURLWithPath: expandedPath)
                let pickerKind = Self.pickerKind(for: url, kind: kind)
                let recentKind = kind ?? Self.recentKind(for: url, pickerKind: pickerKind)
                _ = startAsyncWorkspaceOpen(
                    name: Self.openingDisplayName(for: url, kind: kind),
                    path: targetPath,
                    kind: kind,
                    pickerKind: pickerKind,
                    recentKind: recentKind,
                    isLaunch: false
                )
            } else {
                openWorkspace(at: targetPath, kind: kind)
            }
        }
    }

    private func usesFilePersistence(_ document: WorkbenchDocument) -> Bool {
        openingMode == .asynchronous && document.editableText != nil && onSaveDocument == nil
    }

    private func startSave(_ document: WorkbenchDocument, asNew: Bool = false,
                           completion: @escaping () -> Void = {}) -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        saveFailure = nil
        savingTask = Task { [weak self] in
            guard let self else { return }
            let url = (asNew || document.fileURL == nil)
                ? self.chooseDestination(document.fileName, document.fileURL) : document.fileURL
            guard let url else {
                self.isSaving = false
                self.cancelSaveReview()
                return
            }
            do {
                let success = try await self.persist(document, to: url.standardizedFileURL)
                self.isSaving = false
                guard success else { self.cancelSaveReview(); return }
                self.savedDocumentIds.insert(document.id)
                self.notifyDebuggerDocumentSaved(document)
                completion()
            } catch {
                self.isSaving = false
                self.saveFailure = error.localizedDescription
            }
        }
        return true
    }

    private func cancelSaveReview() {
        if isReviewActive { cancelReview() }
        else if case .saveBeforeClosing = workbenchViewModel.pendingTransition {
            workbenchViewModel.cancelPendingTransition()
        }
    }

    private func saveDocument(_ document: WorkbenchDocument) -> Bool {
        saveFailure = nil
        guard openingMode != .asynchronous || onSaveDocument != nil else {
            saveFailure = "Saving is unavailable. Your changes are still open."
            return false
        }
        do {
            try onSaveDocument?(document)
        } catch {
            saveFailure = error.localizedDescription
            return false
        }
        savedDocumentIds.insert(document.id)
        workbenchViewModel.markDocumentDirty(false, for: document.id)
        workbenchViewModel.recoveryDidSaveSync(
            document,
            live: workbenchViewModel.documents[document.id]
        )
        notifyDebuggerDocumentSaved(document)
        return true
    }

    private func notifyDebuggerDocumentSaved(_ document: WorkbenchDocument) {
        let live = workbenchViewModel.documents[document.id] ?? document
        guard let path = live.fileURL?.path ?? document.fileURL?.path, !path.isEmpty else { return }
        let text = live.editableText ?? document.editableText ?? ""
        workbenchViewModel.debugController.handleDocumentSaved(filePath: path, text: text)
    }

    public func dismissSaveFailure() { saveFailure = nil }

    public func cancelReview() {
        saveFailure = nil
        activeReviewIntent = nil
        reviewQueueDocumentIds.removeAll()
        if workbenchViewModel.pendingTransition != nil {
            workbenchViewModel.cancelPendingTransition()
        }
        if !queuedReviews.isEmpty {
            let next = queuedReviews.removeFirst()
            _ = requestReview(intent: next)
        }
    }

    /// Escape dismisses the active sheet/dialog first before clearing shell
    /// recovery state or delegating to Home (`#801`).
    @discardableResult
    public func handleEscape() -> Bool {
        if !recoveryReviewItems.isEmpty {
            dismissActiveRecoveryDraft()
            return true
        }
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
        if workbenchViewModel.dismissDebugOverlaysIfNeeded() {
            return true
        }
        if workbenchViewModel.dismissBuildRunOverlaysIfNeeded() {
            return true
        }
        if workbenchViewModel.dismissWorkspaceTrustPromptIfNeeded() {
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
            return saveFailure == nil
        }
        guard let document = workbenchViewModel.activeDocument else { return false }
        if usesFilePersistence(document) { return startSave(document) }
        guard saveDocument(document) else { return false }
        onSaveActiveDocument?()
        return true
    }

    /// Presents/saves the active document as a new path and clears its dirty
    /// state (`#800–#801`).
    @discardableResult
    public func saveActiveDocumentAs() -> Bool {
        if isReviewActive {
            advanceReview(save: true)
            return saveFailure == nil
        }
        guard let document = workbenchViewModel.activeDocument else { return false }
        if usesFilePersistence(document), onSaveDocumentAs == nil { return startSave(document, asNew: true) }
        guard openingMode != .asynchronous || onSaveDocumentAs != nil else { return false }
        workbenchViewModel.markDocumentDirty(false, for: document.id)
        savedDocumentIds.insert(document.id)
        workbenchViewModel.recoveryDidSaveSync(
            document,
            live: workbenchViewModel.documents[document.id]
        )
        notifyDebuggerDocumentSaved(document)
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
        if activeOpeningTask != nil {
            activeOpeningTask?.cancel()
            activeOpeningTask = nil
        }
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        captureHomeSnapshotIfNeeded()
        if openingContext == nil {
            openingContext = OpeningContext(
                sourceSurface: surface,
                snapshot: homeSnapshotBeforeOpening,
                didPresentPlaceholder: false
            )
        }
        let session = WorkspaceOpeningSession(
            targetName: name,
            targetPath: path,
            targetKind: kind,
            completedProjects: completedProjects,
            totalProjects: totalProjects
        )
        beginTypeScriptOpening(session.operationId)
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

    /// Advances the confirmed opening stage while preserving bounded completion
    /// counts. Updates from cancelled or superseded operations are ignored
    /// (`#805–#806`).
    public func updateOpeningStage(
        _ stage: WorkspaceOpeningStage,
        operationId: UUID? = nil
    ) {
        guard var session = workspaceOpeningSession else { return }
        if let operationId, session.operationId != operationId { return }
        guard session.stage != stage else { return }
        session.stage = stage
        workspaceOpeningSession = session
    }

    /// Completes an in-flight workspace switch and replaces the active workspace
    /// ONLY if the operation is still current (not cancelled or superseded).
    @discardableResult
    public func completeOpeningWorkspace(operationId: UUID? = nil) -> Bool {
        guard let session = workspaceOpeningSession else { return false }
        if let operationId, session.operationId != operationId { return false }
        if activeOpeningTask != nil {
            activeOpeningTask?.cancel()
            activeOpeningTask = nil
        }
        workspaceOpeningSession = nil
        openingContext = nil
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
        cancelTypeScriptOpening()
        activeOpeningTask?.cancel()
        activeOpeningTask = nil
        workspaceOpeningSession = nil
        let context = openingContext
        openingContext = nil
        if let snapshot = homeSnapshotBeforeOpening {
            if context?.didPresentPlaceholder == true {
                resetWorkbenchState()
                if surface != .home {
                    surface = .home
                } else {
                    refreshDesiredWindowSize()
                }
            }
            if surface == .home {
                restoreHomeSnapshot(snapshot)
            }
            homeSnapshotBeforeOpening = nil
        } else if context?.didPresentPlaceholder == true {
            resetWorkbenchState()
            if surface != .home {
                surface = .home
            } else {
                refreshDesiredWindowSize()
            }
        }
    }

    private func restoreHomeSnapshot(
        _ snapshot: (searchQuery: String, selectedWorkspaceID: RecentWorkspace.ID?)
    ) {
        if homeViewModel.searchQuery != snapshot.searchQuery {
            homeViewModel.searchQuery = snapshot.searchQuery
        }
        let visible = homeViewModel.visibleWorkspaces
        if let desired = snapshot.selectedWorkspaceID,
           visible.contains(where: { $0.id == desired }) {
            if homeViewModel.selectedWorkspaceID != desired {
                homeViewModel.selectedWorkspaceID = desired
            }
        } else if snapshot.selectedWorkspaceID == nil {
            if homeViewModel.selectedWorkspaceID != nil {
                homeViewModel.selectedWorkspaceID = nil
            }
        } else if let current = homeViewModel.selectedWorkspaceID,
                  visible.contains(where: { $0.id == current }) {
            // The snapshot row was removed while opening; resolve selection
            // against the current list so focus never strands (`#810`).
            homeViewModel.selectedWorkspaceID = visible.first?.id
        } else {
            homeViewModel.selectedWorkspaceID = visible.first?.id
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
        operationId: UUID? = nil,
        diagnosticDetail: String? = nil,
        isStandaloneDocument: Bool = false
    ) {
        if let operationId {
            guard let session = workspaceOpeningSession,
                  session.operationId == operationId else {
                return
            }
            activeOpeningTask?.cancel()
            activeOpeningTask = nil
        }
        workspaceOpeningSession = nil
        openingContext = nil
        homeSnapshotBeforeOpening = nil
        workspaceOpenFailure = WorkspaceOpenFailure(
            targetName: targetName,
            targetPath: targetPath,
            targetKind: targetKind,
            currentWorkspaceName: currentWorkspaceIdentity,
            folderDescription: folderDescription,
            reason: reason,
            diagnosticDetail: diagnosticDetail,
            isStandaloneDocument: isStandaloneDocument
        )
    }

    private var currentWorkspaceIdentity: String {
        let rawTitle = workbenchViewModel.workspaceTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if rawTitle.isEmpty {
            return "Current workspace"
        } else if RecentWorkspace.Kind(fileExtension: (rawTitle as NSString).pathExtension) != nil {
            return rawTitle
        } else {
            return "\(rawTitle).sln"
        }
    }

    /// Dismisses a workspace-unavailable alert and stays in the current workspace.
    public func stayInCurrentWorkspace() {
        workspaceOpenFailure = nil
    }

    /// Retries opening the unavailable workspace.
    public func retryFailedWorkspaceOpen() {
        guard let failure = workspaceOpenFailure else { return }
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        if openingMode == .asynchronous {
            let expandedPath = (failure.targetPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expandedPath)
            if failure.isStandaloneDocument {
                _ = startAsyncStandaloneOpen(at: url, isLaunch: false)
            } else {
                let pickerKind = Self.pickerKind(for: url, kind: failure.targetKind)
                _ = startAsyncWorkspaceOpen(
                    name: failure.targetName,
                    path: failure.targetPath,
                    kind: failure.targetKind,
                    pickerKind: pickerKind,
                    recentKind: failure.targetKind ?? Self.recentKind(for: url, pickerKind: pickerKind),
                    isLaunch: false
                )
            }
            return
        }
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

    /// Async retry counterpart used by tests/integrators that need to await the
    /// retried opening. Clears the prior failure and opens the destination once
    /// when the retry succeeds (`#807`).
    @discardableResult
    public func retryFailedWorkspaceOpenAsync() async -> Bool {
        guard let failure = workspaceOpenFailure else { return false }
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        let expandedPath = (failure.targetPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)
        let task: Task<Bool, Never>
        if failure.isStandaloneDocument {
            task = startAsyncStandaloneOpen(at: url, isLaunch: false)
        } else {
            let pickerKind = Self.pickerKind(for: url, kind: failure.targetKind)
            task = startAsyncWorkspaceOpen(
                name: failure.targetName,
                path: failure.targetPath,
                kind: failure.targetKind,
                pickerKind: pickerKind,
                recentKind: failure.targetKind ?? Self.recentKind(for: url, pickerKind: pickerKind),
                isLaunch: false
            )
        }
        return await task.value
    }

    /// Presents the native Locate picker for an unavailable workspace target.
    /// Preserves the current workspace and failure alert if cancelled or mismatched.
    public func locateFailedWorkspace() async {
        guard let failure = workspaceOpenFailure else { return }
        if failure.isStandaloneDocument {
            let kind = WorkspacePickerKind.file
            guard let url = await pickLocation(for: kind) else { return }
            guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
            let status = await asyncAccessStatus(for: url)
            guard status == .accessible else {
                recordSwitchFailure(
                    url: url,
                    status: status,
                    targetName: url.lastPathComponent,
                    targetPath: url.path,
                    targetKind: nil,
                    pickerKind: kind,
                    recentKind: nil,
                    diagnosticDetail: nil,
                    isStandalone: true
                )
                return
            }
            workspaceOpenFailure = nil
            fileAccessFailure = nil
            if openingMode == .asynchronous {
                _ = await openStandaloneDocumentAsync(at: url)
            } else {
                openStandaloneDocument(at: url)
                workbenchViewModel.focusedRegion = .editor
            }
            return
        }
        let expectedKind = failure.targetKind
            ?? RecentWorkspace.Kind(fileExtension: (failure.targetName as NSString).pathExtension)
            ?? .solution
        let kind = WorkspacePickerKind.locate(expectedKind: expectedKind)
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        let status = openingMode == .asynchronous
            ? await asyncAccessStatus(for: url)
            : fileAccessChecker(url)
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
        if openingMode == .asynchronous {
            _ = await openWorkspaceAsync(at: url.path, kind: expectedKind)
        } else {
            openWorkspace(at: url.path, kind: expectedKind)
        }
    }

    // MARK: - Asynchronous opening engine (#804–#809)

    private static func pickerKind(
        for url: URL,
        kind: RecentWorkspace.Kind?
    ) -> WorkspacePickerKind {
        switch kind {
        case .folder:
            return .folder
        case .solution, .project:
            return .projectOrSolution
        case nil:
            let ext = url.pathExtension.lowercased()
            if RecentWorkspace.Kind(fileExtension: ext) != nil {
                return .projectOrSolution
            }
            return .folder
        }
    }

    private static func openingDisplayName(for url: URL, kind: RecentWorkspace.Kind?) -> String {
        let name = url.lastPathComponent
        if !name.isEmpty {
            return name
        }
        return url.path.isEmpty ? "Workspace" : url.path
    }

    private func asyncAccessStatus(for url: URL) async -> FileAccessStatus {
        let checker = fileAccessChecker
        return await Task.detached(priority: .userInitiated) {
            checker(url)
        }.value
    }

    private func isCurrentOpening(_ operationId: UUID) -> Bool {
        workspaceOpeningSession?.operationId == operationId
    }

    private func cancelActiveOpeningTask() {
        activeOpeningTask?.cancel()
        activeOpeningTask = nil
    }

    private func startAsyncWorkspaceOpen(
        name: String,
        path: String,
        kind: RecentWorkspace.Kind?,
        pickerKind: WorkspacePickerKind,
        recentKind: RecentWorkspace.Kind?,
        isLaunch: Bool
    ) -> Task<Bool, Never> {
        beginTypeScriptOpening(UUID())
        let inheritedContext = workspaceOpeningSession != nil ? openingContext : nil
        cancelActiveOpeningTask()
        let expandedPath = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)
        let source = inheritedContext?.sourceSurface ?? surface
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        if source == .home, inheritedContext == nil {
            captureHomeSnapshotIfNeeded()
        }
        let snapshot = inheritedContext?.snapshot ?? homeSnapshotBeforeOpening
        var didPresentPlaceholder = false
        if source == .home {
            // Present the workspace progress surface directly so a cold launch
            // never draws Home first and Home-origin opens retain a visible
            // cancel affordance (`#804–#806`).
            resetWorkbenchState()
            surface = .workbench
            didPresentPlaceholder = true
        }
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        let session = WorkspaceOpeningSession(
            targetName: name,
            targetPath: path,
            targetKind: kind,
            stage: .checkingAccess
        )
        beginTypeScriptOpening(session.operationId)
        workspaceOpeningSession = session
        openingContext = OpeningContext(
            sourceSurface: source,
            snapshot: snapshot,
            didPresentPlaceholder: didPresentPlaceholder
        )
        let operationId = session.operationId
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.runAsyncWorkspaceOpen(
                operationId: operationId,
                url: url,
                targetName: name,
                targetPath: path,
                kind: kind,
                pickerKind: pickerKind,
                recentKind: recentKind,
                isLaunch: isLaunch
            )
        }
        activeOpeningTask = task
        return task
    }

    private func runAsyncWorkspaceOpen(
        operationId: UUID,
        url: URL,
        targetName: String,
        targetPath: String,
        kind: RecentWorkspace.Kind?,
        pickerKind: WorkspacePickerKind,
        recentKind: RecentWorkspace.Kind?,
        isLaunch: Bool
    ) async -> Bool {
        guard !Task.isCancelled, isCurrentOpening(operationId) else { return false }
        let status = await asyncAccessStatus(for: url)
        guard !Task.isCancelled, isCurrentOpening(operationId) else { return false }
        guard status == .accessible else {
            failAsyncOpening(
                operationId: operationId,
                url: url,
                targetName: targetName,
                targetPath: targetPath,
                targetKind: kind,
                pickerKind: pickerKind,
                recentKind: recentKind,
                status: status,
                diagnosticDetail: nil,
                isStandalone: false,
                isLaunch: isLaunch
            )
            return false
        }

        let fromHome = openingContext?.didPresentPlaceholder == true
        let selected = url.standardizedFileURL
        let isProject = fromHome && pickerKind == .projectOrSolution && !selected.hasDirectoryPath
        // Only Home has an empty workbench. A switch must preserve the old session on failure.
        if isProject, workspaceToolsProvider != nil,
           ["csproj", "sln", "slnx"].contains(selected.pathExtension.lowercased()) {
            configureWorkspaceServices(
                root: selected.deletingLastPathComponent().path,
                path: selected.path,
                name: FileSystemWorkspaceLoader.workspaceTitle(for: selected, kind: kind ?? .project)
            )
        }

        let progress: WorkspaceOpeningProgressHandler = { [weak self] stage in
            self?.updateOpeningStage(stage, operationId: operationId)
        }
        do {
            let payload = try await workspaceLoader.loadWorkspace(
                at: url,
                kind: kind,
                progress: progress
            )
            guard !Task.isCancelled, isCurrentOpening(operationId) else { return false }
            commitAsyncWorkspaceOpen(operationId: operationId, payload: payload, url: url, kind: recentKind)
            if isProject, !isLaunch, let tools = workbenchViewModel.workspaceTools,
               tools.trustPath == selected.path, !(await tools.ensureTrustLoaded()) {
                tools.requestWorkspaceTrust(onOpen: true)
            }
            return true
        } catch is CancellationError {
            if isCurrentOpening(operationId) { cancelOpeningWorkspace() }
            return false
        } catch let error as WorkspaceOpeningError {
            guard isCurrentOpening(operationId) else { return false }
            if case .cancelled = error {
                cancelOpeningWorkspace()
                return false
            }
            failAsyncOpening(
                operationId: operationId,
                url: url,
                targetName: targetName,
                targetPath: targetPath,
                targetKind: kind,
                pickerKind: pickerKind,
                recentKind: recentKind,
                status: error.accessStatus,
                diagnosticDetail: error.diagnosticDetail,
                isStandalone: false,
                isLaunch: isLaunch
            )
            return false
        } catch {
            guard !Task.isCancelled, isCurrentOpening(operationId) else { return false }
            failAsyncOpening(
                operationId: operationId,
                url: url,
                targetName: targetName,
                targetPath: targetPath,
                targetKind: kind,
                pickerKind: pickerKind,
                recentKind: recentKind,
                status: .unreadable,
                diagnosticDetail: error.localizedDescription,
                isStandalone: false,
                isLaunch: isLaunch
            )
            return false
        }
    }

    private func commitAsyncWorkspaceOpen(
        operationId: UUID,
        payload: WorkspaceLoadPayload,
        url: URL,
        kind: RecentWorkspace.Kind?
    ) {
        guard isCurrentOpening(operationId) else { return }
        // Clear the operation before committing so completion callbacks can
        // never leave a progress overlay behind or commit twice (`#805`).
        let name = workspaceOpeningSession?.targetName
        let reuseServices = openingContext?.didPresentPlaceholder == true
            && workbenchViewModel.workspaceTools?.trustPath == payload.locationPath
            && workbenchViewModel.workspaceTools?.workspacePath == payload.workspaceDirectory
        workspaceOpeningSession = nil
        openingContext = nil
        activeOpeningTask = nil
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        homeSnapshotBeforeOpening = nil

        installWorkspace(
            payload,
            displayName: name,
            reuseServices: reuseServices,
            sessionPath: payload.locationPath.isEmpty
                ? url.standardizedFileURL.path
                : payload.locationPath
        )
        if let kind, !isDemoHarborSession {
            history?.record(url, kind: kind, in: homeViewModel)
        }
    }

    private func configureWorkspaceServices(root: String, path: String, name: String) {
        workbenchViewModel.configureWorkspaceTools(
            path: root,
            selectedPath: path,
            storageDir: workspaceToolsStorageDirectory,
            provider: workspaceToolsProvider,
            workspaceName: name,
            autoRestoreOnOpen: true
        )
        if let buildRun = workbenchViewModel.buildRun {
            wireBuildRunHooks(buildRun)
        }
        if let nuGet = workbenchViewModel.nuGet {
            wireNuGetHooks(nuGet)
        }
        if workspaceToolsProvider != nil {
            workbenchViewModel.configureWorkspaceLsp(
                workspaceRoot: root,
                selectedPath: path
            )
        }
        wireDebugCallbacks()
        syncDebugDefaultLaunchRequest()
    }

    private func wireBuildRunHooks(_ buildRun: BuildRunController) {
        buildRun.dirtyDocumentsProvider = { [weak self] in
            guard let self else { return [] }
            let root = self.workbenchViewModel.buildRun?.workspacePath
                ?? self.workbenchViewModel.workspaceLocationPath
            return self.workbenchViewModel.openDocuments
                .filter(\.isDirty)
                .map { document in
                    BuildRunDirtyDocument(
                        id: document.id,
                        path: document.fileURL?.path,
                        displayName: document.fileName,
                        relativeDetail: Self.buildRunRelativeDetail(
                            for: document,
                            workspacePath: root
                        ),
                        isUntitled: document.fileURL == nil
                    )
                }
        }
        buildRun.saveDocumentHandler = { [weak self] path in
            guard let self else {
                return .failed(reason: "The window closed before saving.")
            }
            return await self.saveBuildRunDocument(path: path)
        }
        buildRun.openFileHandler = { [weak self] path in
            self?.openFileInWorkbench(path: path)
        }
        buildRun.onSelectionChanged = { [weak self] in
            self?.syncDebugDefaultLaunchRequest()
        }
        syncDebugDefaultLaunchRequest()
    }

    private func wireNuGetHooks(_ nuGet: NuGetController) {
        nuGet.dirtyDocumentsProvider = { [weak self] in
            guard let self else { return [] }
            let root = self.workbenchViewModel.nuGet?.workspacePath
                ?? self.workbenchViewModel.workspaceLocationPath
            return self.workbenchViewModel.openDocuments
                .filter(\.isDirty)
                .map { document in
                    BuildRunDirtyDocument(
                        id: document.id,
                        path: document.fileURL?.path,
                        displayName: document.fileName,
                        relativeDetail: Self.buildRunRelativeDetail(
                            for: document,
                            workspacePath: root
                        ),
                        isUntitled: document.fileURL == nil
                    )
                }
        }
        nuGet.saveDocumentHandler = { [weak self] path in
            guard let self else {
                return .failed(reason: "The window closed before saving.")
            }
            return await self.saveBuildRunDocument(path: path)
        }
        nuGet.openFileHandler = { [weak self] path in
            guard let self else { return }
            self.workbenchViewModel.selectedLeftRailTab = .explorer
            self.workbenchViewModel.isSidebarVisible = true
            self.openFileInWorkbench(path: path)
        }
    }

    private func saveBuildRunDocument(path: String) async -> BuildRunSaveResult {
        guard let document = workbenchViewModel.openDocuments.first(where: { document in
            document.fileURL.map { Self.canonicalFileSystemPath($0.path) == Self.canonicalFileSystemPath(path) } ?? false
        }), let url = document.fileURL else {
            return .failed(reason: "The file is no longer open in the workspace.")
        }
        do {
            let saved = try await persist(document, to: url)
            if saved {
                notifyDebuggerDocumentSaved(document)
                return .saved
            }
            return .failed(reason: "The file could not be saved. Review the document and try again.")
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func canonicalFileSystemPath(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    private static func buildRunRelativeDetail(
        for document: WorkbenchDocument,
        workspacePath: String
    ) -> String {
        guard let fileURL = document.fileURL, !workspacePath.isEmpty else {
            return "unsaved changes"
        }
        let root = canonicalFileSystemPath(workspacePath)
        let parent = canonicalFileSystemPath(fileURL.deletingLastPathComponent().path)
        if parent == root {
            return "unsaved changes"
        }
        if parent.hasPrefix(root + "/") {
            let relative = String(parent.dropFirst(root.count + 1))
            return relative.isEmpty ? "unsaved changes" : "\(relative) · unsaved changes"
        }
        return "unsaved changes"
    }

    private func openFileInWorkbench(path: String) {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let canonical = Self.canonicalFileSystemPath(url.path)
        if let existing = workbenchViewModel.openDocuments.first(where: { document in
            document.fileURL.map { Self.canonicalFileSystemPath($0.path) == canonical } ?? false
        }) {
            workbenchViewModel.activateDocument(existing.id)
            return
        }
        guard let document = try? FileSystemWorkspaceLoader.loadDocumentSync(
            at: url,
            id: url.path,
            workspaceTitle: workbenchViewModel.workspaceTitle,
            folderPath: [],
            iconKind: FileSystemWorkspaceLoader.fileIconKind(for: url)
        ) else { return }
        if surface == .home || workbenchViewModel.windowMode == .emptyWorkspace {
            surface = .workbench
        }
        workbenchViewModel.presentDocument(document)
        workbenchViewModel.focusedRegion = .editor
    }

    private func installWorkspace(
        _ payload: WorkspaceLoadPayload,
        displayName: String?,
        reuseServices: Bool = false,
        sessionPath: String? = nil
    ) {
        commitTypeScriptOwner(root: payload.workspaceDirectory ?? payload.locationPath)
        persistCurrentSession()
        for document in workbenchViewModel.openDocuments
            where reviewedSwitchRevisions[document.recoveryID] == document.recoveryRevision {
            workbenchViewModel.recoveryDidDiscard(document)
        }
        reviewedSwitchRevisions.removeAll()
        if !reuseServices { resetWorkbenchState() }
        workbenchViewModel.workspaceTitle = payload.title
        workbenchViewModel.workspaceLocationPath = payload.locationPath
        workbenchViewModel.workspaceDisplayName = displayName
        if openingMode == .asynchronous {
            workbenchViewModel.setRunAvailable(!payload.targetName.isEmpty, reason: "No runnable target")
        }
        workbenchViewModel.branchName = payload.branchName
        workbenchViewModel.targetName = payload.targetName
        workbenchViewModel.destinationName = payload.destinationName
        workbenchViewModel.configureWorkspace(
            solutionTree: payload.solutionTree,
            fileTree: payload.fileTree,
            documents: [:]
        )
        workbenchViewModel.loadsDocumentsInBackground = openingMode == .asynchronous
        workbenchViewModel.documentLoaders = payload.documentSources.mapValues { $0.loader }
        workbenchViewModel.explorerLoader = FileSystemWorkspaceLoader.branchLoader(for: payload)
        let toolPath = payload.locationPath.isEmpty
            ? (sessionPath ?? "")
            : payload.locationPath
        if !reuseServices {
            configureWorkspaceServices(root: payload.workspaceDirectory ?? toolPath, path: toolPath, name: payload.title)
        }
        workbenchViewModel.focusedRegion = workbenchViewModel.hasOpenDocuments
            ? .editor
            : .sidebar
        surface = .workbench
        if let sessionPath {
            restoreSessionIfAvailable(for: sessionPath, payload: payload)
        }
    }

    private func failAsyncOpening(
        operationId: UUID,
        url: URL,
        targetName: String,
        targetPath: String,
        targetKind: RecentWorkspace.Kind?,
        pickerKind: WorkspacePickerKind,
        recentKind: RecentWorkspace.Kind?,
        status: FileAccessStatus,
        diagnosticDetail: String?,
        isStandalone: Bool,
        isLaunch: Bool
    ) {
        guard isCurrentOpening(operationId) else { return }
        cancelTypeScriptOpening()
        let context = openingContext
        workspaceOpeningSession = nil
        openingContext = nil
        activeOpeningTask = nil
        if context?.sourceSurface == .home {
            routeLaunchFailure(
                url: url,
                status: status,
                recentKind: isStandalone ? nil : recentKind,
                pickerKind: pickerKind,
                diagnosticDetail: diagnosticDetail
            )
        } else {
            homeSnapshotBeforeOpening = nil
            recordSwitchFailure(
                url: url,
                status: status,
                targetName: targetName,
                targetPath: targetPath,
                targetKind: targetKind,
                pickerKind: pickerKind,
                recentKind: recentKind,
                diagnosticDetail: diagnosticDetail,
                isStandalone: isStandalone
            )
        }
    }

    private func recordSwitchFailure(
        url: URL,
        status: FileAccessStatus,
        targetName: String,
        targetPath: String,
        targetKind: RecentWorkspace.Kind?,
        pickerKind: WorkspacePickerKind,
        recentKind: RecentWorkspace.Kind?,
        diagnosticDetail: String?,
        isStandalone: Bool
    ) {
        var workspaceID = recentKind != nil
            ? updateRecentAvailability(for: url, status: status)
            : nil
        if recentKind != nil, workspaceID == nil {
            if let existing = homeViewModel.recents.first(where: {
                Self.expandedPath($0.fullPath) == Self.expandedPath(url.path)
            }) {
                workspaceID = existing.id
            }
        }
        let folderDescription: String?
        switch status {
        case .missing, .accessible, .unreadable:
            folderDescription = nil
        case .volumeOffline:
            folderDescription = "\(url.lastPathComponent) volume"
        case .permissionDenied:
            folderDescription = "\(url.lastPathComponent) access"
        }
        workspaceOpenFailure = WorkspaceOpenFailure(
            targetName: targetName,
            targetPath: targetPath,
            targetKind: targetKind,
            currentWorkspaceName: currentWorkspaceIdentity,
            folderDescription: folderDescription,
            reason: status.workspaceFailureReason,
            diagnosticDetail: diagnosticDetail,
            isStandaloneDocument: isStandalone
        )
        fileAccessFailure = FileAccessFailure(
            url: url,
            status: status,
            kind: pickerKind,
            workspaceID: workspaceID,
            diagnosticDetail: diagnosticDetail
        )
    }

    private func startAsyncStandaloneOpen(
        at url: URL,
        isLaunch: Bool
    ) -> Task<Bool, Never> {
        beginTypeScriptOpening(UUID())
        let inheritedContext = workspaceOpeningSession != nil ? openingContext : nil
        cancelActiveOpeningTask()
        let source = inheritedContext?.sourceSurface ?? surface
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        if source == .home, inheritedContext == nil {
            captureHomeSnapshotIfNeeded()
        }
        let snapshot = inheritedContext?.snapshot ?? homeSnapshotBeforeOpening
        var didPresentPlaceholder = false
        let documentID = "standalone.\(url.path)"
        if source == .home {
            resetWorkbenchState()
            let placeholder = FileSystemWorkspaceLoader.makePlaceholderDocument(
                at: url,
                id: documentID
            )
            workbenchViewModel.windowMode = .standalone
            workbenchViewModel.configureWorkspace(
                solutionTree: [],
                fileTree: [],
                documents: [documentID: placeholder]
            )
            workbenchViewModel.openDocument(documentID)
            workbenchViewModel.bottomPanelVisible = false
            workbenchViewModel.focusedRegion = .editor
            surface = .workbench
            didPresentPlaceholder = true
        }
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        let session = WorkspaceOpeningSession(
            targetName: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
            targetPath: url.path,
            targetKind: nil,
            stage: .checkingAccess,
            isStandaloneDocument: true
        )
        beginTypeScriptOpening(session.operationId)
        workspaceOpeningSession = session
        openingContext = OpeningContext(
            sourceSurface: source,
            snapshot: snapshot,
            didPresentPlaceholder: didPresentPlaceholder
        )
        let operationId = session.operationId
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.runAsyncStandaloneOpen(
                operationId: operationId,
                url: url,
                documentID: documentID,
                isLaunch: isLaunch
            )
        }
        activeOpeningTask = task
        return task
    }

    private func runAsyncStandaloneOpen(
        operationId: UUID,
        url: URL,
        documentID: String,
        isLaunch: Bool
    ) async -> Bool {
        guard !Task.isCancelled, isCurrentOpening(operationId) else { return false }
        let status = await asyncAccessStatus(for: url)
        guard !Task.isCancelled, isCurrentOpening(operationId) else { return false }
        guard status == .accessible else {
            failAsyncStandalone(
                operationId: operationId,
                url: url,
                status: status,
                diagnosticDetail: nil,
                isLaunch: isLaunch
            )
            return false
        }
        let progress: WorkspaceOpeningProgressHandler = { [weak self] stage in
            self?.updateOpeningStage(stage, operationId: operationId)
        }
        do {
            let document: WorkbenchDocument
            do {
                document = try await workspaceLoader.loadStandaloneDocument(at: url, id: documentID, progress: progress)
            } catch DocumentFileError.ambiguousEncoding {
                guard isCurrentOpening(operationId) else { return false }
                guard chooseEncoding(url) else {
                    cancelOpeningWorkspace()
                    return false
                }
                document = try await Task.detached {
                    try FileSystemWorkspaceLoader.loadDocumentSync(at: url, id: documentID,
                        workspaceTitle: url.deletingLastPathComponent().lastPathComponent,
                        folderPath: [], iconKind: FileSystemWorkspaceLoader.fileIconKind(for: url), windows1252: true)
                }.value
            }
            guard !Task.isCancelled, isCurrentOpening(operationId) else { return false }
            commitAsyncStandaloneOpen(operationId: operationId, document: document)
            return true
        } catch is CancellationError {
            return false
        } catch let error as WorkspaceOpeningError {
            guard isCurrentOpening(operationId) else { return false }
            if case .cancelled = error { return false }
            failAsyncStandalone(
                operationId: operationId,
                url: url,
                status: error.accessStatus,
                diagnosticDetail: error.diagnosticDetail,
                isLaunch: isLaunch
            )
            return false
        } catch {
            guard !Task.isCancelled, isCurrentOpening(operationId) else { return false }
            failAsyncStandalone(
                operationId: operationId,
                url: url,
                status: .unreadable,
                diagnosticDetail: error.localizedDescription,
                isLaunch: isLaunch
            )
            return false
        }
    }

    private func commitAsyncStandaloneOpen(
        operationId: UUID,
        document: WorkbenchDocument
    ) {
        guard isCurrentOpening(operationId) else { return }
        let fromHome = openingContext?.sourceSurface == .home
        if fromHome || workbenchViewModel.windowMode == .standalone { commitTypeScriptOwner(root: nil) }
        else { cancelTypeScriptOpening() }
        workspaceOpeningSession = nil
        openingContext = nil
        activeOpeningTask = nil
        workspaceOpenFailure = nil
        fileAccessFailure = nil
        homeSnapshotBeforeOpening = nil

        if fromHome {
            resetWorkbenchState()
            workbenchViewModel.windowMode = .standalone
            workbenchViewModel.bottomPanelVisible = false
        }
        presentFile(document)
    }

    private func failAsyncStandalone(
        operationId: UUID,
        url: URL,
        status: FileAccessStatus,
        diagnosticDetail: String?,
        isLaunch: Bool
    ) {
        guard isCurrentOpening(operationId) else { return }
        cancelTypeScriptOpening()
        let context = openingContext
        let targetName = workspaceOpeningSession?.targetName
            ?? (url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent)
        workspaceOpeningSession = nil
        openingContext = nil
        activeOpeningTask = nil
        if context?.sourceSurface == .home {
            routeLaunchFailure(
                url: url,
                status: status,
                recentKind: nil,
                pickerKind: .file,
                diagnosticDetail: diagnosticDetail
            )
        } else {
            homeSnapshotBeforeOpening = nil
            recordSwitchFailure(
                url: url,
                status: status,
                targetName: targetName,
                targetPath: url.path,
                targetKind: nil,
                pickerKind: .file,
                recentKind: nil,
                diagnosticDetail: diagnosticDetail,
                isStandalone: true
            )
        }
    }

    public func confirmCloseDirtyTab() {
        if isReviewActive {
            advanceReview(save: true)
            return
        }
        if case let .saveBeforeClosing(documentId, _) = workbenchViewModel.pendingTransition {
            guard let document = workbenchViewModel.documents[documentId] else { return }
            if usesFilePersistence(document) {
                _ = startSave(document) { [weak self] in
                    guard let self, case .saveBeforeClosing(documentId, _) = self.workbenchViewModel.pendingTransition else { return }
                    self.workbenchViewModel.confirmSaveAndCloseTab()
                }
                return
            }
            guard saveDocument(document) else { return }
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

    func resetWorkbenchState() {
        workbenchViewModel.consoleDraft = ""
        workbenchViewModel.clearDocumentState()
        workbenchViewModel.propertiesModel.cancelKeyboardResize()
        workbenchViewModel.setInspectorWidth(WorkbenchPropertiesModel.defaultWidth)
        workbenchViewModel.propertiesModel.filterQuery = ""
        workbenchViewModel.propertiesModel.collapsedGroups = []
        workbenchViewModel.propertiesModel.selectedEntryID = ""
        workbenchViewModel.windowMode = isFullScreen ? .fullScreen : .windowed
        workbenchViewModel.isInspectorVisible = false
        workbenchViewModel.workspaceLocationPath = ""
        workbenchViewModel.workspaceTitle = ""
        workbenchViewModel.workspaceDisplayName = nil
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
        workbenchViewModel.outputLines = []
        workbenchViewModel.issues = []
        workbenchViewModel.appZoomPercent = 100
        workbenchViewModel.editorZoomPercent = 100
        // #53: reset display toggles to defaults, then reapply saved preferences.
        workbenchViewModel.editorSoftWrap = false
        workbenchViewModel.editorShowWhitespace = false
        preferences?.apply(to: workbenchViewModel)
        workbenchViewModel.setRunAvailable(openingMode == .synchronousFixture, reason: "No runnable target")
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

    var hasNativeSheetHost: Bool { attachedWindow?.styleMask.contains(.titled) == true }

    public func attachWindow(_ window: NSWindow?) {
        attachedWindow = window
    }

    func windowDidClose(_ window: NSWindow) {
        guard attachedWindow === window else { return }
        attachedWindow = nil
        closeWorkspace()
        if let slot = typeScriptWindow { typeScriptLifecycle?.removeWindow(slot) }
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

    /// True when a live Workbench can switch immediately (including replacing
    /// an in-progress opening) without a dirty-document or pending-sheet review.
    private var canStartCleanAsyncSwitch: Bool {
        !isReviewActive && !isSaving
            && workbenchViewModel.runState == .ready
            && workbenchViewModel.pendingTransition == nil
            && dirtyDocumentIDsForReview().isEmpty
    }

    public func pickLocation(for kind: WorkspacePickerKind) async -> URL? {
        await pickerService.pickLocation(for: kind, hostWindow: attachedWindow)
    }

    public func openProjectOrSolution() async {
        let kind = WorkspacePickerKind.projectOrSolution
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        let status = openingMode == .asynchronous
            ? await asyncAccessStatus(for: url)
            : fileAccessChecker(url)
        guard status == .accessible else {
            recordFileAccessFailure(status, url: url, kind: kind)
            return
        }
        fileAccessFailure = nil
        let resolvedKind = WorkspacePickerValidator.resolvedKind(for: url)
        if surface == .workbench {
            if openingMode == .asynchronous, canStartCleanAsyncSwitch {
                _ = await openWorkspaceAsync(at: url.path, kind: resolvedKind)
            } else {
                let requested = requestSwitchWorkspace(to: url.path, kind: resolvedKind)
                if openingMode == .asynchronous, requested,
                   let task = activeOpeningTask {
                    _ = await task.value
                }
            }
        } else if openingMode == .asynchronous {
            _ = await openWorkspaceAsync(at: url.path, kind: resolvedKind)
        } else {
            openWorkspace(at: url.path, kind: resolvedKind)
        }
    }

    public func openFolder() async {
        let kind = WorkspacePickerKind.folder
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        let status = openingMode == .asynchronous
            ? await asyncAccessStatus(for: url)
            : fileAccessChecker(url)
        guard status == .accessible else {
            recordFileAccessFailure(status, url: url, kind: kind)
            return
        }
        fileAccessFailure = nil
        if surface == .workbench {
            if openingMode == .asynchronous, canStartCleanAsyncSwitch {
                _ = await openWorkspaceAsync(at: url.path, kind: .folder)
            } else {
                let requested = requestSwitchWorkspace(to: url.path, kind: .folder)
                if openingMode == .asynchronous, requested,
                   let task = activeOpeningTask {
                    _ = await task.value
                }
            }
        } else if openingMode == .asynchronous {
            _ = await openWorkspaceAsync(at: url.path, kind: .folder)
        } else {
            openWorkspace(at: url.path, kind: .folder)
        }
    }

    public func openFile() async {
        let kind = WorkspacePickerKind.file
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        let status = openingMode == .asynchronous
            ? await asyncAccessStatus(for: url)
            : fileAccessChecker(url)
        guard status == .accessible else {
            recordFileAccessFailure(status, url: url, kind: kind)
            return
        }
        fileAccessFailure = nil
        if openingMode == .asynchronous {
            _ = await openStandaloneDocumentAsync(at: url)
        } else {
            openStandaloneDocument(at: url)
            workbenchViewModel.focusedRegion = .editor
        }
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
        let status = openingMode == .asynchronous
            ? await asyncAccessStatus(for: url)
            : fileAccessChecker(url)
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
        if openingMode == .asynchronous {
            fileAccessFailure = nil
            workspaceOpenFailure = nil
            Task { @MainActor [weak self] in
                await self?.retryFileAccessFailureAsync(failure)
            }
            return
        }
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

    /// Async retry for a failed picker selection. Revalidates off the main
    /// actor and opens only after success (`#807`).
    @discardableResult
    public func retryFileAccessFailureAsync() async -> Bool {
        guard let failure = fileAccessFailure else { return false }
        fileAccessFailure = nil
        workspaceOpenFailure = nil
        return await retryFileAccessFailureAsync(failure)
    }

    @discardableResult
    private func retryFileAccessFailureAsync(_ failure: FileAccessFailure) async -> Bool {
        let status = await asyncAccessStatus(for: failure.url)
        guard status == .accessible else {
            recordFileAccessFailure(
                status,
                url: failure.url,
                kind: failure.kind,
                workspaceID: failure.workspaceID
            )
            return false
        }
        fileAccessFailure = nil
        switch failure.kind {
        case .projectOrSolution:
            let resolved = WorkspacePickerValidator.resolvedKind(for: failure.url)
            return await openWorkspaceAsync(at: failure.url.path, kind: resolved)
        case .folder:
            return await openWorkspaceAsync(at: failure.url.path, kind: .folder)
        case .file:
            return await openStandaloneDocumentAsync(at: failure.url)
        case let .locate(expected):
            if let workspaceID = failure.workspaceID,
               homeViewModel.recents.contains(where: { $0.id == workspaceID }) {
                _ = homeViewModel.locateWorkspace(id: workspaceID, with: failure.url)
                return true
            }
            return await openWorkspaceAsync(at: failure.url.path, kind: expected)
        }
    }

    /// Presents the native Locate picker from the Home recovery surface,
    /// revalidating the replacement before opening it.
    public func locateFileAccessFailure() async {
        guard let failure = fileAccessFailure else { return }
        let kind = failure.kind
        guard let url = await pickLocation(for: kind) else { return }
        guard WorkspacePickerValidator.isAllowed(url: url, for: kind) else { return }
        let status = openingMode == .asynchronous
            ? await asyncAccessStatus(for: url)
            : fileAccessChecker(url)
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
        if openingMode == .asynchronous {
            switch kind {
            case .projectOrSolution:
                _ = await openWorkspaceAsync(
                    at: url.path,
                    kind: WorkspacePickerValidator.resolvedKind(for: url)
                )
            case .folder:
                _ = await openWorkspaceAsync(at: url.path, kind: .folder)
            case .file:
                _ = await openStandaloneDocumentAsync(at: url)
            case let .locate(expected):
                if let workspaceID = failure.workspaceID,
                   homeViewModel.recents.contains(where: { $0.id == workspaceID }) {
                    _ = homeViewModel.locateWorkspace(id: workspaceID, with: url)
                } else {
                    _ = await openWorkspaceAsync(at: url.path, kind: expected)
                }
            }
        } else {
            openRecoveredURL(url, kind: kind, workspaceID: failure.workspaceID)
        }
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
            if history == nil, surface == .home, resolvedWorkspaceID == nil {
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
                case .missing, .accessible, .unreadable:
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
        workbenchViewModel.togglePanel(.terminal)
    }

    // MARK: - Issues commands (#56, #57)

    public func toggleIssuesPanel() {
        guard commandAvailability.canShowOutput else { return }
        workbenchViewModel.toggleIssuesPanel()
    }

    public func selectNextIssue() {
        guard commandAvailability.canShowOutput else { return }
        workbenchViewModel.selectNextIssue()
    }

    public func selectPreviousIssue() {
        guard commandAvailability.canShowOutput else { return }
        workbenchViewModel.selectPreviousIssue()
    }

    public func toggleIssueFilterBar() {
        guard commandAvailability.canShowOutput else { return }
        workbenchViewModel.toggleIssueFilterBar()
    }

    public func clearIssueFilters() {
        guard commandAvailability.canShowOutput else { return }
        workbenchViewModel.clearIssueFilters()
    }

    // MARK: - Editor display options (#53)

    public func toggleEditorSoftWrap() {
        guard commandAvailability.canToggleSoftWrap else { return }
        workbenchViewModel.toggleEditorSoftWrap()
    }

    public func setEditorSoftWrap(_ isOn: Bool) {
        guard commandAvailability.canToggleSoftWrap else { return }
        workbenchViewModel.setEditorSoftWrap(isOn)
    }

    public func toggleEditorShowWhitespace() {
        guard commandAvailability.canToggleShowWhitespace else { return }
        workbenchViewModel.toggleEditorShowWhitespace()
    }

    public func setEditorShowWhitespace(_ isOn: Bool) {
        guard commandAvailability.canToggleShowWhitespace else { return }
        workbenchViewModel.setEditorShowWhitespace(isOn)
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

    public func restore() {
        guard commandAvailability.canRestore else { return }
        workbenchViewModel.triggerRestore()
    }

    public func check() {
        guard commandAvailability.canCheck else { return }
        workbenchViewModel.triggerCheck()
    }

    public func run() {
        guard commandAvailability.canRun else { return }
        if workbenchViewModel.buildRun != nil {
            workbenchViewModel.run()
            return
        }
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

    // MARK: - Debugger commands (#116–#126, #142, #242, #248, #250–#253, #259, #490)

    private var activeDebugDocument: WorkbenchDocument? {
        workbenchViewModel.activeDocument
    }

    private func activeDebugFilePath() -> String? {
        guard let document = activeDebugDocument else { return nil }
        let path = document.fileURL?.path
        return (path?.isEmpty == false) ? path : document.id
    }

    private func activeDebugCaretLine() -> UInt32 {
        UInt32(max(1, activeDebugDocument?.cursorLine ?? 1))
    }

    private func activeDebugDocumentText() -> String {
        guard let document = activeDebugDocument else { return "" }
        if let text = document.editableText { return text }
        return document.codeLines.map(\.text).joined(separator: "\n")
    }

    private func activeDebugExpression() -> String {
        guard let document = activeDebugDocument else { return "" }
        let text = activeDebugDocumentText()
        if let selection = document.selection {
            if let selected = DebugExpressionExtractor.expression(
                in: text,
                selectionRange: selection.range
            ) {
                return selected
            }
        }
        if let columnExpression = DebugExpressionExtractor.expression(
            in: text,
            line: document.cursorLine,
            column: document.cursorColumn
        ) {
            return columnExpression
        }
        return ""
    }

    private func prepareDebugAdapterIfNeeded() -> Bool {
        let debug = workbenchViewModel.debugController
        guard debug.isBackendAttached else { return false }
        if debug.adapterResolution == nil {
            _ = debug.resolveAdapter()
        }
        if let resolution = debug.adapterResolution, !resolution.available {
            debug.presentUnavailableDiagnostic()
            return false
        }
        return true
    }

    public func startDebuggingOrContinue() {
        let debug = workbenchViewModel.debugController
        if let session = debug.activeSession {
            switch session.stage {
            case .paused:
                debug.continueExecution()
                return
            case .running, .starting, .stopping:
                return
            case .ready, .exited, .failed:
                break
            }
        }
        launchDebugSession(stopAtEntry: false)
    }

    private func launchDebugSession(stopAtEntry: Bool) {
        let debug = workbenchViewModel.debugController
        if !prepareDebugAdapterIfNeeded(), debug.lastErrorMessage != nil || debug.isUnavailableDiagnosticOpen {
            return
        }
        guard workbenchViewModel.buildRun?.reloadLaunchProfiles() != false else { return }
        syncDebugDefaultLaunchRequest()
        if var request = makeDebugLaunchRequest() {
            request.stopAtEntry = stopAtEntry
            _ = debug.startDebugging(request: request)
            return
        }
        if debug.defaultLaunchRequest != nil {
            _ = debug.startDebugging(stopAtEntry: stopAtEntry)
        } else {
            _ = debug.startDebugging(stopAtEntry: stopAtEntry)
            if debug.lastErrorMessage != nil, debug.isBackendAttached, debug.activeSession == nil,
               debug.adapterResolution?.available == false {
                debug.presentUnavailableDiagnostic()
            }
        }
    }

    public func stepIntoOrLaunchAtEntry() {
        let debug = workbenchViewModel.debugController
        if let session = debug.activeSession {
            if session.stage == .paused {
                debug.stepInto()
            }
            return
        }
        launchDebugSession(stopAtEntry: true)
    }

    public func stepOverDebugExecution() {
        workbenchViewModel.debugController.stepOver()
    }

    public func stepOutDebugExecution() {
        workbenchViewModel.debugController.stepOut()
    }

    public func breakAllDebugExecution() {
        workbenchViewModel.debugController.pauseExecution()
    }

    public func stopDebugging() {
        let debug = workbenchViewModel.debugController
        if debug.activeSession?.ownership == .attached, !debug.canStopDebugging {
            debug.detachActiveSession()
        } else {
            debug.stopActiveSession()
        }
    }

    public func restartDebugging() {
        workbenchViewModel.debugController.restartActiveSession()
    }

    public func detachAllDebugSessions() {
        workbenchViewModel.debugController.detachAllAttachedSessions()
    }

    public func showNextDebugStatement() {
        workbenchViewModel.debugController.showNextStatement()
    }

    public func stepBackwardDebugExecution() {
        workbenchViewModel.debugController.stepBackward()
    }

    public func stepForwardDebugExecution() {
        workbenchViewModel.debugController.stepForward()
    }

    public func toggleBreakpointAtCaret() {
        guard let path = activeDebugFilePath() else { return }
        workbenchViewModel.debugController.toggleSourceBreakpoint(
            filePath: path,
            line: activeDebugCaretLine()
        )
    }

    public func enableOrDisableBreakpointAtCaret() {
        guard let path = activeDebugFilePath() else { return }
        let debug = workbenchViewModel.debugController
        let line = activeDebugCaretLine()
        guard let record = debug.breakpointsForFile(path).first(where: {
            $0.requestedLine == line || $0.boundLine == line
        }) else { return }
        debug.setBreakpointEnabled(id: record.id, enabled: !record.enabled)
    }

    public func runToCursorAtCaret() {
        guard let path = activeDebugFilePath() else { return }
        workbenchViewModel.debugController.runToCursor(
            filePath: path,
            line: activeDebugCaretLine()
        )
    }

    public func openNewFunctionBreakpointSheet() {
        openDebugToolWindow(.breakpoints)
        workbenchViewModel.debugController.openNewFunctionBreakpointSheet()
    }

    public func deleteAllBreakpoints() {
        workbenchViewModel.debugController.deleteAllBreakpoints()
    }

    public func openAttachProcessDialog() {
        workbenchViewModel.debugController.openAttachProcessDialog()
    }

    public func openQuickWatchAtCaret() {
        let debug = workbenchViewModel.debugController
        let expression = debug.variableGridQuickWatchExpression ?? activeDebugExpression()
        debug.openQuickWatch(expression: expression)
    }

    public func applyHotReloadChanges() {
        workbenchViewModel.debugController.applyCodeChanges(
            updatedFiles: workbenchViewModel.collectHotReloadUpdatedFiles()
        )
    }

    public func openDebugToolWindow(_ tab: DebugToolWindowTab) {
        workbenchViewModel.debugController.selectToolWindowTab(tab)
        workbenchViewModel.selectBottomPanelTab(.debugTools)
        workbenchViewModel.bottomPanelVisible = true
        workbenchViewModel.focusRegion(.bottomPanel)
    }

    public func openDebugConsole() {
        workbenchViewModel.selectBottomPanelTab(.debugConsole)
        workbenchViewModel.bottomPanelVisible = true
        workbenchViewModel.focusRegion(.bottomPanel)
    }

    // MARK: - Workspace loading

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
