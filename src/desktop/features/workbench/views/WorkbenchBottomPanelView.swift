import AppKit
import MinkDesignSystem
import SwiftUI

/// Controls whether `WorkbenchBottomPanelView` renders its full resizable
/// console body or the 32pt collapsed Domain 13 command strip above the status bar.
public enum BottomPanelPresentationMode: Sendable, Equatable {
    case expanded
    case collapsedStrip
}

/// Presentation style for the expanded bottom panel. Legacy keeps the Domain
/// 03/13 Debug Console/Build/Issues/Terminal chrome; `checkpointOutput` matches
/// the Board 10 `Shell / Output` panel (`vsawX` / `BVCqS`).
public enum WorkbenchBottomPanelStyle: Sendable, Equatable {
    case standard
    case checkpointOutput
}

/// Resizable bottom panel with Debug Console / Build / Issues / Terminal tabs,
/// scrollable console log rows, expression prompt, and a 32pt collapsed command
/// strip mode matching Domain 13 (`JRV0z` / `VRP4t`).
@MainActor
public struct WorkbenchBottomPanelView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let availableHeight: CGFloat?
    public let presentationMode: BottomPanelPresentationMode
    public let issueCount: Int
    public let style: WorkbenchBottomPanelStyle
    @State private var expression: String = ""
    @State private var hoveredAction: String?
    @FocusState private var isPromptFocused: Bool

    public static let collapsedStripHeight: CGFloat = 32

    public init(
        viewModel: WorkbenchViewModel,
        availableHeight: CGFloat? = nil,
        presentationMode: BottomPanelPresentationMode = .expanded,
        issueCount: Int = 0,
        style: WorkbenchBottomPanelStyle = .standard
    ) {
        self.viewModel = viewModel
        self.availableHeight = availableHeight
        self.presentationMode = presentationMode
        self.issueCount = issueCount
        self.style = style
    }

    public var body: some View {
        switch presentationMode {
        case .expanded:
            if style == .checkpointOutput {
                checkpointOutputBody
            } else {
                expandedBody
            }
        case .collapsedStrip:
            collapsedStripBody
        }
    }

    // MARK: - Checkpoint Output panel (`vsawX` / `BVCqS`)

    private var checkpointOutputBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let activeTab = viewModel.activeBottomPanelTab

            ZStack(alignment: .topLeading) {
                if activeTab == .issues {
                    checkpointIssuesBody(width: width, height: height)
                } else {
                    checkpointBuildOutputBody(width: width, height: height)
                }

                bottomPanelResizeHandle(width: width, height: height)
            }
            .frame(width: width, height: height, alignment: .topLeading)
        }
    }

    private func checkpointBuildOutputBody(width: CGFloat, height: CGFloat) -> some View {
        let isOutputActive = viewModel.activeBottomPanelTab == .build
        let isPanelFocused = viewModel.focusedRegion == .bottomPanel

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: height)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: 1)
                .offset(x: 0, y: 0)

            // Active tab label + inactive tabs (tab order: Output, Issues,
            // Terminal, Debug Console)
            WorkbenchLabel(
                text: "Output",
                x: 18,
                y: 12,
                font: WorkbenchNSFonts.ui13Semibold,
                color: isOutputActive ? MinkPalette.link.color : MinkPalette.sub.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "Issues             Terminal             Debug Console",
                x: 97,
                y: 12,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )

            // Active tab underline
            Rectangle()
                .fill(MinkPalette.link.color)
                .frame(width: 49, height: 2)
                .offset(x: 16, y: 36)

            if isOutputActive && isPanelFocused {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .frame(width: 67, height: 30)
                    .offset(x: 12, y: 4)
                    .accessibilityHidden(true)
            }

            WorkbenchIcon(
                .x,
                x: width - 34,
                y: 12,
                width: 16,
                height: 16,
                tint: MinkPalette.sub.color
            )
            overridePanelButton(
                id: "outputClose",
                x: width - 40,
                y: 6,
                width: 28,
                height: 28,
                label: "Close output",
                identifier: "workbench.bottomPanel.close"
            ) {
                viewModel.bottomPanelVisible = false
            }

            // Build log surface
            Rectangle()
                .fill(MinkPalette.console.color)
                .frame(width: width, height: max(0, height - 38))
                .offset(x: 0, y: 38)

            if isOutputActive {
                ForEach(Array(viewModel.outputLines.enumerated()), id: \.offset) { index, line in
                    WorkbenchLabel(
                        text: line,
                        x: 18,
                        y: 51 + CGFloat(index) * 24,
                        font: WorkbenchNSFonts.mono13Regular,
                        color: checkpointOutputLineColor(line),
                        accessibilityHidden: true
                    )
                }
            }

            // Tab hit targets
            overridePanelButton(
                id: "output",
                x: 10,
                y: 4,
                width: 72,
                height: 30,
                label: "Output",
                identifier: BottomPanelTab.build.accessibilityIdentifier
            ) {
                viewModel.selectBottomPanelTab(.build)
            }
            overridePanelButton(
                id: "issues",
                x: 97,
                y: 4,
                width: 58,
                height: 30,
                label: "Issues",
                identifier: BottomPanelTab.issues.accessibilityIdentifier
            ) {
                viewModel.selectBottomPanelTab(.issues)
            }
            overridePanelButton(
                id: "terminal",
                x: 176,
                y: 4,
                width: 68,
                height: 30,
                label: "Terminal",
                identifier: BottomPanelTab.terminal.accessibilityIdentifier
            ) {
                viewModel.selectBottomPanelTab(.terminal)
            }
            overridePanelButton(
                id: "debugConsole",
                x: 272,
                y: 4,
                width: 112,
                height: 30,
                label: "Debug Console",
                identifier: BottomPanelTab.debugConsole.accessibilityIdentifier
            ) {
                viewModel.selectBottomPanelTab(.debugConsole)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
    }

    private func checkpointIssuesBody(width: CGFloat, height: CGFloat) -> some View {
        let isPanelFocused = viewModel.focusedRegion == .bottomPanel
        let detailText = viewModel.selectedIssue?.detail
            ?? "Select a diagnostic to inspect its details."

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: height)

            // Tab labels: Output, Issues N, Terminal, Debug Console
            WorkbenchLabel(
                text: "Output",
                x: 18,
                y: 12,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "Issues   \(viewModel.issues.count)",
                x: 96,
                y: 12,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.link.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "Terminal",
                x: 189,
                y: 12,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "Debug Console",
                x: 290,
                y: 12,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )

            Rectangle()
                .fill(MinkPalette.link.color)
                .frame(width: 65, height: 2)
                .offset(x: 94, y: 36)

            WorkbenchIcon(
                .listFilter,
                x: width - 76,
                y: 11,
                width: 16,
                height: 16,
                tint: MinkPalette.sub.color
            )
            WorkbenchIcon(
                .x,
                x: width - 34,
                y: 11,
                width: 16,
                height: 16,
                tint: MinkPalette.sub.color
            )
            overridePanelButton(
                id: "issuesClose",
                x: width - 42,
                y: 5,
                width: 30,
                height: 30,
                label: "Close issues",
                identifier: "workbench.bottomPanel.close"
            ) {
                viewModel.bottomPanelVisible = false
            }

            // Issues body surface
            Rectangle()
                .fill(MinkPalette.console.color)
                .frame(width: width, height: max(0, height - 38))
                .offset(x: 0, y: 38)

            ForEach(Array(viewModel.issues.enumerated()), id: \.element.id) { index, issue in
                let rowY = 50 + CGFloat(index) * 34
                let isSelected = viewModel.selectedIssueId == issue.id
                let markerTint: Color = issue.severity == .error
                    ? MinkPalette.fail.color
                    : (issue.severity == .warning ? MinkPalette.warn.color : MinkPalette.link.color)

                if isSelected {
                    let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                    shape
                        .fill(MinkPalette.checkpointSelection.color)
                        .frame(width: max(0, width - 20), height: 32)
                        .offset(x: 10, y: rowY)
                    if isPanelFocused {
                        shape
                            .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 1)
                            .frame(width: max(0, width - 20), height: 32)
                            .offset(x: 10, y: rowY)
                    }
                }

                WorkbenchIcon(
                    .info,
                    x: 22,
                    y: rowY + 8,
                    width: 16,
                    height: 16,
                    tint: markerTint
                )

                WorkbenchLabel(
                    text: issue.code,
                    x: 51,
                    y: rowY + 8,
                    font: WorkbenchNSFonts.ui13Medium,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )

                WorkbenchLabel(
                    text: issue.message,
                    x: 148,
                    y: rowY + 8,
                    font: WorkbenchNSFonts.ui13Medium,
                    color: MinkPalette.ink.color,
                    accessibilityHidden: true
                )

                WorkbenchLabel(
                    text: issue.locationLabel,
                    x: max(148, width - 281),
                    y: rowY + 8,
                    font: WorkbenchNSFonts.ui13Medium,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )

                Button {
                    viewModel.selectIssue(issue.id)
                } label: {
                    Color.clear
                        .frame(width: max(0, width - 20), height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: 10, y: rowY)
                .accessibilityLabel("\(issue.code): \(issue.message), \(issue.locationLabel)")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("workbench.issues.row.\(issue.id)")
            }

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: max(0, width - 30), height: 1)
                .offset(x: 15, y: 134)

            WorkbenchLabel(
                text: detailText,
                x: 22,
                y: 150,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.sub.color
            )
            .accessibilityIdentifier("workbench.issues.detail")

            // Tab hit targets
            overridePanelButton(
                id: "output",
                x: 10,
                y: 4,
                width: 72,
                height: 30,
                label: "Output",
                identifier: BottomPanelTab.build.accessibilityIdentifier
            ) {
                viewModel.selectBottomPanelTab(.build)
            }
            overridePanelButton(
                id: "issues",
                x: 90,
                y: 4,
                width: 86,
                height: 30,
                label: "Issues",
                identifier: BottomPanelTab.issues.accessibilityIdentifier
            ) {
                viewModel.selectBottomPanelTab(.issues)
            }
            overridePanelButton(
                id: "terminal",
                x: 182,
                y: 4,
                width: 68,
                height: 30,
                label: "Terminal",
                identifier: BottomPanelTab.terminal.accessibilityIdentifier
            ) {
                viewModel.selectBottomPanelTab(.terminal)
            }
            overridePanelButton(
                id: "debugConsole",
                x: 282,
                y: 4,
                width: 112,
                height: 30,
                label: "Debug Console",
                identifier: BottomPanelTab.debugConsole.accessibilityIdentifier
            ) {
                viewModel.selectBottomPanelTab(.debugConsole)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
    }

    private func checkpointOutputLineColor(_ line: String) -> Color {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("Build succeeded") { return MinkPalette.pass.color }
        if trimmed.hasPrefix("Build failed") { return MinkPalette.fail.color }
        return MinkPalette.code.color
    }

    private func overridePanelButton(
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

    private var collapsedStripBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let stripLabels = "Issues    \(issueCount)          Output          Terminal          Debug Console"

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: height)

                if hoveredAction == "expand" {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 23, height: 22)
                        .offset(x: 11, y: 5)
                }

                WorkbenchIcon(
                    .chevronUp,
                    x: 15,
                    y: 8,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )

                WorkbenchLabel(
                    text: stripLabels,
                    x: 47,
                    y: 8,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )

                panelButton(
                    id: "expand",
                    x: 11,
                    y: 5,
                    width: 23,
                    height: 22,
                    label: "Expand bottom panel",
                    identifier: "workbench.bottomPanel.expand"
                ) {
                    viewModel.toggleBottomPanel()
                }

                collapsedStripTabButton(
                    tab: .issues,
                    label: "Issues, \(issueCount)",
                    x: 43,
                    width: 58
                )
                collapsedStripTabButton(
                    tab: .build,
                    label: "Output",
                    x: 118,
                    width: 54
                )
                collapsedStripTabButton(
                    tab: .terminal,
                    label: "Terminal",
                    x: 186,
                    width: 64
                )
                collapsedStripTabButton(
                    tab: .debugConsole,
                    label: "Debug Console",
                    x: 264,
                    width: 102
                )
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    private func collapsedStripTabButton(
        tab: BottomPanelTab,
        label: String,
        x: CGFloat,
        width: CGFloat
    ) -> some View {
        Button {
            viewModel.selectBottomPanelTab(tab)
            if !viewModel.bottomPanelVisible {
                viewModel.toggleBottomPanel()
            }
        } label: {
            Color.clear
                .frame(width: width, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x, y: 4)
        .accessibilityLabel(label)
        .accessibilityIdentifier("workbench.bottomPanel.collapsed.\(tab.rawValue)")
    }

    private var expandedBody: some View {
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

                if width < 444 {
                    Menu(viewModel.activeBottomPanelTab.title) {
                        ForEach(BottomPanelTab.allCases) { tab in
                            Button(tab.title) { viewModel.selectBottomPanelTab(tab) }
                        }
                    }
                    .frame(width: max(0, width - 150))
                    .offset(x: 10, y: 7)
                    .accessibilityLabel("Bottom panel")
                } else if let rect = selectedTabRect() {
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

                if width >= 444 {
                    // Tab labels
                    tabLabel(.debugConsole, x: 22)
                    tabLabel(.build, x: 139)
                    tabLabel(.issues, x: 190)
                    tabLabel(.terminal, x: 248)
                }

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

                if width >= 444 {
                    // Tab hit targets
                    tabButton(.debugConsole, x: 10, width: 112, height: 23)
                    tabButton(.build, x: 127, width: 53, height: 23)
                    tabButton(.issues, x: 178, width: 61, height: 23)
                    tabButton(.terminal, x: 236, width: 73, height: 23)
                }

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
                bottomPanelResizeHandle(width: width, height: height)
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    // MARK: - Divider resizing (#795)

    @ViewBuilder
    private func bottomPanelResizeHandle(width: CGFloat, height: CGFloat) -> some View {
        if width > 0 && height > 0 {
            WorkbenchPanelDivider(kind: .bottomPanel, size: height, preferred: viewModel.bottomPanelHeight,
                                  range: bottomPanelAccessibilityRange, setSize: viewModel.setBottomPanelHeight)
        }
    }

    private var bottomPanelAccessibilityRange: ClosedRange<CGFloat> {
        let lower = WorkbenchViewModel.minimumBottomPanelHeight
        let upper: CGFloat
        if let availableHeight {
            let minEditor = min(WorkbenchViewModel.minimumEditorHeight, max(0, availableHeight) * 0.45)
            let maxPanel = max(0, availableHeight - minEditor)
            upper = min(WorkbenchViewModel.maximumBottomPanelHeight, max(lower, maxPanel))
        } else {
            upper = WorkbenchViewModel.maximumBottomPanelHeight
        }
        return lower...max(lower, upper)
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
