import MinkDesignSystem
import SwiftUI

/// A single recent workspace row (484x49 at canonical width, 358x50 in compact
/// mode) with icon, name, middle-truncated path, recency (standard mode),
/// optional pin, hover/selected/focused states, and context menu.
@MainActor
public struct HomeRecentRowView: View {
    private let workspace: RecentWorkspace
    private let isSelected: Bool
    private let isFocused: Bool
    private let isHighlighted: Bool
    private let isCompact: Bool
    private let isWindowActive: Bool
    private let showsMutedSelectedText: Bool
    private let usesCenteredFocusRing: Bool
    private let onOpen: () -> Void
    private let onTogglePin: () -> Void
    private let onShowInFinder: () -> Void
    private let onCopyPath: () -> Void
    private let onRemove: () -> Void

    @State private var isHovered = false

    public init(
        workspace: RecentWorkspace,
        isSelected: Bool,
        isFocused: Bool = false,
        isHighlighted: Bool = false,
        isCompact: Bool = false,
        isWindowActive: Bool = true,
        showsMutedSelectedText: Bool = false,
        usesCenteredFocusRing: Bool = false,
        onOpen: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onShowInFinder: @escaping () -> Void,
        onCopyPath: @escaping () -> Void = {},
        onRemove: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.isHighlighted = isHighlighted
        self.isCompact = isCompact
        self.isWindowActive = isWindowActive
        self.showsMutedSelectedText = showsMutedSelectedText
        self.usesCenteredFocusRing = usesCenteredFocusRing
        self.onOpen = onOpen
        self.onTogglePin = onTogglePin
        self.onShowInFinder = onShowInFinder
        self.onCopyPath = onCopyPath
        self.onRemove = onRemove
    }

    public var body: some View {
        let effectiveHover = isHovered || isHighlighted
        let rowHeight: CGFloat = isCompact ? 50 : 49
        let cornerRadius: CGFloat = isCompact ? 6 : 7

        GeometryReader { proxy in
            let rowWidth = max(proxy.size.width, isCompact ? 240 : 320)

            Button(action: onOpen) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                        .fill(backgroundColor(isHovering: effectiveHover))

                    if effectiveHover && !isSelected {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(MinkPalette.hoverHighlightBorder.color, lineWidth: 1)
                    }

                    if isCompact {
                        compactRowContent(rowWidth: rowWidth)
                    } else {
                        standardRowContent(rowWidth: rowWidth)
                    }
                }
                .frame(width: rowWidth, height: rowHeight, alignment: .topLeading)
                .overlay(alignment: .topLeading) {
                    if isFocused {
                        if usesCenteredFocusRing {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                                .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                                .homePlaced(x: 0, y: 0, width: rowWidth, height: rowHeight)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        } else {
                            HomeOuterFocusRing(cornerRadius: cornerRadius, color: MinkPalette.primaryFocusRing.color)
                                .homePlaced(x: -2, y: -2, width: rowWidth + 4, height: rowHeight + 4)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .contextMenu {
                Button(workspace.isPinned ? "Unpin" : "Pin", action: onTogglePin)
                Button("Show in Finder", action: onShowInFinder)
                Button("Copy Path", action: onCopyPath)
                Divider()
                Button("Remove from Recents", role: .destructive, action: onRemove)
            }
            .accessibilityAction(named: Text(workspace.isPinned ? "Unpin" : "Pin")) {
                onTogglePin()
            }
            .accessibilityAction(named: Text("Copy Path")) {
                onCopyPath()
            }
            .accessibilityLabel(Text(workspace.accessibilityLabel))
            .accessibilityIdentifier("home.recentRow.\(workspace.id.uuidString)")
        }
        .frame(height: rowHeight)
    }

    @ViewBuilder
    private func compactRowContent(rowWidth: CGFloat) -> some View {
        let trailingReserve: CGFloat = workspace.isPinned ? 36 : 12
        let textWidth = max(rowWidth - 39 - trailingReserve, 120)
        let pinX = rowWidth - 29

        MinkIcon(iconName, size: 18)
            .foregroundStyle(MinkPalette.link.color)
            .homePlaced(x: 10, y: 15, width: 18, height: 18)

        MinkCrispText(
            workspace.name,
            style: .control,
            color: MinkPalette.ink.color,
            accessibilityHidden: true
        )
        .homePlaced(x: 39, y: 6, width: textWidth, height: 16, alignment: .leading)

        MinkCrispText(
            workspace.displayPath,
            style: .meta,
            color: MinkPalette.sub.color,
            truncationMode: .middle,
            accessibilityHidden: true
        )
        .homePlaced(x: 39, y: 26, width: textWidth, height: 15, alignment: .leading)
        .help(workspace.fullPath)

        if workspace.isPinned {
            MinkIcon(.pin, size: 14)
                .foregroundStyle(MinkPalette.link.color)
                .homePlaced(x: pinX, y: 15, width: 14, height: 14)
        }
    }

    @ViewBuilder
    private func standardRowContent(rowWidth: CGFloat) -> some View {
        let textWidth = max(rowWidth - 204, 120)
        let timestampX = rowWidth - 149
        let pinX = rowWidth - 29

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

    private func backgroundColor(isHovering: Bool) -> Color {
        if isSelected {
            if !isWindowActive {
                return MinkPalette.homeInactiveRow.color
            }
            return isCompact
                ? MinkPalette.selection.color
                : MinkPalette.homeSelectedRow.color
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
        if let iconTint = workspace.iconTint {
            switch iconTint {
            case .solution:
                return HomeColors.rowSolutionIcon.color
            case .project, .folder:
                return HomeColors.rowProjectIcon.color
            }
        }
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
        guard isSelected else { return MinkPalette.homeTextSecondary.color }
        if showsMutedSelectedText || !isWindowActive {
            return MinkPalette.homeTextSecondary.color
        }
        return MinkPalette.homeTextSelectedSecondary.color
    }
}
