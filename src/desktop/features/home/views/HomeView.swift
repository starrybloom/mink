import MinkDesignSystem
import SwiftUI

/// Root view for the Home screen: launch sidebar + flexible recents pane.
/// Switches automatically to the compact 620x480 layout when width <= 680pt (#787).
@MainActor
public struct HomeView: View {
    public static let compactWidthThreshold: CGFloat = 680
    public static let compactWindowSize = CGSize(width: 620, height: 480)
    public static let compactSidebarWidth: CGFloat = 238

    @Bindable private var viewModel: HomeViewModel
    private let showsWindowChrome: Bool
    private let showsFileActions: Bool
    private let isWindowActive: Bool

    public init(
        viewModel: HomeViewModel = HomeViewModel(),
        showsWindowChrome: Bool = true,
        showsFileActions: Bool = true,
        isWindowActive: Bool = true
    ) {
        self.viewModel = viewModel
        self.showsWindowChrome = showsWindowChrome
        self.showsFileActions = showsFileActions
        self.isWindowActive = isWindowActive
    }

    public var body: some View {
        if showsWindowChrome {
            GeometryReader { proxy in
                let width = proxy.size.width > 0 ? proxy.size.width : MinkMetrics.homeWindowSize.width
                let height = proxy.size.height > 0 ? proxy.size.height : MinkMetrics.homeWindowSize.height
                let windowSize = CGSize(width: width, height: height)

                layoutBody(width: width, height: height)
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: MinkMetrics.homeCornerRadius, style: .circular))
                    .background(
                        HomeSoftShadow(
                            shapeSize: windowSize,
                            cornerRadius: MinkMetrics.homeCornerRadius,
                            color: HomeColors.windowShadow.color,
                            blurRadius: 18,
                            offsetY: 16,
                            padding: 60
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MinkMetrics.homeCornerRadius, style: .circular)
                            .strokeBorder(MinkPalette.homeWindowBorder.color, lineWidth: 1)
                    )
            }
            .frame(
                idealWidth: MinkMetrics.homeWindowSize.width,
                idealHeight: MinkMetrics.homeWindowSize.height
            )
        } else {
            GeometryReader { proxy in
                let width = max(proxy.size.width, Self.compactWindowSize.width)
                let height = max(proxy.size.height, Self.compactWindowSize.height)
                layoutBody(width: width, height: height)
                    .frame(width: width, height: height, alignment: .topLeading)
            }
            .frame(
                minWidth: Self.compactWindowSize.width,
                minHeight: Self.compactWindowSize.height
            )
        }
    }

    private func layoutBody(width: CGFloat, height: CGFloat) -> some View {
        let isCompact = width <= Self.compactWidthThreshold
        let sidebarWidth = isCompact
            ? Self.compactSidebarWidth
            : min(MinkMetrics.homeSidebarWidth, max(328, width - 512))
        let recentsWidth = max(width - sidebarWidth, 320)

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                HomeLaunchSidebarView(
                    viewModel: viewModel,
                    showsTrafficLights: showsWindowChrome,
                    showsFileActions: showsFileActions,
                    isCompact: isCompact,
                    isWindowActive: isWindowActive
                )
                .frame(width: sidebarWidth, height: height)

                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(MinkPalette.homeWindowBackground.color)
                    HomeRecentsListView(
                        viewModel: viewModel,
                        isCompact: isCompact,
                        isWindowActive: isWindowActive,
                        paneOriginX: sidebarWidth
                    )
                }
                .frame(width: recentsWidth, height: height)
            }
            .frame(width: sidebarWidth + recentsWidth, height: height, alignment: .topLeading)

            if !isWindowActive {
                Rectangle()
                    .fill(MinkPalette.homeInactiveWindowTint.color)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            if viewModel.isClearHistoryConfirmationOpen {
                HomeClearHistoryDialogOverlay(
                    windowSize: CGSize(width: width, height: height),
                    onCancel: { viewModel.cancelClearRecentHistory() },
                    onClearAll: { viewModel.confirmClearRecentHistory() }
                )
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .onKeyPress(.downArrow) {
            guard viewModel.historyState.isLoaded, !viewModel.visibleWorkspaces.isEmpty else {
                return .ignored
            }
            viewModel.moveSelectionDown()
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard viewModel.historyState.isLoaded, !viewModel.visibleWorkspaces.isEmpty else {
                return .ignored
            }
            viewModel.moveSelectionUp()
            return .handled
        }
        .onKeyPress(.return) {
            guard viewModel.historyState.isLoaded else { return .ignored }
            return viewModel.handleReturnKey() ? .handled : .ignored
        }
        .onKeyPress(.escape) {
            viewModel.handleEscape() ? .handled : .ignored
        }
    }
}
