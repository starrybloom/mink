import MinkDesignSystem
import SwiftUI

/// Centered empty state for the right pane when there are no recent
/// workspaces.
@MainActor
public struct HomeEmptyRecentsView: View {
    public init() {}

    public var body: some View {
        GeometryReader { proxy in
            let paneWidth = max(proxy.size.width, 320)
            let paneHeight = max(proxy.size.height, 360)
            let iconX = floor((paneWidth - 54) / 2)
            let iconY = max(110, floor((paneHeight - 152) / 2))
            let textWidth = min(max(paneWidth - 52, 240), 460)
            let textX = floor((paneWidth - textWidth) / 2)

            ZStack(alignment: .topLeading) {
                MinkIcon(.folderOpen, size: 54)
                    .foregroundStyle(HomeColors.emptyFolderIcon.color)
                    .homePlaced(x: iconX, y: iconY, width: 54, height: 54)

                Circle()
                    .fill(MinkPalette.homeWindowBackground.color)
                    .homePlaced(x: iconX + 30, y: iconY + 28, width: 30, height: 30)

                MinkIcon(.history, size: 22)
                    .foregroundStyle(MinkPalette.homeTextLink.color)
                    .homePlaced(x: iconX + 34, y: iconY + 32, width: 22, height: 22)

                Text("No recent projects")
                    .font(MinkTypography.font(for: .emptyTitle))
                    .foregroundStyle(MinkPalette.homeEmptyTitle.color)
                    .lineLimit(1)
                    .homeTextPlaced(
                        x: textX,
                        y: iconY + 74,
                        width: textWidth,
                        height: 26,
                        alignment: Alignment(horizontal: .center, vertical: .center)
                    )

                Text("Create a project or open a solution to get started.\nYour recent work will appear here.")
                    .font(MinkTypography.font(for: .body))
                    .foregroundStyle(MinkPalette.homeTextDescription.color)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .homeTextPlaced(
                        x: textX,
                        y: iconY + 110,
                        width: textWidth,
                        height: 44,
                        alignment: Alignment(horizontal: .center, vertical: .top)
                    )
            }
            .frame(width: paneWidth, height: paneHeight, alignment: .topLeading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("No recent projects. Create a project or open a solution to get started. Your recent work will appear here."))
        .accessibilityIdentifier("home.emptyRecents")
    }
}
