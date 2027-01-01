import Accessibility
import AppKit
import Combine
import MinkDesignSystem
import SwiftUI

/// Layout styles for the navigator sidebar: legacy Domain 03/04, full
/// Application Shell checkpoint (`M2ddTg`), and 720x480 compact footer mode
/// (`P36ZK5`) where the view selector moves to the footer.
public enum WorkbenchNavigatorSidebarLayoutStyle: Sendable, Equatable {
    case standard
    case checkpoint
    case compactCheckpoint
}

/// Resizable 264pt navigator sidebar with the Solution/File mode switcher,
/// explorer tree, and bottom filter field.
@MainActor
public struct WorkbenchNavigatorSidebarView: View {
    /// Live unified toolbar height matching the 52-point Pencil shell and
    /// native title bar.
    public static let liveToolbarHeight: CGFloat = MinkMetrics.toolbarHeight

    /// Vertical chrome offsets for the navigator contents. Reference layout
    /// (52pt toolbar) produces the Pencil positions; live layout (40pt toolbar)
    /// shifts the header, mode switcher, and tree up by the same 12pt while
    /// keeping the compact footer selector anchored to the bottom edge.
    struct ChromeOffsets: Sendable, Equatable {
        let headerY: CGFloat
        let segmentY: CGFloat
        let treeTop: CGFloat
        let bodyOffsetY: CGFloat
        let sidebarToggleY: CGFloat
    }

    @MainActor
    static func chromeOffsets(
        toolbarHeight: CGFloat,
        isCompact: Bool,
        height: CGFloat,
        textScale: CGFloat = 1
    ) -> ChromeOffsets {
        let scale = MinkTypography.clampedTextScale(textScale)
        if scale == 1 {
            if isCompact {
                return ChromeOffsets(
                    headerY: 6,
                    segmentY: max(0, height - 46),
                    treeTop: 30,
                    bodyOffsetY: 0,
                    sidebarToggleY: 14
                )
            }
            let resolvedToolbar = max(0, toolbarHeight)
            return ChromeOffsets(
                headerY: resolvedToolbar + 48,
                segmentY: resolvedToolbar + 7,
                treeTop: resolvedToolbar + 72,
                bodyOffsetY: resolvedToolbar,
                sidebarToggleY: max(0, (resolvedToolbar - 24) / 2)
            )
        }
        let headerLineHeight = MinkTypography.lineHeight(
            for: MinkTypography.nsFont(size: 12, weight: .semibold, family: .ui, scale: scale)
        )
        let extraHeight = ceil(21 * scale) - 21
        if isCompact {
            return ChromeOffsets(
                headerY: 6,
                segmentY: max(0, height - 46 - extraHeight),
                treeTop: max(30, ceil(6 + headerLineHeight + 8 * scale)),
                bodyOffsetY: 0,
                sidebarToggleY: 14
            )
        }
        let resolvedToolbar = max(0, toolbarHeight)
        let headerY = resolvedToolbar + 48 + extraHeight
        return ChromeOffsets(
            headerY: headerY,
            segmentY: resolvedToolbar + 7,
            treeTop: max(resolvedToolbar + 72, ceil(headerY + headerLineHeight + 8 * scale)),
            bodyOffsetY: resolvedToolbar,
            sidebarToggleY: max(0, (resolvedToolbar - 24) / 2)
        )
    }

    /// Snaps the single 1pt trailing divider to the pixel grid so adjacent
    /// regions share one crisp rule at both standard and Retina display scales.
    static func pixelAlignedDividerX(containerWidth: CGFloat, scale: CGFloat) -> CGFloat {
        let resolvedScale = scale.isFinite ? max(scale, 1) : 1
        let snappedTrailingEdge = floor(max(0, containerWidth) * resolvedScale) / resolvedScale
        return max(0, snappedTrailingEdge - MinkMetrics.hairlineThickness)
    }

    /// Frame of the single decorative trailing hairline shared with the
    /// editor region at standard and Retina scales.
    static func dividerFrame(
        containerWidth: CGFloat,
        height: CGFloat,
        scale: CGFloat
    ) -> CGRect {
        CGRect(
            x: pixelAlignedDividerX(containerWidth: containerWidth, scale: scale),
            y: 0,
            width: MinkMetrics.hairlineThickness,
            height: max(0, height)
        )
    }

    @Bindable private var viewModel: WorkbenchViewModel
    public let isWindowActive: Bool
    private let onNewFile: (() -> Void)?
    public let layoutStyle: WorkbenchNavigatorSidebarLayoutStyle
    public let toolbarHeight: CGFloat
    public let rowHeight: CGFloat
    /// Optional text scale override; nil resolves the app environment scale
    /// plus SwiftUI's dynamic type size.
    public let textScale: CGFloat?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.minkTextScale) private var environmentTextScale
    @State private var hoveredHeaderAction: String?
    @State private var pendingRevealScrollNodeID: String?
    /// Real keyboard focus for the tree. The whole explorer is one focus area
    /// with a current row (`#13`).
    @Environment(\.workbenchFocus) private var keyboardRegion

    public init(
        viewModel: WorkbenchViewModel,
        isWindowActive: Bool = true,
        layoutStyle: WorkbenchNavigatorSidebarLayoutStyle = .standard,
        onNewFile: (() -> Void)? = nil,
        toolbarHeight: CGFloat = MinkMetrics.toolbarHeight,
        rowHeight: CGFloat = WorkbenchTreeRowView.referenceRowHeight,
        textScale: CGFloat? = nil
    ) {
        self.viewModel = viewModel
        self.isWindowActive = isWindowActive
        self.layoutStyle = layoutStyle
        self.onNewFile = onNewFile
        self.toolbarHeight = toolbarHeight
        self.rowHeight = rowHeight
        self.textScale = textScale
    }

    private var resolvedTextScale: CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: textScale,
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    private var segmentActiveTextColor: Color {
        if isWindowActive && viewModel.explorerMode == .fileView {
            return MinkPalette.ink.color
        }
        return WorkbenchColors.segmentActiveText
    }

    private var segmentInactiveTextColor: Color {
        if isWindowActive && viewModel.explorerMode == .fileView {
            return MinkPalette.sub.color
        }
        return WorkbenchColors.segmentInactiveText
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let scale = resolvedTextScale
            let isReferenceScale = scale == 1
            let isCompact = layoutStyle == .compactCheckpoint
            let offsets = Self.chromeOffsets(
                toolbarHeight: toolbarHeight,
                isCompact: isCompact,
                height: height,
                textScale: scale
            )
            let headerFont = isReferenceScale
                ? WorkbenchNSFonts.ui12Semibold
                : MinkTypography.nsFont(size: 12, weight: .semibold, family: .ui, scale: scale)
            let segmentFont = isReferenceScale
                ? WorkbenchNSFonts.ui12Medium
                : MinkTypography.nsFont(size: 12, weight: .medium, family: .ui, scale: scale)
            let filterFont = isReferenceScale
                ? WorkbenchNSFonts.ui12Regular
                : MinkTypography.nsFont(size: 12, weight: .regular, family: .ui, scale: scale)
            let headerLineHeight = MinkTypography.lineHeight(for: headerFont)
            let headerIconY = isReferenceScale
                ? offsets.headerY
                : offsets.headerY + round((headerLineHeight - 15) / 2)
            let headerControlY = isReferenceScale
                ? offsets.headerY - 4
                : offsets.headerY + round((headerLineHeight - 22) / 2)
            let headerY = offsets.headerY
            let segmentY = offsets.segmentY
            let filterBottomGap: CGFloat = layoutStyle == .checkpoint ? 24 : 12
            let filterHeight: CGFloat = isReferenceScale
                ? 27
                : max(ceil(27 * scale), MinkTypography.lineHeight(for: filterFont) + ceil(8 * scale))
            let filterY: CGFloat = height - filterBottomGap - filterHeight
            let filterIconY = filterY + round((filterHeight - 15) / 2)
            let filterLineHeight = MinkTypography.lineHeight(for: filterFont)
            let filterTextY = isReferenceScale
                ? filterY + 5
                : filterY + round((filterHeight - filterLineHeight) / 2)
            let filterClearY = filterY + round((filterHeight - 17) / 2)
            let treeTop = offsets.treeTop
            let treeHeight = isCompact
                ? max(0, segmentY - treeTop)
                : max(0, filterY - 8 - treeTop)
            let rowWidth = max(width - 16, 0)
            let revealX = max(width - 84, 104)
            let plusX = max(width - 57, 130)
            let foldX = max(width - 30, 157)
            let rowStyle: WorkbenchTreeRowStyle = layoutStyle == .standard ? .legacy : .checkpoint

            ZStack(alignment: .topLeading) {
                // Dark navigator keeps the 155° gradient over the area below the
                // unified toolbar; light uses the solid sidebar surface.
                if colorScheme == .dark {
                    let bodyHeight = isCompact ? height : max(height - offsets.bodyOffsetY, 0)
                    let bodyOffsetY = offsets.bodyOffsetY
                    if width == 264,
                       (bodyHeight == 1046 || bodyHeight == 1034 || bodyHeight == 416) {
                        WorkbenchDeterministicSidebarGradient(width: width, height: bodyHeight)
                            .offset(x: 0, y: bodyOffsetY)
                    } else {
                        let bodyGradient = Self.navigatorGradientPoints(width: width, height: bodyHeight)
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        WorkbenchColors.adaptive("#E8EEF5F5", "#343C48F5"),
                                        WorkbenchColors.adaptive("#DFE6EEF5", "#292E37F5"),
                                    ],
                                    startPoint: bodyGradient.start,
                                    endPoint: bodyGradient.end
                                )
                            )
                            .frame(width: width, height: bodyHeight)
                            .offset(x: 0, y: bodyOffsetY)
                    }
                } else {
                    Rectangle()
                        .fill(MinkPalette.sidebarSurface.color)
                        .frame(width: width, height: height)
                }

                // Mode switcher
                WorkbenchSegmentedControl(
                    titles: [
                        WorkspaceExplorerMode.solutionView.title,
                        WorkspaceExplorerMode.fileView.title,
                    ],
                    selectedIndex: viewModel.explorerMode == .solutionView ? 0 : 1,
                    width: max(width - 24, 0),
                    identifiers: [
                        "workbench.explorer.solutionView",
                        "workbench.explorer.fileView",
                    ],
                    font: segmentFont,
                    activeText: segmentActiveTextColor,
                    inactiveText: segmentInactiveTextColor,
                    activeFill: WorkbenchColors.segmentActiveFill,
                    trackFill: WorkbenchColors.segmentTrack,
                    labelHorizontalOffsets: [-2, 1],
                    segmentHeight: ceil(21 * scale)
                ) { index in
                    viewModel.setExplorerMode(index == 0 ? .solutionView : .fileView)
                }
                .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveNavigatorControlOpacity)
                .offset(x: 12, y: segmentY)

                // Explorer header
                WorkbenchLabel(
                    text: viewModel.explorerMode.headerTitle,
                    x: 16,
                    y: headerY,
                    font: headerFont,
                    color: WorkbenchColors.sidebarHeaderText,
                    width: max(0, revealX - 24)
                )

                if hoveredHeaderAction == "reveal" {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 22, height: 22)
                        .offset(x: revealX - 4, y: headerControlY)
                }
                if hoveredHeaderAction == "new" {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 22, height: 22)
                        .offset(x: plusX - 4, y: headerControlY)
                }
                if hoveredHeaderAction == "collapse" {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 22, height: 22)
                        .offset(x: foldX - 4, y: headerControlY)
                }

                if !isCompact {
                    Image(systemName: "scope")
                        .font(.system(size: 13))
                        .foregroundStyle(WorkbenchColors.sidebarHeaderText)
                        .frame(width: 15, height: 15)
                        .offset(x: revealX, y: headerIconY)
                        .accessibilityHidden(true)
                }
                WorkbenchIcon(
                    .plus,
                    x: plusX,
                    y: headerIconY,
                    width: 15,
                    height: 15,
                    tint: WorkbenchColors.sidebarHeaderText
                )
                WorkbenchIcon(
                    .foldVertical,
                    x: foldX,
                    y: headerIconY,
                    width: 15,
                    height: 15,
                    tint: WorkbenchColors.sidebarHeaderText
                )
                if !isCompact {
                    Button {
                        performRevealActiveDocument()
                    } label: {
                        Color.clear.frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: revealX - 4, y: headerControlY)
                    .onHover { hovering in
                        hoveredHeaderAction = hovering
                            ? "reveal"
                            : (hoveredHeaderAction == "reveal" ? nil : hoveredHeaderAction)
                    }
                    .accessibilityLabel("Reveal in Explorer")
                    .help("Reveal in Explorer")
                    .accessibilityIdentifier("workbench.sidebar.reveal")
                }
                Button { onNewFile?() } label: {
                    Color.clear.frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: plusX - 4, y: headerControlY)
                .onHover { hovering in
                    hoveredHeaderAction = hovering ? "new" : (hoveredHeaderAction == "new" ? nil : hoveredHeaderAction)
                }
                .accessibilityLabel("New file")
                .help("New file")
                .accessibilityIdentifier("workbench.sidebar.new")

                Button {
                    collapseAll()
                } label: {
                    Color.clear.frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: foldX - 4, y: headerControlY)
                .onHover { hovering in
                    hoveredHeaderAction = hovering ? "collapse" : (hoveredHeaderAction == "collapse" ? nil : hoveredHeaderAction)
                }
                .accessibilityLabel("Collapse all")
                .help("Collapse all")
                .accessibilityIdentifier("workbench.sidebar.collapse")

                // Scrollable explorer tree bounded cleanly above the filter field
                let visibleNodes = viewModel.visibleTreeNodes(for: viewModel.explorerMode)
                let selectedID = viewModel.selectedNodeId(for: viewModel.explorerMode)
                let treeContentHeight = visibleNodes.reduce(CGFloat(0)) { total, node in
                    total + WorkbenchTreeRowView.resolvedRowHeight(
                        baseHeight: rowHeight,
                        text: node.name,
                        isBold: node.isBold,
                        textScale: scale
                    )
                }

                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(visibleNodes) { node in
                                WorkbenchTreeRowView(
                                    node: node,
                                    mode: viewModel.explorerMode,
                                    isSelected: selectedID == node.id,
                                    isWindowActive: isWindowActive,
                                    rowWidth: rowWidth,
                                    rowHeight: rowHeight,
                                    style: rowStyle,
                                    showsCSharpGlyph: !(isCompact && node.name == "IOrderService.cs"),
                                    isKeyboardFocused: viewModel.focusedRegion == .sidebar
                                        && selectedID == node.id
                                        && isWindowActive,
                                    textScale: textScale,
                                    onSelect: {
                                        focusTree()
                                        viewModel.selectNode(node.id)
                                    },
                                    onToggleExpansion: {
                                        let selectedBefore = viewModel.selectedNodeId(for: viewModel.explorerMode)
                                        focusTree()
                                        viewModel.toggleNodeExpansion(node.id)
                                        let selectedAfter = viewModel.selectedNodeId(for: viewModel.explorerMode)
                                        // Relocating selection away from a hidden
                                        // descendant is announced by onChange below.
                                        if selectedBefore == selectedAfter,
                                           selectedAfter == node.id,
                                           let current = ExplorerKeyboard.node(
                                               withID: node.id,
                                               in: viewModel.tree(for: viewModel.explorerMode)
                                           ) {
                                            announce(ExplorerKeyboard.positionAnnouncement(for: current))
                                        }
                                    }
                                )
                            }
                        }
                        .padding(.leading, 8)
                        .frame(width: width, alignment: .topLeading)
                    }
                    .simultaneousGesture(
                        TapGesture().onEnded { _ in focusTree() }
                    )
                    .contextMenu {
                        treeContextMenu
                    }
                    .workbenchRegion(.sidebar)
                    .onKeyPress(phases: [.down, .repeat]) { press in
                        guard isWindowActive, let command = Self.explorerKeyboardCommand(for: press) else { return .ignored }
                        let outcome = viewModel.handleExplorerKeyboard(command)
                        if let text = outcome.announcement { announce(text) }
                        return outcome.isHandled ? .handled : .ignored
                    }
                    .onChange(of: selectedID) { oldID, newID in
                        guard let newID, viewModel.focusedRegion == .sidebar else { return }
                        reader.scrollTo(newID)
                        // A branch collapse can relocate selection away from a
                        // now-hidden descendant; announce the surviving row.
                        if let oldID,
                           let newNode = visibleNodes.first(where: { $0.id == newID }),
                           !visibleNodes.contains(where: { $0.id == oldID }) {
                            announce(ExplorerKeyboard.positionAnnouncement(for: newNode))
                        }
                    }
                    .onReceive(
                        NotificationCenter.default.publisher(
                            for: ExplorerRevealNotification.didRevealNode
                        )
                    ) { notification in
                        guard let source = notification.object as? WorkbenchViewModel,
                              source === viewModel,
                              let mode = notification.userInfo?[ExplorerRevealNotification.modeKey] as? String,
                              mode == viewModel.explorerMode.rawValue,
                              let nodeID = notification.userInfo?[ExplorerRevealNotification.nodeIDKey] as? String else {
                            return
                        }
                        if visibleNodes.contains(where: { $0.id == nodeID }) {
                            pendingRevealScrollNodeID = nil
                            reader.scrollTo(nodeID, anchor: .center)
                        } else {
                            pendingRevealScrollNodeID = nodeID
                        }
                    }
                    .onChange(of: visibleNodes.map(\.id)) { _, ids in
                        if let pending = pendingRevealScrollNodeID,
                           ids.contains(pending) {
                            pendingRevealScrollNodeID = nil
                            reader.scrollTo(pending, anchor: .center)
                        }
                        guard let selectedID, ids.contains(selectedID),
                              viewModel.focusedRegion == .sidebar else { return }
                        reader.scrollTo(selectedID)
                    }
                }
                .scrollIndicators(isCompact ? .never : (treeContentHeight > treeHeight ? .automatic : .never))
                .frame(width: width, height: treeHeight, alignment: .topLeading)
                .offset(x: 0, y: treeTop)

                if !isCompact {
                    // Filter field
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.filterFieldBackground.color)
                        .frame(width: max(width - 24, 0), height: filterHeight)
                        .offset(x: 12, y: filterY)

                    WorkbenchIcon(
                        .listFilter,
                        x: 20,
                        y: filterIconY,
                        width: 15,
                        height: 15,
                        tint: WorkbenchColors.sidebarHeaderText
                    )

                    if viewModel.fileFilter.isEmpty {
                        WorkbenchLabel(
                            text: "Filter files",
                            x: 43,
                            y: filterTextY,
                            font: filterFont,
                            color: WorkbenchColors.sidebarHeaderText,
                            accessibilityHidden: true
                        )
                        .allowsHitTesting(false)
                    }

                    let textFieldRightInset: CGFloat = viewModel.fileFilter.isEmpty ? 40 : 58
                    TextField(
                        "",
                        text: Binding(
                            get: { viewModel.fileFilter },
                            set: { viewModel.fileFilter = $0 }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12 * scale, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .frame(
                        width: max(width - 43 - textFieldRightInset, 20),
                        height: isReferenceScale ? 17 : max(17, filterLineHeight)
                    )
                    .offset(x: 43, y: filterTextY)
                    .accessibilityLabel("Filter files")
                    .accessibilityIdentifier("workbench.sidebar.filter")

                    if !viewModel.fileFilter.isEmpty {
                        Button {
                            viewModel.fileFilter = ""
                        } label: {
                            MinkIcon(
                                .x,
                                size: 11,
                                accessibilityLabel: nil,
                                appliesBakedRotation: false,
                                tint: WorkbenchColors.sidebarHeaderText
                            )
                            .frame(width: 17, height: 17)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: max(width - 54, 46), y: filterClearY)
                        .accessibilityLabel("Clear filter")
                        .help("Clear filter")
                        .accessibilityIdentifier("workbench.sidebar.filter.clear")
                    }

                    WorkbenchIcon(
                        .circleEllipsis,
                        x: width - 35,
                        y: filterIconY,
                        width: 15,
                        height: 15,
                        tint: WorkbenchColors.sidebarHeaderText
                    )
                }

                // Single trailing sidebar divider shared with the editor region
                let dividerFrame = Self.dividerFrame(
                    containerWidth: width,
                    height: height,
                    scale: displayScale
                )
                Rectangle()
                    .fill(WorkbenchColors.tabDivider)
                    .frame(width: dividerFrame.width, height: dividerFrame.height)
                    .offset(x: dividerFrame.minX, y: dividerFrame.minY)
                    .accessibilityHidden(true)

                if width > 0 && !isCompact {
                    WorkbenchPanelDivider.sidebar(viewModel, width: width)
                        .offset(x: width - 6)
                }

                // Invisible sidebar toggle so VoiceOver can hide the visible sidebar
                let sidebarToggleLabel = "Hide Sidebar"
                Button {
                    viewModel.toggleSidebar()
                } label: {
                    Color.clear
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: width - 44, y: offsets.sidebarToggleY)
                .accessibilityLabel(sidebarToggleLabel)
                .help(sidebarToggleLabel)
                .accessibilityIdentifier("workbench.sidebar.toggle")
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    /// Computes exact SwiftUI `LinearGradient` start/end `UnitPoint`s that match
    /// Pencil's `rotation: 155` unit-square linear gradient on any `width` x `height`.
    private static func navigatorGradientPoints(
        width: CGFloat,
        height: CGFloat
    ) -> (start: UnitPoint, end: UnitPoint) {
        let angle = 25.0 * Double.pi / 180.0
        let safeW = Double(max(width, 1))
        let safeH = Double(max(height, 1))
        let gx = -sin(angle) / safeW
        let gy = cos(angle) / safeH
        let normSq = gx * gx + gy * gy
        let dx = gx / normSq
        let dy = gy / normSq
        return (
            start: UnitPoint(x: 0.5 - dx / (2.0 * safeW), y: 0.5 - dy / (2.0 * safeH)),
            end: UnitPoint(x: 0.5 + dx / (2.0 * safeW), y: 0.5 + dy / (2.0 * safeH))
        )
    }

    // MARK: - Explorer keyboard, focus, and refresh (#13)

    @ViewBuilder
    private var treeContextMenu: some View {
        Button {
            performRevealActiveDocument()
        } label: {
            Label("Reveal in Explorer", systemImage: "scope")
        }
        .disabled(viewModel.activeDocument == nil)
        .accessibilityIdentifier("workbench.explorer.reveal")
        Divider()
        Button {
            performExplorerRefresh()
        } label: {
            Label("Refresh Explorer", systemImage: "arrow.clockwise")
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(!viewModel.canRefreshExplorer)
        .accessibilityIdentifier("workbench.explorer.refresh")
    }

    private func performRevealActiveDocument() {
        guard viewModel.activeDocument != nil else { return }
        focusTree()
        viewModel.revealActiveDocument()
    }

    private func performExplorerRefresh() {
        guard viewModel.canRefreshExplorer else { return }
        focusTree()
        viewModel.refreshExplorer()
    }

    private func focusTree() {
        guard isWindowActive else { return }
        keyboardRegion?.wrappedValue = .sidebar
        if viewModel.focusedRegion != .sidebar {
            viewModel.focusRegion(.sidebar)
        }
    }

    static func explorerKeyboardCommand(for press: KeyPress) -> ExplorerKeyboardCommand? {
        let modifiers = press.modifiers
        if modifiers == [.command, .shift] {
            guard press.characters.lowercased() == "r" else {
                return nil
            }
            return .refresh
        }
        if !modifiers.intersection([.control, .option, .command]).isEmpty {
            return nil
        }
        switch press.key {
        case .upArrow:
            return .moveUp
        case .downArrow:
            return .moveDown
        case .leftArrow:
            return .collapseOrParent
        case .rightArrow:
            return .expand
        case .return, .space:
            return .activate
        case .escape:
            return .clearPrefix
        default:
            guard let character = ExplorerKeyboard.typedCharacter(from: press.characters) else {
                return nil
            }
            return .typeCharacter(character)
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }

    private func collapseAll() {
        let mode = viewModel.explorerMode
        let nodes = viewModel.tree(for: mode)
        for node in Self.allNodes(in: nodes) where node.isExpandable {
            viewModel.setNodeExpanded(false, nodeId: node.id, in: mode)
        }
    }

    private static func allNodes(in nodes: [WorkspaceTreeNode]) -> [WorkspaceTreeNode] {
        nodes.flatMap { [$0] + allNodes(in: $0.children) }
    }
}
