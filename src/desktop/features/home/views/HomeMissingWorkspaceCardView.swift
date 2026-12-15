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
    private let onRemove: () -> Void
    private let onRetry: () -> Void
    private let onLocate: () -> Void
    @State private var hoveredButton: CardButton?

    public init(
        workspace: RecentWorkspace,
        onRemove: @escaping () -> Void,
        onRetry: @escaping () -> Void,
        onLocate: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.onRemove = onRemove
        self.onRetry = onRetry
        self.onLocate = onLocate
    }

    public var body: some View {
        GeometryReader { proxy in
            let cardWidth = max(proxy.size.width, 320)
            let titleWidth = max(cardWidth - 184, 140)
            let bodyWidth = max(cardWidth - 64, 200)
            let missingLabelX = cardWidth - 126
            let retryX = cardWidth - 212
            let locateX = cardWidth - 117

            ZStack(alignment: .topLeading) {
                MinkIcon(.triangleAlert, size: 19)
                    .foregroundStyle(HomeColors.missingWarnIcon.color)
                    .homePlaced(x: 12, y: 11, width: 19, height: 19)

                Text(workspace.name)
                    .font(MinkTypography.font(for: .rowTitle))
                    .foregroundStyle(MinkPalette.homeTextPrimary.color)
                    .lineLimit(1)
                    .homeTextPlaced(x: 43, y: 11, width: titleWidth, height: 17, alignment: .leading)

                Text(workspace.fullPath)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.homeTextSubtle.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .homeTextPlaced(x: 43, y: 31, width: bodyWidth, height: 15, alignment: .leading)

                Text("Missing")
                    .font(MinkTypography.font(for: .label))
                    .foregroundStyle(MinkPalette.homeMissingWarn.color)
                    .lineLimit(1)
                    .homeTextPlaced(
                        x: missingLabelX,
                        y: 12,
                        width: 107,
                        height: 15,
                        alignment: Alignment(horizontal: .trailing, vertical: .center)
                    )

                Text(workspace.missingReason)
                    .font(MinkTypography.font(for: .body))
                    .foregroundStyle(MinkPalette.homeTextDescription.color)
                    .lineLimit(1)
                    .homeTextPlaced(x: 43, y: 55, width: bodyWidth, height: 16, alignment: .leading)

                removeButton
                retryButton(x: retryX)
                locateButton(x: locateX)
            }
            .frame(width: cardWidth, height: 132, alignment: .topLeading)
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
        .frame(height: 132)
    }

    private var removeButton: some View {
        let isHovered = hoveredButton == .remove
        return Button(action: onRemove) {
            ZStack(alignment: .topLeading) {
                Color.clear
                Text("Remove from Recents")
                    .font(MinkTypography.font(for: .label))
                    .foregroundStyle(MinkPalette.homeTextLink.color)
                    .underline(isHovered)
                    .lineLimit(1)
                    .homeTextPlaced(x: 8, y: 8, width: 140, height: 15, alignment: .leading)
            }
            .frame(width: 160, height: 30, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredButton = hovering ? .remove : (hoveredButton == .remove ? nil : hoveredButton)
        }
        .accessibilityIdentifier("home.removeFromRecents.\(workspace.id.uuidString)")
        .homePlaced(x: 35, y: 85, width: 160, height: 30)
    }

    private func retryButton(x: CGFloat) -> some View {
        let isHovered = hoveredButton == .retry
        return Button(action: onRetry) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(MinkPalette.homeMissingRetryFill.color)
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(MinkPalette.homeMissingRetryBorder.color, lineWidth: 1)
                Text("Try Again")
                    .font(MinkTypography.font(for: .label))
                    .foregroundStyle(MinkPalette.homeEmptyTitle.color)
                    .lineLimit(1)
                    .homeTextPlaced(x: 15, y: 7, width: 58, height: 15, alignment: .leading)
            }
            .frame(width: 86, height: 30, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: false, isHovered: isHovered))
        .onHover { hovering in
            hoveredButton = hovering ? .retry : (hoveredButton == .retry ? nil : hoveredButton)
        }
        .accessibilityIdentifier("home.tryAgain.\(workspace.id.uuidString)")
        .homePlaced(x: x, y: 86, width: 86, height: 30)
    }

    private func locateButton(x: CGFloat) -> some View {
        let isHovered = hoveredButton == .locate
        return Button(action: onLocate) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(MinkPalette.homeMissingLocateFill.color)
                Text("Locate…")
                    .font(MinkTypography.font(for: .label))
                    .foregroundStyle(MinkPalette.homeTextOnPrimary.color)
                    .lineLimit(1)
                    .homeTextPlaced(x: 26, y: 7, width: 54, height: 15, alignment: .leading)
            }
            .frame(width: 100, height: 30, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: true, isHovered: isHovered))
        .onHover { hovering in
            hoveredButton = hovering ? .locate : (hoveredButton == .locate ? nil : hoveredButton)
        }
        .accessibilityIdentifier("home.locate.\(workspace.id.uuidString)")
        .homePlaced(x: x, y: 86, width: 100, height: 30)
    }
}
