import AppKit
import MinkDesignSystem
import SwiftUI

/// Resizable bottom panel with Debug Console / Build / Issues / Terminal tabs,
/// scrollable console log rows, and the expression prompt.
@MainActor
public struct WorkbenchBottomPanelView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let availableHeight: CGFloat?
    @State private var dragStartHeight: CGFloat?
    @State private var expression: String = ""
    @State private var hoveredAction: String?
    @FocusState private var isPromptFocused: Bool

    public init(viewModel: WorkbenchViewModel, availableHeight: CGFloat? = nil) {
        self.viewModel = viewModel
        self.availableHeight = availableHeight
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.console.color)
                    .frame(width: width, height: height)

                // Header toolbar
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: 36)
                    .offset(x: 0, y: 0)

                // Selected console tab background
                if let rect = selectedTabRect() {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.selectedConsole.color)
                        .frame(width: rect.width, height: 23)
                        .offset(x: rect.minX, y: 7)
                }

                // Splitter hairline
                Rectangle()
                    .fill(WorkbenchColors.tabDivider)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: 0)

                // Tab labels
                tabLabel(.debugConsole, x: 22)
                tabLabel(.build, x: 139)
                tabLabel(.issues, x: 190)
                tabLabel(.terminal, x: 248)

                // Subtle hover highlights for trailing actions
                trailingHoverPill(id: "filter", x: width - 131)
                trailingHoverPill(id: "clear", x: width - 99)
                trailingHoverPill(id: "collapse", x: width - 67)
                trailingHoverPill(id: "close", x: width - 35)

                // Trailing action icons
                WorkbenchIcon(
                    .listFilter,
                    x: width - 127,
                    y: 11,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )
                WorkbenchIcon(
                    .trash2,
                    x: width - 95,
                    y: 11,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )
                WorkbenchIcon(
                    .chevronUp,
                    x: width - 63,
                    y: 11,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )
                WorkbenchIcon(
                    .x,
                    x: width - 31,
                    y: 11,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )

                // Console body
                switch viewModel.activeBottomPanelTab {
                case .debugConsole:
                    debugConsoleBody(width: width, height: height)
                case .build:
                    emptyTabBody(
                        icon: .hammer,
                        title: "No build output yet",
                        subtitle: "Run a build to inspect compiler diagnostics and timing.",
                        width: width,
                        height: height
                    )
                case .issues:
                    emptyTabBody(
                        icon: .circleCheck,
                        title: "No issues detected",
                        subtitle: "0 errors, 0 warnings across the workspace.",
                        width: width,
                        height: height
                    )
                case .terminal:
                    emptyTabBody(
                        icon: .chevronRight,
                        title: "Terminal ready",
                        subtitle: "Start a shell session in the workspace directory.",
                        width: width,
                        height: height
                    )
                }

                // Tab hit targets
                tabButton(.debugConsole, x: 10, width: 112, height: 23)
                tabButton(.build, x: 127, width: 53, height: 23)
                tabButton(.issues, x: 178, width: 61, height: 23)
                tabButton(.terminal, x: 236, width: 73, height: 23)

                // Trailing action hit targets
                panelButton(
                    id: "filter",
                    x: width - 131,
                    y: 7,
                    width: 23,
                    height: 23,
                    label: "Filter console",
                    identifier: "workbench.bottomPanel.filter"
                ) {}

                panelButton(
                    id: "clear",
                    x: width - 99,
                    y: 7,
                    width: 23,
                    height: 23,
                    label: "Clear console",
                    identifier: "workbench.bottomPanel.clear"
                ) {
                    viewModel.clearConsoleLogs()
                }

                panelButton(
                    id: "collapse",
                    x: width - 67,
                    y: 7,
                    width: 23,
                    height: 23,
                    label: "Collapse panel",
                    identifier: "workbench.bottomPanel.collapse"
                ) {
                    viewModel.toggleBottomPanel()
                }

                panelButton(
                    id: "close",
                    x: width - 35,
                    y: 7,
                    width: 23,
                    height: 23,
                    label: "Close panel",
                    identifier: "workbench.bottomPanel.close"
                ) {
                    viewModel.toggleBottomPanel()
                }

                // Resize handle along the top edge
                Color.clear
                    .frame(width: width, height: 6)
                    .contentShape(Rectangle())
                    .offset(x: 0, y: -2)
                    .workbenchResizeCursor(.resizeUpDown)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                if dragStartHeight == nil {
                                    dragStartHeight = viewModel.bottomPanelHeight
                                }
                                let start = dragStartHeight ?? viewModel.bottomPanelHeight
                                let proposed = start - value.translation.height
                                if let availableHeight {
                                    viewModel.setBottomPanelHeight(proposed, availableHeight: availableHeight)
                                } else {
                                    viewModel.setBottomPanelHeight(proposed)
                                }
                            }
                            .onEnded { _ in
                                dragStartHeight = nil
                            }
                    )
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    @ViewBuilder
    private func trailingHoverPill(id: String, x: CGFloat) -> some View {
        if hoveredAction == id {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(MinkPalette.hoverHighlightFill.color)
                .frame(width: 23, height: 23)
                .offset(x: x, y: 7)
        }
    }

    // MARK: - Tabs

    private func selectedTabRect() -> CGRect? {
        switch viewModel.activeBottomPanelTab {
        case .debugConsole:
            return CGRect(x: 10, y: 7, width: 112, height: 23)
        case .build:
            return CGRect(x: 127, y: 7, width: 53, height: 23)
        case .issues:
            return CGRect(x: 178, y: 7, width: 61, height: 23)
        case .terminal:
            return CGRect(x: 236, y: 7, width: 73, height: 23)
        }
    }

    @ViewBuilder
    private func tabLabel(_ tab: BottomPanelTab, x: CGFloat) -> some View {
        let active = viewModel.activeBottomPanelTab == tab
        WorkbenchLabel(
            text: tab.title,
            x: x,
            y: 11,
            font: WorkbenchNSFonts.ui12Regular,
            color: active ? MinkPalette.ink.color : MinkPalette.sub.color,
            accessibilityHidden: true
        )
    }

    private func tabButton(
        _ tab: BottomPanelTab,
        x: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        Button {
            viewModel.selectBottomPanelTab(tab)
        } label: {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x, y: 7)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(viewModel.activeBottomPanelTab == tab ? .isSelected : [])
        .accessibilityIdentifier(tab.accessibilityIdentifier)
    }

    private func panelButton(
        id: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x, y: y)
        .onHover { hovering in
            if hovering {
                hoveredAction = id
            } else if hoveredAction == id {
                hoveredAction = nil
            }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Debug console

    @ViewBuilder
    private func debugConsoleBody(width: CGFloat, height: CGFloat) -> some View {
        let promptY = max(44, height - 31)
        let logsTop: CGFloat = 40
        let logsHeight = max(0, (promptY - 5) - logsTop)
        let logsContentHeight = 7 + CGFloat(viewModel.consoleLogs.count) * 22

        ScrollView(.vertical) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(viewModel.consoleLogs.enumerated()), id: \.element.id) { index, entry in
                    let y = 6 + CGFloat(index) * 22
                    WorkbenchLabel(
                        text: entry.timestamp,
                        x: 19,
                        y: y,
                        font: WorkbenchNSFonts.mono13Regular,
                        color: WorkbenchColors.consoleTimestamp,
                        height: 17
                    )
                    WorkbenchLabel(
                        text: entry.categoryLabel,
                        x: 108,
                        y: y,
                        font: WorkbenchNSFonts.mono13Regular,
                        color: categoryColor(entry.category),
                        height: 17
                    )
                    WorkbenchLabel(
                        text: entry.message,
                        x: 170,
                        y: y,
                        font: WorkbenchNSFonts.mono13Regular,
                        color: entry.isEmphasized ? MinkPalette.iconCSharp.color : MinkPalette.ink.color,
                        height: 17
                    )
                }
            }
            .frame(width: width, height: max(logsHeight, logsContentHeight), alignment: .topLeading)
        }
        .scrollIndicators(logsContentHeight > logsHeight ? .automatic : .never)
        .frame(width: width, height: logsHeight, alignment: .topLeading)
        .offset(x: 0, y: logsTop)

        // Expression prompt pinned to the bottom edge of the panel
        WorkbenchIcon(
            .chevronRight,
            x: 17,
            y: promptY + 2,
            width: 15,
            height: 15,
            tint: MinkPalette.iconProject.color
        )
        if !isPromptFocused && expression.isEmpty {
            Rectangle()
                .fill(MinkPalette.iconProject.color)
                .frame(width: 1, height: 17)
                .offset(x: 39, y: promptY + 1)
        }
        if expression.isEmpty {
            WorkbenchLabel(
                text: "Evaluate expression",
                x: 43,
                y: promptY - 1,
                font: WorkbenchNSFonts.mono13Regular,
                color: MinkPalette.sub.color,
                height: 17,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)
        }
        TextField("", text: $expression)
            .textFieldStyle(.plain)
            .font(WorkbenchFonts.mono13Regular)
            .foregroundStyle(MinkPalette.ink.color)
            .focused($isPromptFocused)
            .onSubmit {
                viewModel.evaluateExpression(expression)
                expression = ""
            }
            .frame(width: max(width - 60, 120), height: 17)
            .offset(x: 43, y: promptY - 1)
            .accessibilityLabel("Evaluate expression")
            .accessibilityIdentifier("workbench.bottomPanel.evaluate")
    }

    @ViewBuilder
    private func emptyTabBody(
        icon: MinkIconName,
        title: String,
        subtitle: String,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let bodyHeight = max(0, height - 36)
        VStack(spacing: 6) {
            MinkIcon(
                icon,
                size: 16,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.sub.color
            )
            MinkCrispText(
                title,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.ink.color,
                horizontalAlignment: .center
            )
            MinkCrispText(
                subtitle,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .center
            )
        }
        .frame(width: width, height: bodyHeight)
        .offset(x: 0, y: 36)
    }

    private func categoryColor(_ category: ConsoleLogCategory) -> Color {
        switch category {
        case .build:
            return MinkPalette.iconCSharp.color
        case .debug:
            return WorkbenchColors.consoleDebug
        case .info:
            return MinkPalette.iconProject.color
        case .pause:
            return MinkPalette.pausedBadge.color
        }
    }
}
