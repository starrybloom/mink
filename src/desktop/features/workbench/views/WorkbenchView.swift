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
    public let transition: WorkbenchTransitionState?
    public let transitionActions: WorkbenchTransitionActions?
    public let onExitFullScreen: (() -> Void)?
    public let onOpenProject: (() -> Void)?
    public let onOpenFile: (() -> Void)?
    public let onNewFile: (() -> Void)?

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
        transition: WorkbenchTransitionState? = nil,
        transitionActions: WorkbenchTransitionActions? = nil,
        onExitFullScreen: (() -> Void)? = nil,
        onOpenProject: (() -> Void)? = nil,
        onOpenFile: (() -> Void)? = nil,
        onNewFile: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.showsWindowChrome = showsWindowChrome
        self.isWindowActive = isWindowActive
        self.isFullScreen = isFullScreen
        self.showsShellToggles = showsShellToggles
        self.showsCollapsedBottomStrip = showsCollapsedBottomStrip
        self.usesLiveResponsiveLayout = usesLiveResponsiveLayout
        self.transition = transition
        self.transitionActions = transitionActions
        self.onExitFullScreen = onExitFullScreen
        self.onOpenProject = onOpenProject
        self.onOpenFile = onOpenFile
        self.onNewFile = onNewFile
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
            } else {
                fullWorkbenchBody(width: width, height: height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func fullWorkbenchBody(width: CGFloat, height: CGFloat) -> some View {
        let sidebarWidth = viewModel.isSidebarVisible ? viewModel.sidebarWidth : 0
        let centralX: CGFloat = MinkMetrics.toolRailWidth + sidebarWidth
        let rightRailX = width - MinkMetrics.toolRailWidth
        let centralWidth = max(0, rightRailX - centralX)
        let toolbarWidth = max(0, width - centralX)
        let toolbarHeight = MinkMetrics.toolbarHeight
        let statusHeight = MinkMetrics.statusStripHeight
        let contentBottom = height - statusHeight
        let railHeight = max(0, height - toolbarHeight)
        let tabHeight: CGFloat = 36
        let breadcrumbHeight: CGFloat = 31
        let inspectorWidth: CGFloat = viewModel.isInspectorVisible
            ? min(viewModel.propertiesModel.inspectorWidth, max(0, centralWidth - 280))
            : 0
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
        let toolbarLeadingSafeInset: CGFloat = (!showsWindowChrome && !isFullScreen && !viewModel.isSidebarVisible)
            ? 40
            : 0
        let chromeOpacity: Double = isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity

        let shell = ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.canvas.color)
                .frame(width: width, height: height)

            if viewModel.isSidebarVisible {
                WorkbenchNavigatorSidebarView(
                    viewModel: viewModel,
                    isWindowActive: isWindowActive
                )
                .frame(width: sidebarWidth, height: height)
                .offset(x: MinkMetrics.toolRailWidth, y: 0)
            }

            WorkbenchLeftToolRailView(viewModel: viewModel)
                .opacity(chromeOpacity)
                .frame(width: MinkMetrics.toolRailWidth, height: railHeight)
                .offset(x: 0, y: toolbarHeight)

            WorkbenchRightToolRailView(viewModel: viewModel)
                .opacity(chromeOpacity)
                .frame(width: MinkMetrics.toolRailWidth, height: railHeight)
                .offset(x: rightRailX, y: toolbarHeight)

            WorkbenchToolbarView(
                viewModel: viewModel,
                leadingSafeInset: toolbarLeadingSafeInset,
                showsShellToggles: showsShellToggles,
                isFullScreen: isFullScreen,
                isInspectorVisible: viewModel.isInspectorVisible,
                onToggleSidebar: { viewModel.toggleSidebar() },
                onToggleInspector: { viewModel.toggleInspector() },
                onOverflowTapped: { viewModel.toggleOverflowMenu() },
                onExitFullScreen: onExitFullScreen
            )
            .opacity(chromeOpacity)
            .frame(width: toolbarWidth, height: toolbarHeight)
            .offset(x: centralX, y: 0)

            if viewModel.hasOpenDocuments {
                if showsShellToggles {
                    WorkbenchTabStripView(
                        viewModel: viewModel,
                        presentationState: .enhanced(
                            TabStripEnhancedConfiguration(
                                isChooserOpen: viewModel.isDocumentChooserOpen
                            )
                        ),
                        onNewDocument: onNewFile,
                        onToggleChooser: { viewModel.toggleDocumentChooser() },
                        onCloseDocument: { doc in viewModel.requestCloseTab(doc.id) }
                    )
                    .opacity(chromeOpacity)
                    .frame(width: editorColumnWidth, height: tabHeight)
                    .offset(x: centralX, y: toolbarHeight)
                } else {
                    WorkbenchTabStripView(
                        viewModel: viewModel,
                        onNewDocument: onNewFile,
                        onCloseDocument: { doc in viewModel.requestCloseTab(doc.id) }
                    )
                    .opacity(chromeOpacity)
                    .frame(width: editorColumnWidth, height: tabHeight)
                    .offset(x: centralX, y: toolbarHeight)
                }

                if let document = viewModel.activeDocument {
                    WorkbenchBreadcrumbBarView(document: document)
                        .opacity(chromeOpacity)
                        .frame(width: editorColumnWidth, height: breadcrumbHeight)
                        .offset(x: centralX, y: toolbarHeight + tabHeight)

                    WorkbenchCodeEditorView(document: document)
                        .frame(width: editorColumnWidth, height: editorHeight)
                        .offset(x: centralX, y: editorTop)
                } else {
                    WorkbenchEmptyEditorView()
                        .frame(
                            width: editorColumnWidth,
                            height: availableEditorAndPanelHeight
                        )
                        .offset(x: centralX, y: editorTop)
                }

                if viewModel.bottomPanelVisible && effectivePanelHeight > 0 {
                    WorkbenchBottomPanelView(
                        viewModel: viewModel,
                        availableHeight: availableEditorAndPanelHeight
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
                WorkbenchEmptyEditorView()
                    .frame(width: editorColumnWidth, height: max(0, contentBottom - toolbarHeight))
                    .offset(x: centralX, y: toolbarHeight)
            }

            if viewModel.isInspectorVisible && inspectorWidth > 0 {
                WorkbenchPropertiesInspectorView(model: viewModel.propertiesModel)
                    .frame(width: inspectorWidth, height: max(0, contentBottom - toolbarHeight))
                    .offset(x: inspectorX, y: toolbarHeight)

                WorkbenchPropertiesResizeOverlayView(
                    resizeState: viewModel.propertiesModel.resizeState,
                    boundaryX: inspectorX,
                    topY: toolbarHeight,
                    height: max(0, contentBottom - toolbarHeight)
                )
            }

            WorkbenchStatusStripView(viewModel: viewModel)
                .frame(width: centralWidth, height: statusHeight)
                .offset(x: centralX, y: contentBottom)

            if viewModel.isDocumentChooserOpen {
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
                    actions: resolvedTransitionActions
                )
                .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)

        if showsWindowChrome && !isFullScreen {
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
