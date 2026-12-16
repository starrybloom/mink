import MinkDesignSystem
import SwiftUI

/// 40pt left navigator rail with vertical labels, icons, dividers, and the
/// continuous active Explorer surface.
@MainActor
public struct WorkbenchLeftToolRailView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    @State private var hoveredTab: ToolRailTab?

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let debugBaseY = max(452, height - 148)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.rail.color)
                    .frame(width: 40, height: height)

                // Separator along the rail's trailing edge
                Rectangle()
                    .fill(WorkbenchColors.railSeparator)
                    .frame(width: 1, height: height)
                    .offset(x: 39, y: 0)

                // Continuous active Explorer surface
                if viewModel.selectedLeftRailTab == .explorer {
                    MinkIcon(
                        .openTabContinuousSurface,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.activeToolTabFill.color
                    )
                    .frame(width: 36, height: 107)
                    .offset(x: 4, y: 0)
                }

                // Subtle hover highlight on inactive left rail tabs
                if let hoveredTab, hoveredTab != viewModel.selectedLeftRailTab,
                   let rect = hoverPillRect(for: hoveredTab, debugBaseY: debugBaseY) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(MinkPalette.hoverHighlightBorder.color, lineWidth: 1)
                        )
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }

                explorerTab
                gitTab
                pullRequestsTab
                nuGetTab
                debugTab(baseY: debugBaseY)

                // Dividers
                Rectangle()
                    .fill(MinkPalette.toolGroupDivider.color)
                    .frame(width: 20, height: 1)
                    .offset(x: 10, y: debugBaseY - 10)
                Rectangle()
                    .fill(MinkPalette.toolGroupDivider.color)
                    .frame(width: 20, height: 1)
                    .offset(x: 10, y: height - 50)

                // Settings utility button
                WorkbenchIcon(
                    .materialSettings,
                    x: 10,
                    y: height - 35,
                    width: 20,
                    height: 20,
                    tint: WorkbenchColors.railIconSettings
                )

                railButton(
                    tab: .explorer,
                    y: 6,
                    height: 95,
                    label: "Explorer",
                    identifier: "workbench.rail.explorer"
                ) {
                    if viewModel.selectedLeftRailTab == .explorer {
                        viewModel.toggleSidebar()
                    } else {
                        viewModel.selectedLeftRailTab = .explorer
                        if !viewModel.isSidebarVisible {
                            viewModel.toggleSidebar()
                        }
                    }
                }
                railButton(
                    tab: .git,
                    y: 112,
                    height: 64,
                    label: "Git",
                    identifier: "workbench.rail.git"
                ) {
                    viewModel.selectedLeftRailTab = .git
                }
                railButton(
                    tab: .pullRequests,
                    y: 176,
                    height: 125,
                    label: "Pull Requests",
                    identifier: "workbench.rail.pullRequests"
                ) {
                    viewModel.selectedLeftRailTab = .pullRequests
                }
                railButton(
                    tab: .nuGetManager,
                    y: 301,
                    height: 137,
                    label: "NuGet Manager",
                    identifier: "workbench.rail.nuGetManager"
                ) {
                    viewModel.selectedLeftRailTab = .nuGetManager
                }
                railButton(
                    tab: .debug,
                    y: debugBaseY,
                    height: 86,
                    label: "Debug",
                    identifier: "workbench.rail.debug"
                ) {
                    viewModel.selectedLeftRailTab = .debug
                }

                Button {} label: {
                    Color.clear.frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: 8, y: height - 37)
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("workbench.rail.settings")
            }
            .frame(width: 40, height: height, alignment: .topLeading)
        }
    }

    private func hoverPillRect(for tab: ToolRailTab, debugBaseY: CGFloat) -> CGRect? {
        switch tab {
        case .explorer:
            return CGRect(x: 4, y: 6, width: 32, height: 95)
        case .git:
            return CGRect(x: 4, y: 112, width: 32, height: 64)
        case .pullRequests:
            return CGRect(x: 4, y: 176, width: 32, height: 125)
        case .nuGetManager:
            return CGRect(x: 4, y: 301, width: 32, height: 137)
        case .debug:
            return CGRect(x: 4, y: debugBaseY, width: 32, height: 86)
        default:
            return nil
        }
    }

    // MARK: - Tabs

    private var explorerTab: some View {
        let active = viewModel.selectedLeftRailTab == .explorer
        let hovered = hoveredTab == .explorer
        let labelColor = active
            ? WorkbenchColors.railLabelActive
            : (hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel)
        let iconColor = active
            ? WorkbenchColors.railIconActive
            : (hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconPurple)

        return Group {
            verticalLabel(
                "Explorer",
                centerX: 22.5,
                centerY: 41.5,
                font: WorkbenchFonts.ui12Semibold,
                color: labelColor
            )
            WorkbenchRailIcon(
                .files,
                x: 14,
                y: 73,
                width: 16,
                height: 16,
                tint: iconColor,
                rotationDegrees: -90
            )
        }
    }

    private var gitTab: some View {
        let hovered = hoveredTab == .git
        return Group {
            verticalLabel(
                "Git",
                centerX: 20.5,
                centerY: 133.5,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchIcon(
                .gitBranch,
                x: 13,
                y: 149,
                width: 14,
                height: 14,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconPurple,
                rotationDegrees: -90
            )
        }
    }

    private var pullRequestsTab: some View {
        let hovered = hoveredTab == .pullRequests
        return Group {
            verticalLabel(
                "Pull Requests",
                centerX: 20.5,
                centerY: 227,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchRailIcon(
                .gitPullRequest,
                x: 12.5,
                y: 273,
                width: 15,
                height: 15,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconPurple,
                rotationDegrees: -90
            )
        }
    }

    private var nuGetTab: some View {
        let hovered = hoveredTab == .nuGetManager
        return Group {
            verticalLabel(
                "NuGet Manager",
                centerX: 20.5,
                centerY: 358.5,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchRailIcon(
                .package,
                x: 12.5,
                y: 411,
                width: 15,
                height: 15,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconBlue,
                rotationDegrees: -90
            )
        }
    }

    private func debugTab(baseY: CGFloat) -> some View {
        let hovered = hoveredTab == .debug
        return Group {
            verticalLabel(
                "Debug",
                centerX: 20.5,
                centerY: baseY + 31,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchRailIcon(
                .bugReport,
                x: 11.5,
                y: baseY + 57,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconGreen,
                rotationDegrees: -90
            )
        }
    }

    private func verticalLabel(
        _ title: String,
        centerX: CGFloat,
        centerY: CGFloat,
        font: Font,
        color: Color
    ) -> some View {
        let canvasHeight: CGFloat = 150
        let originY = floor(centerY - canvasHeight / 2)
        let localCenterY = centerY - originY
        return Canvas { context, _ in
            let resolved = context.resolve(
                Text(title)
                    .font(font)
                    .foregroundStyle(color)
            )
            context.translateBy(x: centerX, y: localCenterY)
            context.rotate(by: .degrees(-90))
            context.draw(resolved, at: .zero, anchor: .center)
        }
        .frame(width: 40, height: canvasHeight)
        .offset(x: 0, y: originY)
        .allowsHitTesting(false)
    }

    private func railButton(
        tab: ToolRailTab,
        y: CGFloat,
        height: CGFloat,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Color.clear
                .frame(width: 40, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 0, y: y)
        .onHover { hovering in
            if hovering {
                hoveredTab = tab
            } else if hoveredTab == tab {
                hoveredTab = nil
            }
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(viewModel.selectedLeftRailTab == tab ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}
