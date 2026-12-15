import MinkDesignSystem
import SwiftUI

/// A single 484x49 recent workspace row with icon, name, path, recency,
/// optional pin, hover/selected/focused states, and context menu.
@MainActor
public struct HomeRecentRowView: View {
    private let workspace: RecentWorkspace
    private let isSelected: Bool
    private let isFocused: Bool
    private let onOpen: () -> Void
    private let onTogglePin: () -> Void
    private let onShowInFinder: () -> Void
    private let onRemove: () -> Void

    @State private var isHovered = false

    public init(
        workspace: RecentWorkspace,
        isSelected: Bool,
        isFocused: Bool = false,
        onOpen: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onShowInFinder: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.onOpen = onOpen
        self.onTogglePin = onTogglePin
        self.onShowInFinder = onShowInFinder
        self.onRemove = onRemove
    }

    public var body: some View {
        Button(action: onOpen) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(backgroundColor)

                if isHovered && !isSelected {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(MinkPalette.hoverHighlightBorder.color, lineWidth: 1)
                }

                if isFocused {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(HomeColors.focusRing.color, lineWidth: 2)
                }

                MinkIcon(iconName, size: 19)
                    .foregroundStyle(iconColor)
                    .homePlaced(x: 12, y: 15, width: 19, height: 19)

                Text(workspace.name)
                    .font(MinkTypography.font(for: .rowTitle))
                    .foregroundStyle(primaryTextColor)
                    .lineLimit(1)
                    .homePlaced(x: 43, y: 6, width: 280, height: 17, alignment: .leading)

                Text(workspace.displayPath)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(secondaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(workspace.fullPath)
                    .homePlaced(x: 43, y: 26, width: 280, height: 15, alignment: .leading)

                Text(workspace.lastOpenedLabel)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(secondaryTextColor)
                    .lineLimit(1)
                    .homePlaced(
                        x: 335,
                        y: 17,
                        width: 107,
                        height: 15,
                        alignment: Alignment(horizontal: .trailing, vertical: .center)
                    )

                if workspace.isPinned {
                    MinkIcon(.pin, size: 14)
                        .foregroundStyle(HomeColors.rowProjectIcon.color)
                        .homePlaced(x: 455, y: 17, width: 14, height: 14)
                }
            }
            .frame(width: 484, height: 49, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(workspace.isPinned ? "Unpin" : "Pin", action: onTogglePin)
            Button("Show in Finder", action: onShowInFinder)
            Divider()
            Button("Remove from Recents", role: .destructive, action: onRemove)
        }
        .accessibilityLabel(Text(workspace.accessibilityLabel))
        .accessibilityIdentifier("home.recentRow.\(workspace.id.uuidString)")
    }

    private var backgroundColor: Color {
        if isSelected {
            return MinkPalette.homeSelectedRow.color
        }
        if isHovered {
            return MinkPalette.hoverHighlightFill.color
        }
        return .clear
    }

    private var iconName: MinkIconName {
        switch workspace.kind {
        case .solution:
            return .layers
        case .project:
            return .box
        case .folder:
            return .folder
        }
    }

    private var iconColor: Color {
        switch workspace.kind {
        case .solution:
            return HomeColors.rowSolutionIcon.color
        case .project, .folder:
            return HomeColors.rowProjectIcon.color
        }
    }

    private var primaryTextColor: Color {
        isSelected
            ? MinkPalette.homeTextSelectedPrimary.color
            : MinkPalette.homeTextPrimary.color
    }

    private var secondaryTextColor: Color {
        isSelected
            ? MinkPalette.homeTextSelectedSecondary.color
            : MinkPalette.homeTextSecondary.color
    }
}
