import MinkDesignSystem
import SwiftUI

/// Centered empty state for the right pane when there are no recent
/// workspaces.
@MainActor
public struct HomeEmptyRecentsView: View {
    public init() {}

    public var body: some View {
        ZStack(alignment: .topLeading) {
            MinkIcon(.folderOpen, size: 54)
                .foregroundStyle(HomeColors.emptyFolderIcon.color)
                .homePlaced(x: 229, y: 194, width: 54, height: 54)

            Circle()
                .fill(MinkPalette.homeWindowBackground.color)
                .homePlaced(x: 259, y: 222, width: 30, height: 30)

            MinkIcon(.history, size: 22)
                .foregroundStyle(MinkPalette.homeTextLink.color)
                .homePlaced(x: 263, y: 226, width: 22, height: 22)

            Text("No recent projects")
                .font(MinkTypography.font(for: .emptyTitle))
                .foregroundStyle(MinkPalette.homeEmptyTitle.color)
                .lineLimit(1)
                .homePlaced(
                    x: 26,
                    y: 268,
                    width: 460,
                    height: 26,
                    alignment: Alignment(horizontal: .center, vertical: .center)
                )

            Text("Create a project or open a solution to get started.\nYour recent work will appear here.")
                .font(MinkTypography.font(for: .body))
                .foregroundStyle(MinkPalette.homeTextDescription.color)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .homePlaced(
                    x: 26,
                    y: 304,
                    width: 460,
                    height: 44,
                    alignment: Alignment(horizontal: .center, vertical: .top)
                )
        }
        .frame(width: 512, height: 540, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("No recent projects. Create a project or open a solution to get started. Your recent work will appear here."))
        .accessibilityIdentifier("home.emptyRecents")
    }
}
