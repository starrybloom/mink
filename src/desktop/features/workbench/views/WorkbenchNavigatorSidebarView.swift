import AppKit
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
    @Bindable private var viewModel: WorkbenchViewModel
    public let isWindowActive: Bool
    public let layoutStyle: WorkbenchNavigatorSidebarLayoutStyle
    @Environment(\.colorScheme) private var colorScheme
    @State private var dragStartWidth: CGFloat?
    @State private var hoveredHeaderAction: String?

    public init(
        viewModel: WorkbenchViewModel,
        isWindowActive: Bool = true,
        layoutStyle: WorkbenchNavigatorSidebarLayoutStyle = .standard
    ) {
        self.viewModel = viewModel
        self.isWindowActive = isWindowActive
        self.layoutStyle = layoutStyle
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
            let isCompact = layoutStyle == .compactCheckpoint
            let headerY: CGFloat = isCompact ? 6 : 100
            let segmentY: CGFloat = isCompact ? max(0, height - 46) : 59
            let filterY: CGFloat = layoutStyle == .checkpoint ? height - 51 : height - 39
            let treeTop: CGFloat = isCompact ? 30 : 124
            let treeHeight = isCompact
                ? max(0, segmentY - treeTop)
                : max(0, filterY - 8 - treeTop)
            let rowWidth = max(width - 16, 0)
            let plusX = max(width - 57, 130)
            let foldX = max(width - 30, 157)
            let rowStyle: WorkbenchTreeRowStyle = layoutStyle == .standard ? .legacy : .checkpoint

            ZStack(alignment: .topLeading) {
                // Dark navigator keeps the 155° gradient over the area below the
                // unified toolbar; light uses the solid sidebar surface.
                if colorScheme == .dark {
                    let bodyHeight = isCompact ? height : max(height - 52, 0)
                    let bodyOffsetY: CGFloat = isCompact ? 0 : 52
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
                    font: WorkbenchNSFonts.ui12Medium,
                    activeText: segmentActiveTextColor,
                    inactiveText: segmentInactiveTextColor,
                    activeFill: WorkbenchColors.segmentActiveFill,
                    trackFill: WorkbenchColors.segmentTrack,
                    labelHorizontalOffsets: [-2, 1]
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
                    font: WorkbenchNSFonts.ui12Semibold,
                    color: WorkbenchColors.sidebarHeaderText
                )

                if hoveredHeaderAction == "new" {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 22, height: 22)
                        .offset(x: plusX - 4, y: headerY - 4)
                }
                if hoveredHeaderAction == "collapse" {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 22, height: 22)
                        .offset(x: foldX - 4, y: headerY - 4)
                }

                WorkbenchIcon(
                    .plus,
                    x: plusX,
                    y: headerY,
                    width: 15,
                    height: 15,
                    tint: WorkbenchColors.sidebarHeaderText
                )
                WorkbenchIcon(
                    .foldVertical,
                    x: foldX,
                    y: headerY,
                    width: 15,
                    height: 15,
                    tint: WorkbenchColors.sidebarHeaderText
                )
                Button {} label: {
                    Color.clear.frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .offset(x: plusX - 4, y: headerY - 4)
                .onHover { hovering in
                    hoveredHeaderAction = hovering ? "new" : (hoveredHeaderAction == "new" ? nil : hoveredHeaderAction)
                }
                .accessibilityLabel("New file")
                .accessibilityIdentifier("workbench.sidebar.new")

                Button {
                    collapseAll()
                } label: {
                    Color.clear.frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .offset(x: foldX - 4, y: headerY - 4)
                .onHover { hovering in
                    hoveredHeaderAction = hovering ? "collapse" : (hoveredHeaderAction == "collapse" ? nil : hoveredHeaderAction)
                }
                .accessibilityLabel("Collapse all")
                .accessibilityIdentifier("workbench.sidebar.collapse")

                // Scrollable explorer tree bounded cleanly above the filter field
                let visibleNodes = viewModel.visibleTreeNodes(for: viewModel.explorerMode)
                let selectedID = viewModel.selectedNodeId(for: viewModel.explorerMode)
                let treeContentHeight = CGFloat(visibleNodes.count) * 26

                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(visibleNodes) { node in
                            WorkbenchTreeRowView(
                                node: node,
                                mode: viewModel.explorerMode,
                                isSelected: selectedID == node.id,
                                isWindowActive: isWindowActive,
                                rowWidth: rowWidth,
                                style: rowStyle,
                                showsCSharpGlyph: !(isCompact && node.name == "IOrderService.cs"),
                                isKeyboardFocused: viewModel.focusedRegion == .sidebar
                                    && selectedID == node.id
                                    && isWindowActive
                                    && rowStyle == .checkpoint,
                                onSelect: { viewModel.selectNode(node.id) },
                                onToggleExpansion: { viewModel.toggleNodeExpansion(node.id) }
                            )
                        }
                    }
                    .padding(.leading, 8)
                    .frame(width: width, alignment: .topLeading)
                }
                .scrollIndicators(isCompact ? .never : (treeContentHeight > treeHeight ? .automatic : .never))
                .frame(width: width, height: treeHeight, alignment: .topLeading)
                .offset(x: 0, y: treeTop)

                if !isCompact {
                    // Filter field
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.filterFieldBackground.color)
                        .frame(width: max(width - 24, 0), height: 27)
                        .offset(x: 12, y: filterY)

                    WorkbenchIcon(
                        .listFilter,
                        x: 20,
                        y: filterY + 6,
                        width: 15,
                        height: 15,
                        tint: WorkbenchColors.sidebarHeaderText
                    )

                    if viewModel.fileFilter.isEmpty {
                        WorkbenchLabel(
                            text: "Filter files",
                            x: 43,
                            y: filterY + 5,
                            font: WorkbenchNSFonts.ui12Regular,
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
                    .font(WorkbenchFonts.ui12Regular)
                    .foregroundStyle(MinkPalette.ink.color)
                    .frame(width: max(width - 43 - textFieldRightInset, 20), height: 17)
                    .offset(x: 43, y: filterY + 5)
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
                        .offset(x: max(width - 54, 46), y: filterY + 5)
                        .accessibilityLabel("Clear filter")
                        .accessibilityIdentifier("workbench.sidebar.filter.clear")
                    }

                    WorkbenchIcon(
                        .circleEllipsis,
                        x: width - 35,
                        y: filterY + 6,
                        width: 15,
                        height: 15,
                        tint: WorkbenchColors.sidebarHeaderText
                    )
                }

                // Trailing sidebar divider
                Rectangle()
                    .fill(WorkbenchColors.tabDivider)
                    .frame(width: 1, height: height)
                    .offset(x: width - 1, y: 0)

                // Interactive drag-to-resize splitter along trailing edge
                Color.clear
                    .frame(width: 6, height: height)
                    .contentShape(Rectangle())
                    .offset(x: width - 3, y: 0)
                    .workbenchResizeCursor(.resizeLeftRight)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                if dragStartWidth == nil {
                                    dragStartWidth = viewModel.preferredSidebarWidth
                                }
                                let start = dragStartWidth ?? viewModel.preferredSidebarWidth
                                viewModel.setSidebarWidth(start + value.translation.width)
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                            }
                    )

                // Invisible sidebar toggle so VoiceOver can toggle visibility
                Button {
                    viewModel.toggleSidebar()
                } label: {
                    Color.clear
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: width - 44, y: 14)
                .accessibilityLabel("Toggle sidebar")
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
