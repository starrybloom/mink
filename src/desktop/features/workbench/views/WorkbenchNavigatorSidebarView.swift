import MinkDesignSystem
import SwiftUI

/// Resizable 264pt navigator sidebar with the Solution/File mode switcher,
/// explorer tree, and bottom filter field.
@MainActor
public struct WorkbenchNavigatorSidebarView: View {
    @Bindable private var viewModel: WorkbenchViewModel

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let filterY = height - 39

            ZStack(alignment: .topLeading) {
                // Navigator gradient
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [
                                MinkPalette.navigatorGradientTop.color,
                                MinkPalette.navigatorGradientBottom.color,
                            ],
                            startPoint: UnitPoint(x: 0.65, y: 0),
                            endPoint: UnitPoint(x: 0.35, y: 1)
                        )
                    )
                    .frame(width: width, height: height)

                // Continuous title bar
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: 52)

                // Mode switcher
                WorkbenchSegmentedControl(
                    titles: [
                        WorkspaceExplorerMode.solutionView.title,
                        WorkspaceExplorerMode.fileView.title,
                    ],
                    selectedIndex: viewModel.explorerMode == .solutionView ? 0 : 1,
                    width: width - 24,
                    identifiers: [
                        "workbench.explorer.solutionView",
                        "workbench.explorer.fileView",
                    ],
                    font: WorkbenchFonts.ui12Medium,
                    activeText: WorkbenchColors.segmentActiveText,
                    inactiveText: WorkbenchColors.segmentInactiveText,
                    activeFill: WorkbenchColors.segmentActiveFill,
                    trackFill: WorkbenchColors.segmentTrack
                ) { index in
                    viewModel.setExplorerMode(index == 0 ? .solutionView : .fileView)
                }
                .offset(x: 12, y: 59)

                // Explorer header
                WorkbenchLabel(
                    text: viewModel.explorerMode.headerTitle,
                    x: 16,
                    y: 100,
                    font: WorkbenchFonts.ui12Semibold,
                    color: WorkbenchColors.sidebarHeaderText
                )
                WorkbenchIcon(
                    .plus,
                    x: 207,
                    y: 100,
                    width: 15,
                    height: 15,
                    tint: WorkbenchColors.sidebarHeaderText
                )
                WorkbenchIcon(
                    .foldVertical,
                    x: 234,
                    y: 100,
                    width: 15,
                    height: 15,
                    tint: WorkbenchColors.sidebarHeaderText
                )
                Button {} label: {
                    Color.clear.frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .offset(x: 203, y: 96)
                .accessibilityLabel("New file")
                .accessibilityIdentifier("workbench.sidebar.new")

                Button {
                    collapseAll()
                } label: {
                    Color.clear.frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .offset(x: 230, y: 96)
                .accessibilityLabel("Collapse all")
                .accessibilityIdentifier("workbench.sidebar.collapse")

                // Tree
                let visibleNodes = viewModel.visibleTreeNodes(for: viewModel.explorerMode)
                let selectedID = viewModel.selectedNodeId(for: viewModel.explorerMode)
                ForEach(Array(visibleNodes.enumerated()), id: \.element.id) { index, node in
                    WorkbenchTreeRowView(
                        node: node,
                        mode: viewModel.explorerMode,
                        isSelected: selectedID == node.id,
                        onSelect: { viewModel.selectNode(node.id) },
                        onToggleExpansion: { viewModel.toggleNodeExpansion(node.id) }
                    )
                    .frame(width: max(width - 16, 0), alignment: .leading)
                    .offset(x: 8, y: 124 + CGFloat(index) * 26)
                }

                // Filter field
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.filterFieldBackground.color)
                    .frame(width: width - 24, height: 27)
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
                        font: WorkbenchFonts.ui12Regular,
                        color: WorkbenchColors.sidebarHeaderText
                    )
                } else {
                    WorkbenchLabel(
                        text: viewModel.fileFilter,
                        x: 43,
                        y: filterY + 5,
                        font: WorkbenchFonts.ui12Regular,
                        color: MinkPalette.ink.color
                    )
                }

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
                .frame(width: max(width - 83, 20), height: 17)
                .offset(x: 43, y: filterY + 5)
                .accessibilityLabel("Filter files")
                .accessibilityIdentifier("workbench.sidebar.filter")

                WorkbenchIcon(
                    .circleEllipsis,
                    x: width - 35,
                    y: filterY + 6,
                    width: 15,
                    height: 15,
                    tint: WorkbenchColors.sidebarHeaderText
                )

                // Trailing sidebar divider
                Rectangle()
                    .fill(WorkbenchColors.tabDivider)
                    .frame(width: 1, height: max(height - 52, 0))
                    .offset(x: width - 1, y: 52)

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
