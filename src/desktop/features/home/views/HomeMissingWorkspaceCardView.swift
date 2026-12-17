import MinkDesignSystem
import SwiftUI

/// Expanded amber card shown in place of a recent workspace whose file is
/// missing, with recovery actions.
@MainActor
public struct HomeMissingWorkspaceCardView: View {
    private enum CardButton {
        case remove
        case retry
        case locate
    }

    private let workspace: RecentWorkspace
    private let usesStackedActions: Bool
    private let onRemove: () -> Void
    private let onRetry: () -> Void
    private let onLocate: () -> Void
    @State private var hoveredButton: CardButton?

    private var cardHeight: CGFloat {
        usesStackedActions ? 168 : 132
    }

    public init(
        workspace: RecentWorkspace,
        usesStackedActions: Bool = false,
        onRemove: @escaping () -> Void,
        onRetry: @escaping () -> Void,
        onLocate: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.usesStackedActions = usesStackedActions
        self.onRemove = onRemove
        self.onRetry = onRetry
        self.onLocate = onLocate
    }

    public var body: some View {
        let cardHeight = self.cardHeight
        GeometryReader { proxy in
            let cardWidth = max(proxy.size.width, 320)
            let titleWidth = max(cardWidth - 184, 140)
            let bodyWidth = max(cardWidth - 64, 200)
            let pathWidth = max(
                cardWidth - 43 - (workspace.isPinned ? 36 : 21),
                120
            )
            let missingLabelX = cardWidth - 126
            let retryX = cardWidth - 212
            let locateX = cardWidth - 117
            let actionButtonY: CGFloat = usesStackedActions ? 120 : 86

            ZStack(alignment: .topLeading) {
                MinkIcon(.triangleAlert, size: 19)
                    .foregroundStyle(HomeColors.missingWarnIcon.color)
                    .homePlaced(x: 12, y: 11, width: 19, height: 19)

                MinkCrispText(
                    workspace.name,
                    style: .rowTitle,
                    color: MinkPalette.homeTextPrimary.color
                )
                .homePlaced(x: 43, y: 11, width: titleWidth, height: 17, alignment: .leading)

                MinkCrispText(
                    workspace.fullPath,
                    style: .meta,
                    color: MinkPalette.homeTextSubtle.color,
                    truncationMode: .middle
                )
                .homePlaced(x: 43, y: 31, width: pathWidth, height: 15, alignment: .leading)
                .help(workspace.fullPath)

                MinkCrispText(
                    workspace.availabilityBadgeTitle,
                    style: .label,
                    color: MinkPalette.homeMissingWarn.color,
                    horizontalAlignment: .trailing
                )
                .homePlaced(
                    x: missingLabelX,
                    y: 12,
                    width: 107,
                    height: 15,
                    alignment: Alignment(horizontal: .trailing, vertical: .center)
                )

                MinkCrispText(
                    workspace.missingReason,
                    style: .body,
                    color: MinkPalette.homeTextDescription.color
                )
                .homePlaced(x: 43, y: 55, width: bodyWidth, height: 16, alignment: .leading)

                removeButton
                retryButton(x: retryX, y: actionButtonY)
                locateButton(x: locateX, y: actionButtonY)

                if workspace.isPinned {
                    MinkIcon(.pin, size: 14)
                        .foregroundStyle(HomeColors.missingPinnedIcon.color)
                        .homePlaced(
                            x: max(cardWidth - 29, 0),
                            y: 33,
                            width: 14,
                            height: 14
                        )
                        .accessibilityHidden(true)
                }
            }
            .frame(width: cardWidth, height: cardHeight, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(MinkPalette.homeMissingCardFill.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(MinkPalette.homeMissingCardBorder.color, lineWidth: 1)
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(workspace.accessibilityLabel))
            .accessibilityIdentifier("home.missingCard.\(workspace.id.uuidString)")
        }
        .frame(height: cardHeight)
    }

    private var removeButton: some View {
        let isHovered = hoveredButton == .remove
        let y: CGFloat = usesStackedActions ? 82 : 85
        return Button(action: onRemove) {
            ZStack(alignment: .topLeading) {
                Color.clear
                MinkCrispText(
                    "Remove from Recents",
                    style: .label,
                    color: MinkPalette.homeTextLink.color,
                    accessibilityHidden: true
                )
                .overlay(alignment: .bottom) {
                    if isHovered {
                        Rectangle()
                            .fill(MinkPalette.homeTextLink.color)
                            .frame(height: 1)
                    }
                }
                .homePlaced(x: 8, y: 8, width: 140, height: 15, alignment: .leading)
            }
            .frame(width: 160, height: 30, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredButton = hovering ? .remove : (hoveredButton == .remove ? nil : hoveredButton)
        }
        .accessibilityLabel(Text("Remove from Recents"))
        .accessibilityIdentifier("home.removeFromRecents.\(workspace.id.uuidString)")
        .homePlaced(x: 35, y: y, width: 160, height: 30)
    }

    private func retryButton(x: CGFloat, y: CGFloat) -> some View {
        let isHovered = hoveredButton == .retry
        return Button(action: onRetry) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(MinkPalette.homeMissingRetryFill.color)
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(MinkPalette.homeMissingRetryBorder.color, lineWidth: 1)
                MinkCrispText(
                    "Try Again",
                    style: .label,
                    color: MinkPalette.homeEmptyTitle.color,
                    accessibilityHidden: true
                )
                .homePlaced(x: 15, y: 7, width: 58, height: 15, alignment: .leading)
            }
            .frame(width: 86, height: 30, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: false, isHovered: isHovered))
        .onHover { hovering in
            hoveredButton = hovering ? .retry : (hoveredButton == .retry ? nil : hoveredButton)
        }
        .accessibilityLabel(Text("Try Again"))
        .accessibilityIdentifier("home.tryAgain.\(workspace.id.uuidString)")
        .homePlaced(x: x, y: y, width: 86, height: 30)
    }

    private func locateButton(x: CGFloat, y: CGFloat) -> some View {
        let isHovered = hoveredButton == .locate
        return Button(action: onLocate) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(MinkPalette.homeMissingLocateFill.color)
                MinkCrispText(
                    "Locate…",
                    style: .label,
                    color: MinkPalette.homeTextOnPrimary.color,
                    accessibilityHidden: true
                )
                .homePlaced(x: 26, y: 7, width: 54, height: 15, alignment: .leading)
            }
            .frame(width: 100, height: 30, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: true, isHovered: isHovered))
        .onHover { hovering in
            hoveredButton = hovering ? .locate : (hoveredButton == .locate ? nil : hoveredButton)
        }
        .accessibilityLabel(Text("Locate…"))
        .accessibilityIdentifier("home.locate.\(workspace.id.uuidString)")
        .homePlaced(x: x, y: y, width: 100, height: 30)
    }
}
