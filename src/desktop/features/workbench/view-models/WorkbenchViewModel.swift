import Combine
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkLsp
import Observation

private struct EditorReviewOpenTarget {
    let uri: String
    let documentID: String
    let change: EditorReviewChange
    let isNoOp: Bool
}

private struct EditorReviewDiskTarget {
    let uri: String
    let canonicalURL: URL
    let change: EditorReviewChange
    let isNoOp: Bool
    let file: DocumentFile
    let existing: WorkbenchDocument?
}

private enum EditorReviewTarget {
    case open(EditorReviewOpenTarget)
    case disk(EditorReviewDiskTarget)
}

private struct EditorReviewSessionPlan {
    let documentID: String
    let session: DocumentEditorSession
    let edit: EditorReviewTextViewEdit
}

private struct PendingIssueNavigation {
    let issueId: String
    let documentID: String?
}

/// Owns all Workbench shell state: explorer trees, documents/tabs, editor
/// cursor and scroll positions, bottom panel, run state, and focus.
@Observable
@MainActor
public final class WorkbenchViewModel {
    // MARK: - Layout constants

    public static let sidebarMinimumWidth: CGFloat = 200
    public static let sidebarMaximumWidth: CGFloat = 420
    /// Height available between the breadcrumb bar and the status strip.
    public static let editorAndPanelHeight: CGFloat = 979
    public static let minimumEditorHeight: CGFloat = 280
    public static let minimumBottomPanelHeight: CGFloat = 120
    public static let maximumBottomPanelHeight: CGFloat = 979 - 280
    public static let defaultBottomPanelHeight: CGFloat = 201
    public static let checkpointBottomPanelHeight: CGFloat = 190
    public static let minimumZoomPercent: Int = 50
    public static let maximumZoomPercent: Int = 200
    public static let zoomStepPercent: Int = 10

    // MARK: - Toolbar state

    public var workspaceTitle: String = ""
    public var branchName: String = ""
    public var targetName: String = ""
    public var destinationName: String = ""
    public var runState: ToolbarRunState = .ready
    public var buildConfiguration: BuildConfiguration = .debug

    // MARK: - Navigation state

    public static let testExplorerDefaultWidth: CGFloat = 444
    public static let testExplorerMaximumWidth: CGFloat = 600

    public var explorerMode: WorkspaceExplorerMode = .solutionView
    public var isSidebarVisible: Bool = true
    public var preferredSidebarWidth: CGFloat = MinkMetrics.navigatorWidth
    public var preferredTestExplorerWidth: CGFloat = WorkbenchViewModel.testExplorerDefaultWidth
    private var widePanels: (sidebar: Bool, inspector: Bool)?
    private var alternateInspectorWidth = WorkbenchPropertiesModel.expandedWidth
    public var selectedRightRailTab: ToolRailTab = .properties {
        didSet {
            guard (oldValue == .outline) != (selectedRightRailTab == .outline) else { return }
            let previous = inspectorWidth
            setInspectorWidth(alternateInspectorWidth)
            alternateInspectorWidth = previous
        }
    }
    public var selectedLeftRailTab: ToolRailTab = .explorer {
        didSet {
            if selectedLeftRailTab == .nuGetManager {
                nuGet?.loadOfflineWorkspace()
            }
        }
    }
    public var hoveredRightRailTab: ToolRailTab?
    public var fileFilter: String = ""
    public var focusedRegion: WorkbenchRegionFocus = .editor

    // MARK: - Workspace content

    public private(set) var solutionTree: [WorkspaceTreeNode] = []
    public private(set) var fileTree: [WorkspaceTreeNode] = []
    @ObservationIgnored package var documentLoaders: [String: @Sendable () throws -> WorkbenchDocument] = [:]
    @ObservationIgnored package var loadsDocumentsInBackground = false
    @ObservationIgnored package private(set) var pendingDocumentLoad: Task<Void, Never>?
    public private(set) var documents: [String: WorkbenchDocument] = [:] {
        willSet {
            for id in documents.keys where newValue[id] == nil { onTypeScriptDocumentClose?(id) }
            for (id, document) in newValue {
                let old = documents[id]
                if old?.fileURL != document.fileURL || old?.documentLanguage != document.documentLanguage
                    || old?.editableText != document.editableText || old?.recoveryRevision != document.recoveryRevision {
                    onTypeScriptDocumentChange?(document)
                }
            }
        }
    }
    public private(set) var openDocumentIds: [String] = []
    public var activeDocumentId: String?
    private var selectedNodeIds: [WorkspaceExplorerMode: String] = [:]

    // MARK: - Window mode, inspector, chooser & transitions (Domains 12–14)

    public var windowMode: WorkbenchWindowMode = .windowed
    /// True when the live workbench is rendering the 40-point compact toolbar
    /// (Board 10 `Shell / Compact toolbar`) so the native title bar can adopt
    /// matching compact chrome.
    public var usesCompactToolbar: Bool = false
    public var isInspectorVisible: Bool = false {
        didSet {
            if oldValue && !isInspectorVisible {
                restoreFocusIfHidden()
            }
        }
    }
    public let propertiesModel: WorkbenchPropertiesModel
    public var isDocumentChooserOpen: Bool = false
    public let documentChooserState: WorkbenchDocumentChooserState
    public var isOverflowMenuOpen: Bool = false
    public var pendingTransition: WorkbenchTransitionState?
    /// Active document name displayed when a dirty background tab is queued
    /// for closing (`nv6Zw` / `p4mw2`).
    public var pendingCloseActiveDocumentName: String?
    private var pendingCloseQueue: [String] = []
    public private(set) var savedDocumentIds: Set<String> = []
    public private(set) var discardedRecoveryDocumentIds: Set<String> = []

    // MARK: - Tab interaction & editor focus chrome (Sections 26–28)

    /// Document whose tab context menu (`nL75E` / `EjQu2`) is currently open.
    public var activeTabContextMenuDocumentId: String?
    /// Index of the highlighted command inside the open tab context menu.
    public var focusedTabContextCommandIndex: Int = 0
    /// Dirty document whose close affordance substitutes for its dirty dot
    /// while keyboard-focused (`bUcaP` / `oLRLF`).
    public var keyboardFocusedCloseTabId: String?
    /// Document whose tab renders the keyboard move focus ring
    /// (`NT0Xf` / `l0IJAN`).
    public var keyboardFocusedTabId: String?
    /// Opt-in active clean close button; interaction checkpoints render the
    /// shared Document group without x on a clean active tab.
    public var showsActiveCleanTabCloseButton: Bool = true
    /// Opt-in editor caret rendering for checkpoint interaction states.
    public var showsEditorCaret: Bool = false

    // MARK: - Bottom panel

    public var bottomPanelVisible: Bool = false
    public var bottomPanelHeight: CGFloat = WorkbenchViewModel.defaultBottomPanelHeight
    public var activeBottomPanelTab: BottomPanelTab = .debugConsole
    public var consoleDraft = ""
    public var consoleLogs: [ConsoleLogEntry] = []
    public var outputLines: [String] = []
    public var issues: [WorkbenchDiagnostic] = [] {
        didSet { refreshIssueDerivedState() }
    }
    public var selectedIssueId: String?
    /// Personal Issues filter choices (`#56`). Changes refresh cached rows and
    /// persist when an `IssuesFilterStore` is configured.
    public var issuesFilter: IssuesFilterState = IssuesFilterState() {
        didSet {
            guard oldValue != issuesFilter else { return }
            issuesFilterStore?.save(issuesFilter)
            refreshIssueDerivedState()
        }
    }
    /// Whether the 40pt Issues filter bar is expanded (`gyp1Y` / `uEjtU`).
    public var isIssuesFilterBarVisible: Bool = false
    /// Rows visible under `issuesFilter`; views iterate this cache rather than
    /// re-filtering once per row.
    public private(set) var filteredIssues: [WorkbenchDiagnostic] = []
    /// Pre-filter totals per severity so hidden findings stay discoverable.
    public private(set) var issueSeverityCounts: [WorkbenchDiagnosticSeverity: Int] = [:]
    /// Sources offered by the Issues source selector.
    public private(set) var availableIssueSources: [String] = ["Roslyn", "Build", "XML"]
    /// Notice for an activated diagnostic whose destination is unavailable.
    public private(set) var issueNavigationNotice: IssueNavigationNotice?
    /// Monotonic token incremented when a problem activation asks the mounted
    /// editor to reveal its selected range even if the range is unchanged.
    public private(set) var issueNavigationRevealToken: Int = 0
    @ObservationIgnored private var issuesFilterStore: IssuesFilterStore?
    @ObservationIgnored private var pendingIssueNavigation: PendingIssueNavigation?

    // MARK: - Zoom & status detail (Application shell checkpoint)

    public var appZoomPercent: Int = 100
    public var editorZoomPercent: Int = 100
    // #53: Visual-only editor display options (persisted via DesktopPreferences).
    public var editorSoftWrap: Bool = false
    public var editorShowWhitespace: Bool = false
    // #109: opt-in automatic test discovery (persisted via DesktopPreferences).
    public private(set) var testingAutoDiscoveryEnabled: Bool = false
    // #109 parity: opt-in Run tests after build (persisted via DesktopPreferences).
    public private(set) var testingRunTestsAfterBuild: Bool = false
    public var isZoomPopoverOpen: Bool = false
    public var isStatusDetailOpen: Bool = false
    public var statusDetailText: String { activeDocument?.statusDetailText ?? "" }

    // MARK: - Toolbar full-value & run availability

    public var isWorkspaceTitleTooltipVisible: Bool = false
    public var workspaceDisplayName: String?
    /// Full filesystem location of the active workspace (for example the
    /// folder chosen from Home), shown alongside `workspaceTitle` so people can
    /// tell where the workspace lives (`#2`).
    public var workspaceLocationPath: String = ""
    public var isRunAvailable: Bool = true
    public var runUnavailableReason: String? = nil
    public var isRunUnavailablePopoverOpen: Bool = false

    // MARK: - Workspace trust & external tools (#26–#29)

    /// Trust-scoped workspace tooling for the current real workspace folder.
    /// `nil` for fixture, demo and standalone sessions that do not own a
    /// workspace location.
    public private(set) var workspaceTools: WorkspaceToolsController?
    /// .NET target discovery, build/restore/run, and transcripts (#92–#99).
    /// `nil` for fixture, demo and standalone sessions, and for providers that
    /// do not expose a real build/run backend.
    public private(set) var buildRun: BuildRunController?
    /// Offline package sources, references, browse, update, and mutations
    /// (#100–#106). `nil` when the provider does not expose a NuGet backend.
    public private(set) var nuGet: NuGetController?
    /// Test Explorer discovery, execution, outcomes, declaration resolution,
    /// and inline test CodeLens state (#107–#115). Always present; bound to a
    /// workspace backend when one is available.
    public let testExplorerController = TestExplorerController()
    /// Milestone 19 debugger state for the active workspace visit.
    public let debugController = DebugController()
    @ObservationIgnored private var debugAutoOpenedBottomPanel = false
    @ObservationIgnored private var preDebugBottomPanelTab: BottomPanelTab?
    /// Last notice that a clean rebuild cleared obsolete Build rows (#97).
    public private(set) var lastClearedBuildRowsNotice: BuildRunClearedNotice?
    @ObservationIgnored private var buildRunTargetsTask: Task<Void, Never>?
    private let workspaceToolsLineLimit = 2000

    public var managesWorkspaceTools: Bool { workspaceTools != nil }

    // MARK: - Document outline (#54)

    @ObservationIgnored private var outlineRevisions: [String: Int] = [:]
    @ObservationIgnored private var cachedOutlines: [String: CachedDocumentOutline] = [:]
    /// Test/integration hook around outline derivation. Defaults to
    /// `DocumentOutline.derive(from:)`.
    @ObservationIgnored package var outlineDeriver: ((WorkbenchDocument) -> DocumentOutline)?

    private struct CachedDocumentOutline {
        let revision: Int
        let recoveryRevision: Int
        let outline: DocumentOutline
    }

    // MARK: - Callbacks

    public var onCloseWorkspace: (() -> Void)?
    public var onSearchRequested: (() -> Void)?
    /// Called after tab/selection/cursor state changes in a way that should be
    /// recorded in the current workspace session (#23).
    @ObservationIgnored public var onSessionStateChange: (() -> Void)?

    // MARK: - Workspace session restoration (#23)

    public private(set) var sessionRestoreIssues: [WorkspaceSessionIssue] = []
    public private(set) var isRestoringSession: Bool = false
    @ObservationIgnored private var sessionRestoreGeneration = 0

    // MARK: - Recoverable drafts (#24)

    /// Debounced private snapshots of unsaved edits. The shell may replace the
    /// default shared autosaver with an isolated store during tests.
    @ObservationIgnored public var draftAutosaver: DraftAutosaver?

    // MARK: - Project XML checks (#59)

    /// Local debounced well-formedness checks for edited project XML.
    @ObservationIgnored let projectXML = ProjectXMLDiagnostics()

    // MARK: - Companion languages & spelling (#84–#91)

    /// Local debounced companion language checks.
    @ObservationIgnored let companionDiagnostics = CompanionDiagnosticsService()
    /// Optional offline spelling diagnostics.
    @ObservationIgnored let spellingDiagnostics = SpellingDiagnosticsService()

    /// Whether offline spelling diagnostics are enabled (#91).
    public var editorSpellingEnabled: Bool = false {
        didSet {
            guard oldValue != editorSpellingEnabled else { return }
            spellingDiagnostics.isEnabled = editorSpellingEnabled
        }
    }
    /// Custom dictionary words used by spelling diagnostics (#91).
    public var editorSpellingCustomWords: [String] = [] {
        didSet {
            guard oldValue != editorSpellingCustomWords else { return }
            spellingDiagnostics.customWords = editorSpellingCustomWords
        }
    }

    // MARK: - Editor assistance (#67–#69, #71)

    @ObservationIgnored public var lspService: any LspService
    public let completionController: CompletionController
    public let quickInfoController: QuickInfoController

    // MARK: - Symbol navigation (#72–#75, #77)

    public let navigation = NavigationController()
    public private(set) var navigationScrollRestoreToken: Int = 0
    public var isNavigationForwardTooltipVisible: Bool = false

    // MARK: - References and CodeLens (#76, #78)

    public let referencesController = ReferencesController()
    public let codeLensController = CodeLensController()

    // MARK: - Language plugins (#60)

    @ObservationIgnored public let pluginPreferences: LanguagePluginPreferencesStore
    @ObservationIgnored private var pluginObserver: AnyCancellable?
    /// Built-in companion grammar switches (#84–#89).
    @ObservationIgnored public let companionGrammars: CompanionGrammarPreferencesStore
    @ObservationIgnored private var companionGrammarObserver: AnyCancellable?

    // MARK: - Init

    public init(
        propertiesModel: WorkbenchPropertiesModel = .makeEmptyModel(),
        lspService: any LspService = MockLspService(),
        pluginPreferences: LanguagePluginPreferencesStore = .shared,
        issuesFilterStore: IssuesFilterStore? = nil,
        companionGrammars: CompanionGrammarPreferencesStore? = nil
    ) {
        self.lspService = lspService
        self.pluginPreferences = pluginPreferences
        self.companionGrammars = companionGrammars ?? .shared
        self.completionController = CompletionController(service: lspService)
        self.quickInfoController = QuickInfoController(service: lspService)
        self.propertiesModel = propertiesModel
        self.draftAutosaver = DraftAutosaver()
        self.documentChooserState = WorkbenchDocumentChooserState(items: [])
        self.issuesFilterStore = issuesFilterStore
        if let issuesFilterStore {
            let restoredFilter = issuesFilterStore.load()
            self.issuesFilter = restoredFilter
            self.isIssuesFilterBarVisible = restoredFilter.isActive
        }
        self.propertiesModel.onCloseInspector = { [weak self] in
            guard let self else { return }
            self.isInspectorVisible = false
            self.restoreFocusIfHidden()
        }
        pluginObserver = NotificationCenter.default.publisher(
            for: LanguagePluginPreferencesStore.didChangeNotification, object: pluginPreferences
        ).sink { [weak self] notification in
            guard let raw = notification.userInfo?[LanguagePluginPreferencesStore.pluginUserInfoKey] as? String,
                  let plugin = LanguagePluginID(rawValue: raw) else { return }
            self?.pluginPreferencesDidChange(plugin)
        }
        companionGrammarObserver = NotificationCenter.default.publisher(
            for: CompanionGrammarPreferencesStore.didChangeNotification, object: self.companionGrammars
        ).sink { [weak self] notification in
            guard let raw = notification.userInfo?[CompanionGrammarPreferencesStore.groupUserInfoKey] as? String,
                  let group = CompanionGrammarGroup(rawValue: raw) else { return }
            self?.companionGrammarPreferencesDidChange(group)
        }
        projectXML.model = self
        companionDiagnostics.model = self
        spellingDiagnostics.model = self
        testExplorerController.onStateChange = { [weak self] in
            guard let self else { return }
            self.codeLensController.syncInlineTestLenses(in: self)
        }
        debugController.sourceTextForFile = { [weak self] path in
            guard let self else { return nil }
            let path = DiagnosticTargetIdentity.standardizedPath(path)
            guard let id = self.openDocumentIds.first(where: { id in
                guard let url = self.documents[id]?.fileURL else { return false }
                return url.standardizedFileURL.path == path
            }) else { return nil }
            return self.documents[id]?.editableText
        }
        debugController.onOpenLocation = { [weak self] path, line, column in
            let target = Self.debugTarget(path: path, line: line, column: column)
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.openLocation(target, recordingHistory: false)
            }
        }
        debugController.onShowLocation = { [weak self] path, line in
            guard let self else { return }
            self.focusRegion(.bottomPanel)
            _ = await self.openLocation(Self.debugTarget(path: path, line: line), recordingHistory: false)
            // Opening a document focuses the editor; give the panel its focus back.
            self.focusRegion(.bottomPanel)
        }
        debugController.onRequestDiagnosticTools = { [weak self] _ in
            guard let self else { return }
            self.debugController.selectToolWindowTab(.diagnosticTools)
            self.selectBottomPanelTab(.debugTools)
            self.bottomPanelVisible = true
            self.focusRegion(.bottomPanel)
        }
        debugController.onRequestAgentHandoff = { [weak self] _ in
            guard let self else { return }
            self.selectedRightRailTab = .agent
            self.isInspectorVisible = true
            self.focusRegion(.inspector)
        }
        debugController.onRunStateChanged = { [weak self] stage in
            guard let self else { return }
            switch stage {
            case .running:
                self.runState = .running
            case .paused:
                self.runState = .paused
                self.quickInfoController.dismiss()
                if !self.bottomPanelVisible {
                    self.debugAutoOpenedBottomPanel = true
                    self.preDebugBottomPanelTab = self.activeBottomPanelTab
                    self.activeBottomPanelTab = .debugTools
                    self.bottomPanelVisible = true
                } else if self.activeBottomPanelTab == .build {
                    if self.preDebugBottomPanelTab == nil {
                        self.preDebugBottomPanelTab = .build
                    }
                    self.activeBottomPanelTab = .debugTools
                }
            case .exited, .failed, .none:
                self.runState = .ready
                if !self.debugController.hasLiveSession {
                    if self.debugAutoOpenedBottomPanel {
                        self.bottomPanelVisible = false
                        if let saved = self.preDebugBottomPanelTab {
                            self.activeBottomPanelTab = saved
                        }
                        self.debugAutoOpenedBottomPanel = false
                        self.preDebugBottomPanelTab = nil
                    } else if let saved = self.preDebugBottomPanelTab,
                              self.activeBottomPanelTab == .debugTools {
                        self.activeBottomPanelTab = saved
                        self.preDebugBottomPanelTab = nil
                    }
                }
            case .starting, .stopping, .ready:
                self.runState = .ready
            }
        }
        refreshIssueDerivedState()
    }

    private func pluginPreferencesDidChange(_ plugin: LanguagePluginID) {
        if plugin.ownsLocalSyntaxFeatures {
            for id in Array(documents.keys) {
                guard let document = documents[id], document.documentLanguage.languagePlugin == plugin else { continue }
                documents[id] = normalizedForLanguagePlugins(document)
                invalidateOutline(for: id)
            }
        }
        if plugin == .typescript {
            onTypeScriptOwnerPolicyChange?()
            for document in openDocuments where CompanionLanguageFamily.family(for: document.documentLanguage) == .typescript {
                onTypeScriptDocumentChange?(document)
            }
        }
        if plugin == .csharp || plugin == .typescript {
            if !pluginPreferences.isEnabled(plugin) {
                completionController.dismiss()
                quickInfoController.dismiss()
                languageWorkspace?.sourceActions.dismiss()
            }
            languageWorkspace?.refresh()
        } else if activeDocument?.documentLanguage.languagePlugin == plugin {
            languageWorkspace?.refresh()
        }
    }

    private func companionGrammarPreferencesDidChange(_ group: CompanionGrammarGroup) {
        for id in Array(documents.keys) {
            guard let document = documents[id],
                  document.documentLanguage.companionGrammarGroup == group else { continue }
            let updated = normalizedForLanguagePlugins(document)
            guard updated != document else { continue }
            documents[id] = updated
            invalidateOutline(for: id)
        }
        if let active = activeDocument,
           active.documentLanguage.companionGrammarGroup == group {
            languageWorkspace?.refresh()
        }
    }

    /// Effective language for local syntax features and outlines. C# keeps
    /// local highlighting as the fallback while its Roslyn plugin is off;
    /// Razor, Markdown and TypeScript fall back to plain text when disabled,
    /// and companion grammar switches independently fall back to plain text.
    public func effectiveLanguage(for language: DocumentLanguage) -> DocumentLanguage {
        let pluginLanguage = pluginPreferences.effectiveLanguage(for: language)
        return companionGrammars.effectiveLanguage(for: pluginLanguage)
    }

    /// Enables or disables optional offline spelling diagnostics (#91).
    public func setEditorSpellingEnabled(_ isOn: Bool) {
        editorSpellingEnabled = isOn
    }

    /// Replaces the custom spelling dictionary and re-evaluates open documents
    /// when spelling is enabled (#91).
    public func setEditorSpellingCustomWords(_ words: [String]) {
        editorSpellingCustomWords = words
    }

    /// Enables or disables opt-in automatic test discovery (#109).
    public func setTestingAutoDiscoveryEnabled(_ isOn: Bool) {
        testingAutoDiscoveryEnabled = isOn
        testExplorerController.setAutoDiscoveryEnabled(isOn)
    }

    /// Enables or disables running affected tests after a successful build.
    public func setTestingRunTestsAfterBuild(_ isOn: Bool) {
        testingRunTestsAfterBuild = isOn
        testExplorerController.setRunTestsAfterBuild(isOn)
    }

    public func effectiveLanguage(for document: WorkbenchDocument) -> DocumentLanguage {
        if CompanionLanguageFamily.family(for: document.documentLanguage) == .typescript,
           let owner = typeScriptOwner(for: document.id), owner !== self {
            return owner.effectiveLanguage(for: document.documentLanguage)
        }
        return effectiveLanguage(for: document.documentLanguage)
    }

    public func effectiveLanguage(forDocumentId id: String) -> DocumentLanguage {
        if let document = documents[id] {
            return effectiveLanguage(for: document)
        }
        return effectiveLanguage(for: DocumentLanguage(fileName: id))
    }

    public func isLanguagePluginEnabled(_ plugin: LanguagePluginID) -> Bool {
        return pluginPreferences.isEnabled(plugin)
    }

    /// Whether language intelligence (completion, Quick Info, navigation and
    /// source commands) is supported for `language`, honoring the plugin
    /// switches that gate C# and TypeScript/JavaScript.
    public func supportsLanguageIntelligence(for language: DocumentLanguage) -> Bool {
        switch language.lspLanguageIdentifier.lowercased() {
        case "csharp", "c#", "cs":
            return isLanguagePluginEnabled(.csharp)
        case "typescript", "ts", "tsx", "typescriptreact",
             "javascript", "js", "mjs", "cjs", "jsx", "javascriptreact":
            return isLanguagePluginEnabled(.typescript)
        case "html", "htm", "xhtml", "css", "scss", "less",
             "sql", "pgsql", "psql":
            return true
        default:
            return false
        }
    }

    public func supportsLanguageIntelligence(for document: WorkbenchDocument) -> Bool {
        supportsLanguageIntelligence(for: effectiveLanguage(for: document))
    }

    private func normalizedForLanguagePlugins(
        _ document: WorkbenchDocument,
        force: Bool = false
    ) -> WorkbenchDocument {
        let documentLanguage = document.documentLanguage
        let ownsLocalSyntax = documentLanguage.languagePlugin?.ownsLocalSyntaxFeatures == true
        guard force || ownsLocalSyntax || documentLanguage.companionGrammarGroup != nil else { return document }
        let language = effectiveLanguage(for: document)
        guard force || document.tokenizedLanguage != language else { return document }
        let text = DocumentEditorText.resolvedText(for: document).text
        let limit = SourceSyntaxTokenizer.maximumDocumentByteCount
        var normalized = document
        normalized.tokenizedLanguage = language
        normalized.codeLines = text.utf8.count <= limit && (document.baseline?.data.count ?? 0) <= limit
            ? SourceSyntaxTokenizer.tokenize(text: text, documentLanguage: language) : []
        return normalized
    }

    // MARK: - Computed state

    public var sidebarWidth: CGFloat { preferredSidebarWidth }

    public var inspectorWidth: CGFloat { propertiesModel.inspectorWidth }

    /// Clamps the visible navigator width to the space currently available
    /// without mutating the user's preferred width, so widening restores it.
    public func effectiveSidebarWidth(forAvailableWidth availableWidth: CGFloat) -> CGFloat {
        guard isSidebarVisible else { return 0 }
        return max(0, min(preferredSidebarWidth, availableWidth))
    }

    /// Clamps the visible inspector width to the space currently available
    /// without mutating the user's preferred inspector width.
    public func effectiveInspectorWidth(forAvailableWidth availableWidth: CGFloat) -> CGFloat {
        guard isInspectorVisible else { return 0 }
        let preferred = selectedRightRailTab == .tests
            ? preferredTestExplorerWidth
            : propertiesModel.inspectorWidth
        return max(0, min(preferred, availableWidth))
    }

    public func setTestExplorerInspectorWidth(_ width: CGFloat) {
        preferredTestExplorerWidth = min(
            Self.testExplorerMaximumWidth,
            max(WorkbenchPropertiesModel.minimumWidth, round(width))
        )
    }

    public var activeDocument: WorkbenchDocument? {
        guard let activeDocumentId else { return nil }
        return documents[activeDocumentId]
    }

    public var openDocuments: [WorkbenchDocument] {
        openDocumentIds.compactMap { documents[$0] }
    }

    public var hasOpenDocuments: Bool { !openDocumentIds.isEmpty }

    public var showsDocumentMetrics: Bool { activeDocument != nil }

    /// Document-specific metrics for the global status strip. Empty when the
    /// empty editor canvas is showing.
    public var statusDocumentMetrics: [String] { activeDocument?.statusDocumentMetrics ?? [] }

    public var buildConfigurationTitle: String { buildConfiguration.title }

    /// Zoom percentage shown by the status strip: editor zoom for source files
    /// and app zoom when no source document is active (DESIGN.md).
    public var displayedZoomPercent: Int {
        activeDocument != nil ? editorZoomPercent : appZoomPercent
    }

    public var zoomScopeIsTextEditor: Bool { activeDocument != nil }

    /// Full document metrics line for the 24pt checkpoint status strip.
    public var statusMetricsText: String { activeDocument?.statusMetricsText ?? "" }

    /// Compact metrics line used by 720pt compact windows.
    public var compactStatusMetricsText: String { activeDocument?.compactStatusMetricsText ?? "" }

    var runActionsAvailable: Bool {
        isRunAvailable && !targetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var workspaceActivity: WorkspaceActivity {
        if runState == .paused { return .paused }
        if let buildRun {
            if let restore = buildRun.activeRestoreOperation {
                return restore.isCancelRequested ? .cancelling : .restoring
            }
            if let build = buildRun.activeBuildOperation {
                return build.isCancelRequested ? .cancelling : .building
            }
            if let run = buildRun.activeRunOperation {
                return run.isCancelRequested ? .cancelling : .running
            }
            switch buildRun.toolbarStatus {
            case .buildFailed, .restoreFailed, .launchFailed: return .failed
            case .restoring: return .restoring
            case .building: return .building
            case .running: return .running
            default: break
            }
        }
        if let operation = workspaceTools?.operations.last(where: { !$0.state.isTerminal }) {
            if operation.isCancelRequested { return .cancelling }
            let message = operation.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.hasPrefix("Determining projects to restore") || message.hasPrefix("Restoring ") {
                return .restoring
            }
            return operation.action == .build ? .building : .analyzing
        }
        if runState == .running { return .running }
        if isRestoringSession { return .restoring }
        switch languageStatus.state {
        case "failed", "loadFailed": return .failed
        case "restarting": return .restarting
        default: break
        }
        if let activity = languageStatus.activity { return activity }
        if languageStatus.state == "loading" { return .loading }
        if workspaceTools?.availability.state == .checking { return .checking }
        return languageStatus.state == "local" ? .local : .ready
    }

    /// User-facing explanation for why Run is unavailable.
    public var runUnavailableExplanation: String {
        let trimmed = runUnavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        return "Select an executable project to build and run this target."
    }

    public var effectiveBottomPanelHeight: CGFloat {
        bottomPanelVisible ? bottomPanelHeight : 0
    }

    public var editorHeight: CGFloat {
        Self.editorAndPanelHeight - effectiveBottomPanelHeight
    }

    // MARK: - Workspace configuration

    /// Loads the trees and documents for a workspace. Does not inject sample
    /// content: callers pass their real parsed workspace.
    public func configureWorkspace(
        solutionTree: [WorkspaceTreeNode],
        fileTree: [WorkspaceTreeNode],
        documents: [String: WorkbenchDocument]
    ) {
        self.solutionTree = solutionTree.map { $0.normalizedDepth() }
        self.fileTree = fileTree.map { $0.normalizedDepth() }
        self.documents = documents.mapValues { normalizedForLanguagePlugins($0) }
        resetOutlineCache()
    }

    // MARK: - Sidebar

    func setCompactLayout(_ compact: Bool) {
        if compact, widePanels == nil {
            widePanels = (isSidebarVisible, isInspectorVisible)
            isSidebarVisible = false
            isInspectorVisible = false
        } else if !compact, let widePanels {
            (isSidebarVisible, isInspectorVisible) = widePanels
            self.widePanels = nil
        }
        restoreFocusIfHidden()
    }

    public func toggleSidebar() {
        isSidebarVisible.toggle()
        restoreFocusIfHidden()
    }

    public func setSidebarWidth(_ width: CGFloat) {
        preferredSidebarWidth = min(
            Self.sidebarMaximumWidth,
            max(Self.sidebarMinimumWidth, width)
        )
    }

    // MARK: - Explorer

    public var explorerPrefix = ""
    public var explorerPrefixDate = Date.distantPast
    package typealias ExplorerListing = (nodes: [WorkspaceTreeNode], loaders: [String: @Sendable () throws -> WorkbenchDocument])
    package typealias ExplorerLoader = @Sendable (WorkspaceExplorerMode, WorkspaceTreeNode?) throws -> ExplorerListing
    @ObservationIgnored package var explorerLoader: ExplorerLoader?
    private struct Branch: Hashable {
        let mode: WorkspaceExplorerMode
        let id: String
    }
    @ObservationIgnored private var branchTasks: [Branch: Task<Void, Never>] = [:]
    public var canRefreshExplorer: Bool { explorerLoader != nil }
    public var isExplorerLoading: Bool { !branchTasks.isEmpty }

    public func highlightExplorerNode(_ id: String) {
        selectedNodeIds[explorerMode] = id
    }

    public func setExplorerMode(_ mode: WorkspaceExplorerMode) {
        explorerPrefix = ""
        selectedLeftRailTab = .explorer
        isSidebarVisible = true
        explorerMode = mode
    }

    public func tree(for mode: WorkspaceExplorerMode) -> [WorkspaceTreeNode] {
        switch mode {
        case .solutionView:
            return solutionTree
        case .fileView:
            return fileTree
        }
    }

    public func selectedNodeId(for mode: WorkspaceExplorerMode) -> String? {
        selectedNodeIds[mode]
    }

    /// Returns the tree narrowed by the current filter without mutating the
    /// underlying workspace tree.
    public func filteredTree(for mode: WorkspaceExplorerMode) -> [WorkspaceTreeNode] {
        let nodes = tree(for: mode)
        let query = fileFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return nodes }
        return Self.filterNodes(nodes, query: query)
    }

    /// Flattened rows in display order, respecting expansion and the filter.
    public func visibleTreeNodes(for mode: WorkspaceExplorerMode) -> [WorkspaceTreeNode] {
        let nodes = filteredTree(for: mode)
        let filtering = !fileFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var result: [WorkspaceTreeNode] = []

        func walk(_ current: [WorkspaceTreeNode]) {
            for node in current {
                result.append(node)
                if filtering || node.isExpanded {
                    walk(node.children)
                }
            }
        }

        walk(nodes)
        return result
    }

    public func selectNode(_ nodeId: String, in mode: WorkspaceExplorerMode? = nil) {
        let targetMode = mode ?? explorerMode
        guard let node = Self.findNode(nodeId, in: tree(for: targetMode)) else { return }
        selectedNodeIds[targetMode] = nodeId
        if let documentId = node.documentId {
            openDocument(documentId)
        }
    }

    public func toggleNodeExpansion(_ nodeId: String, in mode: WorkspaceExplorerMode? = nil) {
        let targetMode = mode ?? explorerMode
        guard let node = Self.findNode(nodeId, in: tree(for: targetMode)) else { return }
        setNodeExpanded(!node.isExpanded, nodeId: nodeId, in: targetMode)
    }

    public func setNodeExpanded(_ expanded: Bool, nodeId: String, in mode: WorkspaceExplorerMode? = nil) {
        let mode = mode ?? explorerMode
        guard let node = Self.findNode(nodeId, in: tree(for: mode)) else { return }
        if !expanded, let selected = selectedNodeIds[mode], Self.findNode(selected, in: node.children) != nil {
            selectedNodeIds[mode] = nodeId
        }
        let needsLoad = expanded && node.branchURL != nil && node.children.isEmpty && explorerLoader != nil
        setTree(Self.updateNode(in: tree(for: mode), id: nodeId) {
            var copy = $0
            copy.isExpanded = expanded
            if needsLoad { copy.badge = "Loading…" }
            return copy
        }, for: mode)
        if needsLoad { loadBranch(node, mode: mode) }
    }

    public func refreshExplorer() {
        let mode = explorerMode
        guard canRefreshExplorer else { return }
        for key in branchTasks.keys.filter({ $0.mode == mode }) {
            branchTasks.removeValue(forKey: key)?.cancel()
        }
        loadBranch(nil, mode: mode)
    }

    // Resolve membership without expanding unrelated projects or moving selection.
    func loadForReveal(_ node: WorkspaceTreeNode, mode: WorkspaceExplorerMode) async {
        loadBranch(node, mode: mode)
        await branchTasks[Branch(mode: mode, id: node.id)]?.value
    }

    private func loadBranch(_ node: WorkspaceTreeNode?, mode: WorkspaceExplorerMode) {
        guard let loader = explorerLoader else { return }
        let key = Branch(mode: mode, id: node?.id ?? "")
        guard branchTasks[key] == nil else { return }
        let previous = node == nil ? tree(for: mode) : []
        branchTasks[key] = Task { [weak self] in
            defer { if !Task.isCancelled { self?.branchTasks[key] = nil } }
            do {
                let listing = try await Self.reload(loader, mode: mode, parent: node, previous: previous)
                guard !Task.isCancelled, let self else { return }
                self.documentLoaders.merge(listing.loaders) { _, new in new }
                if let node {
                    self.setTree(Self.updateNode(in: self.tree(for: mode), id: node.id) {
                        var copy = $0
                        copy.children = listing.nodes
                        copy.badge = nil
                        return copy
                    }, for: mode)
                } else {
                    if let id = self.selectedNodeIds[mode] {
                        let path = Self.ancestry(id, in: previous)
                        self.selectedNodeIds[mode] = path.first { Self.findNode($0, in: listing.nodes) != nil }
                    }
                    self.setTree(listing.nodes, for: mode)
                    // Retain pending file loaders shared by either explorer mode.
                    var live = Set<String>()
                    func collect(_ nodes: [WorkspaceTreeNode]) {
                        for row in nodes {
                            if let id = row.documentId { live.insert(id) }
                            if !row.children.isEmpty { collect(row.children) }
                        }
                    }
                    collect(self.solutionTree)
                    collect(self.fileTree)
                    self.documentLoaders = self.documentLoaders.filter { live.contains($0.key) }
                }
            } catch {
                guard !Task.isCancelled, let self, let id = node?.id ?? self.tree(for: mode).first?.id else { return }
                self.setTree(Self.updateNode(in: self.tree(for: mode), id: id) {
                    var copy = $0
                    copy.badge = "Unavailable"
                    return copy
                }, for: mode)
            }
        }
    }

    private static func ancestry(_ id: String, in nodes: [WorkspaceTreeNode]) -> [String] {
        for node in nodes {
            if node.id == id { return [id] }
            let path = ancestry(id, in: node.children)
            if !path.isEmpty { return path + [node.id] }
        }
        return []
    }

    nonisolated private static func reload(_ loader: ExplorerLoader, mode: WorkspaceExplorerMode,
                                           parent: WorkspaceTreeNode?, previous: [WorkspaceTreeNode]) async throws -> ExplorerListing {
        var listing = try loader(mode, parent)
        guard !previous.isEmpty else { return listing }
        func restore(_ nodes: inout [WorkspaceTreeNode], from old: [WorkspaceTreeNode]) throws {
            let prior = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for i in nodes.indices {
                try Task.checkCancellation()
                guard let saved = prior[nodes[i].id] else { continue }
                nodes[i].isExpanded = saved.isExpanded
                if saved.isExpanded && nodes[i].branchURL != nil {
                    do {
                        let children = try loader(mode, nodes[i])
                        nodes[i].children = children.nodes
                        listing.loaders.merge(children.loaders) { _, new in new }
                    } catch { nodes[i].badge = "Unavailable" }
                }
                try restore(&nodes[i].children, from: saved.children)
            }
        }
        var nodes = listing.nodes
        try restore(&nodes, from: previous)
        return (nodes, listing.loaders)
    }

    public func isNodeExpanded(
        _ nodeId: String,
        in mode: WorkspaceExplorerMode? = nil
    ) -> Bool {
        let targetMode = mode ?? explorerMode
        return Self.findNode(nodeId, in: tree(for: targetMode))?.isExpanded ?? false
    }

    private func setTree(_ nodes: [WorkspaceTreeNode], for mode: WorkspaceExplorerMode) {
        switch mode {
        case .solutionView:
            solutionTree = nodes
        case .fileView:
            fileTree = nodes
        }
    }

    // MARK: - Documents and tabs

    @ObservationIgnored package var issueFileLoader: (@Sendable (URL, String) throws -> WorkbenchDocument)?
    @ObservationIgnored package var onDocumentReadFailure: ((String, Error) -> Void)?
    @ObservationIgnored private var sessions: [String: DocumentEditorSession] = [:]

    func editorSession(for id: String) -> DocumentEditorSession {
        if let existing = sessions[id] { return existing }
        let session = DocumentEditorSession()
        session.textView.onSessionTextChange = { [weak self, weak session] text in
            guard let self, let session, let documentID = session.boundDocumentId else { return }
            self.editDocument(documentID, text: text)
        }
        sessions[id] = session
        return session
    }

    public func editDocument(_ id: String, text: String) {
        guard let existing = documents[id] else { return }
        guard existing.editableText?.utf8.elementsEqual(text.utf8) != true else { return }
        let dirty = existing.baseline.map { !text.utf8.elementsEqual($0.text.utf8) } ?? true
        let changed = existing.isDirty != dirty
        documents[id]?.editableText = text
        if changed { markDocumentDirty(dirty, for: id) }
        documents[id]?.recoveryRevision = existing.recoveryRevision + 1
        invalidateOutline(for: id)
        if let updated = documents[id] {
            languageWorkspace?.sync(updated)
            draftAutosaver?.documentEdited(updated)
            projectXML.documentChanged(updated)
            companionDiagnostics.documentChanged(updated)
            spellingDiagnostics.documentChanged(updated)
            let path = updated.fileURL?.path
            if let path {
                referencesController.documentEdited(path: path, revision: updated.recoveryRevision)
            }
            let version = path.flatMap { languageWorkspace?.version(for: $0) } ?? updated.recoveryRevision
            if effectiveLanguage(for: updated) == .csharp {
                testExplorerController.documentDidChange(
                    path: path,
                    text: text,
                    version: version
                )
            }
            guard activeDocumentId == id, effectiveLanguage(for: updated) == .csharp,
                  isLanguagePluginEnabled(.csharp) else { return }
            codeLensController.documentDidChange(
                documentId: id,
                path: path,
                text: text,
                version: version
            )
        }
    }

    private func notifyTestExplorerDocumentOpened(_ document: WorkbenchDocument) {
        let path = document.fileURL?.path
        let text = DocumentEditorText.resolvedText(for: document).text
        let version = path.flatMap { languageWorkspace?.version(for: $0) }
            ?? document.recoveryRevision
        testExplorerController.documentDidOpen(path: path, text: text, version: version)
    }

    // MARK: - Atomic review apply (#79)

    /// Applies a validated multi-document review proposal to workbench buffers
    /// without writing any file to disk.
    ///
    /// Every destination, revision, buffer/disk text, and live editor is
    /// validated before the first mutation, so a stale or conflicting change
    /// rejects the whole proposal. Open buffers keep their accepted text
    /// unsaved; files that are not open yet are opened as dirty background tabs
    /// from their current disk contents. Each affected document records the
    /// change as one undoable edit in its own editor session, and the active
    /// document, focused region, and first responder are preserved.
    func applyReview(_ changes: [EditorReviewChange], diskFiles: [URL: DocumentFile] = [:]) throws {
        guard !changes.isEmpty else { return }

        // Phase 1: resolve and validate every destination without mutating state.
        let openIDs = Set(openDocumentIds)
        var byURL: [URL: WorkbenchDocument] = [:]
        for document in documents.values {
            guard let url = document.fileURL else { continue }
            let key = Self.reviewCanonicalURL(forFileURL: url)
            if byURL[key] == nil || openIDs.contains(document.id) { byURL[key] = document }
        }
        var seenPaths = Set<String>()
        var targets: [EditorReviewTarget] = []
        for change in changes {
            guard let url = Self.reviewCanonicalURL(forURI: change.uri) else {
                throw EditorReviewError.invalidURI(uri: change.uri)
            }
            guard seenPaths.insert(url.path).inserted else {
                throw EditorReviewError.duplicateDocument(uri: change.uri)
            }
            if let open = byURL[url], openIDs.contains(open.id) {
                guard let text = open.editableText else {
                    throw EditorReviewError.notEditable(uri: change.uri)
                }
                let currentVersion = reviewVersion(for: open)
                guard currentVersion == change.version else {
                    throw EditorReviewError.staleVersion(
                        uri: change.uri,
                        proposed: change.version,
                        current: currentVersion
                    )
                }
                guard text.utf8.elementsEqual(change.before.utf8) else {
                    throw EditorReviewError.contentChanged(uri: change.uri)
                }
                let isNoOp = change.before.utf8.elementsEqual(change.after.utf8)
                if !isNoOp, let live = sessions[open.id], live.boundDocumentId == open.id {
                    guard !live.textView.hasMarkedText() else {
                        throw EditorReviewError.editorBusy(uri: change.uri)
                    }
                    guard live.textView.isEditable, live.isEditable else {
                        throw EditorReviewError.notEditable(uri: change.uri)
                    }
                    guard live.textView.string.utf8.elementsEqual(change.before.utf8) else {
                        throw EditorReviewError.contentChanged(uri: change.uri)
                    }
                }
                targets.append(.open(EditorReviewOpenTarget(
                    uri: change.uri,
                    documentID: open.id,
                    change: change,
                    isNoOp: isNoOp
                )))
            } else {
                // Disk-only destinations are bound to version 0 by the reviewer.
                guard change.version == 0 else {
                    throw EditorReviewError.staleVersion(
                        uri: change.uri,
                        proposed: change.version,
                        current: 0
                    )
                }
                let file: DocumentFile
                do {
                    file = try diskFiles[url] ?? DocumentFile.read(url)
                } catch {
                    throw EditorReviewError.documentUnavailable(uri: change.uri)
                }
                guard file.text.utf8.elementsEqual(change.before.utf8) else {
                    throw EditorReviewError.contentChanged(uri: change.uri)
                }
                targets.append(.disk(EditorReviewDiskTarget(
                    uri: change.uri,
                    canonicalURL: url,
                    change: change,
                    isNoOp: change.before.utf8.elementsEqual(change.after.utf8),
                    file: file,
                    existing: byURL[url]
                )))
            }
        }

        // Phase 2: preflight already-bound sessions before binding or changing
        // any session or document.
        var boundEdits: [String: EditorReviewTextViewEdit] = [:]
        for target in targets {
            guard case let .open(open) = target, !open.isNoOp,
                  let live = sessions[open.documentID],
                  live.boundDocumentId == open.documentID else { continue }
            guard let edit = live.reviewEdit(
                from: open.change.before,
                to: open.change.after
            ) else {
                throw EditorReviewError.contentChanged(uri: open.uri)
            }
            guard live.preflightReviewEdit(edit) else {
                throw EditorReviewError.editRejected(uri: open.uri)
            }
            boundEdits[open.documentID] = edit
        }

        // Phase 3: prepare sessions for documents that are not yet mounted and
        // for newly opened disk documents.
        var plans: [EditorReviewSessionPlan] = []
        var newDocuments: [WorkbenchDocument] = []
        for target in targets {
            switch target {
            case let .open(open):
                guard !open.isNoOp else { continue }
                if let edit = boundEdits[open.documentID],
                   let live = sessions[open.documentID] {
                    plans.append(EditorReviewSessionPlan(
                        documentID: open.documentID,
                        session: live,
                        edit: edit
                    ))
                    continue
                }
                let document = documents[open.documentID]
                let live = editorSession(for: open.documentID)
                let beforeLength = open.change.before.utf16.count
                let selection = document?.selection.map {
                    $0.clamped(toUTF16Length: beforeLength).range
                } ?? document.map {
                    DocumentEditorText.utf16Selection(
                        line: $0.cursorLine,
                        column: $0.cursorColumn,
                        in: open.change.before
                    )
                }
                live.bindForReview(
                    documentId: open.documentID,
                    text: open.change.before,
                    lineEnding: document?.lineEnding ?? "LF",
                    selection: selection,
                    language: document.map { effectiveLanguage(for: $0) } ?? .plainText,
                    zoomPercent: editorZoomPercent
                )
                guard let edit = live.reviewEdit(
                    from: open.change.before,
                    to: open.change.after
                ), live.preflightReviewEdit(edit) else {
                    throw EditorReviewError.editRejected(uri: open.uri)
                }
                plans.append(EditorReviewSessionPlan(
                    documentID: open.documentID,
                    session: live,
                    edit: edit
                ))
            case let .disk(disk):
                guard !disk.isNoOp else { continue }
                let document = makeReviewedDocument(for: disk)
                newDocuments.append(document)
                let live = editorSession(for: document.id)
                live.bindForReview(
                    documentId: document.id,
                    text: disk.change.before,
                    lineEnding: document.lineEnding,
                    selection: nil,
                    language: effectiveLanguage(for: document),
                    zoomPercent: editorZoomPercent
                )
                guard let edit = live.reviewEdit(
                    from: disk.change.before,
                    to: disk.change.after
                ), live.preflightReviewEdit(edit) else {
                    throw EditorReviewError.editRejected(uri: disk.uri)
                }
                plans.append(EditorReviewSessionPlan(
                    documentID: document.id,
                    session: live,
                    edit: edit
                ))
            }
        }

        // Phase 4: commit model state, then apply each preflight-approved text
        // edit as a single undoable action in its own document session.
        var changed = false
        var reviewedDocuments: [WorkbenchDocument] = []
        for target in targets {
            guard case let .open(open) = target, !open.isNoOp,
                  var document = documents[open.documentID] else { continue }
            let after = open.change.after
            let dirty = document.baseline.map {
                !after.utf8.elementsEqual($0.text.utf8)
            } ?? true
            document.editableText = after
            document.isDirty = dirty
            document.recoveryRevision = document.recoveryRevision + 1
            documents[open.documentID] = document
            invalidateOutline(for: open.documentID)
            languageWorkspace?.sync(document)
            draftAutosaver?.documentEdited(document)
            projectXML.documentChanged(document)
            companionDiagnostics.documentChanged(document)
            spellingDiagnostics.documentChanged(document)
            reviewedDocuments.append(document)
            changed = true
        }
        for document in newDocuments {
            documents[document.id] = document
            if !openDocumentIds.contains(document.id) {
                openDocumentIds.append(document.id)
            }
            invalidateOutline(for: document.id)
            draftAutosaver?.documentEdited(document)
            projectXML.documentChanged(document)
            companionDiagnostics.documentChanged(document)
            spellingDiagnostics.documentChanged(document)
            reviewedDocuments.append(document)
            changed = true
        }
        if activeDocumentId == nil, let first = newDocuments.first {
            activeDocumentId = first.id
        }
        for plan in plans {
            _ = plan.session.applyReviewEdit(plan.edit, preflighted: true)
        }
        for document in reviewedDocuments {
            guard let updated = documents[document.id] else { continue }
            let path = updated.fileURL?.path
            let text = DocumentEditorText.resolvedText(for: updated).text
            let version = path.flatMap { languageWorkspace?.version(for: $0) }
                ?? updated.recoveryRevision
            if effectiveLanguage(for: updated) == .csharp {
                testExplorerController.documentDidChange(
                    path: path,
                    text: text,
                    version: version
                )
                if activeDocumentId == updated.id, isLanguagePluginEnabled(.csharp) {
                    codeLensController.documentDidChange(
                        documentId: updated.id,
                        path: path,
                        text: text,
                        version: version
                    )
                }
            }
        }
        if changed {
            syncDocumentDerivedState()
            notifySessionStateChange()
        }
    }

    private func reviewVersion(for document: WorkbenchDocument) -> Int64 {
        let language = effectiveLanguage(for: document)
        if let path = document.fileURL?.path,
           let wireVersion = languageWorkspace?.version(for: path, language: language) {
            return Int64(wireVersion)
        }
        return Int64(document.recoveryRevision)
    }

    nonisolated static func reviewCanonicalURL(forURI uri: String) -> URL? {
        guard let url = URL(string: uri), url.isFileURL, url.path.hasPrefix("/"),
              url.host?.isEmpty != false || url.host?.lowercased() == "localhost" else { return nil }
        return reviewCanonicalURL(forFileURL: url)
    }

    nonisolated private static func reviewCanonicalURL(forFileURL url: URL) -> URL {
        URL(fileURLWithPath: url.path).standardizedFileURL.resolvingSymlinksInPath()
    }

    /// The path bar for a file that no explorer node has described, such as one
    /// in a folder that has not been expanded yet (#1133).
    func fileBreadcrumbs(for url: URL) -> [BreadcrumbSegment] {
        let path = DiagnosticTargetIdentity.canonicalPath(url.path)
        let relative = explorerRevealWorkspaceDirectory.flatMap { root -> String? in
            let prefix = DiagnosticTargetIdentity.canonicalPath(root) + "/"
            return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
        }
        let parent = url.deletingLastPathComponent().lastPathComponent
        return Self.fileBreadcrumbs(
            for: url,
            title: relative == nil || workspaceTitle.isEmpty ? parent : workspaceTitle,
            folders: relative?.split(separator: "/").dropLast().map(String.init) ?? [],
            baseID: "file-\(path)")
    }

    private static func fileBreadcrumbs(
        for url: URL, title: String, folders: [String], baseID: String
    ) -> [BreadcrumbSegment] {
        var segments = [BreadcrumbSegment(id: "\(baseID)-project", icon: .project, title: title)]
        for (index, folder) in folders.enumerated() {
            segments.append(BreadcrumbSegment(id: "\(baseID)-folder-\(index)", icon: .folder, title: folder))
        }
        segments.append(BreadcrumbSegment(
            id: "\(baseID)-file",
            icon: url.pathExtension.lowercased() == "json" ? .braces : .fileCode,
            title: url.lastPathComponent,
            isCurrent: true))
        return segments
    }

    private func makeReviewedDocument(for target: EditorReviewDiskTarget) -> WorkbenchDocument {
        let url = target.canonicalURL
        let file = target.file
        let existing = target.existing
        let fileName = url.lastPathComponent
        let iconKind = existing?.iconKind ?? Self.reviewIconKind(for: url)
        let relative = explorerRevealWorkspaceDirectory.flatMap { root -> String? in
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : nil
        }
        // Project members use absolute IDs. Folder entries use workspace-relative IDs.
        let candidate = documentLoaders[url.path] != nil ? url.path : relative.map { "file." + $0 } ?? url.path
        let id = existing?.id ?? (documents[candidate] == nil ? candidate : "review." + url.path)
        let folders = relative.map {
            $0.split(separator: "/").dropLast().map(String.init)
        } ?? []
        let breadcrumbs: [BreadcrumbSegment]
        if let existing, !existing.breadcrumbs.isEmpty {
            breadcrumbs = existing.breadcrumbs
        } else {
            let title = workspaceTitle.isEmpty
                ? url.deletingLastPathComponent().lastPathComponent
                : workspaceTitle
            breadcrumbs = Self.fileBreadcrumbs(
                for: url, title: title, folders: folders, baseID: "review-\(url.path)")
        }
        let resolvedLanguage = DocumentLanguage(fileName: fileName, iconKind: iconKind)
        let effective = effectiveLanguage(for: resolvedLanguage)
        let limit = SourceSyntaxTokenizer.maximumDocumentByteCount
        let after = target.change.after
        let codeLines = after.utf8.count <= limit && file.data.count <= limit
            ? SourceSyntaxTokenizer.tokenize(text: after, documentLanguage: effective)
            : []
        var document = WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: iconKind,
            breadcrumbs: breadcrumbs,
            codeLines: codeLines,
            encoding: file.encodingLabel,
            lineEnding: file.lineEndingLabel,
            language: resolvedLanguage.displayName,
            isDirty: !after.utf8.elementsEqual(file.text.utf8),
            recoveryRevision: 1
        )
        document.tokenizedLanguage = effective
        document.fileURL = url
        document.baseline = file
        document.editableText = after
        return document
    }

    private static func reviewIconKind(for url: URL) -> WorkspaceTreeIconKind {
        switch url.pathExtension.lowercased() {
        case "cs", "csx": return .csharp
        case "json": return .braces
        case "sln", "slnx": return .solution
        case "csproj", "fsproj", "vbproj", "props", "targets": return .fileCog
        case "md", "markdown", "txt", "yml", "yaml", "toml": return .fileText
        default: return .fileCode
        }
    }

    // MARK: - Document outline (#54)

    /// Monotonic revision of a document's source text, used to discard stale
    /// outline derivations.
    public func outlineRevision(for documentId: String) -> Int {
        outlineRevisions[documentId] ?? 0
    }

    /// Returns the nested outline for the active (or given) document. The
    /// source is read from the current document text, including unsaved edits;
    /// results are cached per text revision.
    public func outline(for documentId: String? = nil) -> DocumentOutline {
        let targetId = documentId ?? activeDocumentId
        guard let targetId, let document = documents[targetId] else { return .empty }
        let revision = outlineRevisions[targetId] ?? 0
        if let cached = cachedOutlines[targetId],
           cached.revision == revision,
           cached.recoveryRevision == document.recoveryRevision {
            return cached.outline
        }
        let derived: DocumentOutline
        if let outlineDeriver {
            derived = outlineDeriver(document)
        } else {
            derived = DocumentOutline.derive(
                from: document,
                language: effectiveLanguage(for: document)
            )
        }
        // If the document changed while deriving, discard entries that no
        // longer belong to its current revision and derive the current state.
        guard (outlineRevisions[targetId] ?? 0) == revision,
              documents[targetId]?.recoveryID == document.recoveryID else {
            return outline(for: targetId)
        }
        cachedOutlines[targetId] = CachedDocumentOutline(
            revision: revision,
            recoveryRevision: document.recoveryRevision,
            outline: derived
        )
        return derived
    }

    func outlineBreadcrumbDocument(_ document: WorkbenchDocument) -> WorkbenchDocument {
        var result = document
        result.breadcrumbs = Array(document.breadcrumbs.prefix { $0.icon != .symbol && $0.icon != .method })
        if !result.breadcrumbs.contains(where: { $0.icon == .fileCode }) {
            result.breadcrumbs.append(.init(id: document.id, icon: .fileCode, title: document.fileName))
        }
        for entry in outline(for: document.id).path(at: document.cursorLine, column: document.cursorColumn) where entry.kind != .namespace {
            result.breadcrumbs.append(.init(id: entry.id, icon: entry.kind.breadcrumbIcon, title: entry.breadcrumbTitle))
        }
        return result
    }

    /// Moves the editor caret to an outline entry's declaration and returns
    /// focus to the editor.
    public func selectOutlineEntry(_ entry: DocumentOutlineEntry, for documentId: String? = nil) {
        let targetId = documentId ?? activeDocumentId
        guard let targetId, documents[targetId] != nil else { return }
        updateCursor(line: entry.line, column: entry.column, for: targetId)
        returnFocusToEditor()
    }

    private func invalidateOutline(for documentId: String) {
        outlineRevisions[documentId, default: 0] += 1
        cachedOutlines.removeValue(forKey: documentId)
    }

    private func resetOutlineCache() {
        outlineRevisions.removeAll()
        cachedOutlines.removeAll()
    }

    // MARK: - Editor interaction commands (#49–#52)

    /// Returns the bound editor text view for the active editable document,
    /// if one is mounted. Commands are no-ops for read-only documents.
    private func activeEditorTextView() -> NativeDocumentTextView? {
        guard let id = activeDocumentId,
              documents[id]?.editableText != nil,
              let session = sessions[id],
              session.boundDocumentId == id else {
            return nil
        }
        return session.textView
    }

    // #50: Toggle line comments on the current selection.
    public func toggleLineComment() {
        activeEditorTextView()?.toggleLineComment(nil)
    }

    // #51: Move the selected lines up or down.
    public func moveLineUp() {
        activeEditorTextView()?.moveLineUp(nil)
    }

    public func moveLineDown() {
        activeEditorTextView()?.moveLineDown(nil)
    }

    // #52: Duplicate the current line or selected block.
    public func duplicateLine() {
        activeEditorTextView()?.duplicateLine(nil)
    }

    public var canUseEditorEditingCommands: Bool {
        activeDocument?.editableText != nil
    }

    // MARK: - Editor assistance (#67–#69, #71)

    /// Replaces the language-service seam used by completion and Quick Info.
    public func setLspService(_ service: any LspService) {
        lspService = service
        completionController.setService(service)
        quickInfoController.setService(service)
        navigation.serviceDidChange()
    }

    var languageWorkspace: LanguageWorkspace?
    public var hasWorkspaceLsp: Bool { languageWorkspace != nil }
    public var languageStatus = LanguageStatus()

    private final class TypeScriptOwnerReference {
        weak var model: WorkbenchViewModel?
        init(_ model: WorkbenchViewModel) { self.model = model }
    }
    private var typeScriptBorrowedBindings: [String: String] = [:]
    private var typeScriptOwners: [String: TypeScriptOwnerReference] = [:]
    func typeScriptOwner(for id: String) -> WorkbenchViewModel? { typeScriptOwners[id]?.model }
    public var onTypeScriptOwnerPolicyChange: (() -> Void)?

    @ObservationIgnored var typeScriptDocumentPermits: [String: TypeScriptDocumentPermit] = [:]

    public func clearTypeScriptPermit(for id: String, preservingOwner: Bool = false) {
        if !preservingOwner {
            if let bindingID = typeScriptBorrowedBindings.removeValue(forKey: id),
               let owner = typeScriptOwners[id]?.model, owner !== self {
                owner.languageWorkspace?.releaseForeignDemand(bindingID)
            }
            typeScriptOwners.removeValue(forKey: id)
        }
        typeScriptDocumentPermits.removeValue(forKey: id)
        if let document = documents[id] { languageWorkspace?.documentWillChangeLocation(document) }
    }

    func retainTypeScriptBorrowedDemand(for id: String, bindingID: String, owner: WorkbenchViewModel) {
        let old = typeScriptBorrowedBindings.updateValue(bindingID, forKey: id)
        if let old, old != bindingID { owner.languageWorkspace?.releaseForeignDemand(old) }
    }

    public func denyTypeScriptRouting() {
        for id in Array(typeScriptDocumentPermits.keys) { clearTypeScriptPermit(for: id) }
        languageWorkspace?.refresh()
    }

    public func installTypeScriptPermit(_ permit: TypeScriptDocumentPermit?, for expected: WorkbenchDocument, owner: WorkbenchViewModel? = nil) {
        guard let current = documents[expected.id], current.fileURL == expected.fileURL,
              current.recoveryRevision == expected.recoveryRevision,
              current.documentLanguage == expected.documentLanguage else { return }
        typeScriptDocumentPermits[expected.id] = permit
        if let owner { typeScriptOwners[expected.id] = TypeScriptOwnerReference(owner) }
        documents[expected.id] = normalizedForLanguagePlugins(current, force: true)
        languageWorkspace?.typeScriptPermitDidChange()
    }

    public var onTypeScriptDocumentChange: ((WorkbenchDocument) -> Void)?
    public var onTypeScriptDocumentClose: ((String) -> Void)?

    public func configureWorkspaceLsp(workspaceRoot: String, selectedPath: String? = nil) {
        guard !workspaceRoot.isEmpty else { return }
        navigation.reset()
        referencesController.dismiss()
        codeLensController.dismiss()
        languageWorkspace?.stop()
        setLspService(LocalLanguageService())
        languageWorkspace = LanguageWorkspace(model: self, root: workspaceRoot, selectedPath: selectedPath)
        languageWorkspace?.refresh()
    }

    public func retryLanguageService() {
        if languageWorkspace?.retryTypeScriptRevocation() == true { return }
        languageWorkspace?.stop()
        languageWorkspace?.refresh()
    }

    /// Builds the document snapshot sent with LSP completion and hover
    /// requests from the workbench model and live editor text.
    public func lspDocument(for documentId: String, text: String) -> LspDocument {
        let document = documents[documentId]
        let uri = document?.fileURL?.absoluteString ?? "untitled:\(documentId)"
        let language = document.map { effectiveLanguage(for: $0) } ?? .csharp
        let languageId = language.lspLanguageIdentifier
        let version = document?.fileURL.flatMap {
            languageWorkspace?.version(for: $0.path, language: language)
        } ?? document?.recoveryRevision ?? 0
        return LspDocument(
            uri: uri,
            languageId: languageId,
            version: version,
            text: text
        )
    }

    /// Accepts the selected completion in the mounted editable text view as a
    /// single undoable edit. Shared by the popover click path and tests.
    @discardableResult
    public func acceptCompletionInActiveEditor() -> Bool {
        guard let textView = activeEditorTextView() else { return false }
        return completionController.accept(in: textView)
    }

    package func configureDraftAutosaver(_ autosaver: DraftAutosaver) {
        draftAutosaver = autosaver
    }

    package func recoveryDidSave(
        _ snapshot: WorkbenchDocument,
        live: WorkbenchDocument? = nil
    ) async {
        await draftAutosaver?.documentSaved(snapshot, live: live)
    }

    package func recoveryDidSaveSync(
        _ snapshot: WorkbenchDocument,
        live: WorkbenchDocument? = nil
    ) {
        guard let autosaver = draftAutosaver else { return }
        Task { await autosaver.documentSaved(snapshot, live: live) }
    }

    package func recoveryDidDiscard(_ document: WorkbenchDocument) {
        draftAutosaver?.documentDiscarded(document)
    }

    package func recoveryDidDiscardAndWait(_ document: WorkbenchDocument) async {
        await draftAutosaver?.documentDiscardedAndWait(document)
    }

    /// Single resolver for the document's active language (`#47`), honoring an
    /// explicit language override (`#85`).
    private static func resolvedLanguage(for document: WorkbenchDocument) -> String {
        document.documentLanguage.displayName
    }

    package func updateFile(_ document: WorkbenchDocument, reloaded: Bool = false) {
        let previous = documents[document.id]
        // #47: recoveries and Save As can change the document's name; always
        // recompute the active language from the shared resolver.
        var updated = document
        updated.language = Self.resolvedLanguage(for: updated)
        let nameOrLocationChanged = previous?.fileName != updated.fileName
            || previous?.fileURL != updated.fileURL
        updated = normalizedForLanguagePlugins(updated, force: nameOrLocationChanged)
        if let previous, previous.fileURL != updated.fileURL {
            languageWorkspace?.documentWillChangeLocation(previous)
        }
        let fileLocationChanged = documents[document.id]?.fileURL != updated.fileURL
        if reloaded {
            sessions.removeValue(forKey: document.id)
            if !fileLocationChanged { languageWorkspace?.sync(updated, force: true) }
        }
        documents[document.id] = updated
        invalidateOutline(for: document.id)
        projectXML.documentChanged(updated, replacing: previous)
        companionDiagnostics.documentChanged(updated, replacing: previous)
        spellingDiagnostics.documentChanged(updated, replacing: previous)
        notifyTestExplorerDocumentOpened(updated)
        syncDocumentDerivedState()
        if fileLocationChanged { notifySessionStateChange() }
    }

    package func presentDocument(_ input: WorkbenchDocument) {
        if let url = input.fileURL, let existing = openDocuments.first(where: { $0.fileURL == url }) {
            activateDocument(existing.id)
            completePendingIssueNavigation(for: documents[existing.id] ?? existing)
        } else {
            var document = input
            // #47: derive the language on open regardless of what a loader
            // supplied, including extension case and unknown formats.
            document.language = Self.resolvedLanguage(for: document)
            document = normalizedForLanguagePlugins(document)
            if documents[input.id] != nil {
                document.id = UUID().uuidString
                document.recoveryID = UUID().uuidString
                document.recoveryRevision = 0
            }
            documents[document.id] = document
            invalidateOutline(for: document.id)
            showDocument(document.id)
            projectXML.documentChanged(document)
            companionDiagnostics.documentChanged(document)
            spellingDiagnostics.documentChanged(document)
            completePendingIssueNavigation(for: document)
        }
        returnFocusToEditor()
    }

    public func openDocument(_ documentId: String) {
        pendingIssueNavigation = nil
        openDocument(documentId, loader: documentLoaders[documentId])
    }

    private func openDocument(_ documentId: String, loader: (@Sendable () throws -> WorkbenchDocument)?) {
        pendingDocumentLoad?.cancel()
        pendingDocumentLoad = nil
        if let load = loader {
            let navigationID = pendingIssueNavigation?.issueId
            if let existing = openDocuments.first(where: { $0.fileURL?.path == documentId }) {
                activateDocument(existing.id)
                completePendingIssueNavigation(for: existing)
                return
            }
            if loadsDocumentsInBackground {
                pendingDocumentLoad = Task { [weak self] in
                    let result = await Task.detached(priority: .userInitiated, operation: load).result
                    guard let self, !Task.isCancelled else { return }
                    self.pendingDocumentLoad = nil
                    if let navigationID, self.pendingIssueNavigation?.issueId != navigationID { return }
                    switch result {
                    case let .success(document): self.presentDocument(document)
                    case let .failure(error):
                        self.documentLoadFailed(documentId, error: error)
                    }
                }
            } else {
                do { presentDocument(try load()) }
                catch {
                    documentLoadFailed(documentId, error: error)
                }
            }
            return
        }
        if documents[documentId] == nil {
            documents[documentId] = Self.makePlaceholderDocument(id: documentId)
            invalidateOutline(for: documentId)
        }
        showDocument(documentId)
    }

    private func showDocument(_ documentId: String) {
        if !openDocumentIds.contains(documentId) {
            openDocumentIds.append(documentId)
        }
        activeDocumentId = documentId
        if let document = documents[documentId] {
            companionDiagnostics.documentChanged(document)
            spellingDiagnostics.documentChanged(document)
            notifyTestExplorerDocumentOpened(document)
        }
        navigation.activeDocumentDidChange(to: documentId, in: self)
        syncDocumentDerivedState()
        notifySessionStateChange()
    }

    public func cycleDocument(backwards: Bool) {
        guard openDocumentIds.count > 1, let activeDocumentId,
              let index = openDocumentIds.firstIndex(of: activeDocumentId) else { return }
        let count = openDocumentIds.count
        activateDocument(openDocumentIds[(index + (backwards ? count - 1 : 1)) % count])
        returnFocusToEditor()
    }

    public func activateDocument(_ documentId: String) {
        guard openDocumentIds.contains(documentId) else { return }
        pendingDocumentLoad?.cancel()
        pendingDocumentLoad = nil
        activeDocumentId = documentId
        if let document = documents[documentId] {
            notifyTestExplorerDocumentOpened(document)
        }
        navigation.activeDocumentDidChange(to: documentId, in: self)
        syncDocumentDerivedState()
        notifySessionStateChange()
    }

    public func closeTab(_ documentId: String) {
        guard let index = openDocumentIds.firstIndex(of: documentId) else { return }
        onTypeScriptDocumentClose?(documentId)
        let closingDocument = documents[documentId]
        projectXML.documentClosed(documentId, document: closingDocument)
        companionDiagnostics.documentClosed(documentId, document: closingDocument)
        spellingDiagnostics.documentClosed(documentId, document: closingDocument)
        openDocumentIds.remove(at: index)
        sessions.removeValue(forKey: documentId)
        if documents[documentId]?.editableText != nil { documents.removeValue(forKey: documentId) }
        invalidateOutline(for: documentId)

        if activeDocumentId == documentId {
            if openDocumentIds.isEmpty {
                activeDocumentId = nil
            } else {
                let nextIndex = min(index, openDocumentIds.count - 1)
                activeDocumentId = openDocumentIds[nextIndex]
            }
        }

        if openDocumentIds.isEmpty {
            activeDocumentId = nil
            bottomPanelVisible = false
            restoreFocusIfHidden()
            codeLensController.dismiss()
        }
        navigation.activeDocumentDidChange(to: activeDocumentId, in: self)
        syncDocumentDerivedState()
        notifySessionStateChange()
    }

    /// Requests closing a tab, intercepting dirty documents with a window-owned
    /// `Save before closing` transition while closing clean documents immediately.
    public func requestCloseTab(_ documentId: String) {
        guard openDocumentIds.contains(documentId) else { return }
        requestCloseTabInternal(documentId, isQueued: false)
    }

    private func requestCloseTabInternal(_ documentId: String, isQueued: Bool) {
        guard openDocumentIds.contains(documentId) else { return }
        if let document = documents[documentId], document.isDirty {
            if !isQueued && pendingTransition != nil {
                if !pendingCloseQueue.contains(documentId) {
                    pendingCloseQueue.append(documentId)
                }
                return
            }
            pendingCloseActiveDocumentName = documentId == activeDocumentId
                ? nil
                : activeDocument?.fileName
            pendingTransition = .saveBeforeClosing(
                documentId: document.id,
                documentName: document.fileName
            )
            return
        }
        closeTab(documentId)
    }

    private func presentNextQueuedCloseIfNeeded() {
        while let next = pendingCloseQueue.first {
            pendingCloseQueue.removeFirst()
            guard openDocumentIds.contains(next) else { continue }
            if let document = documents[next], document.isDirty {
                pendingCloseActiveDocumentName = next == activeDocumentId
                    ? nil
                    : activeDocument?.fileName
                pendingTransition = .saveBeforeClosing(
                    documentId: document.id,
                    documentName: document.fileName
                )
                return
            }
            closeTab(next)
        }
    }

    public func markDocumentDirty(_ isDirty: Bool, for documentId: String? = nil) {
        guard let targetId = documentId ?? activeDocumentId,
              var document = documents[targetId] else { return }
        document.isDirty = isDirty
        documents[targetId] = document
        syncDocumentDerivedState()
    }

    /// Confirms Save in the `Save before closing` transition: clears dirty flag,
    /// records the save, dismisses the dialog, and closes the tab.
    public func confirmSaveAndCloseTab() {
        guard case let .saveBeforeClosing(documentId, _) = pendingTransition else { return }
        if let closing = documents[documentId] {
            recoveryDidDiscard(closing)
        }
        if var doc = documents[documentId] {
            doc.isDirty = false
            documents[documentId] = doc
        }
        savedDocumentIds.insert(documentId)
        pendingTransition = nil
        pendingCloseActiveDocumentName = nil
        closeTab(documentId)
        presentNextQueuedCloseIfNeeded()
    }

    /// Confirms Don't Save in the `Save before closing` transition: discards
    /// pending edits, dismisses the dialog, and closes the tab.
    public func confirmDontSaveAndCloseTab() {
        guard case let .saveBeforeClosing(documentId, _) = pendingTransition else { return }
        if let closing = documents[documentId] {
            recoveryDidDiscard(closing)
        }
        if var doc = documents[documentId] {
            doc.isDirty = false
            documents[documentId] = doc
        }
        pendingTransition = nil
        pendingCloseActiveDocumentName = nil
        closeTab(documentId)
        presentNextQueuedCloseIfNeeded()
    }

    /// Dismisses an active document-level transition without altering tabs or edits.
    public func cancelPendingTransition() {
        pendingTransition = nil
        pendingCloseActiveDocumentName = nil
        pendingCloseQueue.removeAll()
    }

    /// Presents the `Recover unsaved edits` window-owned dialog for a document.
    public func presentRecoverEdits(
        documentId: String,
        documentName: String? = nil,
        timestamp: String = "10:42 AM"
    ) {
        let resolvedName = documentName ?? documents[documentId]?.fileName ?? documentId
        pendingTransition = .recoverUnsavedEdits(
            documentId: documentId,
            documentName: resolvedName,
            timestamp: timestamp
        )
    }

    /// Opens recovered edits in a separate copy tab so the saved file on disk
    /// is never overwritten until the user explicitly chooses to replace it.
    @discardableResult
    public func reviewRecoveredCopy() -> String? {
        guard case let .recoverUnsavedEdits(documentId, documentName, _) = pendingTransition else {
            return nil
        }
        let copyId = "\(documentId).recovered"
        let baseName = (documentName as NSString).deletingPathExtension
        let ext = (documentName as NSString).pathExtension
        let copyName = ext.isEmpty
            ? "\(baseName) (Recovered)"
            : "\(baseName) (Recovered).\(ext)"

        let source = documents[documentId]
        var copyDoc = WorkbenchDocument(
            id: copyId,
            fileName: copyName,
            iconKind: source?.iconKind ?? .csharp,
            breadcrumbs: source?.breadcrumbs ?? [],
            codeLines: source?.codeLines ?? [],
            codeLensLines: source?.codeLensLines ?? [],
            cursorLine: source?.cursorLine ?? 1,
            cursorColumn: source?.cursorColumn ?? 1,
            encoding: source?.encoding ?? "UTF-8",
            lineEnding: source?.lineEnding ?? "LF",
            // #47: the recovered copy's language is resolved from its name.
            language: nil,
            sdkLabel: source?.sdkLabel ?? "",
            isDirty: true,
            isPinned: false
        )
        copyDoc = normalizedForLanguagePlugins(copyDoc)
        documents[copyId] = copyDoc
        invalidateOutline(for: copyId)
        pendingTransition = nil
        openDocument(copyId)
        return copyId
    }

    /// Defers interrupted-edit recovery without altering the saved file.
    public func deferRecoverEdits() {
        guard case .recoverUnsavedEdits = pendingTransition else { return }
        pendingTransition = nil
    }

    /// Discards interrupted edits and dismisses the recovery dialog.
    public func discardRecoveredEdits() {
        guard case let .recoverUnsavedEdits(documentId, _, _) = pendingTransition else { return }
        if let document = documents[documentId] {
            recoveryDidDiscard(document)
        }
        discardedRecoveryDocumentIds.insert(documentId)
        pendingTransition = nil
    }

    // MARK: - Inspector, Chooser & Overflow (Domains 12–13)

    func selectInspector(_ tab: ToolRailTab) {
        if isInspectorVisible && selectedRightRailTab == tab {
            toggleInspector()
        } else {
            selectedRightRailTab = tab
            isInspectorVisible = true
            if tab == .properties { syncPropertiesInspector() }
        }
    }

    public func toggleInspector() {
        isInspectorVisible.toggle()
        if isInspectorVisible {
            syncPropertiesInspector()
        }
        restoreFocusIfHidden()
    }

    public func setInspectorWidth(_ width: CGFloat) {
        propertiesModel.setInspectorWidth(width)
    }

    public func toggleDocumentChooser() {
        isDocumentChooserOpen.toggle()
        if isDocumentChooserOpen {
            syncDocumentChooser()
        }
    }

    public func dismissDocumentChooser() {
        isDocumentChooserOpen = false
    }

    public func toggleOverflowMenu() {
        isOverflowMenuOpen.toggle()
    }

    public func dismissOverflowMenu() {
        isOverflowMenuOpen = false
    }

    public func syncDocumentDerivedState() {
        languageWorkspace?.refresh()
        syncDocumentChooser()
        syncPropertiesInspector()
    }

    public func syncDocumentChooser() {
        let items = openDocuments.map { doc in
            let context = doc.breadcrumbs.last(where: { $0.icon == .folder })?.title
                ?? doc.breadcrumbs.first(where: { $0.icon == .project })?.title
                ?? workspaceTitle
            return DocumentChooserItem(
                id: doc.id,
                fileName: doc.fileName,
                contextLabel: context,
                iconKind: doc.iconKind,
                isDirty: doc.isDirty,
                isPinned: doc.isPinned
            )
        }
        documentChooserState.items = items
        documentChooserState.activeDocumentId = activeDocumentId
        if documentChooserState.selectedDocumentId == nil
            || !items.contains(where: { $0.id == documentChooserState.selectedDocumentId }) {
            documentChooserState.selectedDocumentId = activeDocumentId ?? items.first?.id
        }
    }

    public func syncPropertiesInspector() {
        propertiesModel.sync(
            to: activeDocument,
            workspaceTitle: workspaceTitle,
            branchName: branchName
        )
    }

    @discardableResult
    public func applyTabOrder(_ orderedIds: [String]) -> Bool {
        guard orderedIds.count == openDocumentIds.count, Set(orderedIds) == Set(openDocumentIds) else { return false }
        openDocumentIds = orderedIds
        syncDocumentDerivedState()
        notifySessionStateChange()
        return true
    }

    public func moveTab(fromIndex: Int, toIndex: Int) {
        guard openDocumentIds.indices.contains(fromIndex) else { return }
        let id = openDocumentIds.remove(at: fromIndex)
        let destination = max(0, min(toIndex, openDocumentIds.count))
        openDocumentIds.insert(id, at: destination)
        syncDocumentDerivedState()
        notifySessionStateChange()
    }

    /// Moves a tab one slot toward the leading edge while staying strictly
    /// inside its pinned or unpinned segment (`#792`).
    @discardableResult
    public func moveTabLeft(documentId: String) -> Bool {
        guard let index = openDocumentIds.firstIndex(of: documentId), index > 0 else {
            return false
        }
        let isPinned = documents[documentId]?.isPinned == true
        let neighbor = openDocumentIds[index - 1]
        guard (documents[neighbor]?.isPinned == true) == isPinned else { return false }
        openDocumentIds.swapAt(index, index - 1)
        syncDocumentDerivedState()
        notifySessionStateChange()
        return true
    }

    /// Moves a tab one slot toward the trailing edge while staying strictly
    /// inside its pinned or unpinned segment (`#792`).
    @discardableResult
    public func moveTabRight(documentId: String) -> Bool {
        guard let index = openDocumentIds.firstIndex(of: documentId),
              index + 1 < openDocumentIds.count else {
            return false
        }
        let isPinned = documents[documentId]?.isPinned == true
        let neighbor = openDocumentIds[index + 1]
        guard (documents[neighbor]?.isPinned == true) == isPinned else { return false }
        openDocumentIds.swapAt(index, index + 1)
        syncDocumentDerivedState()
        notifySessionStateChange()
        return true
    }

    public func togglePin(documentId: String) {
        guard var document = documents[documentId] else { return }
        document.isPinned.toggle()
        documents[documentId] = document

        let pinned = openDocumentIds.filter { documents[$0]?.isPinned == true }
        let unpinned = openDocumentIds.filter { documents[$0]?.isPinned != true }
        openDocumentIds = pinned + unpinned
        syncDocumentDerivedState()
        notifySessionStateChange()
    }

    /// Closes every open tab except `keepingDocumentId`, routing dirty tabs
    /// through the pending close queue (`#791`–`#792`).
    public func closeOtherTabs(keeping keepingDocumentId: String) {
        guard openDocumentIds.contains(keepingDocumentId) else { return }
        let candidates = openDocumentIds.filter { $0 != keepingDocumentId }
        queueCloseRequests(candidates)
    }

    /// Closes every open tab to the right of `documentId`, routing dirty tabs
    /// through the pending close queue (`#792`).
    public func closeTabsToRight(of documentId: String) {
        guard let index = openDocumentIds.firstIndex(of: documentId) else { return }
        let candidates = Array(openDocumentIds.dropFirst(index + 1))
        queueCloseRequests(candidates)
    }

    private func queueCloseRequests(_ candidates: [String]) {
        var dirtyIDs: [String] = []
        for id in candidates {
            if documents[id]?.isDirty == true {
                dirtyIDs.append(id)
            } else {
                closeTab(id)
            }
        }
        guard !dirtyIDs.isEmpty else { return }
        pendingCloseQueue.append(contentsOf: dirtyIDs)
        if pendingTransition == nil {
            presentNextQueuedCloseIfNeeded()
        }
    }

    public func openTabContextMenu(for documentId: String) {
        guard openDocumentIds.contains(documentId) else { return }
        activeTabContextMenuDocumentId = documentId
        focusedTabContextCommandIndex = 0
    }

    public func dismissTabContextMenu() {
        activeTabContextMenuDocumentId = nil
    }

    public var activeTabContextMenuDocument: WorkbenchDocument? {
        guard let activeTabContextMenuDocumentId else { return nil }
        return documents[activeTabContextMenuDocumentId]
    }

    public func updateCursor(
        line: Int,
        column: Int,
        for documentId: String? = nil
    ) {
        guard let targetId = documentId ?? activeDocumentId,
              var document = documents[targetId] else { return }
        guard document.cursorLine != line || document.cursorColumn != column else { return }
        document.selection = nil
        document.cursorLine = line
        document.cursorColumn = column
        documents[targetId] = document
        notifySessionStateChange()
    }

    /// Records the editor's UTF-16 selection and keeps the caret line/column in
    /// step with the selection head so workspace sessions restore both.
    public func updateSelection(
        _ range: NSRange?,
        cursorAlreadyReported: Bool = false,
        for documentId: String? = nil
    ) {
        guard let targetId = documentId ?? activeDocumentId,
              var document = documents[targetId] else { return }
        let selection = range.map { WorkbenchSelection($0) }
        guard document.selection != selection else { return }
        document.selection = selection
        if !cursorAlreadyReported, let selection, let text = Self.restorableText(for: document) {
            let clamped = selection.clamped(toUTF16Length: text.utf16.count)
            let position = DocumentEditorText.lineColumn(
                forUTF16Location: clamped.location + clamped.length,
                in: text
            )
            document.cursorLine = position.line
            document.cursorColumn = position.column
        }
        documents[targetId] = document
        notifySessionStateChange()
    }

    public func updateScrollOffset(
        _ offset: CGFloat,
        for documentId: String? = nil
    ) {
        guard let targetId = documentId ?? activeDocumentId,
              var document = documents[targetId] else { return }
        guard document.scrollOffset != offset else { return }
        document.scrollOffset = offset
        documents[targetId] = document
        notifySessionStateChange()
    }

    /// Applies a navigation destination or restored history location without
    /// changing document text, dirty state, or undo history. `reveal` scrolls
    /// the shared editor to the selection; history restores keep the recorded
    /// scroll offset instead.
    @discardableResult
    func applyNavigationLocation(
        documentID: String,
        selection: NSRange,
        scrollOffset: CGFloat?,
        reveal: Bool
    ) -> NavigationLocation? {
        guard var document = documents[documentID] else { return nil }
        let text = DocumentEditorText.resolvedText(for: document).text
        let clamped = DocumentEditorText.clampedSelection(selection, in: text)
        document.selection = WorkbenchSelection(clamped)
        let position = DocumentEditorText.lineColumn(
            forUTF16Location: clamped.location + clamped.length,
            in: text
        )
        document.cursorLine = position.line
        document.cursorColumn = position.column
        if let scrollOffset {
            document.scrollOffset = max(0, scrollOffset.isFinite ? scrollOffset : 0)
        }
        documents[documentID] = document
        if reveal {
            issueNavigationRevealToken &+= 1
        } else {
            navigationScrollRestoreToken &+= 1
        }
        focusedRegion = .editor
        notifySessionStateChange()
        return NavigationLocation.snapshot(of: document)
    }

    public func updateDocument(_ document: WorkbenchDocument) {
        let previous = documents[document.id]
        guard previous != nil else { return }
        // #47: renaming a document recomputes its language.
        var updated = document
        if previous?.fileName != updated.fileName {
            updated.languageOverride = nil
        }
        updated.language = Self.resolvedLanguage(for: updated)
        let nameOrLocationChanged = previous?.fileName != updated.fileName
            || previous?.fileURL != updated.fileURL
        updated = normalizedForLanguagePlugins(updated, force: nameOrLocationChanged)
        documents[updated.id] = updated
        invalidateOutline(for: updated.id)
        projectXML.documentChanged(updated, replacing: previous)
        companionDiagnostics.documentChanged(updated, replacing: previous)
        spellingDiagnostics.documentChanged(updated, replacing: previous)
        notifyTestExplorerDocumentOpened(updated)
        syncDocumentDerivedState()
    }

    /// Explicitly overrides or clears a document's language (`#85`, `#86`).
    ///
    /// Tokens are recomputed in place without editing the buffer or its dirty
    /// state; outlines and all local diagnostics are invalidated, and Roslyn
    /// or companion providers are re-evaluated for the new language.
    public func setDocumentLanguage(_ language: DocumentLanguage?, for documentId: String) {
        guard var updated = documents[documentId] else { return }
        let previous = updated
        guard updated.languageOverride != language else { return }
        updated.languageOverride = language
        updated.language = Self.resolvedLanguage(for: updated)
        let text = DocumentEditorText.resolvedText(for: updated).text
        let effective = effectiveLanguage(for: updated)
        let limit = SourceSyntaxTokenizer.maximumDocumentByteCount
        updated.tokenizedLanguage = effective
        updated.codeLines = text.utf8.count <= limit && (updated.baseline?.data.count ?? 0) <= limit
            ? SourceSyntaxTokenizer.tokenize(text: text, documentLanguage: effective) : []
        documents[documentId] = updated
        invalidateOutline(for: documentId)
        projectXML.documentChanged(updated, replacing: previous)
        companionDiagnostics.documentChanged(updated, replacing: previous)
        spellingDiagnostics.documentChanged(updated, replacing: previous)
        languageWorkspace?.refresh()
        syncPropertiesInspector()
    }

    // MARK: - Workspace session restoration (#23)

    private struct LoadedSessionDocument: Sendable {
        let item: WorkbenchSessionRestoreItem
        let document: WorkbenchDocument
    }

    private struct SessionRestoreLoadResult: Sendable {
        let loaded: [LoadedSessionDocument]
        let issues: [WorkspaceSessionIssue]
        let wasCancelled: Bool
    }

    /// Restores saved tabs for a newly opened workspace. Documents are loaded
    /// first (off the main actor in asynchronous workspaces); saved caret,
    /// selection and active-tab state is applied only to documents that loaded.
    /// Missing files become session issues and never block the other tabs.
    package func restoreSession(
        _ items: [WorkbenchSessionRestoreItem],
        loaders: [String: @Sendable () throws -> WorkbenchDocument]
    ) {
        pendingDocumentLoad?.cancel()
        pendingDocumentLoad = nil
        sessionRestoreGeneration += 1
        let generation = sessionRestoreGeneration
        sessionRestoreIssues = []
        guard !items.isEmpty else {
            isRestoringSession = false
            return
        }
        isRestoringSession = true
        if loadsDocumentsInBackground {
            pendingDocumentLoad = Task { [weak self] in
                let load = Task.detached(priority: .userInitiated) {
                    Self.loadSessionDocuments(items: items, loaders: loaders)
                }
                let result = await withTaskCancellationHandler {
                    await load.value
                } onCancel: { load.cancel() }
                guard let self else { return }
                if self.sessionRestoreGeneration == generation {
                    self.isRestoringSession = false
                }
                guard !Task.isCancelled, !result.wasCancelled,
                      self.sessionRestoreGeneration == generation else { return }
                self.pendingDocumentLoad = nil
                self.sessionRestoreIssues = result.issues
                self.installRestoredSession(result.loaded)
                self.notifySessionStateChange()
            }
            return
        }
        let result = Self.loadSessionDocuments(items: items, loaders: loaders)
        sessionRestoreIssues = result.issues
        installRestoredSession(result.loaded)
        isRestoringSession = false
        notifySessionStateChange()
    }

    public func clearSessionRestoreIssues() {
        sessionRestoreIssues = []
    }

    nonisolated private static func loadSessionDocuments(
        items: [WorkbenchSessionRestoreItem],
        loaders: [String: @Sendable () throws -> WorkbenchDocument]
    ) -> SessionRestoreLoadResult {
        var loaded: [LoadedSessionDocument] = []
        var issues: [WorkspaceSessionIssue] = []
        for item in items {
            if Task.isCancelled {
                return SessionRestoreLoadResult(loaded: loaded, issues: issues, wasCancelled: true)
            }
            guard let loader = loaders[item.documentID] else {
                issues.append(WorkspaceSessionIssue(
                    documentID: item.documentID,
                    fileName: item.fileName,
                    message: DocumentFileError.missing.localizedDescription
                ))
                continue
            }
            do {
                var document = try loader()
                if let text = Self.restorableText(for: document) {
                    let cursor = Self.clampedCursor(
                        line: item.cursorLine,
                        column: item.cursorColumn,
                        in: text
                    )
                    document.cursorLine = cursor.line
                    document.cursorColumn = cursor.column
                    if let selection = item.selection {
                        document.selection = selection.clamped(toUTF16Length: text.utf16.count)
                    } else {
                        document.selection = nil
                    }
                } else {
                    document.selection = nil
                }
                document.scrollOffset = item.scrollOffset.isFinite
                    ? max(0, item.scrollOffset)
                    : 0
                document.isPinned = item.isPinned
                loaded.append(LoadedSessionDocument(item: item, document: document))
            } catch {
                let description = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                issues.append(WorkspaceSessionIssue(
                    documentID: item.documentID,
                    fileName: item.fileName,
                    message: description.isEmpty
                        ? "The file could not be opened."
                        : description
                ))
            }
        }
        return SessionRestoreLoadResult(
            loaded: loaded,
            issues: issues,
            wasCancelled: false
        )
    }

    private func installRestoredSession(
        _ loaded: [LoadedSessionDocument]
    ) {
        guard !loaded.isEmpty else {
            if openDocumentIds.isEmpty { focusedRegion = .sidebar }
            syncDocumentDerivedState()
            return
        }
        var activeID: String?
        for entry in loaded {
            let document = normalizedForLanguagePlugins(entry.document)
            let item = entry.item
            guard documents[document.id] == nil else { continue }
            documents[document.id] = document
            invalidateOutline(for: document.id)
            if !openDocumentIds.contains(document.id) {
                openDocumentIds.append(document.id)
            }
            projectXML.documentChanged(document)
            companionDiagnostics.documentChanged(document)
            spellingDiagnostics.documentChanged(document)
            if item.isActive { activeID = document.id }
        }
        if let activeID, openDocumentIds.contains(activeID) {
            activeDocumentId = activeID
        } else if activeDocumentId == nil {
            activeDocumentId = openDocumentIds.first
        }
        for entry in loaded {
            if let document = documents[entry.document.id] {
                notifyTestExplorerDocumentOpened(document)
            }
        }
        syncDocumentDerivedState()
        if !openDocumentIds.isEmpty { focusedRegion = .editor }
    }

    nonisolated private static func restorableText(for document: WorkbenchDocument) -> String? {
        if let text = document.editableText { return text }
        guard !document.codeLines.isEmpty else { return nil }
        let ending = DocumentEditorText.resolveLineEnding(
            named: document.lineEnding,
            text: ""
        )
        return document.codeLines.map(\.text).joined(separator: ending)
    }

    /// Clamps a saved 1-based line/grapheme column to a valid position in
    /// `text`, including when the file has become shorter since it was saved.
    nonisolated private static func clampedCursor(
        line: Int,
        column: Int,
        in text: String
    ) -> (line: Int, column: Int) {
        let starts = DocumentEditorText.lineStarts(in: text)
        let lineCount = max(1, starts.count)
        let clampedLine = min(max(1, line), lineCount)
        let location = DocumentEditorText.utf16Location(
            line: clampedLine,
            column: max(1, column),
            in: text
        )
        return DocumentEditorText.lineColumn(
            forUTF16Location: location,
            in: text,
            cachedStarts: starts
        )
    }

    private func notifySessionStateChange() {
        guard !isRestoringSession else { return }
        onSessionStateChange?()
    }

    // MARK: - Bottom panel

    public func selectBottomPanelTab(_ tab: BottomPanelTab) {
        debugAutoOpenedBottomPanel = false
        preDebugBottomPanelTab = nil
        if tab == .issues, languageStatus.isActive, bottomPanelHeight == Self.defaultBottomPanelHeight {
            setBottomPanelHeight(248)
        }
        activeBottomPanelTab = tab
    }

    public func toggleBottomPanel() {
        debugAutoOpenedBottomPanel = false
        preDebugBottomPanelTab = nil
        bottomPanelVisible.toggle()
        restoreFocusIfHidden()
    }

    var selectedIssueDetail: String? {
        guard let issue = selectedIssue else { return nil }
        guard issue.source.caseInsensitiveCompare("Roslyn") == .orderedSame,
              let path = issue.path, issue.line > 0,
              let text = openDocuments.first(where: {
                  DiagnosticTargetIdentity.pathsMatch($0.fileURL?.path, path)
              })?.editableText
        else { return issue.detail }
        var number = 0
        var context: String?
        text.enumerateLines { line, stop in
            number += 1
            if number == issue.line {
                context = line.trimmingCharacters(in: .whitespaces)
                stop = true
            }
        }
        guard let context, !context.isEmpty else { return issue.detail }
        return "\(issue.fileName)  ›  Line \(issue.line)     \(context)"
    }

    public var selectedIssue: WorkbenchDiagnostic? {
        guard let selectedIssueId else { return nil }
        return issues.first(where: { $0.id == selectedIssueId })
    }

    /// Number of issues matching the current filters versus all findings.
    public var issueCountText: String {
        "\(filteredIssueCount) of \(totalIssueCount) issues"
    }

    public var totalIssueCount: Int { issues.count }
    public var filteredIssueCount: Int { filteredIssues.count }

    /// Pre-filter count for one severity chip.
    public func issueCount(for severity: WorkbenchDiagnosticSeverity) -> Int {
        issueSeverityCounts[severity] ?? 0
    }

    /// One-based position of the selected issue in the visible sequence, or
    /// `nil` when no visible issue is selected.
    public var selectedIssuePosition: Int? {
        guard let selectedIssueId,
              let index = filteredIssues.firstIndex(where: { $0.id == selectedIssueId }) else {
            return nil
        }
        return index + 1
    }

    /// `2 of 5` position label in the Issues header.
    public var issueNavigationPositionText: String {
        "\(selectedIssuePosition ?? 0) of \(filteredIssues.count)"
    }

    /// Activates the selected issue row: selects its range in the destination
    /// document or records a readable missing-destination notice (`#57`).
    public func selectIssue(_ issueId: String) {
        guard filteredIssues.contains(where: { $0.id == issueId }) else { return }
        selectedIssueId = issueId
        navigateToSelectedIssue()
    }

    public func activateIssue(_ issueId: String) {
        selectIssue(issueId)
    }

    /// Next/Previous navigation follows the current filtered list (never
    /// hidden rows) and wraps at both ends.
    public func selectNextIssue() {
        let sequence = filteredIssues
        guard !sequence.isEmpty else { return }
        let nextIndex: Int
        if let selectedIssueId,
           let index = sequence.firstIndex(where: { $0.id == selectedIssueId }) {
            nextIndex = (index + 1) % sequence.count
        } else {
            nextIndex = 0
        }
        selectedIssueId = sequence[nextIndex].id
        navigateToSelectedIssue()
    }

    public func selectPreviousIssue() {
        let sequence = filteredIssues
        guard !sequence.isEmpty else { return }
        let previousIndex: Int
        if let selectedIssueId,
           let index = sequence.firstIndex(where: { $0.id == selectedIssueId }) {
            previousIndex = (index - 1 + sequence.count) % sequence.count
        } else {
            previousIndex = sequence.count - 1
        }
        selectedIssueId = sequence[previousIndex].id
        navigateToSelectedIssue()
    }

    public func nextIssue() {
        selectNextIssue()
    }

    public func previousIssue() {
        selectPreviousIssue()
    }

    public func moveIssueSelectionDown() {
        let sequence = filteredIssues
        guard !sequence.isEmpty else { return }
        guard let selectedIssueId,
              let index = sequence.firstIndex(where: { $0.id == selectedIssueId }) else {
            self.selectedIssueId = sequence.first?.id
            return
        }
        let next = min(index + 1, sequence.count - 1)
        self.selectedIssueId = sequence[next].id
    }

    public func moveIssueSelectionUp() {
        let sequence = filteredIssues
        guard !sequence.isEmpty else { return }
        guard let selectedIssueId,
              let index = sequence.firstIndex(where: { $0.id == selectedIssueId }) else {
            self.selectedIssueId = sequence.first?.id
            return
        }
        let previous = max(index - 1, 0)
        self.selectedIssueId = sequence[previous].id
    }

    // MARK: - Issues filters (#56)

    public func toggleIssueFilterBar() {
        isIssuesFilterBarVisible.toggle()
    }

    public func toggleIssueSeverityFilter(_ severity: WorkbenchDiagnosticSeverity) {
        var next = issuesFilter
        if next.severities.contains(severity) {
            next.severities.remove(severity)
        } else {
            next.severities.insert(severity)
        }
        issuesFilter = next
    }

    public func setIssueSourceFilter(_ source: String?) {
        var next = issuesFilter
        let trimmed = source?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed?.isEmpty == false ? trimmed : nil
        guard next.source != resolved else { return }
        next.source = resolved
        issuesFilter = next
    }

    public func setIssueFilterText(_ text: String) {
        var next = issuesFilter
        guard next.text != text else { return }
        next.text = text
        issuesFilter = next
    }

    public func clearIssueFilters() {
        var next = issuesFilter
        guard next.isActive else { return }
        next.clear()
        issuesFilter = next
    }

    /// Opens the bottom panel on the Issues tab, preserving diagnostic
    /// selection when switching between Issues and Output (`#794`).
    public func toggleIssuesPanel() {
        if bottomPanelVisible && activeBottomPanelTab == .issues {
            bottomPanelVisible = false
            restoreFocusIfHidden()
        } else {
            selectBottomPanelTab(.issues)
            bottomPanelVisible = true
        }
    }

    public func setBottomPanelHeight(_ height: CGFloat) {
        bottomPanelHeight = min(
            Self.maximumBottomPanelHeight,
            max(Self.minimumBottomPanelHeight, height)
        )
    }

    /// Clamps the rendered bottom panel height against the actual available
    /// vertical space between the breadcrumb bar and status strip so short
    /// windows never crush the editor below a usable height.
    public func clampedBottomPanelHeight(forAvailableHeight availableHeight: CGFloat) -> CGFloat {
        guard bottomPanelVisible, availableHeight > 0 else { return 0 }
        let minEditor = min(Self.minimumEditorHeight, availableHeight * 0.45)
        let maxPanel = max(0, availableHeight - minEditor)
        if maxPanel < Self.minimumBottomPanelHeight {
            return min(bottomPanelHeight, maxPanel)
        }
        return min(maxPanel, max(Self.minimumBottomPanelHeight, bottomPanelHeight))
    }

    public func setBottomPanelHeight(_ height: CGFloat, availableHeight: CGFloat) {
        let minEditor = min(Self.minimumEditorHeight, max(0, availableHeight) * 0.45)
        let maxPanel = max(Self.minimumBottomPanelHeight, availableHeight - minEditor)
        let upperBound = min(Self.maximumBottomPanelHeight, maxPanel)
        bottomPanelHeight = min(upperBound, max(Self.minimumBottomPanelHeight, height))
    }

    public func clearConsoleLogs() {
        consoleLogs.removeAll()
    }

    /// Opens the bottom panel on the Output (.build) tab, or collapses it when
    /// Output is already the visible panel.
    public func toggleOutputPanel() {
        togglePanel(.build)
    }

    public func togglePanel(_ tab: BottomPanelTab) {
        if bottomPanelVisible && activeBottomPanelTab == tab {
            bottomPanelVisible = false
            restoreFocusIfHidden()
        } else {
            selectBottomPanelTab(tab)
            bottomPanelVisible = true
        }
    }

    // MARK: - Zoom & status detail

    private static func clampedZoom(_ percent: Int) -> Int {
        min(maximumZoomPercent, max(minimumZoomPercent, percent))
    }

    @ObservationIgnored package var onAppZoomCommit: ((Int) -> Void)?
    @ObservationIgnored package var onEditorZoomCommit: ((Int) -> Void)?
    @ObservationIgnored package var onSidebarCommit: ((CGFloat) -> Void)?
    // #53
    @ObservationIgnored package var onEditorSoftWrapCommit: ((Bool) -> Void)?
    @ObservationIgnored package var onEditorShowWhitespaceCommit: ((Bool) -> Void)?

    public func stepAppZoom(delta: Int) {
        appZoomPercent = Self.clampedZoom(appZoomPercent + delta)
        onAppZoomCommit?(appZoomPercent)
    }

    public func resetAppZoom() {
        appZoomPercent = 100
        onAppZoomCommit?(appZoomPercent)
    }

    public func stepEditorZoom(delta: Int) {
        editorZoomPercent = Self.clampedZoom(editorZoomPercent + delta)
        onEditorZoomCommit?(editorZoomPercent)
    }

    public func resetEditorZoom() {
        editorZoomPercent = 100
        onEditorZoomCommit?(editorZoomPercent)
    }

    // MARK: - Editor display options (#53)

    /// Toggles soft wrapping. Display-only: never edits or dirties documents.
    public func setEditorSoftWrap(_ isOn: Bool) {
        guard editorSoftWrap != isOn else { return }
        editorSoftWrap = isOn
        onEditorSoftWrapCommit?(isOn)
    }

    public func toggleEditorSoftWrap() {
        setEditorSoftWrap(!editorSoftWrap)
    }

    /// Toggles visible whitespace markers. Display-only: never edits or dirties
    /// documents or registers undo actions.
    public func setEditorShowWhitespace(_ isOn: Bool) {
        guard editorShowWhitespace != isOn else { return }
        editorShowWhitespace = isOn
        onEditorShowWhitespaceCommit?(isOn)
    }

    public func toggleEditorShowWhitespace() {
        setEditorShowWhitespace(!editorShowWhitespace)
    }

    public func applyZoomStep(delta: Int, isTextEditorScope: Bool) {
        if isTextEditorScope {
            stepEditorZoom(delta: delta)
        } else {
            stepAppZoom(delta: delta)
        }
    }

    public func resetZoom(isTextEditorScope: Bool) {
        if isTextEditorScope {
            resetEditorZoom()
        } else {
            resetAppZoom()
        }
    }

    public func toggleZoomPopover() {
        isZoomPopoverOpen.toggle()
        if isZoomPopoverOpen {
            isStatusDetailOpen = false
        }
    }

    public func dismissZoomPopover() {
        isZoomPopoverOpen = false
    }

    public func toggleStatusDetail() {
        isStatusDetailOpen.toggle()
        if isStatusDetailOpen {
            isZoomPopoverOpen = false
        }
    }

    public func setStatusDetailOpen(_ isOpen: Bool) {
        isStatusDetailOpen = isOpen
    }

    // MARK: - Run availability

    public func setRunAvailable(_ isAvailable: Bool, reason: String? = nil) {
        isRunAvailable = isAvailable
        runUnavailableReason = isAvailable ? nil : reason
        if isAvailable {
            isRunUnavailablePopoverOpen = false
        }
    }

    public func toggleRunUnavailablePopover() {
        guard !isRunAvailable else { return }
        isRunUnavailablePopoverOpen.toggle()
    }

    public func appendConsoleLog(
        category: ConsoleLogCategory,
        message: String,
        isEmphasized: Bool = false
    ) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let timestamp = formatter.string(from: Date())
        let entry = ConsoleLogEntry(
            id: UUID().uuidString,
            timestamp: timestamp,
            category: category,
            message: message,
            isEmphasized: isEmphasized
        )
        consoleLogs.append(entry)
    }

    public func evaluateExpression(_ rawExpression: String) {
        let trimmed = rawExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appendConsoleLog(category: .debug, message: "> \(trimmed)")
    }

    public func triggerBuild() {
        if let buildRun {
            guard windowMode != .standalone, windowMode != .emptyWorkspace else { return }
            lastClearedBuildRowsNotice = nil
            buildRun.requestBuild()
            return
        }
        if let workspaceTools {
            guard windowMode != .standalone, windowMode != .emptyWorkspace else { return }
            Task { await workspaceTools.perform(.build) }
            return
        }
        guard isRunAvailable else {
            isRunUnavailablePopoverOpen = true
            return
        }
        let target = targetName.isEmpty ? (workspaceTitle.isEmpty ? "Workspace" : workspaceTitle) : targetName
        appendConsoleLog(
            category: .build,
            message: "Build succeeded (\(target) • \(buildConfiguration.title)).",
            isEmphasized: true
        )
    }

    /// Starts an explicit .NET restore for the selected target (#95).
    /// Never starts a build automatically when restore fails or is cancelled.
    public func triggerRestore() {
        guard let buildRun else { return }
        guard windowMode != .standalone, windowMode != .emptyWorkspace else { return }
        buildRun.requestRestore()
    }

    /// Restores the selected .NET target (matching the NuGet-selected project
    /// when applicable) and reveals the build output panel.
    public func restorePackagesFromNuGet() {
        guard let buildRun else { return }
        guard windowMode != .standalone, windowMode != .emptyWorkspace else { return }
        if let selectedProjectPath = nuGet?.selectedProjectPath,
           let matchingTarget = buildRun.targets.first(where: {
               DiagnosticTargetIdentity.pathsMatch($0.path, selectedProjectPath)
           }) {
            buildRun.selectTarget(id: matchingTarget.id)
        }
        buildRun.requestRestore()
        bottomPanelVisible = true
        activeBottomPanelTab = .build
    }

    /// Routes a NuGet-provided file path through the shell's file opener.
    public func openNuGetFile(_ path: String) {
        nuGet?.openFileHandler?(path)
    }

    public func dismissBuildRowsClearedNotice() {
        buildRun?.dismissClearedBuildRowsNotice()
        lastClearedBuildRowsNotice = nil
    }

    /// Runs the .NET Compile target in a trusted,
    /// available workspace. Untrusted workspaces show the trust prompt.
    public func triggerCheck() {
        guard let workspaceTools else { return }
        guard windowMode != .standalone, windowMode != .emptyWorkspace else { return }
        Task { await workspaceTools.perform(.check) }
    }

    // MARK: - Workspace tools lifecycle

    /// Installs trust-scoped tooling for the exact workspace folder and closes
    /// any previous workspace's tools first.
    public func configureWorkspaceTools(
        path: String,
        selectedPath: String,
        storageDir: String,
        provider: (any WorkspaceToolsProviding)?,
        workspaceName: String,
        autoRestoreOnOpen: Bool = false
    ) {
        closeWorkspaceTools()
        guard let provider, !path.isEmpty else { return }
        let controller = WorkspaceToolsController(
            workspacePath: path,
            selectedPath: selectedPath,
            workspaceName: workspaceName.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : workspaceName,
            storageDirectory: storageDir,
            provider: provider
        )
        controller.onOutput = { [weak self] line in
            guard let self else { return }
            let pieces = line.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for piece in pieces {
                self.outputLines.append(piece)
                if let issue = WorkbenchDiagnostic.buildOutput(piece) {
                    self.appendDiagnosticFinding(issue)
                }
            }
            if self.outputLines.count > self.workspaceToolsLineLimit {
                self.outputLines.removeFirst(self.outputLines.count - self.workspaceToolsLineLimit)
            }
        }
        controller.onOperationStarted = { [weak self] in
            guard let self else { return }
            if self.buildRun == nil {
                self.replaceDiagnosticReport(source: "Build", with: [])
            }
            self.bottomPanelVisible = true
            self.activeBottomPanelTab = .build
        }
        controller.onTrustChange = { [weak self] in
            guard let self else { return }
            self.languageWorkspace?.refresh()
            self.buildRun?.workspaceTrustDidChange()
            self.nuGet?.workspaceTrustDidChange()
            self.testExplorerController.updateWorkspaceTrust(
                isTrusted: self.workspaceTools?.isTrusted ?? false
            )
        }
        controller.onTrustPromptDismissed = { [weak self] in
            self?.buildRun?.cancelPendingActionAfterTrust()
            self?.nuGet?.cancelPendingActionAfterTrust()
            self?.testExplorerController.cancelPendingActionAfterTrust()
        }
        workspaceTools = controller
        if let debugBackend = controller.makeDebugBackend() {
            attachDebugBackend(debugBackend, workspaceRoot: path)
        }
        if let backend = controller.makeBuildRunBackend() {
            let run = BuildRunController(
                workspacePath: path,
                backend: backend,
                workspaceTools: controller,
                autoRestoreOnOpen: autoRestoreOnOpen
            )
            run.onBuildProblemsUpdated = { [weak self] update in
                guard let self else { return }
                self.applyBuildRunProblems(update)
                self.lastClearedBuildRowsNotice = self.buildRun?.lastClearedBuildRowsNotice
            }
            run.onBuildSucceeded = { [weak self] targetPath, framework in
                self?.testExplorerController.notifyBuildSucceeded(
                    targetPath: targetPath,
                    framework: framework
                )
            }
            run.onShowOutputRequested = { [weak self] in
                guard let self else { return }
                self.bottomPanelVisible = true
                self.activeBottomPanelTab = .build
            }
            run.onShowIssuesRequested = { [weak self] in
                guard let self else { return }
                self.bottomPanelVisible = true
                self.activeBottomPanelTab = .issues
            }
            buildRun = run
            buildRunTargetsTask = Task { @MainActor [weak self] in
                await run.loadTargets()
                guard !Task.isCancelled else { return }
                self?.syncNuGetProjects()
                self?.syncTestExplorerTargets()
            }
        }
        if let backend = controller.makeNuGetBackend() {
            nuGet = NuGetController(
                workspacePath: path,
                backend: backend,
                workspaceTools: controller
            )
        }
        if let testBackend = controller.makeTestExplorerBackend() {
            testExplorerController.buildConfiguration = buildConfiguration
            testExplorerController.bind(
                workspacePath: path,
                backend: testBackend,
                workspaceTools: controller,
                isWorkspaceTrusted: controller.isTrusted
            )
            testExplorerController.setAutoDiscoveryEnabled(testingAutoDiscoveryEnabled)
            testExplorerController.setRunTestsAfterBuild(testingRunTestsAfterBuild)
        }
    }

    private func syncTestExplorerTargets() {
        testExplorerController.buildConfiguration = buildConfiguration
        testExplorerController.notifyWorkspaceTargetsReady(buildRun?.targets ?? [])
    }

    private func syncNuGetProjects() {
        guard let nuGet else { return }
        let projects = (buildRun?.targets ?? [])
            .filter { $0.kind == .project }
            .map { NuGetProjectItem(name: $0.name, path: $0.path, frameworks: $0.frameworks) }
        nuGet.setProjects(projects)
        if selectedLeftRailTab == .nuGetManager {
            nuGet.loadOfflineWorkspace()
        }
    }

    /// Awaits the initial offline target discovery started by
    /// `configureWorkspaceTools` (used by integration wiring and tests).
    package func waitForBuildRunTargets() async {
        await buildRunTargetsTask?.value
    }

    private func applyBuildRunProblems(_ update: BuildRunProblemsUpdate) {
        let diagnostics = update.diagnostics.map { item in
            WorkbenchDiagnostic(
                id: item.id,
                code: item.code,
                message: item.message,
                fileName: item.fileName,
                line: item.line,
                severity: item.severity,
                source: "Build",
                column: item.column,
                endLine: item.endLine,
                endColumn: item.endColumn,
                path: item.filePath,
                target: update.targetPath,
                framework: update.framework ?? item.framework
            )
        }
        replaceDiagnosticReport(
            source: "Build",
            target: update.targetPath,
            framework: update.framework,
            with: diagnostics
        )
    }

    /// Binds the debugger backend for the current workspace visit.
    public func attachDebugBackend(_ backend: any DebugBackend, workspaceRoot: String) {
        debugController.attachBackend(backend, workspaceRoot: workspaceRoot)
    }

    /// Releases the debugger backend subscription and session state.
    public func detachDebugBackend() {
        debugController.detachBackend()
    }

    /// Collects dirty open documents (or the active editable document when
    /// none are dirty) for Hot Reload Apply Code Changes (#259).
    public func collectHotReloadUpdatedFiles() -> [DebugEnvVar] {
        let dirtyFiles: [DebugEnvVar] = openDocuments.compactMap { document in
            guard document.isDirty,
                  let path = document.fileURL?.path,
                  let text = document.editableText else {
                return nil
            }
            return DebugEnvVar(key: path, value: text)
        }
        if !dirtyFiles.isEmpty {
            return dirtyFiles
        }
        if let document = activeDocument,
           let path = document.fileURL?.path,
           let text = document.editableText {
            return [DebugEnvVar(key: path, value: text)]
        }
        return []
    }

    /// Stops all processes owned by the current workspace visit. Safe to call
    /// during teardown and repeated resets.
    public func closeWorkspaceTools() {
        buildRunTargetsTask?.cancel()
        buildRunTargetsTask = nil
        detachDebugBackend()
        testExplorerController.close()
        nuGet?.close()
        nuGet = nil
        buildRun?.close()
        buildRun = nil
        lastClearedBuildRowsNotice = nil
        languageWorkspace?.stop()
        languageWorkspace = nil
        workspaceTools?.close()
        workspaceTools = nil
        isRunUnavailablePopoverOpen = false
    }

    /// Escape dismisses a window-owned trust prompt before other handlers.
    @discardableResult
    public func dismissWorkspaceTrustPromptIfNeeded() -> Bool {
        let dismissed = workspaceTools?.dismissTrustPromptIfPresent() ?? false
        if dismissed { buildRun?.cancelPendingActionAfterTrust() }
        return dismissed
    }

    /// Escape dismisses active debugger overlays in priority order before
    /// existing Workbench overlays.
    @discardableResult
    public func dismissDebugOverlaysIfNeeded() -> Bool {
        let debug = debugController
        if debug.activeVisualizerRequest != nil {
            debug.dismissVisualizer()
            return true
        }
        if debug.isQuickWatchOpen {
            debug.dismissQuickWatch()
            return true
        }
        if debug.isAttachDialogOpen {
            debug.dismissAttachProcessDialog()
            return true
        }
        if debug.isNewFunctionBreakpointOpen {
            debug.dismissNewFunctionBreakpointSheet()
            return true
        }
        if debug.pendingRudeEditResult != nil {
            debug.continueEditingAfterRudeEdit()
            return true
        }
        if debug.activeAIContextPreview != nil {
            debug.dismissAIContextPreview()
            return true
        }
        if debug.editingBreakpointLocation != nil {
            debug.dismissBreakpointSettingsPeek()
            return true
        }
        if debug.activeHoverDataTip != nil {
            debug.dismissHoverDataTip()
            return true
        }
        if debug.activeExceptionHelper != nil {
            debug.dismissExceptionHelper()
            return true
        }
        if debug.isUnavailableDiagnosticOpen {
            debug.dismissUnavailableDiagnostic()
            return true
        }
        return false
    }

    /// Escape dismisses the build/run save guard, launch profile popover, or
    /// target picker before the trust prompt.
    @discardableResult
    public func dismissBuildRunOverlaysIfNeeded() -> Bool {
        guard let buildRun else { return false }
        if buildRun.saveGuardState != nil {
            buildRun.cancelSaveGuard()
            return true
        }
        if buildRun.isLaunchProfilePopoverOpen {
            buildRun.dismissLaunchProfilePopover()
            return true
        }
        if buildRun.isTargetPickerOpen {
            buildRun.dismissTargetPicker()
            return true
        }
        return false
    }

    public func stepOver() {
        guard runState == .paused else { return }
        appendConsoleLog(category: .debug, message: "Step over executed.")
    }

    public func stepInto() {
        guard runState == .paused else { return }
        appendConsoleLog(category: .debug, message: "Step into executed.")
    }

    public func hotReload() {
        guard runState != .ready else { return }
        appendConsoleLog(category: .info, message: "Hot Reload applied.")
    }

    public func requestSearch() {
        if let onSearchRequested {
            onSearchRequested()
        } else if windowMode == .standalone || windowMode == .emptyWorkspace {
            focusedRegion = .toolbar
        } else {
            if !isSidebarVisible {
                isSidebarVisible = true
            }
            focusedRegion = .sidebar
        }
    }

    // MARK: - Toolbar run state

    public func run() {
        if let buildRun {
            guard windowMode != .standalone, windowMode != .emptyWorkspace else { return }
            buildRun.requestRun()
            return
        }
        guard isRunAvailable else {
            isRunUnavailablePopoverOpen = true
            return
        }
        runState = .running
    }

    public func pause() {
        guard runState == .running else { return }
        runState = .paused
    }

    public func continueExecution() {
        guard runState == .paused else { return }
        runState = .running
    }

    public func stop() {
        if let buildRun {
            if buildRun.activeRunOperation != nil {
                buildRun.stopActiveRun()
            } else if let build = buildRun.activeBuildOperation {
                buildRun.cancelOperation(id: build.id)
            } else if let restore = buildRun.activeRestoreOperation {
                buildRun.cancelOperation(id: restore.id)
            }
            return
        }
        runState = .ready
    }

    public func toggleRunPause() {
        if let buildRun {
            if buildRun.activeRunOperation != nil {
                buildRun.stopActiveRun()
            } else {
                buildRun.requestRun()
            }
            return
        }
        guard isRunAvailable else {
            isRunUnavailablePopoverOpen = true
            return
        }
        switch runState {
        case .ready:
            run()
        case .running:
            pause()
        case .paused:
            continueExecution()
        }
    }

    public func setBuildConfiguration(_ configuration: BuildConfiguration) {
        buildConfiguration = configuration
        testExplorerController.buildConfiguration = configuration
    }

    public func toggleBuildConfiguration() {
        buildConfiguration = buildConfiguration == .debug ? .release : .debug
        testExplorerController.buildConfiguration = buildConfiguration
    }

    private static func debugTarget(path: String, line: UInt32, column: UInt32? = nil) -> NavigationTarget {
        let url = URL(fileURLWithPath: path)
        return NavigationTarget(
            uri: url.absoluteString,
            path: path,
            fileName: url.lastPathComponent,
            line: max(0, Int(line) - 1),
            character: max(0, Int(column ?? 1) - 1),
            symbol: url.lastPathComponent
        )
    }

    // MARK: - Focus

    public func focusRegion(_ region: WorkbenchRegionFocus) {
        focusedRegion = region
    }

    public func focusNextRegion() {
        let regions = visibleFocusRegions
        guard !regions.isEmpty else { return }
        guard let index = regions.firstIndex(of: focusedRegion) else {
            focusedRegion = regions[0]
            return
        }
        focusedRegion = regions[(index + 1) % regions.count]
    }

    public func focusPreviousRegion() {
        let regions = visibleFocusRegions
        guard !regions.isEmpty else { return }
        guard let index = regions.firstIndex(of: focusedRegion) else {
            focusedRegion = regions[0]
            return
        }
        focusedRegion = regions[(index - 1 + regions.count) % regions.count]
    }

    public func returnFocusToEditor() {
        focusedRegion = .editor
    }

    public var visibleFocusRegions: [WorkbenchRegionFocus] {
        if windowMode == .standalone || windowMode == .emptyWorkspace {
            return [.toolbar, .editor]
        }
        return WorkbenchRegionFocus.allCases.filter { region in
            switch region {
            case .sidebar:
                return isSidebarVisible
            case .inspector:
                return isInspectorVisible
            case .bottomPanel:
                return bottomPanelVisible
            case .toolbar, .editor:
                return true
            }
        }
    }

    /// Moves keyboard focus back to a visible region (preferring the editor)
    /// when the focused region is hidden or unavailable (`#794`, `#796`).
    private func restoreFocusIfHidden() {
        let visible = visibleFocusRegions
        guard !visible.contains(focusedRegion) else { return }
        focusedRegion = visible.contains(.editor) ? .editor : (visible.first ?? .editor)
    }

    // MARK: - Workspace lifecycle

    public func requestCloseWorkspace() {
        onCloseWorkspace?()
    }

    // MARK: - Sample/test configuration support

    func applyDocumentState(
        documents: [String: WorkbenchDocument],
        openDocumentIds: [String],
        activeDocumentId: String?,
        solutionSelection: String?,
        fileSelection: String?
    ) {
        self.documents = documents
        resetOutlineCache()
        self.openDocumentIds = openDocumentIds
        self.activeDocumentId = activeDocumentId
        for id in openDocumentIds {
            if let document = documents[id] {
                notifyTestExplorerDocumentOpened(document)
            }
        }
        if let solutionSelection {
            selectedNodeIds[.solutionView] = solutionSelection
        } else {
            selectedNodeIds.removeValue(forKey: .solutionView)
        }
        if let fileSelection {
            selectedNodeIds[.fileView] = fileSelection
        } else {
            selectedNodeIds.removeValue(forKey: .fileView)
        }
    }

    package func clearDocumentState() {
        projectXML.reset()
        companionDiagnostics.reset()
        spellingDiagnostics.reset()
        navigation.reset()
        referencesController.dismiss()
        codeLensController.dismiss()
        closeWorkspaceTools()
        widePanels = nil
        selectedRightRailTab = .properties
        pendingDocumentLoad?.cancel()
        pendingDocumentLoad = nil
        sessionRestoreGeneration += 1
        isRestoringSession = false
        sessionRestoreIssues = []
        for task in branchTasks.values { task.cancel() }
        branchTasks.removeAll()
        explorerLoader = nil
        explorerPrefix = ""
        sessions.removeAll()
        documentLoaders.removeAll()
        documents = [:]
        resetOutlineCache()
        openDocumentIds = []
        activeDocumentId = nil
        selectedNodeIds.removeAll()
        consoleLogs = []
        pendingTransition = nil
        isDocumentChooserOpen = false
        documentChooserState.filterQuery = ""
        isOverflowMenuOpen = false
        isZoomPopoverOpen = false
        isStatusDetailOpen = false
        isWorkspaceTitleTooltipVisible = false
        workspaceLocationPath = ""
        isRunUnavailablePopoverOpen = false
        pendingCloseActiveDocumentName = nil
        pendingCloseQueue.removeAll()
        activeTabContextMenuDocumentId = nil
        focusedTabContextCommandIndex = 0
        keyboardFocusedCloseTabId = nil
        keyboardFocusedTabId = nil
        showsEditorCaret = false
        selectedIssueId = nil
        resetIssueNavigationState()
        savedDocumentIds.removeAll()
        discardedRecoveryDocumentIds.removeAll()
        syncDocumentDerivedState()
    }

    // MARK: - Tree helpers

    private static func findNode(
        _ nodeId: String,
        in nodes: [WorkspaceTreeNode]
    ) -> WorkspaceTreeNode? {
        for node in nodes {
            if node.id == nodeId { return node }
            if let match = findNode(nodeId, in: node.children) { return match }
        }
        return nil
    }

    private static func updateNode(
        in nodes: [WorkspaceTreeNode],
        id: String,
        _ update: (WorkspaceTreeNode) -> WorkspaceTreeNode
    ) -> [WorkspaceTreeNode] {
        nodes.map { node in
            if node.id == id {
                return update(node)
            }
            var copy = node
            copy.children = updateNode(in: node.children, id: id, update)
            return copy
        }
    }

    private static func filterNodes(
        _ nodes: [WorkspaceTreeNode],
        query: String
    ) -> [WorkspaceTreeNode] {
        nodes.compactMap { node in
            if node.name.lowercased().contains(query) {
                return node
            }
            let matchingChildren = filterNodes(node.children, query: query)
            guard !matchingChildren.isEmpty else { return nil }
            var copy = node
            copy.children = matchingChildren
            return copy
        }
    }

    private static func makePlaceholderDocument(id: String) -> WorkbenchDocument {
        WorkbenchDocument(
            id: id,
            fileName: id,
            iconKind: .fileText
        )
    }
}

// MARK: - Issues filtering and navigation (#56, #57)

private enum IssueDestination {
    case existing(WorkbenchDocument)
    case loadable(String)
}

@MainActor
extension WorkbenchViewModel {
    private static let knownIssueSources = ["Roslyn", "Build", "XML"]

    /// Rebuilds the cached visible rows, pre-filter counts and source list in
    /// one pass whenever issues or filter choices change.
    func refreshIssueDerivedState() {
        let all = issues
        var counts: [WorkbenchDiagnosticSeverity: Int] = [:]
        counts.reserveCapacity(3)
        var sources = Self.knownIssueSources
        var seenSources = Set(sources.map { $0.lowercased() })
        for issue in all {
            counts[issue.severity, default: 0] += 1
            let key = issue.source.lowercased()
            if seenSources.insert(key).inserted {
                sources.append(issue.source)
            }
        }
        if let selectedSource = issuesFilter.source {
            let key = selectedSource.lowercased()
            if seenSources.insert(key).inserted {
                sources.append(selectedSource)
            }
        }
        let filtered: [WorkbenchDiagnostic]
        if issuesFilter.isActive {
            let filter = issuesFilter
            let query = filter.trimmedText
            filtered = all.filter { filter.matches($0, query: query) }
        } else {
            filtered = all
        }
        if issueSeverityCounts != counts {
            issueSeverityCounts = counts
        }
        if availableIssueSources != sources {
            availableIssueSources = sources
        }
        if filteredIssues != filtered {
            filteredIssues = filtered
        }
        if let id = selectedIssueId, !filtered.contains(where: { $0.id == id }) {
            selectedIssueId = nil
            issueNavigationNotice = nil
            pendingIssueNavigation = nil
        }
    }

    func resetIssueNavigationState() {
        pendingIssueNavigation = nil
        issueNavigationNotice = nil
    }

    // MARK: Navigation

    func navigateToSelectedIssue() {
        guard let issue = selectedIssue else { return }
        if pendingIssueNavigation != nil { pendingDocumentLoad?.cancel() }
        pendingIssueNavigation = nil
        guard let destination = resolveIssueDestination(for: issue) else {
            showIssueNavigationNotice(for: issue)
            return
        }
        let id: String
        switch destination {
        case .existing(let document):
            id = document.id
            if openDocumentIds.contains(id) || documentLoaders[id] == nil {
                applyIssueSelection(issue, to: document)
                return
            }
        case .loadable(let documentID):
            id = documentID
        }
        pendingIssueNavigation = PendingIssueNavigation(issueId: issue.id, documentID: id)
        if let load = documentLoaders[id] {
            openDocument(id, loader: load)
        } else if let load = issueFileLoader {
            let title = workspaceTitle
            openDocument(id, loader: { try load(URL(fileURLWithPath: id), title) })
        } else {
            showIssueNavigationNotice(for: issue)
        }
    }

    func completePendingIssueNavigation(for document: WorkbenchDocument) {
        guard let pending = pendingIssueNavigation,
              let issue = issues.first(where: { $0.id == pending.issueId }) else {
            return
        }
        if let expected = pending.documentID, expected != document.id {
            guard Self.document(document, matchesIssue: issue) else { return }
        }
        pendingIssueNavigation = nil
        guard pending.issueId == selectedIssueId,
              filteredIssues.contains(where: { $0.id == issue.id }) else {
            return
        }
        if documents[document.id] == nil {
            documents[document.id] = document
        }
        if openDocumentIds.contains(document.id) {
            if activeDocumentId != document.id {
                activateDocument(document.id)
            }
        } else {
            showDocument(document.id)
        }
        if let current = documents[document.id] {
            applyIssueSelection(issue, to: current)
        }
    }

    private func documentLoadFailed(_ documentId: String, error: Error) {
        guard let pending = pendingIssueNavigation, pending.documentID == documentId else {
            onDocumentReadFailure?(documentId, error)
            return
        }
        pendingIssueNavigation = nil
        if pending.issueId == selectedIssueId,
           let issue = issues.first(where: { $0.id == pending.issueId }) {
            showIssueNavigationNotice(for: issue)
        }
    }

    func showIssueNavigationNotice(for issue: WorkbenchDiagnostic) {
        pendingIssueNavigation = nil
        issueNavigationNotice = IssueNavigationNotice(
            issueId: issue.id,
            fileName: issue.fileName
        )
    }

    func applyIssueSelection(_ issue: WorkbenchDiagnostic, to document: WorkbenchDocument) {
        guard var doc = documents[document.id] else { return }
        let text = DocumentEditorText.resolvedText(for: doc).text
        let ns = text as NSString
        let range = DocumentDiagnosticMarkers.markers(for: [issue], in: ns).first?.characterRange
            ?? DocumentDiagnosticMarkers.resolvedRange(for: issue, in: ns)
        guard let range else {
            showIssueNavigationNotice(for: issue)
            return
        }
        let clamped = DocumentEditorText.clampedSelection(range, in: text)
        doc.selection = WorkbenchSelection(clamped)
        let position = DocumentEditorText.lineColumn(
            forUTF16Location: clamped.location + clamped.length,
            in: text
        )
        doc.cursorLine = position.line
        doc.cursorColumn = position.column
        documents[doc.id] = doc
        if activeDocumentId != doc.id {
            if openDocumentIds.contains(doc.id) {
                activateDocument(doc.id)
            } else {
                showDocument(doc.id)
            }
        }
        issueNavigationNotice = nil
        issueNavigationRevealToken &+= 1
        focusedRegion = .editor
        notifySessionStateChange()
    }

    // MARK: Destination resolution

    private static func document(
        _ document: WorkbenchDocument,
        matchesIssue issue: WorkbenchDiagnostic
    ) -> Bool {
        if let issuePath = issue.path, let documentPath = document.fileURL?.path {
            return DiagnosticTargetIdentity.pathsMatch(issuePath, documentPath)
        }
        return document.fileName == issue.fileName
    }

    private func issueDocumentLocationPath(for document: WorkbenchDocument) -> String? {
        if let url = document.fileURL {
            return DiagnosticTargetIdentity.canonicalPath(url.path)
        }
        return issueDocumentLocationPath(forDocumentID: document.id)
    }

    private func issueDocumentLocationPath(forDocumentID raw: String) -> String? {
        if raw.hasPrefix("/") {
            return DiagnosticTargetIdentity.canonicalPath(raw)
        }
        if raw.hasPrefix("standalone.") {
            let path = String(raw.dropFirst("standalone.".count))
            if path.hasPrefix("/") {
                return DiagnosticTargetIdentity.canonicalPath(path)
            }
        }
        if let root = explorerRevealWorkspaceDirectory {
            if raw.hasPrefix("file.") {
                let relative = String(raw.dropFirst("file.".count))
                if !relative.isEmpty {
                    return DiagnosticTargetIdentity.canonicalPath(root + "/" + relative)
                }
            } else if !raw.hasPrefix("untitled."), raw.contains("/") {
                return DiagnosticTargetIdentity.canonicalPath(root + "/" + raw)
            }
        }
        return nil
    }

    private func resolveIssueDestination(for issue: WorkbenchDiagnostic) -> IssueDestination? {
        let rawPath = issue.path?.trimmingCharacters(in: .whitespacesAndNewlines)
        let issuePath: String? = {
            guard let rawPath, !rawPath.isEmpty else { return nil }
            let expanded = (rawPath as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                return DiagnosticTargetIdentity.canonicalPath(expanded)
            }
            if let root = explorerRevealWorkspaceDirectory {
                return DiagnosticTargetIdentity.canonicalPath(root + "/" + expanded)
            }
            return DiagnosticTargetIdentity.canonicalPath(expanded)
        }()

        if let issuePath {
            if let open = openDocuments.first(where: {
                issueDocumentLocationPath(for: $0) == issuePath
            }) {
                return .existing(open)
            }
            if let inMemory = documents.values.first(where: {
                issueDocumentLocationPath(for: $0) == issuePath
            }) {
                return .existing(inMemory)
            }
            if let documentID = loadableIssueDocumentID(matching: issuePath) {
                if let document = documents[documentID] {
                    return .existing(document)
                }
                return .loadable(documentID)
            }
        }

        let fileName = issue.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if issuePath == nil, !fileName.isEmpty,
           let destination = basenameIssueDestination(fileName: fileName) {
            return destination
        }

        if let issuePath, issueFileLoader != nil { return .loadable(issuePath) }
        return nil
    }

    private func loadableIssueDocumentID(matching canonicalPath: String) -> String? {
        if documentLoaders[canonicalPath] != nil {
            return canonicalPath
        }
        if let root = explorerRevealWorkspaceDirectory {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if canonicalPath.hasPrefix(prefix) {
                let relative = String(canonicalPath.dropFirst(prefix.count))
                for candidate in ["file." + relative, relative] where documentLoaders[candidate] != nil {
                    return candidate
                }
            }
        }
        let name = (canonicalPath as NSString).lastPathComponent
        for id in documentLoaders.keys where id.hasSuffix(name)
            && issueDocumentLocationPath(forDocumentID: id) == canonicalPath {
            return id
        }
        return nil
    }

    private func basenameIssueDestination(
        fileName: String
    ) -> IssueDestination? {
        var candidateIDs: [String] = []
        var seenIDs = Set<String>()
        func consider(_ id: String) {
            guard seenIDs.insert(id).inserted else { return }
            candidateIDs.append(id)
        }

        for document in documents.values where document.fileName == fileName {
            consider(document.id)
        }
        for mode in [WorkspaceExplorerMode.solutionView, .fileView] {
            collectBasenameCandidates(
                in: tree(for: mode),
                fileName: fileName,
                consider: consider
            )
        }
        for id in documentLoaders.keys {
            let candidateName = documents[id]?.fileName ?? (id as NSString).lastPathComponent
            if candidateName == fileName {
                consider(id)
            }
        }

        guard candidateIDs.count == 1, let id = candidateIDs.first else {
            return nil
        }
        if let document = documents[id] {
            return .existing(document)
        }
        if documentLoaders[id] != nil {
            return .loadable(id)
        }
        return nil
    }

    private func collectBasenameCandidates(
        in nodes: [WorkspaceTreeNode],
        fileName: String,
        consider: (String) -> Void
    ) {
        for node in nodes {
            if let id = node.documentId {
                let candidateName = documents[id]?.fileName
                    ?? (id as NSString).lastPathComponent
                if candidateName == fileName || node.name == fileName,
                   documents[id] != nil || documentLoaders[id] != nil {
                    consider(id)
                }
            }
            if !node.children.isEmpty {
                collectBasenameCandidates(
                    in: node.children,
                    fileName: fileName,
                    consider: consider
                )
            }
        }
    }
}
