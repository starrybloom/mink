import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// Domain 13 scenarios represented by `WorkbenchDocumentsInspectorHostView`.
public enum Domain13WorkbenchScenario: String, CaseIterable, Sendable {
    case unsavedTabs
    case pinnedTabs
    case openDocumentsChooser
    case propertiesHover
    case propertiesResizing
    case workspaceSummary
}

/// Complete configuration for composing a Domain 13 Workbench state using
/// existing Workbench chrome views alongside the upgraded tab strip, Open
/// Documents chooser, Properties inspector, and 32pt collapsed console strip.
public struct WorkbenchDocumentsInspectorConfiguration: Sendable {
    public var tabStripConfiguration: TabStripEnhancedConfiguration
    public var showsPropertiesInspector: Bool
    public var showsDocumentChooser: Bool
    public var showsCollapsedBottomStrip: Bool
    public var showsOrderSourcePreview: Bool
    public var selectedSidebarRowIndex: Int?
    public var reorderPreviewDocument: WorkbenchDocument?
    public var reorderInsertionX: CGFloat?
    public var reorderPreviewX: CGFloat?
    public var isWindowActive: Bool
    public var transition: WorkbenchTransitionState?

    public init(
        tabStripConfiguration: TabStripEnhancedConfiguration = TabStripEnhancedConfiguration(),
        showsPropertiesInspector: Bool = false,
        showsDocumentChooser: Bool = false,
        showsCollapsedBottomStrip: Bool = true,
        showsOrderSourcePreview: Bool = true,
        selectedSidebarRowIndex: Int? = 8,
        reorderPreviewDocument: WorkbenchDocument? = nil,
        reorderInsertionX: CGFloat? = nil,
        reorderPreviewX: CGFloat? = nil,
        isWindowActive: Bool = true,
        transition: WorkbenchTransitionState? = nil
    ) {
        self.tabStripConfiguration = tabStripConfiguration
        self.showsPropertiesInspector = showsPropertiesInspector
        self.showsDocumentChooser = showsDocumentChooser
        self.showsCollapsedBottomStrip = showsCollapsedBottomStrip
        self.showsOrderSourcePreview = showsOrderSourcePreview
        self.selectedSidebarRowIndex = selectedSidebarRowIndex
        self.reorderPreviewDocument = reorderPreviewDocument
        self.reorderInsertionX = reorderInsertionX
        self.reorderPreviewX = reorderPreviewX
        self.isWindowActive = isWindowActive
        self.transition = transition
    }
}

/// Domain 13 composite host composing the full 1440x1124 Workbench shell with
/// enhanced dirty/pinned/reorder tabs, Open Documents chooser popover,
/// resizable 20-property Properties inspector, and 32pt collapsed console strip.
@MainActor
public struct WorkbenchDocumentsInspectorHostView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    @Bindable private var propertiesModel: WorkbenchPropertiesModel
    @Bindable private var chooserState: WorkbenchDocumentChooserState
    public let configuration: WorkbenchDocumentsInspectorConfiguration
    public let showsWindowChrome: Bool
    public let transitionActions: WorkbenchTransitionActions

    @State private var isChooserOpen: Bool
    @State private var isInspectorOpen: Bool

    public init(
        viewModel: WorkbenchViewModel,
        propertiesModel: WorkbenchPropertiesModel,
        chooserState: WorkbenchDocumentChooserState,
        configuration: WorkbenchDocumentsInspectorConfiguration = WorkbenchDocumentsInspectorConfiguration(),
        showsWindowChrome: Bool = true,
        transitionActions: WorkbenchTransitionActions = WorkbenchTransitionActions()
    ) {
        self.viewModel = viewModel
        self.propertiesModel = propertiesModel
        self.chooserState = chooserState
        self.configuration = configuration
        self.showsWindowChrome = showsWindowChrome
        self.transitionActions = transitionActions
        _isChooserOpen = State(initialValue: configuration.showsDocumentChooser)
        _isInspectorOpen = State(initialValue: configuration.showsPropertiesInspector)
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let sidebarWidth = viewModel.isSidebarVisible ? viewModel.sidebarWidth : 0
            let centralX: CGFloat = MinkMetrics.toolRailWidth + sidebarWidth
            let rightRailX = width - MinkMetrics.toolRailWidth
            let centralWidth = max(0, rightRailX - centralX)
            let toolbarWidth = max(0, width - centralX)
            let toolbarHeight = MinkMetrics.toolbarHeight
            let statusHeight = MinkMetrics.statusStripHeight
            let contentBottom = height - statusHeight
            let railHeight = max(0, height - toolbarHeight)
            let tabHeight = WorkbenchTabStripView.height
            let breadcrumbHeight: CGFloat = 31
            let inspectorWidth: CGFloat = isInspectorOpen ? propertiesModel.inspectorWidth : 0
            let editorColumnWidth = max(0, centralWidth - inspectorWidth)
            let inspectorX = centralX + editorColumnWidth
            let editorTop = toolbarHeight + tabHeight + breadcrumbHeight
            let collapsedStripHeight: CGFloat = configuration.showsCollapsedBottomStrip
                ? WorkbenchBottomPanelView.collapsedStripHeight
                : 0
            let editorHeight = max(0, contentBottom - editorTop - collapsedStripHeight)
            let isWindowActive = configuration.isWindowActive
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

                    if let rowIndex = configuration.selectedSidebarRowIndex,
                       let activeDocument = viewModel.activeDocument {
                        domain13SidebarSelectionOverlay(
                            fileName: activeDocument.fileName,
                            sidebarX: MinkMetrics.toolRailWidth,
                            sidebarWidth: sidebarWidth,
                            rowIndex: rowIndex,
                            isWindowActive: isWindowActive
                        )
                    }
                }

                WorkbenchLeftToolRailView(viewModel: viewModel)
                    .opacity(chromeOpacity)
                    .frame(width: MinkMetrics.toolRailWidth, height: railHeight)
                    .offset(x: 0, y: toolbarHeight)

                WorkbenchRightToolRailView(viewModel: viewModel)
                    .opacity(chromeOpacity)
                    .frame(width: MinkMetrics.toolRailWidth, height: railHeight)
                    .offset(x: rightRailX, y: toolbarHeight)

                if isInspectorOpen {
                    rightRailOpenPropertiesJoin(x: rightRailX, y: toolbarHeight + 6)
                        .opacity(chromeOpacity)
                }

                // Toolbar composed with WorkbenchToolbarView (trailing 40pt reserved for overflow)
                WorkbenchToolbarView(
                    viewModel: viewModel,
                    leadingSafeInset: 0
                )
                .opacity(chromeOpacity)
                .frame(width: max(0, toolbarWidth - 40), height: toolbarHeight)
                .offset(x: centralX, y: 0)

                domain13ToolbarTrailingOverflow(x: width - 40, y: 0)
                    .opacity(chromeOpacity)
                domain13LeadingSidebarToggleButton(x: 98, y: 17)
                    .opacity(chromeOpacity)

                if viewModel.hasOpenDocuments {
                    let activeTabConfig = TabStripEnhancedConfiguration(
                        parentHints: configuration.tabStripConfiguration.parentHints,
                        hoveredCloseTabId: configuration.tabStripConfiguration.hoveredCloseTabId,
                        draggedTabId: configuration.tabStripConfiguration.draggedTabId,
                        isChooserOpen: isChooserOpen,
                        showsActiveCleanCloseButton: configuration.tabStripConfiguration.showsActiveCleanCloseButton
                    )

                    WorkbenchTabStripView(
                        viewModel: viewModel,
                        presentationState: .enhanced(activeTabConfig),
                        onToggleChooser: {
                            isChooserOpen.toggle()
                        }
                    )
                    .opacity(chromeOpacity)
                    .frame(width: editorColumnWidth, height: tabHeight)
                    .offset(x: centralX, y: toolbarHeight)

                    if let document = viewModel.activeDocument {
                        if configuration.showsOrderSourcePreview {
                            domain13BreadcrumbBar(width: editorColumnWidth, isWindowActive: isWindowActive)
                                .offset(x: centralX, y: toolbarHeight + tabHeight)

                            Domain13OrderSourceEditorView(width: editorColumnWidth, height: editorHeight)
                                .offset(x: centralX, y: editorTop)
                        } else {
                            WorkbenchBreadcrumbBarView(document: document)
                                .frame(width: editorColumnWidth, height: breadcrumbHeight)
                                .offset(x: centralX, y: toolbarHeight + tabHeight)

                            WorkbenchCodeEditorView(document: document)
                                .frame(width: editorColumnWidth, height: editorHeight)
                                .offset(x: centralX, y: editorTop)
                        }
                    }

                    if configuration.showsCollapsedBottomStrip {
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

                // Properties inspector & leading resize chrome
                if isInspectorOpen {
                    WorkbenchPropertiesInspectorView(model: propertiesModel)
                        .frame(width: inspectorWidth, height: max(0, contentBottom - toolbarHeight))
                        .offset(x: inspectorX, y: toolbarHeight)

                    WorkbenchPropertiesResizeOverlayView(
                        resizeState: propertiesModel.resizeState,
                        boundaryX: inspectorX,
                        topY: toolbarHeight,
                        height: max(0, contentBottom - toolbarHeight)
                    )
                }

                // Global 26pt status strip
                if viewModel.hasOpenDocuments && configuration.showsOrderSourcePreview {
                    domain13StatusStrip(width: centralWidth)
                        .offset(x: centralX, y: contentBottom)
                } else {
                    WorkbenchStatusStripView(viewModel: viewModel)
                        .frame(width: centralWidth, height: statusHeight)
                        .offset(x: centralX, y: contentBottom)
                }

                // Floating tab drag preview & drop insertion indicator
                if let previewDocument = configuration.reorderPreviewDocument,
                   let insertionX = configuration.reorderInsertionX,
                   let previewX = configuration.reorderPreviewX {
                    WorkbenchTabReorderOverlayView(
                        document: previewDocument,
                        insertionX: insertionX,
                        previewX: previewX,
                        previewY: 28
                    )
                    .offset(x: centralX, y: toolbarHeight)
                }

                // Open Documents chooser popover anchored to the trailing edge
                if isChooserOpen {
                    let chooserX = max(16, rightRailX - WorkbenchDocumentChooserView.width - 8)
                    WorkbenchDocumentChooserView(
                        state: chooserState,
                        showsInitialFocusRing: true,
                        onSelectDocument: { selectedId in
                            viewModel.activateDocument(selectedId)
                            isChooserOpen = false
                        },
                        onDismiss: {
                            isChooserOpen = false
                        }
                    )
                    .offset(x: chooserX, y: 85)
                }

                // Window-owned Domain 14 transition overlay (dialogs & progress)
                if let transition = configuration.transition {
                    WorkbenchTransitionDialogHost(
                        transition: transition,
                        actions: transitionActions
                    )
                    .frame(width: width, height: height)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)

            if showsWindowChrome {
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Domain 13 chrome overlays

    private func domain13LeadingSidebarToggleButton(x: CGFloat, y: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            WorkbenchIcon(
                .panelLeft,
                x: x,
                y: y,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )

            Button {
                viewModel.toggleSidebar()
            } label: {
                Color.clear
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: x - 4, y: y - 3)
            .accessibilityLabel("Toggle navigator sidebar")
            .accessibilityIdentifier("workbench.toolbar.toggleSidebar")
        }
    }

    private func domain13ToolbarTrailingOverflow(x: CGFloat, y: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.canvas.color)
                .frame(width: 40, height: MinkMetrics.toolbarHeight)

            WorkbenchIcon(
                .ellipsis,
                x: 0,
                y: 17,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )

            Button {} label: {
                Color.clear
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: -4, y: 14)
            .accessibilityLabel("More toolbar actions")
            .accessibilityIdentifier("workbench.toolbar.overflow")
        }
        .frame(width: 40, height: MinkMetrics.toolbarHeight, alignment: .topLeading)
        .offset(x: x, y: y)
    }

    private func domain13SidebarSelectionOverlay(
        fileName: String,
        sidebarX: CGFloat,
        sidebarWidth: CGFloat,
        rowIndex: Int,
        isWindowActive: Bool
    ) -> some View {
        let rowY: CGFloat = 124 + CGFloat(rowIndex) * 26
        let pillWidth = max(0, sidebarWidth - 18)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isWindowActive ? MinkPalette.selection.color : WorkbenchColors.inactiveSelectionFill)
                .frame(width: pillWidth, height: 26)
                .offset(x: 9, y: 0)

            WorkbenchLabel(
                text: "C#",
                x: 76,
                y: 6,
                font: WorkbenchNSFonts.ui12Bold,
                color: MinkPalette.pass.color,
                width: 17,
                height: 15,
                alignment: .center,
                accessibilityHidden: true
            )

            WorkbenchLabel(
                text: fileName,
                x: 99,
                y: 5,
                font: WorkbenchNSFonts.ui13Regular,
                color: MinkPalette.ink.color,
                accessibilityHidden: true
            )
        }
        .frame(width: sidebarWidth, height: 26, alignment: .topLeading)
        .offset(x: sidebarX, y: rowY)
        .allowsHitTesting(false)
    }

    private func rightRailOpenPropertiesJoin(x: CGFloat, y: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: 40, height: 107)

            WorkbenchVerticalLabel(
                title: "Properties",
                centerX: 20.5,
                centerY: 66,
                boxLength: 60,
                canvasHeight: 107,
                rotationDegrees: 90,
                font: WorkbenchNSFonts.ui12Medium,
                color: WorkbenchColors.propertiesIdleText
            )

            WorkbenchRailIcon(
                .tune,
                x: 11.5,
                y: 12,
                width: 17,
                height: 17,
                tint: WorkbenchColors.propertiesIdleText,
                rotationDegrees: 90
            )
        }
        .frame(width: 40, height: 107, alignment: .topLeading)
        .offset(x: x, y: y)
        .allowsHitTesting(false)
    }

    private func domain13BreadcrumbBar(width: CGFloat, isWindowActive: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.rail.color)
                .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                .frame(width: width, height: 31)

            WorkbenchLabel(
                text: "Harbor.Api    ›    Models    ›    Order.cs    ›    Order",
                x: 17,
                y: 7,
                font: WorkbenchNSFonts.ui13Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityLabel("Symbol path Harbor.Api, Models, Order.cs, Order")
            .accessibilityIdentifier("workbench.breadcrumb.path")
        }
        .frame(width: width, height: 31, alignment: .topLeading)
        .clipped()
    }

    private func domain13StatusStrip(width: CGFloat) -> some View {
        let doc = viewModel.activeDocument
        let cursorText = doc?.cursorLabel ?? "Ln 8, Col 1"
        let encoding = doc?.encoding ?? "UTF-8"
        let lineEnding = doc?.lineEnding ?? "LF"
        let language = doc?.language ?? "C#"
        let sdkLabel = doc?.sdkLabel ?? ".NET 9.0"
        let metricsText = "\(cursorText)        Spaces: 4        \(encoding)        \(lineEnding)        \(language)"

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.statusBar.color)
                .frame(width: width, height: 26)

            WorkbenchIcon(
                .circleCheck,
                x: 14,
                y: 6,
                width: 14,
                height: 14,
                tint: MinkPalette.pass.color
            )
            WorkbenchLabel(
                text: "Build succeeded",
                x: 35,
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityLabel("Build succeeded")
            .accessibilityIdentifier("workbench.status.build")

            WorkbenchIcon(
                .circleX,
                x: 153,
                y: 6,
                width: 15,
                height: 15,
                tint: MinkPalette.sub.color
            )
            WorkbenchLabel(
                text: "0",
                x: 173,
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityLabel("0 errors")
            .accessibilityIdentifier("workbench.status.errors")

            WorkbenchIcon(
                .triangleAlert,
                x: 196,
                y: 6,
                width: 15,
                height: 15,
                tint: MinkPalette.sub.color
            )
            WorkbenchLabel(
                text: "0",
                x: 217,
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityLabel("0 warnings")
            .accessibilityIdentifier("workbench.status.warnings")

            WorkbenchLabel(
                text: metricsText,
                x: max(240, width - 426),
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityLabel("\(cursorText), Spaces: 4, \(encoding), \(lineEnding), \(language)")
            .accessibilityIdentifier("workbench.status.metrics")

            WorkbenchLabel(
                text: sdkLabel,
                x: max(240, width - 70),
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityIdentifier("workbench.status.sdk")
        }
        .frame(width: width, height: 26, alignment: .topLeading)
        .clipped()
    }

    // MARK: - Domain 13 scenario factory

    /// Builds a ready-to-render `WorkbenchDocumentsInspectorHostView` for any
    /// of the 6 Domain 13 reference scenarios (`#774`, `#788`, `#790–795`).
    public static func makeScenarioView(
        _ scenario: Domain13WorkbenchScenario,
        showsWindowChrome: Bool = true
    ) -> WorkbenchDocumentsInspectorHostView {
        if scenario == .workspaceSummary {
            let vm = SampleHarborWorkspace.makeViewModel(for: .noFile)
            vm.hoveredRightRailTab = nil
            let props = WorkbenchPropertiesModel.makeOrderModel()
            let chooser = WorkbenchDocumentChooserState.makeHarborSampleState()
            let config = WorkbenchDocumentsInspectorConfiguration(
                showsPropertiesInspector: false,
                showsDocumentChooser: false,
                showsCollapsedBottomStrip: false,
                showsOrderSourcePreview: false,
                selectedSidebarRowIndex: nil
            )
            return WorkbenchDocumentsInspectorHostView(
                viewModel: vm,
                propertiesModel: props,
                chooserState: chooser,
                configuration: config,
                showsWindowChrome: showsWindowChrome
            )
        }

        let vm = WorkbenchViewModel()
        vm.workspaceTitle = SampleHarborWorkspace.workspaceTitle
        vm.branchName = SampleHarborWorkspace.branchName
        vm.targetName = SampleHarborWorkspace.targetName
        vm.destinationName = SampleHarborWorkspace.destinationName
        vm.runState = .ready
        vm.buildConfiguration = .debug
        vm.explorerMode = .solutionView
        vm.isSidebarVisible = true
        vm.preferredSidebarWidth = 264
        vm.bottomPanelVisible = false
        vm.hoveredRightRailTab = nil

        let docs = makeDomain13Documents(for: scenario)
        let docMap = Dictionary(uniqueKeysWithValues: docs.map { ($0.id, $0) })
        vm.configureWorkspace(
            solutionTree: SampleHarborWorkspace.solutionTree,
            fileTree: SampleHarborWorkspace.fileTree,
            documents: docMap
        )
        for doc in docs {
            vm.openDocument(doc.id)
        }
        vm.activateDocument("Models/Order.cs")
        vm.bottomPanelVisible = false

        let parentHints: [String: String] = [
            "Models/Order.cs": "Models",
            "Contracts/Order.cs": "Contracts",
            "Tests/Program.cs": "Tests",
        ]

        let chooser = WorkbenchDocumentChooserState.makeHarborSampleState()

        switch scenario {
        case .unsavedTabs:
            let props = WorkbenchPropertiesModel.makeOrderModel()
            let config = WorkbenchDocumentsInspectorConfiguration(
                tabStripConfiguration: TabStripEnhancedConfiguration(
                    parentHints: parentHints,
                    hoveredCloseTabId: "Contracts/Order.cs"
                ),
                showsPropertiesInspector: false,
                showsDocumentChooser: false,
                showsCollapsedBottomStrip: true,
                showsOrderSourcePreview: true,
                selectedSidebarRowIndex: 8
            )
            return WorkbenchDocumentsInspectorHostView(
                viewModel: vm,
                propertiesModel: props,
                chooserState: chooser,
                configuration: config,
                showsWindowChrome: showsWindowChrome
            )

        case .pinnedTabs:
            let props = WorkbenchPropertiesModel.makeOrderModel()
            let draggedDoc = docMap["OrderService.cs"]
            let config = WorkbenchDocumentsInspectorConfiguration(
                tabStripConfiguration: TabStripEnhancedConfiguration(
                    parentHints: parentHints,
                    hoveredCloseTabId: "Models/Order.cs",
                    draggedTabId: "OrderService.cs"
                ),
                showsPropertiesInspector: false,
                showsDocumentChooser: false,
                showsCollapsedBottomStrip: true,
                showsOrderSourcePreview: true,
                selectedSidebarRowIndex: 8,
                reorderPreviewDocument: draggedDoc,
                reorderInsertionX: 340,
                reorderPreviewX: 358
            )
            return WorkbenchDocumentsInspectorHostView(
                viewModel: vm,
                propertiesModel: props,
                chooserState: chooser,
                configuration: config,
                showsWindowChrome: showsWindowChrome
            )

        case .openDocumentsChooser:
            let props = WorkbenchPropertiesModel.makeOrderModel()
            let config = WorkbenchDocumentsInspectorConfiguration(
                tabStripConfiguration: TabStripEnhancedConfiguration(
                    parentHints: parentHints,
                    isChooserOpen: true
                ),
                showsPropertiesInspector: false,
                showsDocumentChooser: true,
                showsCollapsedBottomStrip: true,
                showsOrderSourcePreview: true,
                selectedSidebarRowIndex: 8
            )
            return WorkbenchDocumentsInspectorHostView(
                viewModel: vm,
                propertiesModel: props,
                chooserState: chooser,
                configuration: config,
                showsWindowChrome: showsWindowChrome
            )

        case .propertiesHover:
            let props = WorkbenchPropertiesModel.makeOrderModel(
                width: 264,
                resizeState: .hoveringDivider
            )
            let config = WorkbenchDocumentsInspectorConfiguration(
                tabStripConfiguration: TabStripEnhancedConfiguration(
                    parentHints: parentHints,
                    hoveredCloseTabId: "Models/Order.cs"
                ),
                showsPropertiesInspector: true,
                showsDocumentChooser: false,
                showsCollapsedBottomStrip: true,
                showsOrderSourcePreview: true,
                selectedSidebarRowIndex: 8
            )
            return WorkbenchDocumentsInspectorHostView(
                viewModel: vm,
                propertiesModel: props,
                chooserState: chooser,
                configuration: config,
                showsWindowChrome: showsWindowChrome
            )

        case .propertiesResizing:
            let props = WorkbenchPropertiesModel.makeOrderModel(
                width: 336,
                resizeState: .resizing(width: 336)
            )
            let config = WorkbenchDocumentsInspectorConfiguration(
                tabStripConfiguration: TabStripEnhancedConfiguration(
                    parentHints: parentHints
                ),
                showsPropertiesInspector: true,
                showsDocumentChooser: false,
                showsCollapsedBottomStrip: true,
                showsOrderSourcePreview: true,
                selectedSidebarRowIndex: 8
            )
            return WorkbenchDocumentsInspectorHostView(
                viewModel: vm,
                propertiesModel: props,
                chooserState: chooser,
                configuration: config,
                showsWindowChrome: showsWindowChrome
            )

        case .workspaceSummary:
            // Handled above
            fatalError("Unreachable")
        }
    }

    // MARK: - Domain 14 scenario factory

    /// Builds a ready-to-render `WorkbenchDocumentsInspectorHostView` for any
    /// of the 5 Domain 14 window transition scenarios (`#791`, `#800`, `#802`,
    /// `#805–807`, `#809`).
    public static func makeDomain14ScenarioView(
        _ scenario: Domain14WorkbenchScenario,
        orderServiceDirty: Bool = false,
        showsWindowChrome: Bool = true,
        transitionActions: WorkbenchTransitionActions = WorkbenchTransitionActions()
    ) -> WorkbenchDocumentsInspectorHostView {
        let vm = WorkbenchViewModel()
        vm.workspaceTitle = SampleHarborWorkspace.workspaceTitle
        vm.branchName = SampleHarborWorkspace.branchName
        vm.targetName = SampleHarborWorkspace.targetName
        vm.destinationName = SampleHarborWorkspace.destinationName
        vm.runState = .ready
        vm.buildConfiguration = .debug
        vm.explorerMode = .solutionView
        vm.isSidebarVisible = true
        vm.preferredSidebarWidth = 264
        vm.bottomPanelVisible = false
        vm.hoveredRightRailTab = nil

        let isOrderDirty = scenario != .recoverUnsavedEdits
        let docs = makeDomain14Documents(
            isOrderDirty: isOrderDirty,
            isOrderServiceDirty: orderServiceDirty
        )
        let docMap = Dictionary(uniqueKeysWithValues: docs.map { ($0.id, $0) })
        vm.configureWorkspace(
            solutionTree: SampleHarborWorkspace.solutionTree,
            fileTree: SampleHarborWorkspace.fileTree,
            documents: docMap
        )
        for doc in docs {
            vm.openDocument(doc.id)
        }
        vm.activateDocument("Models/Order.cs")
        vm.bottomPanelVisible = false

        let parentHints: [String: String] = [
            "Models/Order.cs": "Models",
            "Contracts/Order.cs": "Contracts",
            "Tests/Program.cs": "Tests",
        ]
        let tabConfig = TabStripEnhancedConfiguration(
            parentHints: parentHints,
            showsActiveCleanCloseButton: false
        )

        let transition: WorkbenchTransitionState?
        let isWindowActive: Bool

        switch scenario {
        case .saveBeforeClosing:
            isWindowActive = true
            transition = .saveBeforeClosing(documentId: "Models/Order.cs", documentName: "Order.cs")
        case .recoverUnsavedEdits:
            isWindowActive = true
            transition = .recoverUnsavedEdits(
                documentId: "Models/Order.cs",
                documentName: "Order.cs",
                timestamp: "10:42 AM"
            )
        case .inactiveWindow:
            isWindowActive = false
            transition = nil
        case .openingWorkspace:
            isWindowActive = true
            transition = .openingWorkspace(
                operationId: UUID(),
                targetName: "Atlas.sln",
                completedProjects: 3,
                totalProjects: 8
            )
        case .workspaceUnavailable:
            isWindowActive = true
            transition = .workspaceUnavailable(
                targetName: "Atlas.sln",
                targetPath: "~/Developer/Atlas/Atlas.sln",
                currentWorkspaceName: "Harbor.sln"
            )
        }

        let config = WorkbenchDocumentsInspectorConfiguration(
            tabStripConfiguration: tabConfig,
            showsPropertiesInspector: false,
            showsDocumentChooser: false,
            showsCollapsedBottomStrip: true,
            showsOrderSourcePreview: true,
            selectedSidebarRowIndex: 8,
            isWindowActive: isWindowActive,
            transition: transition
        )

        return WorkbenchDocumentsInspectorHostView(
            viewModel: vm,
            propertiesModel: WorkbenchPropertiesModel.makeOrderModel(),
            chooserState: WorkbenchDocumentChooserState.makeHarborSampleState(),
            configuration: config,
            showsWindowChrome: showsWindowChrome,
            transitionActions: transitionActions
        )
    }

    private static func makeDomain14Documents(
        isOrderDirty: Bool,
        isOrderServiceDirty: Bool
    ) -> [WorkbenchDocument] {
        [
            WorkbenchDocument(
                id: "Program.cs",
                fileName: "Program.cs",
                iconKind: .csharp,
                cursorLine: 1,
                cursorColumn: 1
            ),
            WorkbenchDocument(
                id: "Models/Order.cs",
                fileName: "Order.cs",
                iconKind: .csharp,
                breadcrumbs: [
                    BreadcrumbSegment(id: "p", icon: .project, title: "Harbor.Api"),
                    BreadcrumbSegment(id: "f", icon: .folder, title: "Models"),
                    BreadcrumbSegment(id: "d", icon: .fileCode, title: "Order.cs"),
                    BreadcrumbSegment(id: "s", icon: .symbol, title: "Order", isCurrent: true),
                ],
                cursorLine: 8,
                cursorColumn: 1,
                isDirty: isOrderDirty
            ),
            WorkbenchDocument(
                id: "Contracts/Order.cs",
                fileName: "Order.cs",
                iconKind: .csharp,
                breadcrumbs: [
                    BreadcrumbSegment(id: "p", icon: .project, title: "Harbor.Api"),
                    BreadcrumbSegment(id: "f", icon: .folder, title: "Contracts"),
                    BreadcrumbSegment(id: "d", icon: .fileCode, title: "Order.cs", isCurrent: true),
                ]
            ),
            WorkbenchDocument(
                id: "OrderService.cs",
                fileName: "OrderService.cs",
                iconKind: .csharp,
                isDirty: isOrderServiceDirty
            ),
            WorkbenchDocument(
                id: "Tests/Program.cs",
                fileName: "Program.cs",
                iconKind: .csharp,
                breadcrumbs: [
                    BreadcrumbSegment(id: "p", icon: .project, title: "Harbor.Tests"),
                    BreadcrumbSegment(id: "f", icon: .folder, title: "Tests"),
                    BreadcrumbSegment(id: "d", icon: .fileCode, title: "Program.cs", isCurrent: true),
                ]
            ),
        ]
    }

    private static func makeDomain13Documents(
        for scenario: Domain13WorkbenchScenario
    ) -> [WorkbenchDocument] {
        let program = WorkbenchDocument(
            id: "Program.cs",
            fileName: "Program.cs",
            iconKind: .csharp,
            cursorLine: 1,
            cursorColumn: 1,
            isPinned: scenario == .pinnedTabs
        )
        let orderModels = WorkbenchDocument(
            id: "Models/Order.cs",
            fileName: "Order.cs",
            iconKind: .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "p", icon: .project, title: "Harbor.Api"),
                BreadcrumbSegment(id: "f", icon: .folder, title: "Models"),
                BreadcrumbSegment(id: "d", icon: .fileCode, title: "Order.cs"),
                BreadcrumbSegment(id: "s", icon: .symbol, title: "Order", isCurrent: true),
            ],
            cursorLine: 8,
            cursorColumn: 1,
            isDirty: scenario == .unsavedTabs || scenario == .openDocumentsChooser
        )
        let orderContracts = WorkbenchDocument(
            id: "Contracts/Order.cs",
            fileName: "Order.cs",
            iconKind: .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "p", icon: .project, title: "Harbor.Api"),
                BreadcrumbSegment(id: "f", icon: .folder, title: "Contracts"),
                BreadcrumbSegment(id: "d", icon: .fileCode, title: "Order.cs", isCurrent: true),
            ]
        )
        let orderService = WorkbenchDocument(
            id: "OrderService.cs",
            fileName: "OrderService.cs",
            iconKind: .csharp,
            isDirty: scenario == .unsavedTabs
        )
        let programTests = WorkbenchDocument(
            id: "Tests/Program.cs",
            fileName: "Program.cs",
            iconKind: .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "p", icon: .project, title: "Harbor.Tests"),
                BreadcrumbSegment(id: "f", icon: .folder, title: "Tests"),
                BreadcrumbSegment(id: "d", icon: .fileCode, title: "Program.cs", isCurrent: true),
            ]
        )
        let userDoc = WorkbenchDocument(
            id: "User.cs",
            fileName: "User.cs",
            iconKind: .csharp
        )

        switch scenario {
        case .unsavedTabs, .pinnedTabs:
            return [program, orderModels, orderContracts, orderService, programTests]
        case .openDocumentsChooser:
            return [program, orderModels, orderContracts, orderService, programTests, userDoc]
        case .propertiesHover, .propertiesResizing:
            return [program, orderModels, orderContracts]
        case .workspaceSummary:
            return []
        }
    }
}

// MARK: - Domain 13 Order.cs Source Editor View

/// Renders the Domain 13 `Order.cs` 22-line C# record specimen matching
/// `HdPoI` (Dark) and `i77yV` (Light) at exact 22pt line pitch with current-line
/// highlight, fold chevrons, and CodeLens metadata.
@MainActor
private struct Domain13OrderSourceEditorView: View {
    let width: CGFloat
    let height: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    private struct SourceToken {
        let text: String
        let column: Int
        let kind: SyntaxToken.Kind
    }

    private struct SourceLine {
        let number: Int
        let gutterLabel: String
        let y: CGFloat
        let tokens: [SourceToken]
    }

    private static let lines: [SourceLine] = [
        SourceLine(number: 1, gutterLabel: " 1", y: 15, tokens: [
            SourceToken(text: "using", column: 0, kind: .keyword),
            SourceToken(text: "System", column: 6, kind: .plain),
            SourceToken(text: ";", column: 12, kind: .plain),
        ]),
        SourceLine(number: 2, gutterLabel: " 2", y: 37, tokens: []),
        SourceLine(number: 3, gutterLabel: " 3", y: 59, tokens: [
            SourceToken(text: "namespace", column: 0, kind: .keyword),
            SourceToken(text: "Harbor", column: 10, kind: .plain),
            SourceToken(text: ".", column: 16, kind: .plain),
            SourceToken(text: "Api", column: 17, kind: .plain),
            SourceToken(text: ".", column: 20, kind: .plain),
            SourceToken(text: "Models", column: 21, kind: .plain),
            SourceToken(text: ";", column: 27, kind: .plain),
        ]),
        SourceLine(number: 4, gutterLabel: " 4", y: 81, tokens: []),
        SourceLine(number: 5, gutterLabel: " 5", y: 103, tokens: [
            SourceToken(text: "/// <summary>", column: 0, kind: .comment),
        ]),
        SourceLine(number: 6, gutterLabel: " 6", y: 125, tokens: [
            SourceToken(text: "/// An order submitted by a customer.", column: 0, kind: .comment),
        ]),
        SourceLine(number: 7, gutterLabel: " 7", y: 147, tokens: [
            SourceToken(text: "/// </summary>", column: 0, kind: .comment),
        ]),
        SourceLine(number: 8, gutterLabel: " 8", y: 194, tokens: [
            SourceToken(text: "public", column: 0, kind: .keyword),
            SourceToken(text: "sealed", column: 7, kind: .keyword),
            SourceToken(text: "record", column: 14, kind: .keyword),
            SourceToken(text: "Order", column: 21, kind: .type),
            SourceToken(text: "(", column: 26, kind: .plain),
        ]),
        SourceLine(number: 9, gutterLabel: " 9", y: 216, tokens: [
            SourceToken(text: "Guid", column: 4, kind: .type),
            SourceToken(text: "Id", column: 9, kind: .plain),
            SourceToken(text: ",", column: 11, kind: .plain),
        ]),
        SourceLine(number: 10, gutterLabel: "10", y: 238, tokens: [
            SourceToken(text: "Guid", column: 4, kind: .type),
            SourceToken(text: "CustomerId", column: 9, kind: .plain),
            SourceToken(text: ",", column: 19, kind: .plain),
        ]),
        SourceLine(number: 11, gutterLabel: "11", y: 260, tokens: [
            SourceToken(text: "decimal", column: 4, kind: .keyword),
            SourceToken(text: "Subtotal", column: 12, kind: .plain),
            SourceToken(text: ",", column: 20, kind: .plain),
        ]),
        SourceLine(number: 12, gutterLabel: "12", y: 282, tokens: [
            SourceToken(text: "DateTimeOffset", column: 4, kind: .type),
            SourceToken(text: "CreatedAt", column: 19, kind: .plain),
            SourceToken(text: ")", column: 28, kind: .plain),
        ]),
        SourceLine(number: 13, gutterLabel: "13", y: 304, tokens: [
            SourceToken(text: "{", column: 0, kind: .plain),
        ]),
        SourceLine(number: 14, gutterLabel: "14", y: 326, tokens: [
            SourceToken(text: "public", column: 4, kind: .keyword),
            SourceToken(text: "decimal", column: 11, kind: .keyword),
            SourceToken(text: "Total", column: 19, kind: .method),
            SourceToken(text: "(", column: 24, kind: .plain),
            SourceToken(text: "decimal", column: 25, kind: .keyword),
            SourceToken(text: "discount", column: 33, kind: .symbol),
            SourceToken(text: ")", column: 41, kind: .plain),
        ]),
        SourceLine(number: 15, gutterLabel: "15", y: 348, tokens: [
            SourceToken(text: "    {", column: 0, kind: .plain),
        ]),
        SourceLine(number: 16, gutterLabel: "16", y: 370, tokens: [
            SourceToken(text: "if", column: 8, kind: .flow),
            SourceToken(text: " (", column: 10, kind: .plain),
            SourceToken(text: "discount", column: 12, kind: .symbol),
            SourceToken(text: " < 0 || ", column: 20, kind: .plain),
            SourceToken(text: "discount", column: 28, kind: .symbol),
            SourceToken(text: " > ", column: 36, kind: .plain),
            SourceToken(text: "Subtotal", column: 39, kind: .plain),
            SourceToken(text: ")", column: 47, kind: .plain),
        ]),
        SourceLine(number: 17, gutterLabel: "17", y: 392, tokens: [
            SourceToken(text: "throw", column: 12, kind: .flow),
            SourceToken(text: "new", column: 18, kind: .keyword),
            SourceToken(text: "ArgumentOutOfRangeException", column: 22, kind: .type),
            SourceToken(text: "(", column: 49, kind: .plain),
        ]),
        SourceLine(number: 18, gutterLabel: "18", y: 414, tokens: [
            SourceToken(text: "nameof", column: 16, kind: .keyword),
            SourceToken(text: "(", column: 22, kind: .plain),
            SourceToken(text: "discount", column: 23, kind: .symbol),
            SourceToken(text: "));", column: 31, kind: .plain),
        ]),
        SourceLine(number: 19, gutterLabel: "19", y: 436, tokens: []),
        SourceLine(number: 20, gutterLabel: "20", y: 458, tokens: [
            SourceToken(text: "return", column: 8, kind: .flow),
            SourceToken(text: "Subtotal", column: 15, kind: .plain),
            SourceToken(text: " - ", column: 23, kind: .plain),
            SourceToken(text: "discount", column: 26, kind: .symbol),
            SourceToken(text: ";", column: 34, kind: .plain),
        ]),
        SourceLine(number: 21, gutterLabel: "21", y: 480, tokens: [
            SourceToken(text: "    }", column: 0, kind: .plain),
        ]),
        SourceLine(number: 22, gutterLabel: "22", y: 502, tokens: [
            SourceToken(text: "}", column: 0, kind: .plain),
        ]),
    ]

    var body: some View {
        let mono15 = WorkbenchNSFonts.mono15Regular
        let mono13 = WorkbenchNSFonts.mono13Regular
        let mono15Ascent = CTFontGetAscent(mono15)
        let mono13Ascent = CTFontGetAscent(mono13)
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)

        let resolveCGColor: (Color) -> CGColor = { color in
            var result = NSColor.white.cgColor
            appearance?.performAsCurrentDrawingAppearance {
                result = (NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)).cgColor
            }
            return result
        }

        let gutterCG = resolveCGColor(MinkPalette.gutter.color)
        let tokenColors: [SyntaxToken.Kind: CGColor] = [
            .plain: resolveCGColor(MinkPalette.code.color),
            .keyword: resolveCGColor(MinkPalette.keyword.color),
            .type: resolveCGColor(MinkPalette.type.color),
            .symbol: resolveCGColor(MinkPalette.symbol.color),
            .method: resolveCGColor(MinkPalette.method.color),
            .flow: resolveCGColor(MinkPalette.flow.color),
            .comment: resolveCGColor(MinkPalette.comment.color),
        ]

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.canvas.color)
                .frame(width: width, height: height)

            // Current line highlight on line 8
            Rectangle()
                .fill(MinkPalette.rail.color)
                .frame(width: width, height: 22)
                .offset(x: 0, y: 193)

            // CodeLens row above line 8
            WorkbenchLabel(
                text: "12 references     |     4 tests passed",
                x: 73,
                y: 173,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityIdentifier("workbench.editor.codeLens")

            // Fold chevrons on lines 8 and 14
            WorkbenchIcon(
                .chevronDown,
                x: 47,
                y: 197,
                width: 13,
                height: 13,
                tint: MinkPalette.sub.color
            )
            WorkbenchIcon(
                .chevronDown,
                x: 47,
                y: 329,
                width: 13,
                height: 13,
                tint: MinkPalette.sub.color
            )

            // CoreText syntax-highlighted source canvas
            Canvas { context, size in
                context.withCGContext { cgContext in
                    cgContext.saveGState()
                    cgContext.setAllowsAntialiasing(true)
                    cgContext.setShouldAntialias(true)
                    cgContext.setAllowsFontSmoothing(false)
                    cgContext.setShouldSmoothFonts(false)
                    cgContext.setAllowsFontSubpixelPositioning(true)
                    cgContext.setShouldSubpixelPositionFonts(true)

                    cgContext.translateBy(x: 0, y: size.height)
                    cgContext.scaleBy(x: 1, y: -1)
                    cgContext.textMatrix = .identity

                    func drawText(
                        _ text: String,
                        font: NSFont,
                        ascent: CGFloat,
                        color: CGColor,
                        x: CGFloat,
                        topY: CGFloat
                    ) {
                        let attrs: [NSAttributedString.Key: Any] = [
                            .font: font,
                            .foregroundColor: color,
                        ]
                        let line = CTLineCreateWithAttributedString(
                            NSAttributedString(string: text, attributes: attrs)
                        )
                        let baselineY = size.height - (topY + ascent - 0.5)
                        cgContext.textPosition = CGPoint(x: x, y: baselineY)
                        CTLineDraw(line, cgContext)
                    }

                    for line in Self.lines {
                        drawText(
                            line.gutterLabel,
                            font: mono13,
                            ascent: mono13Ascent,
                            color: gutterCG,
                            x: 24,
                            topY: line.y + 1
                        )

                        for token in line.tokens {
                            let tokenX = 73 + CGFloat(token.column) * 9
                            let color = tokenColors[token.kind] ?? gutterCG
                            drawText(
                                token.text,
                                font: mono15,
                                ascent: mono15Ascent,
                                color: color,
                                x: tokenX,
                                topY: line.y
                            )
                        }
                    }

                    cgContext.restoreGState()
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .allowsHitTesting(false)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Order.cs source editor")
        .accessibilityIdentifier("workbench.editor.source")
    }
}
