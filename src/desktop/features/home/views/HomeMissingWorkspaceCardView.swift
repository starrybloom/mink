import MinkDesignSystem
import SwiftUI

/// Expanded amber card shown in place of a recent workspace whose file is
/// missing, with recovery actions.
@MainActor
public struct HomeMissingWorkspaceCardView: View {
    private let workspace: RecentWorkspace
    private let onRemove: () -> Void
    private let onRetry: () -> Void
    private let onLocate: () -> Void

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
        ZStack(alignment: .topLeading) {
            MinkIcon(.triangleAlert, size: 19)
                .foregroundStyle(HomeColors.missingWarnIcon.color)
                .homePlaced(x: 12, y: 11, width: 19, height: 19)

            Text(workspace.name)
                .font(MinkTypography.font(for: .rowTitle))
                .foregroundStyle(MinkPalette.homeTextPrimary.color)
                .lineLimit(1)
                .homePlaced(x: 43, y: 11, width: 300, height: 17, alignment: .leading)

            Text(workspace.fullPath)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .homePlaced(x: 43, y: 31, width: 420, height: 15, alignment: .leading)

            Text("Missing")
                .font(MinkTypography.font(for: .label))
                .foregroundStyle(MinkPalette.homeMissingWarn.color)
                .lineLimit(1)
                .homePlaced(
                    x: 358,
                    y: 12,
                    width: 107,
                    height: 15,
                    alignment: Alignment(horizontal: .trailing, vertical: .center)
                )

            Text(workspace.missingReason)
                .font(MinkTypography.font(for: .body))
                .foregroundStyle(MinkPalette.homeTextDescription.color)
                .lineLimit(1)
                .homePlaced(x: 43, y: 55, width: 420, height: 16, alignment: .leading)

            removeButton
            retryButton
            locateButton
        }
        .frame(width: 484, height: 132, alignment: .topLeading)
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

    private var removeButton: some View {
        Button(action: onRemove) {
            ZStack(alignment: .topLeading) {
                Color.clear
                Text("Remove from Recents")
                    .font(MinkTypography.font(for: .label))
                    .foregroundStyle(MinkPalette.homeTextLink.color)
                    .lineLimit(1)
                    .homePlaced(x: 8, y: 8, width: 140, height: 15, alignment: .leading)
            }
            .frame(width: 160, height: 30, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.removeFromRecents.\(workspace.id.uuidString)")
        .homePlaced(x: 35, y: 85, width: 160, height: 30)
    }

    private var retryButton: some View {
        Button(action: onRetry) {
            Text("Try Again")
                .font(MinkTypography.font(for: .label))
                .foregroundStyle(MinkPalette.homeEmptyTitle.color)
                .lineLimit(1)
                .frame(width: 86, height: 30, alignment: .center)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(MinkPalette.homeMissingRetryFill.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(MinkPalette.homeMissingRetryBorder.color, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.tryAgain.\(workspace.id.uuidString)")
        .homePlaced(x: 272, y: 86, width: 86, height: 30)
    }

    private var locateButton: some View {
        Button(action: onLocate) {
            Text("Locate…")
                .font(MinkTypography.font(for: .label))
                .foregroundStyle(MinkPalette.homeTextOnPrimary.color)
                .lineLimit(1)
                .frame(width: 100, height: 30, alignment: .center)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(MinkPalette.homeMissingLocateFill.color)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.locate.\(workspace.id.uuidString)")
        .homePlaced(x: 367, y: 86, width: 100, height: 30)
    }
}
