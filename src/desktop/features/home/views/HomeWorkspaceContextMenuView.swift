import MinkDesignSystem
import SwiftUI

/// 270x158 floating context menu for a Home recent workspace row.
@MainActor
struct HomeWorkspaceContextMenuView: View {
    private let workspace: RecentWorkspace
    private let highlightedAction: HomeViewModel.ContextMenuAction?
    private let onAction: (HomeViewModel.ContextMenuAction) -> Void
    @State private var hoveredAction: HomeViewModel.ContextMenuAction?

    static let size = CGSize(width: 270, height: 158)
    private static let rowHeight: CGFloat = 28
    private static let rowWidth: CGFloat = 258

    init(
        workspace: RecentWorkspace,
        highlightedAction: HomeViewModel.ContextMenuAction? = nil,
        onAction: @escaping (HomeViewModel.ContextMenuAction) -> Void
    ) {
        self.workspace = workspace
        self.highlightedAction = highlightedAction
        self.onAction = onAction
    }

    var body: some View {
        let activeHighlight = hoveredAction ?? highlightedAction
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .fill(MinkPalette.popoverSurface.color)
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .stroke(MinkPalette.popoverBorder.color, lineWidth: 1)

            menuRow(.open, title: "Open", y: 6, highlight: activeHighlight)
            menuRow(.togglePin, title: workspace.isPinned ? "Unpin" : "Pin", y: 34, highlight: activeHighlight)
            menuRow(.showInFinder, title: "Show in Finder", y: 62, highlight: activeHighlight)
            menuRow(.copyPath, title: "Copy Path", y: 90, highlight: activeHighlight)

            Rectangle()
                .fill(MinkPalette.popoverSeparator.color)
                .homePlaced(x: 14, y: 120, width: 242, height: 1)

            menuRow(.removeFromRecents, title: "Remove from Recents", y: 124, highlight: activeHighlight)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(
            HomeSoftShadow(
                shapeSize: Self.size,
                cornerRadius: 10,
                color: HomeColors.locationMenuShadow.color,
                blurRadius: 8,
                offsetY: 5,
                padding: 40
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.contextMenu")
    }

    private func menuRow(
        _ action: HomeViewModel.ContextMenuAction,
        title: String,
        y: CGFloat,
        highlight: HomeViewModel.ContextMenuAction?
    ) -> some View {
        let isHighlighted = highlight == action
        return Button {
            onAction(action)
        } label: {
            ZStack(alignment: .topLeading) {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 5, style: .circular)
                        .fill(MinkPalette.checkpointAccent.color)
                }
                MinkCrispText(
                    title,
                    style: .control,
                    color: isHighlighted
                        ? MinkPalette.onPrimary.color
                        : MinkPalette.popoverTextPrimary.color,
                    accessibilityHidden: true
                )
                .homePlaced(x: 10, y: 5, width: 230, height: 16, alignment: .leading)
            }
            .frame(width: Self.rowWidth, height: Self.rowHeight, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .circular))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredAction = action
            } else if hoveredAction == action {
                hoveredAction = nil
            }
        }
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("home.contextMenu.\(action.rawValue)")
        .homePlaced(x: 6, y: y, width: Self.rowWidth, height: Self.rowHeight)
    }
}
