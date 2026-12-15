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
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.rail.color)
                    .frame(width: 40, height: height)

                Rectangle()
                    .fill(WorkbenchColors.railSeparator)
                    .frame(width: 1, height: height)
                    .offset(x: 0, y: 0)

                propertiesTab
                outlineTab
                syntaxTreeTab
                bookmarksTab
                testsTab
                extensionsTab

                // Dividers
                divider(y: 118)
                divider(y: 804)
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
                    y: 814,
                    height: 86,
                    identifier: "workbench.rail.tests"
                )
                railButton(
                    tab: .extensions,
                    y: 900,
                    height: 110,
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

    // MARK: - Tabs

    private var propertiesTab: some View {
        let hovered = viewModel.hoveredRightRailTab == .properties
        return Group {
            if hovered {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.hoverHighlightFill.color)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(MinkPalette.hoverHighlightBorder.color, lineWidth: 1)
                    )
                    .frame(width: 32, height: 107)
                    .offset(x: 4, y: 6)
            }
            verticalLabel(
                "Properties",
                centerX: 20.5,
                centerY: 72,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.propertiesIdleText
            )
            WorkbenchIcon(
                .tune,
                x: 11.5,
                y: 18,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.propertiesIdleText,
                appliesBakedRotation: false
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
            WorkbenchIcon(
                .formatListBulleted,
                x: 11.5,
                y: 136,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconOutline,
                appliesBakedRotation: false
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
            WorkbenchIcon(
                .network,
                x: 12.5,
                y: 224,
                width: 15,
                height: 15,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconOutline,
                appliesBakedRotation: false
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
            WorkbenchIcon(
                .bookmark,
                x: 11.5,
                y: 397,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconPurple,
                appliesBakedRotation: false
            )
        }
    }

    private var testsTab: some View {
        let hovered = viewModel.hoveredRightRailTab == .tests
        return Group {
            verticalLabel(
                "Tests",
                centerX: 20.5,
                centerY: 869.5,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchIcon(
                .science,
                x: 11.5,
                y: 830,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconGreen,
                appliesBakedRotation: false
            )
        }
    }

    private var extensionsTab: some View {
        let hovered = viewModel.hoveredRightRailTab == .extensions
        return Group {
            verticalLabel(
                "Extensions",
                centerX: 20.5,
                centerY: 967.5,
                font: WorkbenchFonts.ui12Medium,
                color: hovered ? WorkbenchColors.railLabelHover : WorkbenchColors.railLabel
            )
            WorkbenchIcon(
                .extensionIcon,
                x: 11.5,
                y: 912,
                width: 17,
                height: 17,
                tint: hovered ? WorkbenchColors.railIconHover : WorkbenchColors.railIconPurple,
                appliesBakedRotation: false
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
        Text(title)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .rotationEffect(.degrees(-90))
            .drawingGroup()
            .position(x: centerX, y: centerY)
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
