import MinkDesignSystem
import SwiftUI

/// Root view for the Home screen: 354pt launch sidebar + 512pt recents pane
/// inside an 866x540 rounded window.
@MainActor
public struct HomeView: View {
    @State private var viewModel: HomeViewModel

    public init(viewModel: HomeViewModel = HomeViewModel()) {
        _viewModel = State(initialValue: viewModel)
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                HomeLaunchSidebarView(viewModel: viewModel)
                    .frame(width: MinkMetrics.homeSidebarWidth, height: MinkMetrics.homeWindowSize.height)

                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(MinkPalette.homeWindowBackground.color)
                    HomeRecentsListView(viewModel: viewModel)
                }
                .frame(
                    width: MinkMetrics.homeWindowSize.width - MinkMetrics.homeSidebarWidth,
                    height: MinkMetrics.homeWindowSize.height
                )
            }
        }
        .frame(
            width: MinkMetrics.homeWindowSize.width,
            height: MinkMetrics.homeWindowSize.height
        )
        .clipShape(RoundedRectangle(cornerRadius: MinkMetrics.homeCornerRadius))
        .background(
            HomeSoftShadow(
                shapeSize: MinkMetrics.homeWindowSize,
                cornerRadius: MinkMetrics.homeCornerRadius,
                color: HomeColors.windowShadow.color,
                blurRadius: 18,
                offsetY: 16,
                padding: 60
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: MinkMetrics.homeCornerRadius)
                .strokeBorder(MinkPalette.homeWindowBorder.color, lineWidth: 1)
        )
    }
}
