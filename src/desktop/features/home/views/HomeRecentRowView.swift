import MinkDesignSystem
import SwiftUI

/// A single recent workspace row (484x49 at canonical width) with icon, name,
/// path, recency, optional pin, hover/selected/focused states, and context menu.
@MainActor
public struct HomeRecentRowView: View {
    private let workspace: RecentWorkspace
    private let isSelected: Bool
    private let isFocused: Bool
    private let isHighlighted: Bool
    private let onOpen: () -> Void
    private let onTogglePin: () -> Void
    private let onShowInFinder: () -> Void
    private let onRemove: () -> Void

    @State private var isHovered = false

    public init(
        workspace: RecentWorkspace,
        isSelected: Bool,
        isFocused: Bool = false,
        isHighlighted: Bool = false,
        onOpen: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onShowInFinder: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.isHighlighted = isHighlighted
        self.onOpen = onOpen
        self.onTogglePin = onTogglePin
        self.onShowInFinder = onShowInFinder
        self.onRemove = onRemove
    }

    public var body: some View {
        let effectiveHover = isHovered || isHighlighted

        GeometryReader { proxy in
            let rowWidth = max(proxy.size.width, 320)
            let textWidth = max(rowWidth - 204, 120)
            let timestampX = rowWidth - 149
            let pinX = rowWidth - 29

            Button(action: onOpen) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(backgroundColor(isHovering: effectiveHover))

                    if effectiveHover && !isSelected {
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

                    MinkCrispText(
                        workspace.name,
                        style: .rowTitle,
                        color: primaryTextColor,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: 43, y: 6, width: textWidth, height: 17, alignment: .leading)

                    MinkCrispText(
                        workspace.displayPath,
                        style: .meta,
                        color: secondaryTextColor,
                        truncationMode: .middle,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: 43, y: 26, width: textWidth, height: 15, alignment: .leading)
                    .help(workspace.fullPath)

                    MinkCrispText(
                        workspace.lastOpenedLabel,
                        style: .meta,
                        color: secondaryTextColor,
                        horizontalAlignment: .trailing,
                        accessibilityHidden: true
                    )
                    .homePlaced(
                        x: timestampX,
                        y: 17,
                        width: 107,
                        height: 15,
                        alignment: Alignment(horizontal: .trailing, vertical: .center)
                    )

                    if workspace.isPinned {
                        MinkIcon(.pin, size: 14)
                            .foregroundStyle(HomeColors.rowProjectIcon.color)
                            .homePlaced(x: pinX, y: 17, width: 14, height: 14)
                    }
                }
                .frame(width: rowWidth, height: 49, alignment: .topLeading)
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
        .frame(height: 49)
    }

    private func backgroundColor(isHovering: Bool) -> Color {
        if isSelected {
            return MinkPalette.homeSelectedRow.color
        }
        if isHovering {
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
