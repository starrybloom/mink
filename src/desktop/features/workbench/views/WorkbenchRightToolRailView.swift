import AppKit
import MinkDesignSystem
import SwiftUI

/// 40pt right inspector rail matching `Sidebar / Inspector rail` (b6EE8k):
/// Properties, Outline, Syntax Tree Visualizer, Bookmarks, Agent, divider,
/// Tests and Extensions, utility divider, and the bottom Toggle inspector.
@MainActor
public struct WorkbenchRightToolRailView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let isWindowActive: Bool
    public let selectedTab: ToolRailTab?
    public let isFullScreen: Bool
    @State private var hoveredTab: ToolRailTab?
    @FocusState private var focusedTab: ToolRailTab?

    public init(
        viewModel: WorkbenchViewModel,
        isWindowActive: Bool = true,
        selectedTab: ToolRailTab? = nil,
        isFullScreen: Bool = false
    ) {
        self.viewModel = viewModel
        self.isWindowActive = isWindowActive
        self.selectedTab = selectedTab
        self.isFullScreen = isFullScreen
    }

    private struct TabSpec {
        let tab: ToolRailTab
        let y: CGFloat
        let length: CGFloat
        let icon: MinkIconName
        let usesBakedRailIcon: Bool
        let identifier: String
    }

    private static let topTabs: [TabSpec] = [
        TabSpec(tab: .properties, y: 6, length: 107, icon: .slidersHorizontal, usesBakedRailIcon: false, identifier: "workbench.rail.properties"),
        TabSpec(tab: .outline, y: 124, length: 88, icon: .lucideListTree, usesBakedRailIcon: false, identifier: "workbench.rail.outline"),
        TabSpec(tab: .syntaxTree, y: 212, length: 173, icon: .network, usesBakedRailIcon: true, identifier: "workbench.rail.syntaxTree"),
        TabSpec(tab: .bookmarks, y: 385, length: 112, icon: .lucideBookmark, usesBakedRailIcon: false, identifier: "workbench.rail.bookmarks"),
        TabSpec(tab: .agent, y: 500, length: 88, icon: .lucideMessageSquare, usesBakedRailIcon: false, identifier: "workbench.rail.agent"),
    ]

    public var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            // Lower tools stay bottom-anchored for the 28pt full-screen gain.
            let testsY = max(130, height - 258)
            let extensionsY = testsY + 86
            let extensionsLength = min(110, max(60, (height - 50) - extensionsY))
            let utilityY = height - 33
            let testsSpec = TabSpec(tab: .tests, y: testsY, length: 86, icon: .flaskConical, usesBakedRailIcon: false, identifier: "workbench.rail.tests")
            let extensionsSpec = TabSpec(tab: .extensions, y: extensionsY, length: extensionsLength, icon: .blocks, usesBakedRailIcon: false, identifier: "workbench.rail.extensions")
            let inspectorToggleLabel = selectedTab == nil ? "Show Inspector" : "Hide Inspector"

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.sidebarSurface.color)
                    .frame(width: 40, height: height)

                // Leading 1pt sidebar rule
                Rectangle()
                    .fill(MinkPalette.sidebarRule.color)
                    .frame(width: 1, height: height)
                    .offset(x: 0, y: 0)

                ScrollView(.vertical, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        ForEach(Self.topTabs, id: \.tab) { spec in
                            tabContent(for: spec)
                            railButton(spec)
                        }
                        divider(y: 118)
                    }
                    .frame(width: 40, height: 588, alignment: .topLeading)
                }
                .frame(width: 40, height: testsY - 10)

                tabContent(for: testsSpec)
                tabContent(for: extensionsSpec)

                divider(y: testsY - 10)
                divider(y: height - 50)

                WorkbenchIcon(
                    .panelRight,
                    x: 11.5,
                    y: utilityY,
                    width: 17,
                    height: 17,
                    tint: MinkPalette.sub.color
                )

                railButton(testsSpec)
                railButton(extensionsSpec)

                Button {
                    viewModel.toggleInspector()
                } label: {
                    Color.clear.frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: 8, y: max(0, utilityY - 4))
                .accessibilityLabel(inspectorToggleLabel)
                .help(inspectorToggleLabel)
                .accessibilityIdentifier("workbench.rail.dockToRight")
            }
            .frame(width: 40, height: height, alignment: .topLeading)
        }
    }

    private func state(for tab: ToolRailTab) -> WorkbenchRailTabState {
        if selectedTab == tab {
            return isWindowActive ? .selected : .inactive
        }
        if (hoveredTab ?? viewModel.hoveredRightRailTab) == tab {
            return .hover
        }
        return .rest
    }

    private func tabContent(for spec: TabSpec) -> some View {
        WorkbenchRailTabContent(
            title: spec.tab.title,
            icon: spec.icon,
            usesBakedRailIcon: spec.usesBakedRailIcon,
            tabY: spec.y,
            length: spec.length,
            isLeft: false,
            state: state(for: spec.tab),
            labelCenterX: 20.0
        )
        .overlay(alignment: .topLeading) {
            if focusedTab == spec.tab {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .frame(width: 30, height: max(0, spec.length - 4))
                    .offset(x: 5, y: spec.y + 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func divider(y: CGFloat) -> some View {
        Rectangle()
            .fill(MinkPalette.sidebarRule.color)
            .frame(width: 20, height: 1)
            .offset(x: 10, y: y)
    }

    private func railButton(_ spec: TabSpec) -> some View {
        Button {
            viewModel.selectInspector(spec.tab)
        } label: {
            Color.clear
                .frame(width: 40, height: spec.length)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredTab = spec.tab
            } else if hoveredTab == spec.tab {
                hoveredTab = nil
            }
        }
        .focused($focusedTab, equals: spec.tab)
        .offset(x: 0, y: spec.y)
        .accessibilityLabel(spec.tab.title)
        .help(spec.tab.title)
        .accessibilityAddTraits(selectedTab == spec.tab ? .isSelected : [])
        .accessibilityIdentifier(spec.identifier)
    }
}
