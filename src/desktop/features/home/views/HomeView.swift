import MinkDesignSystem
import SwiftUI

/// Live keyboard focus destinations shared between the Home sidebar and
/// recents pane (#770, #786).
public enum HomeFocus: Hashable, Sendable {
    case search
    case list
    case primaryAction
    case launchAction(HomeLaunchAction)
    case typeSelectorButton
    case typeSelectorPopover
    case moreMenu
    case contextMenu
}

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
    @FocusState private var focusedControl: HomeFocus?
    @State private var didApplyInitialFocus = false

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
                    isWindowActive: isWindowActive,
                    focus: $focusedControl
                )
                .frame(width: sidebarWidth, height: height)

                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(MinkPalette.homeWindowBackground.color)
                    HomeRecentsListView(
                        viewModel: viewModel,
                        isCompact: isCompact,
                        isWindowActive: isWindowActive,
                        paneOriginX: sidebarWidth,
                        focus: $focusedControl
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
                    highlightedAction: viewModel.clearHistoryHighlightedAction,
                    onCancel: { viewModel.cancelClearRecentHistory() },
                    onClearAll: { viewModel.confirmClearRecentHistory() }
                )
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .onAppear {
            applyInitialFocusIfNeeded()
        }
        .onChange(of: isWindowActive) { _, active in
            if active {
                applyInitialFocusIfNeeded()
            }
        }
        .onChange(of: viewModel.historyState) { _, _ in
            applyInitialFocusIfNeeded()
        }
        .onChange(of: viewModel.focusRequest) { _, request in
            applyFocusRequest(request)
        }
        .onKeyPress(keys: [.space, .return]) { _ in
            if viewModel.isClearHistoryConfirmationOpen {
                viewModel.activateHighlightedClearHistoryAction()
                return .handled
            }
            switch focusedControl {
            case .primaryAction: viewModel.perform(.openProjectOrSolution)
            case let .launchAction(action): viewModel.perform(action)
            default: return .ignored
            }
            return .handled
        }
        .onKeyPress(keys: [.tab]) { press in
            guard !viewModel.isClearHistoryConfirmationOpen,
                  press.modifiers.isEmpty || press.modifiers == .shift else { return .ignored }
            let actions: [HomeFocus] = [.primaryAction, .launchAction(.openFolder),
                                        .launchAction(.openFile), .launchAction(.newFile)]
            guard let focusedControl, let index = actions.firstIndex(of: focusedControl) else { return .ignored }
            let next = index + (press.modifiers == .shift ? -1 : 1)
            guard actions.indices.contains(next) else { return .ignored }
            self.focusedControl = actions[next]
            return .handled
        }
        .onKeyPress(.downArrow) {
            if viewModel.isClearHistoryConfirmationOpen {
                viewModel.moveClearHistoryHighlightRight()
                return .handled
            }
            if viewModel.activeContextMenuWorkspaceID != nil {
                viewModel.moveContextMenuHighlightDown()
                return .handled
            }
            if viewModel.isTypeSelectorOpen {
                viewModel.moveTypeSelectorHighlightDown()
                return .handled
            }
            guard focusedControl == .list,
                  viewModel.historyState.isLoaded,
                  !viewModel.visibleWorkspaces.isEmpty else {
                return .ignored
            }
            viewModel.moveSelectionDown()
            return .handled
        }
        .onKeyPress(.upArrow) {
            if viewModel.isClearHistoryConfirmationOpen {
                viewModel.moveClearHistoryHighlightLeft()
                return .handled
            }
            if viewModel.activeContextMenuWorkspaceID != nil {
                viewModel.moveContextMenuHighlightUp()
                return .handled
            }
            if viewModel.isTypeSelectorOpen {
                viewModel.moveTypeSelectorHighlightUp()
                return .handled
            }
            guard focusedControl == .list,
                  viewModel.historyState.isLoaded,
                  !viewModel.visibleWorkspaces.isEmpty else {
                return .ignored
            }
            viewModel.moveSelectionUp()
            return .handled
        }
        .onKeyPress(.return) {
            if viewModel.isClearHistoryConfirmationOpen {
                return viewModel.activateHighlightedClearHistoryAction() ? .handled : .ignored
            }
            if viewModel.activeContextMenuWorkspaceID != nil || viewModel.isTypeSelectorOpen {
                return viewModel.handleReturnKey() ? .handled : .ignored
            }
            guard focusedControl == .list, viewModel.historyState.isLoaded else {
                return .ignored
            }
            return viewModel.handleReturnKey() ? .handled : .ignored
        }
        .onKeyPress(.leftArrow) {
            if viewModel.isClearHistoryConfirmationOpen {
                viewModel.moveClearHistoryHighlightLeft()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.rightArrow) {
            if viewModel.isClearHistoryConfirmationOpen {
                viewModel.moveClearHistoryHighlightRight()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.escape) {
            viewModel.handleEscape() ? .handled : .ignored
        }
    }

    private func applyInitialFocusIfNeeded() {
        guard isWindowActive, !didApplyInitialFocus else { return }
        if viewModel.focusSearchOnAppearance {
            didApplyInitialFocus = true
            viewModel.focusSearchOnAppearance = false
            viewModel.isSearchFocused = true
            focusedControl = .search
            return
        }
        guard viewModel.historyState.isLoaded else { return }
        didApplyInitialFocus = true
        switch viewModel.initialFocusTarget {
        case .workspace(let first):
            if !showsWindowChrome {
                viewModel.focusWorkspace(id: viewModel.selectedWorkspaceID ?? first)
            }
            focusedControl = .list
        case .primaryAction:
            if !showsWindowChrome || viewModel.recents.isEmpty { focusedControl = .primaryAction }
        default:
            break
        }
    }

    private func applyFocusRequest(_ request: HomeViewModel.FocusRequest?) {
        guard let request else { return }
        switch request.target {
        case .searchField:
            if !viewModel.isSearchFocused {
                viewModel.isSearchFocused = true
            }
            focusedControl = .search
        case .primaryAction:
            focusedControl = .primaryAction
        case let .launchAction(action):
            focusedControl = action == .openProjectOrSolution
                ? .primaryAction
                : .launchAction(action)
        case .list, .workspace:
            focusedControl = .list
        case .typeSelector:
            focusedControl = viewModel.isTypeSelectorOpen ? .typeSelectorPopover : .typeSelectorButton
        case .contextMenu:
            focusedControl = .contextMenu
        }
    }
}
