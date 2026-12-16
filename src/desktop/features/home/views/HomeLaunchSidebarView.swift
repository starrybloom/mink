import MinkDesignSystem
import SwiftUI

/// Left launch sidebar with welcome artwork, primary launch actions, and
/// settings.
@MainActor
public struct HomeLaunchSidebarView: View {
    private let viewModel: HomeViewModel
    private let showsTrafficLights: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredAction: HomeLaunchAction?

    public init(
        viewModel: HomeViewModel,
        showsTrafficLights: Bool = true
    ) {
        self.viewModel = viewModel
        self.showsTrafficLights = showsTrafficLights
    }

    public var body: some View {
        GeometryReader { proxy in
            let height = max(proxy.size.height, MinkMetrics.homeWindowSize.height)
            let settingsY = max(height - 54, 434)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.homeSidebarBackground.color)
                    .frame(width: MinkMetrics.homeSidebarWidth, height: height)

                if showsTrafficLights {
                    trafficLights
                }
                welcomeMark

                launchButton(.newProject, y: 241)
                launchButton(.openProjectOrSolution, y: 289)
                launchButton(.openFolder, y: 337)
                launchButton(.cloneRepository, y: 385)

                settingsButton(y: settingsY)
            }
            .frame(width: MinkMetrics.homeSidebarWidth, height: height, alignment: .topLeading)
        }
        .frame(width: MinkMetrics.homeSidebarWidth)
    }

    // MARK: - Welcome block

    private var trafficLights: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(MinkPalette.windowControlClose.color)
                .homePlaced(x: 16, y: 16, width: 12, height: 12)
            Circle()
                .fill(MinkPalette.windowControlMinimize.color)
                .homePlaced(x: 36, y: 16, width: 12, height: 12)
            Circle()
                .fill(MinkPalette.windowControlZoom.color)
                .homePlaced(x: 56, y: 16, width: 12, height: 12)
        }
        .frame(width: 354, height: 229, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private var welcomeMark: some View {
        Group {
            if let silhouette = MinkAssets.silhouette {
                silhouette
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 194, height: 84)
                    .opacity(colorScheme == .dark ? 0.42 : 0.12)
                    .homePlaced(x: 80, y: 91, width: 194, height: 84)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Launch actions

    private func launchButton(_ action: HomeLaunchAction, y: CGFloat) -> some View {
        let isPrimary = action == .newProject
        let isHovered = hoveredAction == action
        let foreground = isPrimary
            ? MinkPalette.homeTextOnPrimary.color
            : MinkPalette.homeTextPrimary.color
        let shortcutColor = isPrimary
            ? MinkPalette.homeShortcutOnPrimary.color
            : MinkPalette.homeTextSecondary.color
        let fill = isPrimary
            ? MinkPalette.homePrimaryActionFill.color
            : MinkPalette.homeSecondaryActionFill.color
        let border = isPrimary
            ? MinkPalette.homePrimaryActionBorder.color
            : MinkPalette.homeSecondaryActionBorder.color

        return Button {
            viewModel.dismissTypeSelector()
            viewModel.perform(action)
        } label: {
            ZStack(alignment: .topLeading) {
                MinkIcon(icon(for: action), size: 18)
                    .foregroundStyle(isPrimary ? MinkPalette.homeTextOnPrimary.color : HomeColors.actionIcon.color)
                    .homePlaced(x: 12, y: 10, width: 18, height: 18)

                MinkCrispText(
                    action.title,
                    style: .control,
                    color: foreground,
                    accessibilityHidden: true
                )
                .homePlaced(x: 41, y: 11, width: 200, height: 16, alignment: .leading)

                if let shortcut = action.shortcut {
                    MinkCrispText(
                        shortcut,
                        style: .label,
                        color: shortcutColor,
                        horizontalAlignment: .trailing,
                        accessibilityHidden: true
                    )
                    .homePlaced(
                        x: 248,
                        y: 11,
                        width: 49,
                        height: 15,
                        alignment: Alignment(horizontal: .trailing, vertical: .center)
                    )
                }
            }
            .frame(width: 310, height: 38, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: MinkMetrics.homeActionCornerRadius)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MinkMetrics.homeActionCornerRadius)
                    .strokeBorder(border, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: MinkMetrics.homeActionCornerRadius))
        }
        .buttonStyle(
            HomeInteractiveButtonStyle(
                cornerRadius: MinkMetrics.homeActionCornerRadius,
                isPrimary: isPrimary,
                isHovered: isHovered
            )
        )
        .onHover { hovering in
            hoveredAction = hovering ? action : (hoveredAction == action ? nil : hoveredAction)
        }
        .accessibilityLabel(Text(action.title))
        .accessibilityIdentifier(accessibilityIdentifier(for: action))
        .homePlaced(x: 22, y: y, width: 310, height: 38)
    }

    private func settingsButton(y: CGFloat) -> some View {
        let isHovered = hoveredAction == .settings
        let textColor = isHovered
            ? MinkPalette.homeTextPrimary.color
            : MinkPalette.homeTextSecondary.color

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
        .onHover { hovering in
            hoveredAction = hovering ? .settings : (hoveredAction == .settings ? nil : hoveredAction)
        }
        .accessibilityLabel(Text(HomeLaunchAction.settings.title))
        .accessibilityIdentifier("home.settings")
        .homePlaced(x: 16, y: y, width: 160, height: 38)
    }

    // MARK: - Mapping

    private func icon(for action: HomeLaunchAction) -> MinkIconName {
        switch action {
        case .newProject:
            return .plus
        case .openProjectOrSolution:
            return .folderOpen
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
        case .openProjectOrSolution:
            return "home.openProjectOrSolution"
        case .openFolder:
            return "home.openFolder"
        case .cloneRepository:
            return "home.cloneRepository"
        case .settings:
            return "home.settings"
        }
    }
}
