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

    /// Responsive width threshold below which the live shell adapts into
    /// `WorkbenchNarrowShellView` with a compact toolbar and collapsed side panels.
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
        onFocusNavigator: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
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

    private var activeTransition: WorkbenchTransitionState? {
        transition ?? viewModel.pendingTransition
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
                        onNewFile: onNewFile
                    )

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
                        currentLineNumber: standaloneDocument.cursorLine,
                        showsWindowChrome: showsWindowChrome,
                        isFullScreen: isFullScreen,
                        isWindowActive: isWindowActive,
                        isSearchFocused: viewModel.focusedRegion == .toolbar,
                        onSearch: { viewModel.requestSearch() },
                        onOverflowTapped: { viewModel.toggleOverflowMenu() },
                        onExitFullScreen: onExitFullScreen
                    )

                    if let activeTransition {
                        WorkbenchTransitionDialogHost(
                            transition: activeTransition,
                            actions: resolvedTransitionActions
                        )
                    }
                }
                .frame(width: width, height: height)
            } else if usesLiveResponsiveLayout && width < Self.liveNarrowWidthThreshold {
                if usesCheckpointChrome {
                    ZStack {
                        WorkbenchCheckpointNarrowShellView(
                            viewModel: viewModel,
                            showsWindowChrome: showsWindowChrome && !isFullScreen,
                            isFullScreen: isFullScreen,
                            isWindowActive: isWindowActive,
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

                        if let activeTransition {
                            WorkbenchTransitionDialogHost(
                                transition: activeTransition,
                                actions: resolvedTransitionActions
                            )
                        }
                    }
                    .frame(width: width, height: height)
                } else {
                ZStack {
                    WorkbenchNarrowShellView(
                        workspaceTitle: viewModel.workspaceTitle,
                        branchName: viewModel.branchName,
                        targetName: viewModel.targetName,
                        destinationName: viewModel.destinationName,
                        buildConfiguration: viewModel.buildConfiguration,
                        runState: viewModel.runState,
                        openTabs: viewModel.openDocuments,
                        activeDocumentId: viewModel.activeDocumentId ?? "",
                        currentLineNumber: viewModel.activeDocument?.cursorLine,
                        isOverflowMenuOpen: viewModel.isOverflowMenuOpen,
                        showsWindowChrome: showsWindowChrome,
                        isFullScreen: isFullScreen,
                        isWindowActive: isWindowActive,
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

                    if let activeTransition {
                        WorkbenchTransitionDialogHost(
                            transition: activeTransition,
                            actions: resolvedTransitionActions
                        )
                    }
                }
                .frame(width: width, height: height)
                }
            } else {
                fullWorkbenchBody(width: width, height: height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func fullWorkbenchBody(width: CGFloat, height: CGFloat) -> some View {
        let sidebarWidth = viewModel.effectiveSidebarWidth(
            forAvailableWidth: max(0, width - 2 * MinkMetrics.toolRailWidth - 280)
        )
        let centralX: CGFloat = MinkMetrics.toolRailWidth + sidebarWidth
        let rightRailX = width - MinkMetrics.toolRailWidth
        let centralWidth = max(0, rightRailX - centralX)
        let toolbarHeight = MinkMetrics.toolbarHeight
        let statusHeight = statusStripHeight
        let contentBottom = height - statusHeight
        let railHeight = max(0, contentBottom - toolbarHeight)
        let tabHeight: CGFloat = 36
        let breadcrumbHeight: CGFloat = 31
        let inspectorWidth = viewModel.effectiveInspectorWidth(
            forAvailableWidth: max(0, centralWidth - 280)
        )
        let editorColumnWidth = max(0, centralWidth - inspectorWidth)
        let inspectorX = centralX + editorColumnWidth
        let editorTop = toolbarHeight + tabHeight + breadcrumbHeight
        let availableEditorAndPanelHeight = max(0, contentBottom - editorTop)
        let showsCollapsedStrip = showsCollapsedBottomStrip
            && viewModel.hasOpenDocuments
            && !viewModel.bottomPanelVisible
        let collapsedStripHeight: CGFloat = showsCollapsedStrip
            ? WorkbenchBottomPanelView.collapsedStripHeight
            : 0
        let effectivePanelHeight = viewModel.clampedBottomPanelHeight(
            forAvailableHeight: availableEditorAndPanelHeight
        )
        let editorHeight = max(
            0,
            availableEditorAndPanelHeight - effectivePanelHeight - collapsedStripHeight
        )
        let shell = ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.canvas.color)
                .frame(width: width, height: height)

            if viewModel.isSidebarVisible {
                WorkbenchNavigatorSidebarView(
                    viewModel: viewModel,
                    isWindowActive: isWindowActive,
                    layoutStyle: usesCheckpointChrome ? .checkpoint : .standard
                )
                .frame(width: sidebarWidth, height: contentBottom)
                .offset(x: MinkMetrics.toolRailWidth, y: 0)
            }

            WorkbenchLeftToolRailView(
                viewModel: viewModel,
                isWindowActive: isWindowActive,
                isFullScreen: isFullScreen
            )
                .frame(width: MinkMetrics.toolRailWidth, height: railHeight)
                .offset(x: 0, y: toolbarHeight)

            WorkbenchRightToolRailView(
                viewModel: viewModel,
                isWindowActive: isWindowActive,
                selectedTab: viewModel.isInspectorVisible ? .properties : nil,
                isFullScreen: isFullScreen
            )
                .frame(width: MinkMetrics.toolRailWidth, height: railHeight)
                .offset(x: rightRailX, y: toolbarHeight)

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
                onToggleSidebar: { viewModel.toggleSidebar() },
                onToggleInspector: { viewModel.toggleInspector() },
                onOverflowTapped: { viewModel.toggleOverflowMenu() },
                onExitFullScreen: onExitFullScreen
            )
            .frame(width: width, height: toolbarHeight)
            .offset(x: 0, y: 0)

            if viewModel.hasOpenDocuments {
                if showsShellToggles || usesCheckpointChrome {
                    WorkbenchTabStripView(
                        viewModel: viewModel,
                        presentationState: .enhanced(
                            TabStripEnhancedConfiguration(
                                parentHints: [WorkbenchCheckpointFixtures.invoiceDocumentID: "Models"],
                                isChooserOpen: viewModel.isDocumentChooserOpen,
                                showsActiveCleanCloseButton: viewModel.showsActiveCleanTabCloseButton,
                                showsCheckpointPinnedBoundary: usesCheckpointChrome
                            )
                        ),
                        onNewDocument: onNewFile,
                        onToggleChooser: { viewModel.toggleDocumentChooser() },
                        onCloseDocument: { doc in viewModel.requestCloseTab(doc.id) }
                    )
                    .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                    .frame(width: editorColumnWidth, height: tabHeight)
                    .offset(x: centralX, y: toolbarHeight)
                } else {
                    WorkbenchTabStripView(
                        viewModel: viewModel,
                        onNewDocument: onNewFile,
                        onCloseDocument: { doc in viewModel.requestCloseTab(doc.id) }
                    )
                    .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                    .frame(width: editorColumnWidth, height: tabHeight)
                    .offset(x: centralX, y: toolbarHeight)
                }

                if let document = viewModel.activeDocument {
                    if usesCheckpointChrome {
                        WorkbenchCheckpointBreadcrumbBarView(document: document)
                            .frame(width: editorColumnWidth, height: breadcrumbHeight)
                            .offset(x: centralX, y: toolbarHeight + tabHeight)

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
                        .offset(x: centralX, y: editorTop)
                    } else {
                        WorkbenchBreadcrumbBarView(document: document)
                            .frame(width: editorColumnWidth, height: breadcrumbHeight)
                            .offset(x: centralX, y: toolbarHeight + tabHeight)

                        WorkbenchCodeEditorView(document: document)
                            .frame(width: editorColumnWidth, height: editorHeight)
                            .offset(x: centralX, y: editorTop)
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
                        .offset(x: centralX, y: editorTop)
                }

                if viewModel.bottomPanelVisible && effectivePanelHeight > 0 {
                    WorkbenchBottomPanelView(
                        viewModel: viewModel,
                        availableHeight: availableEditorAndPanelHeight,
                        style: usesCheckpointChrome ? .checkpointOutput : .standard
                    )
                    .frame(width: editorColumnWidth, height: effectivePanelHeight)
                    .offset(x: centralX, y: editorTop + editorHeight)
                } else if showsCollapsedStrip {
                    WorkbenchBottomPanelView(
                        viewModel: viewModel,
                        presentationMode: .collapsedStrip,
                        issueCount: 0
                    )
                    .frame(width: editorColumnWidth, height: collapsedStripHeight)
                    .offset(x: centralX, y: contentBottom - collapsedStripHeight)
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
                    .frame(width: editorColumnWidth, height: max(0, contentBottom - toolbarHeight))
                    .offset(x: centralX, y: toolbarHeight)
            }

            if viewModel.isInspectorVisible && inspectorWidth > 0 {
                WorkbenchPropertiesInspectorView(model: viewModel.propertiesModel)
                    .frame(width: inspectorWidth, height: max(0, contentBottom - toolbarHeight))
                    .offset(x: inspectorX, y: toolbarHeight)

                if usesCheckpointChrome {
                    Rectangle()
                        .fill(MinkPalette.line.color)
                        .frame(width: 1, height: max(0, contentBottom - toolbarHeight))
                        .offset(x: inspectorX, y: toolbarHeight)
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
                style: usesCheckpointChrome ? .checkpoint : .legacy,
                height: statusHeight,
                metricsText: usesCheckpointChrome ? viewModel.statusMetricsText : nil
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
                .offset(x: titleOriginX - 2, y: 48)
            }

            if usesCheckpointChrome && viewModel.isStatusDetailOpen {
                WorkbenchTooltipPopoverView(
                    text: viewModel.statusDetailText,
                    width: WorkbenchTooltipPopoverView.measuredWidth(
                        for: viewModel.statusDetailText,
                        minimum: 398
                    )
                )
                .offset(x: max(12, width - 420), y: contentBottom - 10 - 30)
            }

            if usesCheckpointChrome && viewModel.isZoomPopoverOpen {
                WorkbenchZoomPopoverView(viewModel: viewModel, showsShadow: true)
                    .offset(x: 183, y: contentBottom - 8 - MinkMetrics.zoomPopoverSize.height)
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
                    .offset(x: chooserX, y: 87)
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
                    .offset(x: chooserX, y: 85)
                }
            }

            if let menuDocument = viewModel.activeTabContextMenuDocument,
               let menuLayout = WorkbenchTabStripView.computeEnhancedLayouts(
                   documents: viewModel.openDocuments,
                   activeDocumentId: viewModel.activeDocumentId
               ).first(where: { $0.id == menuDocument.id }) {
                WorkbenchTabCommandsPopoverView(
                    document: menuDocument,
                    focusedCommandIndex: viewModel.focusedTabContextCommandIndex,
                    onSelectCommand: { command in
                        handleTabContextCommand(command, documentId: menuDocument.id)
                    }
                )
                .offset(
                    x: centralX + menuLayout.x + 28,
                    y: toolbarHeight + 32
                )
            }

            if let closeId = viewModel.keyboardFocusedCloseTabId,
               let closeDocument = viewModel.documents[closeId],
               let closeLayout = WorkbenchTabStripView.computeEnhancedLayouts(
                   documents: viewModel.openDocuments,
                   activeDocumentId: viewModel.activeDocumentId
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
                    y: toolbarHeight + 37
                )
            }

            if viewModel.isOverflowMenuOpen {
                let menuX = max(12, width - WorkbenchToolbarOverflowMenuView.referenceSize.width - 18)
                WorkbenchToolbarOverflowMenuView(
                    destinationName: viewModel.destinationName,
                    isNavigatorVisible: viewModel.isSidebarVisible,
                    isInspectorVisible: viewModel.isInspectorVisible,
                    isTerminalVisible: viewModel.bottomPanelVisible && viewModel.activeBottomPanelTab == .terminal,
                    onSelectAction: { action in
                        handleOverflowAction(action)
                    }
                )
                .offset(x: menuX, y: 45)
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

    private var emptyWorkspaceSolutionTitle: String {
        guard !viewModel.workspaceTitle.isEmpty, showsWorkspaceActionsOnEmpty else { return "" }
        return "\(viewModel.workspaceTitle).sln"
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
            viewModel.selectBottomPanelTab(.terminal)
            viewModel.toggleBottomPanel()
        case .runDestination, .switchBranch, .customizeToolbar:
            break
        }
    }
}
