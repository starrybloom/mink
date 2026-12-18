import MinkDesignSystem
import SwiftUI

/// Left launch sidebar with welcome artwork, primary launch actions, and
/// settings. Uses the shared Board 09 launch rail action order and supports
/// the compact 238pt sidebar (`#787`).
@MainActor
public struct HomeLaunchSidebarView: View {
    private let viewModel: HomeViewModel
    private let showsTrafficLights: Bool
    private let isCompact: Bool
    private let isWindowActive: Bool
    private let focus: FocusState<HomeFocus?>.Binding
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredAction: HomeLaunchAction?

    public init(
        viewModel: HomeViewModel,
        showsTrafficLights: Bool = true,
        showsFileActions: Bool = true,
        isCompact: Bool = false,
        isWindowActive: Bool = true,
        focus: FocusState<HomeFocus?>.Binding
    ) {
        self.viewModel = viewModel
        self.showsTrafficLights = showsTrafficLights
        self.isCompact = isCompact
        self.isWindowActive = isWindowActive
        self.focus = focus
    }

    private func resolvedSidebarWidth(proxyWidth: CGFloat) -> CGFloat {
        if isCompact { return HomeView.compactSidebarWidth }
        if proxyWidth > 0 {
            return min(MinkMetrics.homeSidebarWidth, max(328, proxyWidth))
        }
        return MinkMetrics.homeSidebarWidth
    }

    private var showsPrimaryFocusRing: Bool {
        viewModel.historyState.isLoaded && viewModel.recents.isEmpty
    }

    private static let visibleActions: [HomeLaunchAction] = [
        .openProjectOrSolution,
        .openFolder,
        .openFile,
        .newFile,
        .newProject,
        .cloneRepository,
    ]

    public var body: some View {
        GeometryReader { proxy in
            let sidebarWidth = resolvedSidebarWidth(proxyWidth: proxy.size.width)
            let minHeight: CGFloat = isCompact ? HomeView.compactWindowSize.height : MinkMetrics.homeWindowSize.height
            let height = max(proxy.size.height, minHeight)
            let settingsY: CGFloat = max(height - 51, isCompact ? 418 : 468)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.homeSidebarBackground.color)
                    .frame(width: sidebarWidth, height: height)

                if showsTrafficLights {
                    trafficLights(width: sidebarWidth)
                }
                welcomeMark(width: sidebarWidth)

                ForEach(Array(Self.visibleActions.enumerated()), id: \.element.id) { index, action in
                    launchButton(action, y: actionY(at: index), sidebarWidth: sidebarWidth)
                }

                settingsButton(y: settingsY)
            }
            .frame(width: sidebarWidth, height: height, alignment: .topLeading)
        }
    }

    // MARK: - Layout metrics

    private func actionY(at index: Int) -> CGFloat {
        if isCompact {
            return 160 + CGFloat(index) * 43
        }
        return 196 + CGFloat(index) * 46
    }

    // MARK: - Welcome block

    private func trafficLights(width: CGFloat) -> some View {
        let closeColor = isWindowActive
            ? MinkPalette.windowControlClose.color
            : HomeColors.inactiveTrafficLight.color
        let minimizeColor = isWindowActive
            ? MinkPalette.windowControlMinimize.color
            : HomeColors.inactiveTrafficLight.color
        let zoomColor = isWindowActive
            ? MinkPalette.windowControlZoom.color
            : HomeColors.inactiveTrafficLight.color
        return ZStack(alignment: .topLeading) {
            Circle()
                .fill(closeColor)
                .homePlaced(x: 16, y: 16, width: 12, height: 12)
            Circle()
                .fill(minimizeColor)
                .homePlaced(x: 36, y: 16, width: 12, height: 12)
            Circle()
                .fill(zoomColor)
                .homePlaced(x: 56, y: 16, width: 12, height: 12)
        }
        .frame(width: width, height: isCompact ? 150 : 229, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func welcomeMark(width: CGFloat) -> some View {
        let frame: CGRect
        if isCompact {
            frame = CGRect(x: 51, y: 61, width: 136, height: 59)
        } else {
            frame = CGRect(x: floor((width - 174) / 2), y: 76, width: 174, height: 75)
        }

        return Group {
            if let silhouette = MinkAssets.silhouette {
                silhouette
                    .resizable()
                    .interpolation(.high)
                    .frame(width: frame.width, height: frame.height)
                    .opacity(colorScheme == .dark ? 0.42 : 0.12)
                    .homePlaced(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Launch actions

    private func launchButton(_ action: HomeLaunchAction, y: CGFloat, sidebarWidth: CGFloat) -> some View {
        domain11LaunchButton(action, y: y, sidebarWidth: sidebarWidth)
    }

    private func domain11LaunchButton(_ action: HomeLaunchAction, y: CGFloat, sidebarWidth: CGFloat) -> some View {
        let isPrimary = action == .openProjectOrSolution
        let isHovered = hoveredAction == action
        let buttonX: CGFloat = isCompact ? 12 : 22
        let buttonWidth: CGFloat = isCompact ? 214 : max(246, sidebarWidth - 44)
        let buttonHeight: CGFloat = 36
        let fill = isPrimary
            ? MinkPalette.dialogPrimaryButtonFill.color
            : MinkPalette.controlFace.color
        let iconColor = isPrimary
            ? MinkPalette.onPrimary.color
            : MinkPalette.link.color
        let foreground = isPrimary
            ? MinkPalette.onPrimary.color
            : MinkPalette.ink.color
        let shortcutColor = isPrimary
            ? MinkPalette.onPrimary.color
            : MinkPalette.sub.color
        let titleStyle: MinkTypography.Style = isCompact ? .label : .control
        let titleWidth: CGFloat = isCompact ? 170 : 220
        let isDisabled = (action == .newProject && viewModel.onNewProject == nil)
            || (action == .cloneRepository && viewModel.onCloneRepository == nil)
        let focusValue: HomeFocus? = isDisabled
            ? nil
            : (isPrimary ? .primaryAction : .launchAction(action))
        let showsFocusRing: Bool = isPrimary
            ? (focus.wrappedValue == .primaryAction || (showsPrimaryFocusRing && focus.wrappedValue == nil))
            : (focusValue != nil && focus.wrappedValue == focusValue)

        return Button {
            viewModel.dismissTypeSelector()
            viewModel.perform(action)
        } label: {
            ZStack(alignment: .topLeading) {
                MinkIcon(icon(for: action), size: 16)
                    .foregroundStyle(iconColor)
                    .homePlaced(x: 11, y: 10, width: 16, height: 16)

                MinkCrispText(
                    isCompact ? action.compactTitle : action.title,
                    style: titleStyle,
                    color: foreground,
                    accessibilityHidden: true
                )
                .homePlaced(x: 36, y: isCompact ? 9 : 10, width: titleWidth, height: 16, alignment: .leading)

                if !isCompact, let shortcut = action.shortcut {
                    MinkCrispText(
                        shortcut,
                        style: .meta,
                        color: shortcutColor,
                        horizontalAlignment: .leading,
                        accessibilityHidden: true
                    )
                    .homePlaced(
                        x: buttonWidth - 47,
                        y: 10,
                        width: 42,
                        height: 15,
                        alignment: .leading
                    )
                }
            }
            .frame(width: buttonWidth, height: buttonHeight, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: MinkMetrics.homeActionCornerRadius, style: .circular)
                    .fill(fill)
            )
            .contentShape(RoundedRectangle(cornerRadius: MinkMetrics.homeActionCornerRadius, style: .circular))
        }
        .buttonStyle(
            HomeInteractiveButtonStyle(
                cornerRadius: MinkMetrics.homeActionCornerRadius,
                isPrimary: isPrimary,
                isHovered: isHovered
            )
        )
        .overlay(alignment: .topLeading) {
            if showsFocusRing {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .frame(width: buttonWidth + 8, height: buttonHeight + 8)
                    .offset(x: -4, y: -4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .disabled(isDisabled)
        .focusable(!isDisabled)
        .focused(focus, equals: focusValue)
        .focusEffectDisabled()
        .onHover { hovering in
            hoveredAction = hovering ? action : (hoveredAction == action ? nil : hoveredAction)
        }
        .accessibilityLabel(Text(action.title))
        .accessibilityIdentifier(accessibilityIdentifier(for: action))
        .homePlaced(x: buttonX, y: y, width: buttonWidth, height: buttonHeight)
    }

    private func settingsButton(y: CGFloat) -> some View {
        let isHovered = hoveredAction == .settings
        let textColor = isHovered
            ? MinkPalette.homeTextPrimary.color
            : MinkPalette.homeTextSecondary.color
        let isDisabled = viewModel.onOpenSettings == nil
        let focusValue: HomeFocus? = isDisabled ? nil : .launchAction(.settings)
        let showsFocusRing = focusValue != nil && focus.wrappedValue == focusValue

        return Button {
            viewModel.dismissTypeSelector()
            viewModel.perform(.settings)
        } label: {
            ZStack(alignment: .topLeading) {
                MinkIcon(.settings, size: 17)
                    .foregroundStyle(textColor)
                    .homePlaced(x: 7, y: 9, width: 17, height: 17)

                MinkCrispText(
                    HomeLaunchAction.settings.title,
                    style: .body,
                    color: textColor,
                    accessibilityHidden: true
                )
                .homePlaced(x: 32, y: 9, width: 100, height: 16, alignment: .leading)
            }
            .frame(width: 160, height: 38, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(
            HomeInteractiveButtonStyle(
                cornerRadius: 6,
                isPrimary: false,
                isHovered: isHovered
            )
        )
        .overlay(alignment: .topLeading) {
            if showsFocusRing {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(HomeColors.focusRing.color, lineWidth: 2)
                    .frame(width: 168, height: 46)
                    .offset(x: -4, y: -4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onHover { hovering in
            hoveredAction = hovering ? .settings : (hoveredAction == .settings ? nil : hoveredAction)
        }
        .disabled(isDisabled)
        .focusable(!isDisabled)
        .focused(focus, equals: focusValue)
        .focusEffectDisabled()
        .accessibilityLabel(Text(HomeLaunchAction.settings.title))
        .accessibilityIdentifier("home.settings")
        .homePlaced(x: 16, y: y, width: 160, height: 38)
    }

    // MARK: - Mapping

    private func icon(for action: HomeLaunchAction) -> MinkIconName {
        switch action {
        case .newProject:
            return .plus
        case .newFile:
            return .fileCode
        case .openProjectOrSolution:
            return .folderOpen
        case .openFile:
            return .fileText
        case .openFolder:
            return .folder
        case .cloneRepository:
            return .gitBranch
        case .settings:
            return .settings
        }
    }

    private func accessibilityIdentifier(for action: HomeLaunchAction) -> String {
        switch action {
        case .newProject:
            return "home.newProject"
        case .newFile:
            return "home.action.newFile"
        case .openProjectOrSolution:
            return "home.openProjectOrSolution"
        case .openFile:
            return "home.action.openFile"
        case .openFolder:
            return "home.openFolder"
        case .cloneRepository:
            return "home.cloneRepository"
        case .settings:
            return "home.settings"
        }
    }
}
