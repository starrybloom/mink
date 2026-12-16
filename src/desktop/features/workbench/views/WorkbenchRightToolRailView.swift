import MinkDesignSystem
import SwiftUI

/// 40pt right inspector rail with vertical labels, hover highlight, dividers,
/// and the dock-to-right utility button.
@MainActor
public struct WorkbenchRightToolRailView: View {
    @Bindable private var viewModel: WorkbenchViewModel

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let testsBaseY = max(512, height - 258)
            let extensionsBaseY = testsBaseY + 86
            let extensionsHeight = min(110, max(60, (height - 50) - extensionsBaseY))
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.rail.color)
                    .frame(width: 40, height: height)

                Rectangle()
                    .fill(WorkbenchColors.railSeparator)
                    .frame(width: 1, height: height)
                    .offset(x: 0, y: 0)

                if let hoveredTab = viewModel.hoveredRightRailTab,
                   let rect = hoverPillRect(
                       for: hoveredTab,
                       testsBaseY: testsBaseY,
                       extensionsBaseY: extensionsBaseY,
                       extensionsHeight: extensionsHeight
                   ) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(MinkPalette.hoverHighlightBorder.color, lineWidth: 1)
                        )
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }

                propertiesTab
                outlineTab
                syntaxTreeTab
                bookmarksTab
                testsTab(baseY: testsBaseY)
                extensionsTab(baseY: extensionsBaseY)

                // Dividers
                divider(y: 118)
                divider(y: testsBaseY - 10)
                divider(y: height - 50)

                WorkbenchIcon(
                    .dockToRight,
                    x: 10,
                    y: height - 35,
                    width: 20,
                    height: 20,
                    tint: WorkbenchColors.railIconSettings
                )

                railButton(
                    tab: .properties,
                    y: 6,
                    height: 107,
                    identifier: "workbench.rail.properties"
                )
                railButton(
                    tab: .outline,
                    y: 124,
                    height: 88,
                    identifier: "workbench.rail.outline"
                )
                railButton(
                    tab: .syntaxTree,
                    y: 212,
                    height: 173,
                    identifier: "workbench.rail.syntaxTree"
                )
                railButton(
                    tab: .bookmarks,
                    y: 385,
                    height: 112,
                    identifier: "workbench.rail.bookmarks"
                )
                railButton(
                    tab: .tests,
                    y: testsBaseY,
                    height: 86,
                    identifier: "workbench.rail.tests"
                )
                railButton(
                    tab: .extensions,
                    y: extensionsBaseY,
                    height: extensionsHeight,
                    identifier: "workbench.rail.extensions"
                )

                Button {} label: {
                    Color.clear.frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: 8, y: height - 37)
                .accessibilityLabel("Dock to right")
                .accessibilityIdentifier("workbench.rail.dockToRight")
            }
            .frame(width: 40, height: height, alignment: .topLeading)
        }
    }

    private func hoverPillRect(
        for tab: ToolRailTab,
        testsBaseY: CGFloat,
        extensionsBaseY: CGFloat,
        extensionsHeight: CGFloat
    ) -> CGRect? {
        switch tab {
        case .properties:
            return CGRect(x: 4, y: 6, width: 32, height: 107)
        case .outline:
            return CGRect(x: 4, y: 124, width: 32, height: 88)
        case .syntaxTree:
            return CGRect(x: 4, y: 212, width: 32, height: 173)
        case .bookmarks:
            return CGRect(x: 4, y: 385, width: 32, height: 112)
        case .tests:
            return CGRect(x: 4, y: testsBaseY, width: 32, height: 86)
        case .extensions:
            return CGRect(x: 4, y: extensionsBaseY, width: 32, height: extensionsHeight)
        default:
            return nil
        }
    }

    // MARK: - Tabs

    private var propertiesTab: some View {
        let hovered = viewModel.hoveredRightRailTab == .properties
        return Group {
            verticalLabel(
                "Properties",
                centerX: 20.5,
                centerY: 72,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.propertiesIdleText
            )
            WorkbenchRailIcon(
                .tune,
                x: 11.5,
                y: 18,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.propertiesIdleText,
                rotationDegrees: 90
            )
        }
    }

    private var outlineTab: some View {
        let hovered = viewModel.hoveredRightRailTab == .outline
        return Group {
            verticalLabel(
                "Outline",
                centerX: 20.5,
                centerY: 180.5,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchRailIcon(
                .formatListBulleted,
                x: 11.5,
                y: 136,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconOutline,
                rotationDegrees: 90
            )
        }
    }

    private var syntaxTreeTab: some View {
        let hovered = viewModel.hoveredRightRailTab == .syntaxTree
        return Group {
            verticalLabel(
                "Syntax Tree Visualizer",
                centerX: 20.5,
                centerY: 310,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchRailIcon(
                .network,
                x: 12.5,
                y: 224,
                width: 15,
                height: 15,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconOutline,
                rotationDegrees: 90
            )
        }
    }

    private var bookmarksTab: some View {
        let hovered = viewModel.hoveredRightRailTab == .bookmarks
        return Group {
            verticalLabel(
                "Bookmarks",
                centerX: 20.5,
                centerY: 453.5,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchRailIcon(
                .bookmark,
                x: 11.5,
                y: 397,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconPurple,
                rotationDegrees: 90
            )
        }
    }

    private func testsTab(baseY: CGFloat) -> some View {
        let hovered = viewModel.hoveredRightRailTab == .tests
        return Group {
            verticalLabel(
                "Tests",
                centerX: 20.5,
                centerY: baseY + 55.5,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchRailIcon(
                .science,
                x: 11.5,
                y: baseY + 16,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconGreen,
                rotationDegrees: 90
            )
        }
    }

    private func extensionsTab(baseY: CGFloat) -> some View {
        let hovered = viewModel.hoveredRightRailTab == .extensions
        return Group {
            verticalLabel(
                "Extensions",
                centerX: 20.5,
                centerY: baseY + 67.5,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchRailIcon(
                .extensionIcon,
                x: 11.5,
                y: baseY + 12,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconPurple,
                rotationDegrees: 90
            )
        }
    }

    private func divider(y: CGFloat) -> some View {
        Rectangle()
            .fill(MinkPalette.toolGroupDivider.color)
            .frame(width: 20, height: 1)
            .offset(x: 10, y: y)
    }

    private func verticalLabel(
        _ title: String,
        centerX: CGFloat,
        centerY: CGFloat,
        font: Font,
        color: Color
    ) -> some View {
        let canvasHeight: CGFloat = 170
        let originY = floor(centerY - canvasHeight / 2)
        let localCenterY = centerY - originY
        return Canvas { context, _ in
            let resolved = context.resolve(
                Text(title)
                    .font(font)
                    .foregroundStyle(color)
            )
            context.translateBy(x: centerX, y: localCenterY)
            context.rotate(by: .degrees(90))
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
        identifier: String
    ) -> some View {
        Button {} label: {
            Color.clear
                .frame(width: 40, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 0, y: y)
        .onHover { hovering in
            if hovering {
                viewModel.hoveredRightRailTab = tab
            } else if viewModel.hoveredRightRailTab == tab {
                viewModel.hoveredRightRailTab = nil
            }
        }
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(viewModel.hoveredRightRailTab == tab ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}
