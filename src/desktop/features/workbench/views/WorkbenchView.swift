import MinkDesignSystem
import SwiftUI

/// The complete Workbench shell: left rail, navigator sidebar, unified
/// toolbar, tab strip, breadcrumbs, editor, bottom console, properties
/// inspector, open-documents chooser, status strip, right inspector rail,
/// live window-mode adaptation, `#802` inactive window dimming, and
/// window-owned Domain 14 transition dialogs.
@MainActor
public struct WorkbenchView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    @Environment(\.minkTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @FocusState private var keyboardRegion: WorkbenchRegionFocus?
    @State private var isLanguageServicePopoverOpen: Bool
    @State private var dismissedBackgroundStopKeys: Set<String> = []
    public let showsWindowChrome: Bool
    public let isWindowActive: Bool
    public let isFullScreen: Bool
    public let showsShellToggles: Bool
    public let showsCollapsedBottomStrip: Bool
    public let usesLiveResponsiveLayout: Bool
    public let statusStripHeight: CGFloat
    public let usesCheckpointChrome: Bool
    public let chromeCornerRadius: CGFloat?
    public let transition: WorkbenchTransitionState?
    public let transitionActions: WorkbenchTransitionActions?
    public let onExitFullScreen: (() -> Void)?
    public let onOpenProject: (() -> Void)?
    public let onOpenFile: (() -> Void)?
    public let onNewFile: (() -> Void)?
    public let showsWorkspaceActionsOnEmpty: Bool
    public let onFocusNavigator: (() -> Void)?

    /// At compact widths the navigator and inspector start collapsed.
    public static let liveNarrowWidthThreshold: CGFloat = 820

    public init(
        viewModel: WorkbenchViewModel,
        showsWindowChrome: Bool = true,
        isWindowActive: Bool = true,
        isFullScreen: Bool = false,
        showsShellToggles: Bool = false,
        showsCollapsedBottomStrip: Bool = false,
        usesLiveResponsiveLayout: Bool = false,
        statusStripHeight: CGFloat = MinkMetrics.statusStripHeight,
        usesCheckpointChrome: Bool = false,
        chromeCornerRadius: CGFloat? = nil,
        transition: WorkbenchTransitionState? = nil,
        transitionActions: WorkbenchTransitionActions? = nil,
        onExitFullScreen: (() -> Void)? = nil,
        onOpenProject: (() -> Void)? = nil,
        onOpenFile: (() -> Void)? = nil,
        onNewFile: (() -> Void)? = nil,
        showsWorkspaceActionsOnEmpty: Bool = false,
        onFocusNavigator: (() -> Void)? = nil,
        initialLanguageServicePopoverOpen: Bool = false
    ) {
        self.viewModel = viewModel
        _isLanguageServicePopoverOpen = State(initialValue: initialLanguageServicePopoverOpen)
        self.showsWindowChrome = showsWindowChrome
        self.isWindowActive = isWindowActive
        self.isFullScreen = isFullScreen
        self.showsShellToggles = showsShellToggles
        self.showsCollapsedBottomStrip = showsCollapsedBottomStrip
        self.usesLiveResponsiveLayout = usesLiveResponsiveLayout
        self.statusStripHeight = statusStripHeight
        self.usesCheckpointChrome = usesCheckpointChrome
        self.chromeCornerRadius = chromeCornerRadius
        self.transition = transition
        self.transitionActions = transitionActions
        self.onExitFullScreen = onExitFullScreen
        self.onOpenProject = onOpenProject
        self.onOpenFile = onOpenFile
        self.onNewFile = onNewFile
        self.showsWorkspaceActionsOnEmpty = showsWorkspaceActionsOnEmpty
        self.onFocusNavigator = onFocusNavigator
    }

    /// Any debug session state that needs the shared debug toolbar cluster visible.
    private var hasDebugToolbarChrome: Bool {
        let controller = viewModel.debugController
        return controller.hasLiveSession
            || controller.isHistoricalMode
            || controller.isUnavailableDiagnosticOpen
    }

    private var activeTransition: WorkbenchTransitionState? {
        transitionActions == nil ? transition ?? viewModel.pendingTransition : transition
    }

    private var resolvedTransitionActions: WorkbenchTransitionActions {
        if let transitionActions {
            return transitionActions
        }
        return WorkbenchTransitionActions(
            onDontSave: { viewModel.confirmDontSaveAndCloseTab() },
            onCancelClose: { viewModel.cancelPendingTransition() },
            onSaveAndClose: { viewModel.confirmSaveAndCloseTab() },
            onDiscardEdits: { viewModel.discardRecoveredEdits() },
            onNotNow: { viewModel.deferRecoverEdits() },
            onReviewCopy: { _ = viewModel.reviewRecoveredCopy() }
        )
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height

            if usesLiveResponsiveLayout && viewModel.windowMode == .emptyWorkspace {
                ZStack {
                    WorkbenchEmptyWorkspaceView(
                        windowTitle: viewModel.workspaceTitle.isEmpty ? "Mink" : viewModel.workspaceTitle,
                        showsWindowChrome: showsWindowChrome,
                        isFullScreen: isFullScreen,
                        isWindowActive: isWindowActive,
                        onToggleSidebar: { viewModel.toggleSidebar() },
                        onSearch: { viewModel.requestSearch() },
                        onOverflowTapped: { viewModel.toggleOverflowMenu() },
                        onExitFullScreen: onExitFullScreen,
                        onOpenProject: onOpenProject,
                        onOpenFile: onOpenFile,
                        onNewFile: onNewFile,
                        sidebarWidth: viewModel.isSidebarVisible ? max(0, min(viewModel.sidebarWidth, width - 310)) : 0,
                        toolbarHeight: WorkbenchToolbarView.liveToolbarHeight
                    )
                    .overlay(alignment: .leading) {
                        if viewModel.isSidebarVisible {
                            WorkbenchNavigatorSidebarView(
                                viewModel: viewModel, isWindowActive: isWindowActive,
                                layoutStyle: .compactCheckpoint, onNewFile: onNewFile,
                                rowHeight: WorkbenchTreeRowView.liveRowHeight
                            )
                            .frame(width: max(0, min(viewModel.sidebarWidth, width - 310)))
                            .padding(.top, WorkbenchToolbarView.liveToolbarHeight)
                        }
                    }

                    debugOverlaySheets(width: width, height: height)

            if viewModel.testExplorerController.pendingAmbiguity != nil
                || viewModel.testExplorerController.pendingDeclarationChooser != nil {
                TestExplorerOverlaysView(viewModel: viewModel)
                    .frame(width: width, height: height)
            }

            if let activeTransition {
                        WorkbenchTransitionDialogHost(
                            transition: activeTransition,
                            actions: resolvedTransitionActions
                        )
                    }
                }
                .frame(width: width, height: height)
            } else if usesLiveResponsiveLayout,
                      viewModel.windowMode == .standalone,
                      let standaloneDocument = viewModel.activeDocument ?? viewModel.openDocuments.first {
                ZStack {
                    WorkbenchStandaloneDocumentView(
                        document: standaloneDocument,
                        editorModel: viewModel, onNewFile: onNewFile,
                        currentLineNumber: standaloneDocument.cursorLine,
                        showsWindowChrome: showsWindowChrome,
                        isFullScreen: isFullScreen,
                        isWindowActive: isWindowActive,
                        isSearchFocused: viewModel.focusedRegion == .toolbar,
                        toolbarHeight: WorkbenchToolbarView.liveToolbarHeight,
                        onSearch: { viewModel.requestSearch() },
                        onOverflowTapped: { viewModel.toggleOverflowMenu() },
                        onExitFullScreen: onExitFullScreen
                    )

                    debugOverlaySheets(width: width, height: height)

                    if viewModel.testExplorerController.pendingAmbiguity != nil
                || viewModel.testExplorerController.pendingDeclarationChooser != nil {
                TestExplorerOverlaysView(viewModel: viewModel)
                    .frame(width: width, height: height)
            }

            if let activeTransition {
                        WorkbenchTransitionDialogHost(
                            transition: activeTransition,
                            actions: resolvedTransitionActions
                        )
                    }
                }
                .frame(width: width, height: height)
            } else if usesLiveResponsiveLayout && usesCheckpointChrome && width < Self.liveNarrowWidthThreshold {
                ZStack {
                    WorkbenchCheckpointNarrowShellView(
                        viewModel: viewModel,
                        showsWindowChrome: showsWindowChrome && !isFullScreen,
                        isFullScreen: isFullScreen,
                        isWindowActive: isWindowActive,
                        highlightedOverflowAction: nil,
                        onToggleSidebar: { viewModel.toggleSidebar() },
                        onSelectTab: { viewModel.activateDocument($0) },
                        onCloseTab: { viewModel.requestCloseTab($0) },
                        onOpenDocumentsChooser: { viewModel.toggleDocumentChooser() },
                        onSelectConfiguration: { viewModel.toggleBuildConfiguration() },
                        onBuild: { viewModel.triggerBuild() },
                        onRun: { viewModel.toggleRunPause() },
                        onSearch: { viewModel.requestSearch() },
                        onToggleOverflow: { viewModel.toggleOverflowMenu() },
                        onOverflowAction: { action in
                            handleOverflowAction(action)
                        },
                        onExitFullScreen: onExitFullScreen
                    )
                    debugOverlaySheets(width: width, height: height)

                    if viewModel.testExplorerController.pendingAmbiguity != nil
                || viewModel.testExplorerController.pendingDeclarationChooser != nil {
                TestExplorerOverlaysView(viewModel: viewModel)
                    .frame(width: width, height: height)
            }

            if let activeTransition {
                        WorkbenchTransitionDialogHost(
                            transition: activeTransition,
                            actions: resolvedTransitionActions
                        )
                    }
                }
                .frame(width: width, height: height)
            } else {
                let scale = usesLiveResponsiveLayout ? CGFloat(viewModel.appZoomPercent) / 100 : 1
                let logicalWidth = usesLiveResponsiveLayout ? max(720, width / scale) : width
                let logicalHeight = usesLiveResponsiveLayout ? max(480, height / scale) : height
                let compact = usesLiveResponsiveLayout && logicalWidth < Self.liveNarrowWidthThreshold
                let compactToolbar = usesLiveResponsiveLayout
                    && !hasDebugToolbarChrome
                    && logicalWidth < (viewModel.runState == .ready ? 1080 : 1216)
                let workspace = fullWorkbenchBody(width: logicalWidth, height: logicalHeight, compact: compact)
                    .coordinateSpace(name: "workbench")
                    .environment(\.displayScale, displayScale * scale)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: logicalWidth * scale, height: logicalHeight * scale, alignment: .topLeading)

                Group {
                    if logicalWidth * scale > width + 0.5 || logicalHeight * scale > height + 0.5 {
                        ScrollView([.horizontal, .vertical]) { workspace }
                    } else {
                        workspace
                    }
                }
                .onChange(of: compact, initial: true) { _, value in
                    if usesLiveResponsiveLayout { viewModel.setCompactLayout(value) }
                }
                .onChange(of: compactToolbar, initial: true) { _, value in
                    if usesLiveResponsiveLayout { viewModel.usesCompactToolbar = value }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.workbenchFocus, usesLiveResponsiveLayout ? $keyboardRegion : nil)
        .onChange(of: viewModel.focusedRegion, initial: true) { _, region in
            if usesLiveResponsiveLayout { keyboardRegion = region }
        }
        .onChange(of: viewModel.isDocumentChooserOpen) { wasOpen, isOpen in
            if usesLiveResponsiveLayout && wasOpen && !isOpen {
                Task { @MainActor in keyboardRegion = .editor }
            }
        }
        .onChange(of: keyboardRegion) { _, region in
            if let region { viewModel.focusRegion(region) }
        }
        .onChange(of: viewModel.languageStatus.state) { _, state in
            if state == "idle" {
                isLanguageServicePopoverOpen = false
            }
        }
        .overlay {
            if let tools = viewModel.workspaceTools,
               let request = tools.pendingTrustRequest {
                WorkspaceTrustPromptView(
                    request: request,
                    isGranting: tools.isGrantingTrust,
                    errorMessage: tools.lastErrorMessage,
                    onTrust: {
                        Task { await tools.grantPendingTrust() }
                    },
                    onCancel: {
                        tools.dismissTrustPrompt()
                    }
                )
            }
        }
        .onExitCommand {
            handleWorkbenchExitCommand()
        }
    }

    @ViewBuilder
    private func fullWorkbenchBody(width: CGFloat, height: CGFloat, compact: Bool) -> some View {
        let railWidth = compact ? 0 : MinkMetrics.toolRailWidth
        let reservedInspector = viewModel.isInspectorVisible ? WorkbenchPropertiesModel.minimumWidth : 0
        let editorScale = usesLiveResponsiveLayout ? CGFloat(viewModel.editorZoomPercent) / 100 : 1
        let appScale = usesLiveResponsiveLayout ? CGFloat(viewModel.appZoomPercent) / 100 : 1
        let availableSidebarWidth = max(0, width - 2 * railWidth - 280 - reservedInspector)
        let nuGetManagerController = viewModel.selectedLeftRailTab == .nuGetManager
            ? viewModel.nuGet : nil
        let sidebarWidth: CGFloat = {
            guard viewModel.isSidebarVisible, nuGetManagerController == nil else { return 0 }
            return viewModel.effectiveSidebarWidth(forAvailableWidth: availableSidebarWidth)
        }()
        let centralX: CGFloat = railWidth + sidebarWidth
        let rightRailX = width - railWidth
        let centralWidth = max(0, rightRailX - centralX)
        let showsCompactToolbar = usesLiveResponsiveLayout
            && !hasDebugToolbarChrome
            && width < (viewModel.runState == .ready ? 1080 : 1216)
        let liveToolbarHeight = showsCompactToolbar
            ? WorkbenchCheckpointCompactToolbarView.height
            : WorkbenchToolbarView.liveToolbarHeight
        let toolbarHeight = usesLiveResponsiveLayout ? liveToolbarHeight : MinkMetrics.toolbarHeight
        let toolsBarHeight: CGFloat = viewModel.workspaceTools?.showsToolNotice == true ? WorkspaceTrustBarView.height : 0
        let contentTop = toolbarHeight + toolsBarHeight
        let statusHeight = statusStripHeight
        let contentBottom = height - statusHeight
        let railHeight = max(0, contentBottom - toolbarHeight)
        let tabScale = usesLiveResponsiveLayout ? max(1, MinkTypography.effectiveTextScale(
            explicit: nil, environment: textScale, dynamicTypeSize: dynamicTypeSize
        )) : 1
        let tabHeight = usesLiveResponsiveLayout
            ? MinkTypography.toolHeaderHeight(forTextScale: tabScale) : WorkbenchTabStripView.height
        let breadcrumbHeight: CGFloat = 31
        let inspectorWidth = viewModel.effectiveInspectorWidth(
            forAvailableWidth: max(0, centralWidth - 280)
        )
        let editorColumnWidth = max(0, centralWidth - inspectorWidth)
        let inspectorX = centralX + editorColumnWidth
        let showsFrameworkBanner = viewModel.buildRun?.frameworkResetNotice != nil
        let noDocumentBannerOffset: CGFloat = showsFrameworkBanner && !viewModel.hasOpenDocuments ? 31 : 0
        let bannerTop = contentTop + (viewModel.hasOpenDocuments ? tabHeight + breadcrumbHeight : noDocumentBannerOffset)
        let hasDisplayedDocument = viewModel.hasOpenDocuments && viewModel.activeDocument != nil
        let activeDebugSession = viewModel.debugController.activeSession
        let attachedDebugSession = activeDebugSession.flatMap { session in
            session.ownership == .attached && !session.stage.isTerminal ? session : nil
        }
        let bannerLayout = WorkbenchEditorBannerLayout(
            showsHistoricalBanner: hasDisplayedDocument && viewModel.debugController.isHistoricalMode,
            showsAttachedNotice: hasDisplayedDocument && attachedDebugSession != nil,
            showsHotReloadNotice: hasDisplayedDocument && viewModel.debugController.showsAppliedWhilePausedNotice
        )
        let editorTop = bannerTop + bannerLayout.totalHeight
        let availableEditorAndPanelHeight = max(0, contentBottom - editorTop)
        let showsReferences = viewModel.referencesController.isPresented
        let showsCollapsedStrip = showsCollapsedBottomStrip && !showsReferences
            && viewModel.hasOpenDocuments
            && !viewModel.bottomPanelVisible
        let collapsedStripHeight: CGFloat = showsCollapsedStrip
            ? WorkbenchBottomPanelView.collapsedStripHeight
            : 0
        let effectivePanelHeight = showsReferences
            ? min(329, availableEditorAndPanelHeight * 0.55)
            : viewModel.clampedBottomPanelHeight(forAvailableHeight: availableEditorAndPanelHeight)
        let editorHeight = max(
            0,
            availableEditorAndPanelHeight - effectivePanelHeight - collapsedStripHeight
        )
        let shell = ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.canvas.color)
                .frame(width: width, height: height)

            if viewModel.isSidebarVisible && nuGetManagerController == nil {
                let inset = compact ? toolbarHeight : 0
                Group {
                    if viewModel.selectedLeftRailTab == .explorer {
                        WorkbenchNavigatorSidebarView(
                            viewModel: viewModel,
                            isWindowActive: isWindowActive,
                            layoutStyle: compact ? .compactCheckpoint : (usesCheckpointChrome ? .checkpoint : .standard),
                            onNewFile: onNewFile,
                            toolbarHeight: toolbarHeight,
                            rowHeight: usesLiveResponsiveLayout ? WorkbenchTreeRowView.liveRowHeight : WorkbenchTreeRowView.referenceRowHeight
                        )
                    } else {
                        toolPanel(viewModel.selectedLeftRailTab)
                            .workbenchRegion(.sidebar)
                            .padding(.top, toolbarHeight - inset)
                    }
                }
                .frame(width: sidebarWidth, height: contentBottom - inset)
                .overlay(alignment: .trailing) {
                    if sidebarWidth > 0 && (compact || viewModel.selectedLeftRailTab != .explorer) {
                        WorkbenchPanelDivider.sidebar(viewModel, width: sidebarWidth)
                    }
                }
                .offset(x: railWidth, y: inset)
            }

            if !compact {
                ScrollView(.vertical, showsIndicators: false) {
                    WorkbenchLeftToolRailView(
                        viewModel: viewModel,
                        isWindowActive: isWindowActive,
                        isFullScreen: isFullScreen
                    )
                    .frame(width: railWidth, height: max(600, railHeight))
                }
                .frame(width: railWidth, height: railHeight)
                .offset(y: toolbarHeight)

                WorkbenchRightToolRailView(
                    viewModel: viewModel,
                    isWindowActive: isWindowActive,
                    selectedTab: viewModel.isInspectorVisible ? viewModel.selectedRightRailTab : nil,
                    isFullScreen: isFullScreen
                )
                .frame(width: railWidth, height: railHeight)
                .offset(x: rightRailX, y: toolbarHeight)
            }

            if showsCompactToolbar {
                WorkbenchCheckpointCompactToolbarView(
                    viewModel: viewModel,
                    showsTrafficLights: showsWindowChrome && !isFullScreen,
                    isFullScreen: isFullScreen,
                    isWindowActive: isWindowActive,
                    onToggleOverflow: { viewModel.toggleOverflowMenu() },
                    onExitFullScreen: onExitFullScreen
                )
                .frame(width: width, height: toolbarHeight)
                .workbenchRegion(.toolbar)
            } else {
                WorkbenchToolbarView(
                    viewModel: viewModel,
                    leadingSafeInset: 0,
                    showsShellToggles: showsShellToggles,
                    isFullScreen: isFullScreen,
                    isInspectorVisible: viewModel.isInspectorVisible,
                    isWindowToolbar: true,
                    showsTrafficLights: showsWindowChrome && !isFullScreen,
                    isWindowActive: isWindowActive,
                    isCheckpointChrome: usesCheckpointChrome,
                    toolbarHeight: toolbarHeight,
                    usesLiveLayout: usesLiveResponsiveLayout,
                    onToggleSidebar: { viewModel.toggleSidebar() },
                    onToggleInspector: { viewModel.toggleInspector() },
                    onOverflowTapped: { viewModel.toggleOverflowMenu() },
                    onExitFullScreen: onExitFullScreen
                )
                .frame(width: width, height: toolbarHeight)
                .workbenchRegion(.toolbar)
                .offset(x: 0, y: 0)
            }

            if let tools = viewModel.workspaceTools, tools.showsToolNotice {
                WorkspaceTrustBarView(tools: tools)
                    .frame(width: editorColumnWidth, height: toolsBarHeight)
                    .offset(x: centralX, y: toolbarHeight)
            }

            if let nuGet = nuGetManagerController {
                let nuGetBottomHeight = (viewModel.bottomPanelVisible && effectivePanelHeight > 0)
                    ? effectivePanelHeight
                    : 0
                NuGetManagerView(
                    controller: nuGet,
                    onRestorePackages: { viewModel.restorePackagesFromNuGet() },
                    onOpenFile: { viewModel.openNuGetFile($0) }
                )
                .frame(width: editorColumnWidth, height: max(0, contentBottom - contentTop - nuGetBottomHeight))
                .background(MinkPalette.canvas.color)
                .workbenchRegion(.editor)
                .offset(x: centralX, y: contentTop)
            }

            if nuGetManagerController == nil && viewModel.hasOpenDocuments {
                if showsShellToggles || usesCheckpointChrome {
                    WorkbenchTabStripView(
                        viewModel: viewModel,
                        presentationState: .enhanced(
                            TabStripEnhancedConfiguration(
                                parentHints: [WorkbenchCheckpointFixtures.invoiceDocumentID: "Models"],
                                isChooserOpen: viewModel.isDocumentChooserOpen,
                                showsActiveCleanCloseButton: viewModel.showsActiveCleanTabCloseButton,
                                scrollsToActiveTab: usesLiveResponsiveLayout,
                                showsCheckpointPinnedBoundary: usesCheckpointChrome
                            )
                        ),
                        onNewDocument: onNewFile,
                        onToggleChooser: { viewModel.toggleDocumentChooser() },
                        onCloseDocument: { doc in viewModel.requestCloseTab(doc.id) },
                        height: tabHeight, textScale: tabScale
                    )
                    .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                    .frame(width: editorColumnWidth, height: tabHeight)
                    .offset(x: centralX, y: contentTop)
                } else {
                    WorkbenchTabStripView(
                        viewModel: viewModel,
                        onNewDocument: onNewFile,
                        onCloseDocument: { doc in viewModel.requestCloseTab(doc.id) },
                        height: tabHeight
                    )
                    .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                    .frame(width: editorColumnWidth, height: tabHeight)
                    .offset(x: centralX, y: contentTop)
                }

                if let document = viewModel.activeDocument {
                    let showingOutline = viewModel.isInspectorVisible && viewModel.selectedRightRailTab == .outline
                    Group {
                        if showingOutline {
                            WorkbenchCheckpointBreadcrumbBarView(document: viewModel.outlineBreadcrumbDocument(document))
                        } else if usesCheckpointChrome {
                            WorkbenchCheckpointBreadcrumbBarView(document: document)
                        } else {
                            WorkbenchBreadcrumbBarView(document: document)
                        }
                    }
                    .frame(width: editorColumnWidth, height: breadcrumbHeight)
                    .offset(x: centralX, y: contentTop + tabHeight)

                    if usesCheckpointChrome {
                        WorkbenchShellSourceEditorCanvas(
                            document: document,
                            codeFontSize: 15,
                            lineHeight: 22,
                            characterAdvance: 9,
                            currentLineNumber: document.cursorLine,
                            showsCodeLens: true,
                            showsCaret: viewModel.showsEditorCaret && viewModel.focusedRegion == .editor
                        )
                        .frame(width: editorColumnWidth, height: editorHeight)
                        .workbenchRegion(.editor)
                        .offset(x: centralX, y: editorTop)
                    } else {
                        Group {
                            if document.editableText != nil, usesLiveResponsiveLayout {
                                NativeDocumentEditor(viewModel: viewModel, document: document,
                                                     session: viewModel.editorSession(for: document.id))
                                    .overlay {
                                        if viewModel.canUseSourceCommands, let workspace = viewModel.languageWorkspace {
                                            SourceActionsView(model: viewModel, document: document, actions: workspace.sourceActions)
                                        }
                                    }
                                    .id(document.id)
                            } else {
                                WorkbenchCodeEditorView(
                                    document: document,
                                    openDocumentIds: viewModel.openDocumentIds,
                                    showsCaret: keyboardRegion == .editor && isWindowActive,
                                    onCaretChange: { id, line, column in
                                        keyboardRegion = .editor
                                        viewModel.updateCursor(line: line, column: column, for: id)
                                    },
                                    onScrollChange: { id, offset in viewModel.updateScrollOffset(offset, for: id) },
                                    usesLiveTypography: usesLiveResponsiveLayout,
                                    textScale: editorScale == 1 ? nil : editorScale,
                                    completionController: viewModel.completionController,
                                    quickInfoController: viewModel.quickInfoController,
                                    isAssistanceEnabled: viewModel.supportsLanguageIntelligence(for: document)
                                )
                                    .environment(\.displayScale, displayScale * appScale)
                            }
                        }
                            .frame(width: editorColumnWidth, height: editorHeight, alignment: .topLeading)
                            .clipped()
                            .workbenchRegion(.editor)
                            .offset(x: centralX, y: editorTop)
                    }
                    if bannerLayout.showsHistoricalBanner {
                        DebugHistoricalBannerView(
                            controller: viewModel.debugController,
                            onOpenSourceLocation: { file, line in
                                viewModel.debugController.onOpenLocation?(file, line, nil)
                            }
                        )
                        .frame(width: editorColumnWidth, height: WorkbenchEditorBannerLayout.historicalHeight)
                        .offset(
                            x: centralX,
                            y: bannerTop + (bannerLayout.historicalOffsetY ?? 0)
                        )
                    }
                    if bannerLayout.showsAttachedNotice, let attachedSession = attachedDebugSession {
                        attachedSessionNoticeStrip(attachedSession)
                            .frame(width: editorColumnWidth, height: WorkbenchEditorBannerLayout.attachedNoticeHeight)
                            .offset(
                                x: centralX,
                                y: bannerTop + (bannerLayout.attachedNoticeOffsetY ?? 0)
                            )
                    }
                    if bannerLayout.showsHotReloadNotice {
                        DebugHotReloadPausedNoticeView(controller: viewModel.debugController)
                            .frame(width: editorColumnWidth, height: WorkbenchEditorBannerLayout.hotReloadNoticeHeight)
                            .offset(
                                x: centralX,
                                y: bannerTop + (bannerLayout.hotReloadNoticeOffsetY ?? 0)
                            )
                    }
                } else {
                    WorkbenchEmptyEditorView(
                        showsWorkspaceActions: showsWorkspaceActionsOnEmpty,
                        workspaceTitle: emptyWorkspaceSolutionTitle,
                        onOpenFile: onOpenFile,
                        onFocusNavigator: {
                            if let onFocusNavigator {
                                onFocusNavigator()
                            } else {
                                viewModel.focusRegion(.sidebar)
                            }
                        }
                    )
                        .frame(
                            width: editorColumnWidth,
                            height: availableEditorAndPanelHeight
                        )
                        .workbenchRegion(.editor)
                        .offset(x: centralX, y: editorTop)
                }
            } else if nuGetManagerController == nil {
                WorkbenchEmptyEditorView(
                    showsWorkspaceActions: showsWorkspaceActionsOnEmpty,
                    workspaceTitle: emptyWorkspaceSolutionTitle,
                    onOpenFile: onOpenFile,
                    onFocusNavigator: {
                        if let onFocusNavigator {
                            onFocusNavigator()
                        } else {
                            viewModel.focusRegion(.sidebar)
                        }
                    }
                )
                    .frame(width: editorColumnWidth, height: editorHeight)
                    .workbenchRegion(.editor)
                    .offset(x: centralX, y: contentTop)
            }

            if nuGetManagerController == nil,
               let buildRun = viewModel.buildRun, buildRun.frameworkResetNotice != nil {
                FrameworkResetNoticeBanner(buildRun: buildRun)
                    .frame(width: editorColumnWidth, height: 31)
                    .offset(
                        x: centralX,
                        y: contentTop + (viewModel.hasOpenDocuments ? tabHeight : 0)
                    )
            }

            if nuGetManagerController == nil && showsReferences {
                ReferencesView(model: viewModel, controller: viewModel.referencesController)
                    .frame(width: editorColumnWidth, height: effectivePanelHeight)
                    .clipped()
                    .workbenchRegion(.bottomPanel)
                    .offset(x: centralX, y: editorTop + editorHeight)
            } else if viewModel.bottomPanelVisible && effectivePanelHeight > 0 {
                let panelY = nuGetManagerController != nil
                    ? max(contentTop, contentBottom - effectivePanelHeight)
                    : editorTop + editorHeight
                WorkbenchBottomPanelView(
                    viewModel: viewModel,
                    availableHeight: availableEditorAndPanelHeight,
                    style: (usesCheckpointChrome || viewModel.buildRun != nil) ? .checkpointOutput : .standard,
                    usesLiveLayout: usesLiveResponsiveLayout
                )
                .frame(width: editorColumnWidth, height: effectivePanelHeight)
                .workbenchRegion(.bottomPanel)
                .offset(x: centralX, y: panelY)
            } else if nuGetManagerController == nil && showsCollapsedStrip {
                WorkbenchBottomPanelView(
                    viewModel: viewModel,
                    presentationMode: .collapsedStrip,
                    issueCount: viewModel.issues.count
                )
                .frame(width: editorColumnWidth, height: collapsedStripHeight)
                .offset(x: centralX, y: contentBottom - collapsedStripHeight)
            }

            if viewModel.isInspectorVisible && inspectorWidth > 0 {
                Group {
                    if viewModel.selectedRightRailTab == .properties {
                        WorkbenchPropertiesInspectorView(model: viewModel.propertiesModel, usesLiveLayout: usesLiveResponsiveLayout)
                    } else {
                        toolPanel(viewModel.selectedRightRailTab)
                    }
                }
                .frame(width: inspectorWidth, height: railHeight)
                .overlay(alignment: .leading) {
                    if viewModel.selectedRightRailTab == .tests {
                        WorkbenchPanelDivider.testExplorerInspector(viewModel, width: inspectorWidth)
                    } else if viewModel.selectedRightRailTab != .properties {
                        WorkbenchPanelDivider.inspector(viewModel.propertiesModel, width: inspectorWidth)
                    }
                }
                .workbenchRegion(.inspector)
                .offset(x: inspectorX, y: toolbarHeight)

                if usesCheckpointChrome || usesLiveResponsiveLayout {
                    Rectangle()
                        .fill(MinkPalette.line.color)
                        .frame(width: 1, height: max(0, contentBottom - toolbarHeight))
                        .offset(x: (inspectorX * displayScale).rounded() / displayScale, y: toolbarHeight)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                WorkbenchPropertiesResizeOverlayView(
                    resizeState: viewModel.propertiesModel.resizeState,
                    boundaryX: inspectorX,
                    topY: toolbarHeight,
                    height: max(0, contentBottom - toolbarHeight),
                    keyboardResizeWidth: viewModel.propertiesModel.isKeyboardResizing
                        ? viewModel.propertiesModel.inspectorWidth
                        : nil
                )
            }

            WorkbenchStatusStripView(
                viewModel: viewModel,
                style: usesCheckpointChrome || usesLiveResponsiveLayout ? .checkpoint : .legacy,
                height: statusHeight,
                metricsText: compact ? viewModel.compactStatusMetricsText : viewModel.statusMetricsText,
                languageServicePopoverPresented: $isLanguageServicePopoverOpen,
                onSelectLanguage: { language in
                    if let documentId = viewModel.activeDocumentId {
                        viewModel.setDocumentLanguage(language, for: documentId)
                    }
                }
            )
            .frame(width: width, height: statusHeight)
            .offset(x: 0, y: contentBottom)

            if usesCheckpointChrome && viewModel.isWorkspaceTitleTooltipVisible {
                let titleOriginX: CGFloat = isFullScreen ? 118 : 160
                WorkbenchTooltipPopoverView(
                    text: viewModel.workspaceTitle,
                    width: WorkbenchTooltipPopoverView.measuredWidth(
                        for: viewModel.workspaceTitle,
                        minimum: 362
                    )
                )
                .offset(x: titleOriginX - 2, y: toolbarHeight - 4)
            }

            if viewModel.isNavigationForwardTooltipVisible, viewModel.canGoForward,
               let label = viewModel.navigationForwardDestinationLabel {
                let toolbarBaseX: CGFloat = isFullScreen ? 40 : 82
                NavigationForwardTooltipView(text: label)
                    .offset(x: toolbarBaseX + 29, y: 46)
            }

            if usesLiveResponsiveLayout && (viewModel.isZoomPopoverOpen || viewModel.isStatusDetailOpen || viewModel.isOverflowMenuOpen || viewModel.isDocumentChooserOpen || isLanguageServicePopoverOpen) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { dismissPopovers() }
                    .onExitCommand { dismissPopovers() }
                    .accessibilityHidden(true)
            }

            if viewModel.isStatusDetailOpen {
                WorkbenchTooltipPopoverView(
                    text: viewModel.statusDetailText,
                    width: WorkbenchTooltipPopoverView.measuredWidth(
                        for: viewModel.statusDetailText,
                        minimum: 398
                    )
                )
                .offset(x: max(12, width - 420), y: contentBottom - 10 - 30)
            }

            if viewModel.isZoomPopoverOpen {
                let statusShift = WorkbenchStatusStripView.leadingStatusShift(
                    for: viewModel.buildRun,
                    availableWidth: width
                )
                WorkbenchZoomPopoverView(viewModel: viewModel, showsShadow: true)
                    .offset(x: 183 + statusShift, y: contentBottom - 8 - MinkMetrics.zoomPopoverSize.height)
            }

            if isLanguageServicePopoverOpen {
                let snapshot = viewModel.languageStatus
                if snapshot.isCompanionUnavailable {
                    let activeItems = snapshot.activeCapabilities.enumerated().map { index, title in
                        CompanionCapabilityItem(id: "active-\(index)", title: title, isAvailable: true)
                    }
                    let unavailableItems = snapshot.unavailableCapabilities.enumerated().map { index, title in
                        CompanionCapabilityItem(id: "unavailable-\(index)", title: title, isAvailable: false)
                    }
                    let capabilities = (activeItems + unavailableItems).isEmpty
                        ? CompanionCapabilityItem.defaultItems
                        : (activeItems + unavailableItems)
                    CompanionProviderUnavailablePopoverView(
                        languageName: snapshot.languageDisplayName,
                        fileName: viewModel.activeDocument?.fileName ?? "",
                        projectName: snapshot.project.isEmpty ? viewModel.workspaceTitle : snapshot.project,
                        capabilities: capabilities,
                        onOpenExtensions: {
                            WorkbenchLanguageServiceActions.postShowExtensions()
                            isLanguageServicePopoverOpen = false
                        },
                        onKeepLocalMode: { isLanguageServicePopoverOpen = false },
                        onDismiss: { isLanguageServicePopoverOpen = false }
                    )
                    .offset(
                        x: 12,
                        y: contentBottom
                            - WorkbenchLanguageServiceLayout.popoverGap
                            - CompanionProviderUnavailablePopoverView.cardSize.height
                    )
                } else {
                    let presentation = snapshot.presentation(fileName: viewModel.activeDocument?.fileName ?? "")
                    if presentation.isVisible {
                        let popoverSize = WorkbenchLanguageServiceLayout.popoverSize(for: presentation)
                        WorkbenchLanguageServicePopoverView(
                            snapshot: snapshot,
                            fileName: viewModel.activeDocument?.fileName ?? "",
                            onRetry: { viewModel.retryLanguageService() },
                            onDismiss: { isLanguageServicePopoverOpen = false },
                            onOpenExtensions: {
                                WorkbenchLanguageServiceActions.postShowExtensions()
                                isLanguageServicePopoverOpen = false
                            },
                            onTrustWorkspace: {
                                isLanguageServicePopoverOpen = false
                                viewModel.workspaceTools?.requestWorkspaceTrust()
                            }
                        )
                        .offset(
                            x: 12,
                            y: contentBottom
                                - WorkbenchLanguageServiceLayout.popoverGap
                                - popoverSize.height
                        )
                    }
                }
            }

            if viewModel.isDocumentChooserOpen {
                if usesCheckpointChrome {
                    let chooserX = max(16, rightRailX - WorkbenchFilteredDocumentsChooserView.width - 16)
                    WorkbenchFilteredDocumentsChooserView(
                        state: viewModel.documentChooserState,
                        showsSearchFocus: true,
                        onSelectDocument: { selectedId in
                            viewModel.activateDocument(selectedId)
                            viewModel.dismissDocumentChooser()
                        },
                        onDismiss: {
                            viewModel.dismissDocumentChooser()
                        }
                    )
                    .offset(x: chooserX, y: contentTop + tabHeight - 1)
                } else {
                    let chooserX = max(16, rightRailX - WorkbenchDocumentChooserView.width - 8)
                    WorkbenchDocumentChooserView(
                        state: viewModel.documentChooserState,
                        showsInitialFocusRing: true,
                        onSelectDocument: { selectedId in
                            viewModel.activateDocument(selectedId)
                            viewModel.dismissDocumentChooser()
                        },
                        onDismiss: {
                            viewModel.dismissDocumentChooser()
                        }
                    )
                    .offset(x: chooserX, y: contentTop + tabHeight - 3)
                }
            }

            if let menuDocument = viewModel.activeTabContextMenuDocument,
               let menuLayout = WorkbenchTabStripView.computeEnhancedLayouts(
                   documents: viewModel.openDocuments,
                   activeDocumentId: viewModel.activeDocumentId, textScale: tabScale
               ).first(where: { $0.id == menuDocument.id }) {
                WorkbenchTabCommandsPopoverView(
                    document: menuDocument,
                    focusedCommandIndex: viewModel.focusedTabContextCommandIndex,
                    onSelectCommand: { command in
                        handleTabContextCommand(command, documentId: menuDocument.id)
                    },
                    onDismiss: { viewModel.dismissTabContextMenu() }
                )
                .offset(
                    x: centralX + menuLayout.x + 28,
                    y: contentTop + tabHeight - 4
                )
            }

            if let closeId = viewModel.keyboardFocusedCloseTabId,
               let closeDocument = viewModel.documents[closeId],
               let closeLayout = WorkbenchTabStripView.computeEnhancedLayouts(
                   documents: viewModel.openDocuments,
                   activeDocumentId: viewModel.activeDocumentId, textScale: tabScale
               ).first(where: { $0.id == closeId }) {
                let tooltipText = closeDocument.isDirty
                    ? "Close \(closeDocument.fileName) · Unsaved changes"
                    : "Close \(closeDocument.fileName)"
                let tooltipWidth = WorkbenchTooltipPopoverView.measuredWidth(
                    for: tooltipText,
                    minimum: 0,
                    font: WorkbenchNSFonts.ui12Regular
                ) + 1
                WorkbenchTooltipPopoverView(
                    text: tooltipText,
                    width: tooltipWidth,
                    font: WorkbenchNSFonts.ui12Regular,
                    textVerticalOffset: -1
                )
                .offset(
                    x: centralX + closeLayout.x + closeLayout.width - 63,
                    y: contentTop + tabHeight + 1
                )
            }

            if viewModel.isOverflowMenuOpen {
                let overflowStyle: WorkbenchOverflowMenuStyle = showsCompactToolbar ? .compactCheckpoint : .standard
                let overflowSize = showsCompactToolbar
                    ? WorkbenchToolbarOverflowMenuView.compactCheckpointSize
                    : WorkbenchToolbarOverflowMenuView.referenceSize
                let menuX = max(12, width - overflowSize.width - 18)
                WorkbenchToolbarOverflowMenuView(
                    destinationName: viewModel.destinationName,
                    isNavigatorVisible: viewModel.isSidebarVisible,
                    isInspectorVisible: viewModel.isInspectorVisible,
                    isTerminalVisible: viewModel.bottomPanelVisible && viewModel.activeBottomPanelTab == .terminal,
                    style: overflowStyle,
                    onSelectAction: { action in
                        handleOverflowAction(action)
                    }
                )
                .offset(x: menuX, y: showsCompactToolbar ? 38 : toolbarHeight - 7)
            }

            if let buildRun = viewModel.buildRun {
                let anchors = WorkbenchToolbarView.buildRunPopoverAnchors(
                    width: width,
                    buildRun: buildRun,
                    workspaceTitle: viewModel.workspaceTitle,
                    branchName: viewModel.branchName,
                    isWindowToolbar: true,
                    isFullScreen: isFullScreen,
                    showsShellToggles: showsShellToggles
                )
                let pickerMaxWidth = max(320, min(480, width - 16))
                let pickerWidth = BuildRunTargetPickerView.preferredWidth(
                    for: buildRun,
                    maxWidth: pickerMaxWidth
                )
                let isMalformed = buildRun.selectedProfile?.validationError != nil
                    || buildRun.malformedProfileError != nil
                let popoverTop = toolbarHeight + 4
                let maxPopoverHeight = max(180, contentBottom - popoverTop - 12)

                if buildRun.isTargetPickerOpen || (buildRun.isLaunchProfilePopoverOpen && !isMalformed) {
                    Color.clear
                        .frame(width: width, height: height)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            buildRun.dismissTargetPicker()
                            buildRun.dismissLaunchProfilePopover()
                        }
                        .accessibilityHidden(true)
                }

                if buildRun.isTargetPickerOpen {
                    BuildRunTargetPickerView(
                        buildRun: buildRun,
                        maxHeight: min(440, maxPopoverHeight),
                        maxWidth: pickerMaxWidth
                    )
                        .offset(
                            x: min(max(8, anchors.pillX), max(8, width - pickerWidth - 8)),
                            y: popoverTop
                        )
                }
                if buildRun.isLaunchProfilePopoverOpen {
                    if isMalformed {
                        ZStack {
                            MinkPalette.dialogScrim.color
                                .onTapGesture { buildRun.dismissLaunchProfilePopover() }
                                .accessibilityHidden(true)
                            BuildRunLaunchProfileView(buildRun: buildRun, maxHeight: maxPopoverHeight)
                        }
                        .frame(width: width, height: height)
                    } else {
                        BuildRunLaunchProfileView(
                            buildRun: buildRun,
                            maxHeight: min(520, maxPopoverHeight)
                        )
                            .offset(
                                x: min(max(8, anchors.profileX), max(8, width - 440 - 8)),
                                y: popoverTop
                            )
                    }
                }
                if buildRun.saveGuardState != nil {
                    BuildRunSaveGuardView(
                        buildRun: buildRun,
                        workspaceName: viewModel.workspaceDisplayName ?? viewModel.workspaceTitle
                    )
                    .frame(width: width, height: height)
                }
            }

            if let backgroundStop = activeBackgroundStopToastSession {
                backgroundBreakpointToast(backgroundStop)
                    .frame(width: min(416, max(240, editorColumnWidth - 24)), alignment: .trailing)
                    .offset(
                        x: centralX + max(12, editorColumnWidth - min(416, max(240, editorColumnWidth - 24)) - 12),
                        y: contentTop + (viewModel.hasOpenDocuments ? tabHeight : 0) + 12
                    )
            }

            debugOverlaySheets(width: width, height: height)

            if viewModel.testExplorerController.pendingAmbiguity != nil
                || viewModel.testExplorerController.pendingDeclarationChooser != nil {
                TestExplorerOverlaysView(viewModel: viewModel)
                    .frame(width: width, height: height)
            }

            if let activeTransition {
                WorkbenchTransitionDialogHost(
                    transition: activeTransition,
                    actions: resolvedTransitionActions,
                    backgroundActiveDocumentName: transition == nil
                        ? viewModel.pendingCloseActiveDocumentName
                        : nil
                )
                .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)

        if usesCheckpointChrome {
            if showsWindowChrome {
                let radius = chromeCornerRadius ?? (isFullScreen ? 12 : 12)
                shell
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
                    )
            } else {
                shell
            }
        } else if showsWindowChrome && !isFullScreen {
            shell
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(WorkbenchColors.rootBorder, lineWidth: 1)
                )
        } else {
            shell
        }
    }

    private var activeBackgroundStopToastSession: DebugSessionSnapshot? {
        let controller = viewModel.debugController
        return controller.sessions.first { session in
            session.sessionId != controller.activeSessionID
                && session.hasUnseenBackgroundStop
                && !session.stage.isTerminal
                && !dismissedBackgroundStopKeys.contains("\(session.sessionId):\(session.stopGeneration)")
        }
    }

    @ViewBuilder
    private func attachedSessionNoticeStrip(_ session: DebugSessionSnapshot) -> some View {
        let pidLabel = session.pid.map { "PID \($0)" } ?? "external process"
        HStack(spacing: 8) {
            MinkIcon(.link, size: 13, tint: MinkPalette.link.color)
                .accessibilityHidden(true)
            Text("Attached to \(session.processName) (\(pidLabel)) · Detach leaves target running · Restart disabled")
                .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Button("Detach") {
                viewModel.debugController.detachActiveSession()
            }
            .buttonStyle(.plain)
            .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
            .foregroundStyle(MinkPalette.link.color)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MinkPalette.link.color.opacity(0.12))
            )
            .accessibilityLabel("Detach from \(session.processName)")
            .accessibilityIdentifier("debug.attachedNotice.detach")
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(MinkPalette.link.color.opacity(0.10))
        .overlay(alignment: .bottom) {
            Rectangle().fill(MinkPalette.line.color).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.attachedNotice")
    }

    @ViewBuilder
    private func backgroundBreakpointToast(_ session: DebugSessionSnapshot) -> some View {
        let key = "\(session.sessionId):\(session.stopGeneration)"
        let activeName = viewModel.debugController.activeSession?.processName ?? "Current session"
        let pidText = session.pid.map { " (\($0))" } ?? ""
        let locationText: String = {
            if let file = session.currentFile, let line = session.currentLine {
                return "\(URL(fileURLWithPath: file).lastPathComponent):\(line)"
            }
            return session.stopReason?.displayName ?? session.stage.displayName
        }()
        HStack(spacing: 10) {
            MinkIcon(.circleDot, size: 14, tint: MinkPalette.warn.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(session.processName)\(pidText) hit a stop")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                Text("\(locationText) · \(activeName) stays focused")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("Switch") {
                viewModel.debugController.selectSession(sessionID: session.sessionId)
            }
            .buttonStyle(.plain)
            .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
            .foregroundStyle(MinkPalette.onPrimary.color)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.dialogPrimaryButtonFill.color)
            )
            .accessibilityIdentifier("debug.backgroundStop.switch")
            Button {
                dismissedBackgroundStopKeys.insert(key)
            } label: {
                MinkIcon(.x, size: 12, tint: MinkPalette.sub.color)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss background stop notification")
            .accessibilityIdentifier("debug.backgroundStop.dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.bar.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.backgroundStop.toast")
    }

    @ViewBuilder
    private func debugOverlaySheets(width: CGFloat, height: CGFloat) -> some View {
        let controller = viewModel.debugController
        if controller.isAttachDialogOpen {
            ZStack {
                MinkPalette.dialogScrim.color
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                DebugAttachProcessSheetView(controller: controller) {
                    controller.dismissAttachProcessDialog()
                }
            }
            .frame(width: width, height: height)
            .onExitCommand { controller.dismissAttachProcessDialog() }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("debug.attach.overlay")
        }
        if let visualizerRequest = controller.activeVisualizerRequest {
            ZStack {
                MinkPalette.dialogScrim.color
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                DebugValueVisualizerSheetView(controller: controller, request: visualizerRequest)
            }
            .frame(width: width, height: height)
            .onExitCommand { controller.dismissVisualizer() }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("debug.visualizer.overlay")
        }
        if controller.isQuickWatchOpen {
            ZStack {
                MinkPalette.dialogScrim.color
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                DebugQuickWatchDialogView(controller: controller)
            }
            .frame(width: width, height: height)
            .onExitCommand { controller.dismissQuickWatch() }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        if controller.pendingRudeEditResult != nil {
            DebugHotReloadRudeEditSheetView(
                controller: controller,
                onOpenFile: { file, line in
                    controller.onOpenLocation?(file, line ?? 1, nil)
                }
            )
            .frame(width: width, height: height)
        }
        if let preview = controller.activeAIContextPreview {
            DebugAIContextPreviewView(
                controller: controller,
                preview: preview,
                presentsBackdrop: true
            )
            .frame(width: width, height: height)
        }
    }

    private func dismissPopovers() {
        viewModel.dismissZoomPopover()
        viewModel.isStatusDetailOpen = false
        viewModel.dismissOverflowMenu()
        viewModel.dismissDocumentChooser()
        isLanguageServicePopoverOpen = false
        viewModel.testExplorerController.dismissInlineTestLensPopover()
    }

    /// Escape closes build-run overlays in order (save guard → launch profile →
    /// target picker) before dismissing the workspace trust prompt.
    private func handleWorkbenchExitCommand() {
        if viewModel.dismissDebugOverlaysIfNeeded() {
            return
        }
        if viewModel.testExplorerController.activeCodeLensPopover != nil {
            viewModel.testExplorerController.dismissInlineTestLensPopover()
            return
        }
        if viewModel.testExplorerController.pendingDeclarationChooser != nil {
            viewModel.testExplorerController.dismissDeclarationChooser()
            return
        }
        if viewModel.testExplorerController.pendingAmbiguity != nil {
            viewModel.testExplorerController.dismissAmbiguity()
            return
        }
        if let buildRun = viewModel.buildRun {
            if let state = buildRun.saveGuardState {
                switch state {
                case let .confirm(_, _, _, isSaving):
                    if !isSaving { buildRun.cancelSaveGuard() }
                case let .saveFailed(_, _, _, _, _, isRetrying):
                    if !isRetrying { buildRun.cancelSaveGuard() }
                }
                return
            }
            if buildRun.isLaunchProfilePopoverOpen {
                buildRun.dismissLaunchProfilePopover()
                return
            }
            if buildRun.isTargetPickerOpen {
                buildRun.dismissTargetPicker()
                return
            }
        }
        if viewModel.workspaceTools?.pendingTrustRequest != nil {
            viewModel.workspaceTools?.dismissTrustPrompt()
        }
    }

    @ViewBuilder
    private func toolPanel(_ tab: ToolRailTab) -> some View {
        if tab == .debug {
            DebugSidebarView(
                controller: viewModel.debugController,
                onStartDebugging: { viewModel.debugController.requestStartDebugging() },
                onAttachToProcess: { viewModel.debugController.openAttachProcessDialog() },
                onOpenToolWindow: { debugTab in
                    viewModel.debugController.selectToolWindowTab(debugTab)
                    viewModel.selectBottomPanelTab(.debugTools)
                    viewModel.bottomPanelVisible = true
                    viewModel.focusRegion(.bottomPanel)
                },
                onOpenDebuggerSettings: {
                    NotificationCenter.default.post(
                        name: Notification.Name("MinkShowDebuggerSettings"),
                        object: nil
                    )
                }
            )
        } else if tab == .agent {
            DebugAgentContextHostView(controller: viewModel.debugController)
        } else if tab == .outline {
            WorkbenchOutlinePanelView(viewModel: viewModel, isWindowActive: isWindowActive)
        } else if tab == .tests {
            TestExplorerInspectorView(viewModel: viewModel)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(tab.title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        if tab.isLeftRail { viewModel.toggleSidebar() } else { viewModel.toggleInspector() }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide \(tab.title)")
                    .help("Hide \(tab.title)")
                }
                Divider()
                switch tab {
                case .git:
                    Label(viewModel.branchName.isEmpty ? "No branch" : viewModel.branchName, systemImage: "arrow.triangle.branch")
                    Text("Unsaved documents").foregroundStyle(.secondary)
                    documentList(viewModel.openDocuments.filter(\.isDirty))
                case .outline:
                    EmptyView()
                default:
                    Text("This tool isn’t available yet.").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MinkPalette.bar.color)
        }
    }

    private func documentList(_ documents: [WorkbenchDocument]) -> some View {
        List(documents, selection: Binding(
            get: { viewModel.activeDocumentId },
            set: { if let id = $0 { viewModel.activateDocument(id) } }
        )) { document in
            Text(document.fileName)
        }
    }

    private var emptyWorkspaceSolutionTitle: String {
        guard !viewModel.workspaceTitle.isEmpty, showsWorkspaceActionsOnEmpty else { return "" }
        return viewModel.workspaceDisplayName ?? viewModel.workspaceTitle
    }

    private func handleTabContextCommand(_ command: WorkbenchTabContextCommand, documentId: String) {
        switch command {
        case .togglePin:
            viewModel.togglePin(documentId: documentId)
        case .moveLeft:
            viewModel.moveTabLeft(documentId: documentId)
        case .moveRight:
            viewModel.moveTabRight(documentId: documentId)
        case .close:
            viewModel.requestCloseTab(documentId)
        case .closeOthers:
            viewModel.closeOtherTabs(keeping: documentId)
        case .closeToRight:
            viewModel.closeTabsToRight(of: documentId)
        }
        viewModel.dismissTabContextMenu()
    }

    private func handleOverflowAction(_ action: WorkbenchOverflowAction) {
        viewModel.dismissOverflowMenu()
        switch action {
        case .toggleNavigator:
            viewModel.toggleSidebar()
        case .toggleInspector:
            viewModel.toggleInspector()
        case .toggleTerminal:
            viewModel.togglePanel(.terminal)
        case .runDestination, .switchBranch, .customizeToolbar:
            break
        }
    }
}

private struct WorkbenchFocusKey: EnvironmentKey {
    static var defaultValue: FocusState<WorkbenchRegionFocus?>.Binding? { nil }
}

extension EnvironmentValues {
    var workbenchFocus: FocusState<WorkbenchRegionFocus?>.Binding? {
        get { self[WorkbenchFocusKey.self] }
        set { self[WorkbenchFocusKey.self] = newValue }
    }
}

extension View {
    func workbenchRegion(_ region: WorkbenchRegionFocus) -> some View {
        modifier(WorkbenchRegionModifier(region: region))
    }
}

private struct WorkbenchRegionModifier: ViewModifier {
    @Environment(\.workbenchFocus) private var focus
    let region: WorkbenchRegionFocus

    func body(content: Content) -> some View {
        if let focus {
            content
                .focusable()
                .focused(focus, equals: region)
                .focusEffectDisabled()
                .accessibilityElement(children: .contain)
                .accessibilityLabel(region == .bottomPanel ? "Bottom panel" : region.rawValue.capitalized)
                .accessibilityIdentifier(region == .inspector ? "workbench.properties.inspector" : "workbench.region.\(region.rawValue)")
        } else {
            content
        }
    }
}
