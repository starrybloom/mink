import MinkDesignSystem
import SwiftUI

/// Root view for the Home screen: 354pt launch sidebar + flexible recents pane
/// (512pt at the canonical 866x540 window size).
@MainActor
public struct HomeView: View {
    @Bindable private var viewModel: HomeViewModel
    private let showsWindowChrome: Bool

    public init(
        viewModel: HomeViewModel = HomeViewModel(),
        showsWindowChrome: Bool = true
    ) {
        self.viewModel = viewModel
        self.showsWindowChrome = showsWindowChrome
    }

    public var body: some View {
        if showsWindowChrome {
            layoutBody(
                width: MinkMetrics.homeWindowSize.width,
                height: MinkMetrics.homeWindowSize.height
            )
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
        } else {
            GeometryReader { proxy in
                let width = max(proxy.size.width, MinkMetrics.homeWindowSize.width)
                let height = max(proxy.size.height, MinkMetrics.homeWindowSize.height)
                layoutBody(width: width, height: height)
                    .frame(width: width, height: height, alignment: .topLeading)
            }
            .frame(
                minWidth: MinkMetrics.homeWindowSize.width,
                minHeight: MinkMetrics.homeWindowSize.height
            )
        }
    }

    private func layoutBody(width: CGFloat, height: CGFloat) -> some View {
        let sidebarWidth = MinkMetrics.homeSidebarWidth
        let recentsWidth = max(width - sidebarWidth, MinkMetrics.homeWindowSize.width - sidebarWidth)

        return HStack(spacing: 0) {
            HomeLaunchSidebarView(
                viewModel: viewModel,
                showsTrafficLights: showsWindowChrome
            )
            .frame(width: sidebarWidth, height: height)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.homeWindowBackground.color)
                HomeRecentsListView(viewModel: viewModel)
            }
            .frame(width: recentsWidth, height: height)
        }
        .frame(width: sidebarWidth + recentsWidth, height: height, alignment: .topLeading)
        .onKeyPress(.downArrow) {
            guard !viewModel.visibleWorkspaces.isEmpty else { return .ignored }
            viewModel.moveSelectionDown()
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !viewModel.visibleWorkspaces.isEmpty else { return .ignored }
            viewModel.moveSelectionUp()
            return .handled
        }
        .onKeyPress(.return) {
            viewModel.openSelectedWorkspace() ? .handled : .ignored
        }
        .onKeyPress(.escape) {
            viewModel.handleEscape() ? .handled : .ignored
        }
    }
}
