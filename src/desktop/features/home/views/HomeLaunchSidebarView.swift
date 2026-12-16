import MinkDesignSystem
import SwiftUI

/// Left launch sidebar with welcome artwork, primary launch actions, and
/// settings. Supports the expanded Domain 11 action set (`New File`,
/// `Open File…`), the compact 238pt sidebar (`#787`), and the legacy Domain 02
/// 4-action variant when `showsFileActions == false`.
@MainActor
public struct HomeLaunchSidebarView: View {
    private let viewModel: HomeViewModel
    private let showsTrafficLights: Bool
    private let showsFileActions: Bool
    private let isCompact: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredAction: HomeLaunchAction?

    public init(
        viewModel: HomeViewModel,
        showsTrafficLights: Bool = true,
        showsFileActions: Bool = true,
        isCompact: Bool = false
    ) {
        self.viewModel = viewModel
        self.showsTrafficLights = showsTrafficLights
        self.showsFileActions = showsFileActions
        self.isCompact = isCompact
    }

    private var sidebarWidth: CGFloat {
        isCompact ? HomeView.compactSidebarWidth : MinkMetrics.homeSidebarWidth
    }

    private var usesDomain11Chrome: Bool {
        showsFileActions || isCompact
    }

    private var visibleActions: [HomeLaunchAction] {
        if showsFileActions {
            return [
                .newProject,
                .newFile,
                .openProjectOrSolution,
                .openFile,
                .openFolder,
                .cloneRepository,
            ]
        }
        return [
            .newProject,
            .openProjectOrSolution,
            .openFolder,
            .cloneRepository,
        ]
    }

    public var body: some View {
        GeometryReader { proxy in
            let minHeight: CGFloat = isCompact ? HomeView.compactWindowSize.height : MinkMetrics.homeWindowSize.height
            let height = max(proxy.size.height, minHeight)
            let settingsY: CGFloat = usesDomain11Chrome
                ? max(height - 51, isCompact ? 418 : 468)
                : max(height - 54, 434)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.homeSidebarBackground.color)
                    .frame(width: sidebarWidth, height: height)

                if showsTrafficLights {
                    trafficLights
                }
                welcomeMark

                ForEach(Array(visibleActions.enumerated()), id: \.element.id) { index, action in
                    launchButton(action, y: actionY(at: index))
                }

                settingsButton(y: settingsY)
            }
            .frame(width: sidebarWidth, height: height, alignment: .topLeading)
        }
        .frame(width: sidebarWidth)
    }

    // MARK: - Layout metrics

    private func actionY(at index: Int) -> CGFloat {
        if isCompact {
            return 160 + CGFloat(index) * 43
        }
        if showsFileActions {
            return 196 + CGFloat(index) * 46
        }
        return 241 + CGFloat(index) * 48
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
        .frame(width: sidebarWidth, height: isCompact ? 150 : 229, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private var welcomeMark: some View {
        let frame: CGRect
        if isCompact {
            frame = CGRect(x: 51, y: 61, width: 136, height: 59)
        } else if showsFileActions {
            frame = CGRect(x: 90, y: 76, width: 174, height: 75)
        } else {
            frame = CGRect(x: 80, y: 91, width: 194, height: 84)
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

    private func launchButton(_ action: HomeLaunchAction, y: CGFloat) -> some View {
        if usesDomain11Chrome {
            return AnyView(domain11LaunchButton(action, y: y))
        }
        return AnyView(legacyLaunchButton(action, y: y))
    }

    private func domain11LaunchButton(_ action: HomeLaunchAction, y: CGFloat) -> some View {
        let isPrimary = action == .newProject
        let isHovered = hoveredAction == action
        let buttonX: CGFloat = isCompact ? 12 : 22
        let buttonWidth: CGFloat = isCompact ? 214 : 310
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

        return Button {
            viewModel.dismissTypeSelector()
            viewModel.perform(action)
        } label: {
            ZStack(alignment: .topLeading) {
                MinkIcon(icon(for: action), size: 16)
                    .foregroundStyle(iconColor)
                    .homePlaced(x: 11, y: 10, width: 16, height: 16)

                MinkCrispText(
                    action.title,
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
                        x: 263,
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
        .onHover { hovering in
            hoveredAction = hovering ? action : (hoveredAction == action ? nil : hoveredAction)
        }
        .accessibilityLabel(Text(action.title))
        .accessibilityIdentifier(accessibilityIdentifier(for: action))
        .homePlaced(x: buttonX, y: y, width: buttonWidth, height: buttonHeight)
    }

    private func legacyLaunchButton(_ action: HomeLaunchAction, y: CGFloat) -> some View {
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
