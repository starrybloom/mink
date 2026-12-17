import AppKit
import MinkDesignSystem
import SwiftUI

/// 40pt left navigator rail matching `Sidebar / Navigator rail` (PQbJ4):
/// flat `sidebarSurface` fill, `sidebarRule` divider, rotated tool tabs with
/// shared face/ink/glyph state tokens, and the bottom Settings utility.
@MainActor
public struct WorkbenchLeftToolRailView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let isWindowActive: Bool
    public let isFullScreen: Bool
    @State private var hoveredTab: ToolRailTab?
    @FocusState private var focusedTab: ToolRailTab?

    public init(
        viewModel: WorkbenchViewModel,
        isWindowActive: Bool = true,
        isFullScreen: Bool = false
    ) {
        self.viewModel = viewModel
        self.isWindowActive = isWindowActive
        self.isFullScreen = isFullScreen
    }

    private struct TabSpec {
        let tab: ToolRailTab
        let yBase: CGFloat
        let length: CGFloat
        let icon: MinkIconName
        let usesBakedRailIcon: Bool
        let labelCenterX: CGFloat
        let identifier: String
    }

    private static let leadingTabs: [TabSpec] = [
        TabSpec(tab: .explorer, yBase: 6, length: 98, icon: .files, usesBakedRailIcon: true, labelCenterX: 20.5, identifier: "workbench.rail.explorer"),
        TabSpec(tab: .git, yBase: 112, length: 64, icon: .gitBranch, usesBakedRailIcon: false, labelCenterX: 20.25, identifier: "workbench.rail.git"),
        TabSpec(tab: .pullRequests, yBase: 176, length: 125, icon: .gitPullRequest, usesBakedRailIcon: true, labelCenterX: 20.25, identifier: "workbench.rail.pullRequests"),
        TabSpec(tab: .nuGetManager, yBase: 301, length: 137, icon: .package, usesBakedRailIcon: true, labelCenterX: 20.25, identifier: "workbench.rail.nuGetManager"),
    ]

    private static let debugSpec = TabSpec(tab: .debug, yBase: 0, length: 86, icon: .bug, usesBakedRailIcon: false, labelCenterX: 20.25, identifier: "workbench.rail.debug")

    public var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            // Lower tools are anchored to the rail's bottom edge, so a full
            // screen surface that gains 28pt of content height moves them down
            // by the same 28pt (DESIGN.md, "Window modes").
            let debugY = max(452, height - 148)
            let toolGroupDividerY = height - 158
            let utilityDividerY = height - 50
            let utilityY = height - 33

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.sidebarSurface.color)
                    .frame(width: 40, height: height)

                // Trailing 1pt sidebar rule
                Rectangle()
                    .fill(MinkPalette.sidebarRule.color)
                    .frame(width: 1, height: height)
                    .offset(x: 39, y: 0)

                tabContent(for: Self.leadingTabs[0], y: Self.leadingTabs[0].yBase)
                tabContent(for: Self.leadingTabs[1], y: Self.leadingTabs[1].yBase)
                tabContent(for: Self.leadingTabs[2], y: Self.leadingTabs[2].yBase)
                tabContent(for: Self.leadingTabs[3], y: Self.leadingTabs[3].yBase)
                tabContent(for: Self.debugSpec, y: debugY)

                Rectangle()
                    .fill(MinkPalette.sidebarRule.color)
                    .frame(width: 20, height: 1)
                    .offset(x: 10, y: toolGroupDividerY)
                Rectangle()
                    .fill(MinkPalette.sidebarRule.color)
                    .frame(width: 20, height: 1)
                    .offset(x: 10, y: utilityDividerY)

                WorkbenchIcon(
                    .settings,
                    x: 11.5,
                    y: utilityY,
                    width: 17,
                    height: 17,
                    tint: MinkPalette.sub.color
                )

                railButton(
                    tab: .explorer,
                    y: Self.leadingTabs[0].yBase,
                    height: Self.leadingTabs[0].length,
                    label: "Explorer",
                    identifier: "workbench.rail.explorer"
                )
                railButton(
                    tab: .git,
                    y: Self.leadingTabs[1].yBase,
                    height: Self.leadingTabs[1].length,
                    label: "Git",
                    identifier: "workbench.rail.git"
                )
                railButton(
                    tab: .pullRequests,
                    y: Self.leadingTabs[2].yBase,
                    height: Self.leadingTabs[2].length,
                    label: "Pull Requests",
                    identifier: "workbench.rail.pullRequests"
                )
                railButton(
                    tab: .nuGetManager,
                    y: Self.leadingTabs[3].yBase,
                    height: Self.leadingTabs[3].length,
                    label: "NuGet Manager",
                    identifier: "workbench.rail.nuGetManager"
                )
                railButton(
                    tab: .debug,
                    y: debugY,
                    height: Self.debugSpec.length,
                    label: "Debug",
                    identifier: "workbench.rail.debug"
                )

                Button {} label: {
                    Color.clear.frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: 8, y: max(0, utilityY - 4))
                .accessibilityLabel("Settings")
                .help("Settings")
                .accessibilityIdentifier("workbench.rail.settings")
            }
            .frame(width: 40, height: height, alignment: .topLeading)
        }
    }

    private func activateTab(_ tab: ToolRailTab) {
        if viewModel.isSidebarVisible && viewModel.selectedLeftRailTab == tab {
            viewModel.toggleSidebar()
        } else {
            viewModel.selectedLeftRailTab = tab
            if !viewModel.isSidebarVisible {
                viewModel.toggleSidebar()
            }
        }
    }

    private func state(for tab: ToolRailTab) -> WorkbenchRailTabState {
        if viewModel.isSidebarVisible && viewModel.selectedLeftRailTab == tab {
            return isWindowActive ? .selected : .inactive
        }
        if hoveredTab == tab {
            return .hover
        }
        return .rest
    }

    private func tabContent(for spec: TabSpec, y: CGFloat) -> some View {
        WorkbenchRailTabContent(
            title: spec.tab.title,
            icon: spec.icon,
            usesBakedRailIcon: spec.usesBakedRailIcon,
            tabY: y,
            length: spec.length,
            isLeft: true,
            state: state(for: spec.tab),
            labelCenterX: spec.labelCenterX
        )
        .overlay(alignment: .topLeading) {
            if focusedTab == spec.tab {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .frame(width: 30, height: max(0, spec.length - 4))
                    .offset(x: 5, y: y + 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func railButton(
        tab: ToolRailTab,
        y: CGFloat,
        height: CGFloat,
        label: String,
        identifier: String
    ) -> some View {
        Button {
            activateTab(tab)
        } label: {
            Color.clear
                .frame(width: 40, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredTab = tab
            } else if hoveredTab == tab {
                hoveredTab = nil
            }
        }
        .focused($focusedTab, equals: tab)
        .offset(x: 0, y: y)
        .accessibilityLabel(label)
        .help(label)
        .accessibilityAddTraits(viewModel.isSidebarVisible && viewModel.selectedLeftRailTab == tab ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}
