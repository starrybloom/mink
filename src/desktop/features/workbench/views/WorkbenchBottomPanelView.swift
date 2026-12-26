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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.minkTextScale) private var environmentTextScale
    public let availableHeight: CGFloat?
    public let presentationMode: BottomPanelPresentationMode
    public let issueCount: Int
    public let style: WorkbenchBottomPanelStyle
    /// Opt into the live desktop tool header (28pt at default scale, #767)
    /// and text-driven row growth. When false at scale 1 the exported Pencil
    /// reference geometry is preserved for snapshot tests.
    public let usesLiveLayout: Bool
    /// Optional text scale override; nil resolves the app environment scale
    /// plus SwiftUI's dynamic type size.
    public let textScale: CGFloat?
    @State private var hoveredAction: String?
    @FocusState private var isPromptFocused: Bool

    public static let collapsedStripHeight: CGFloat = 32

    public init(
        viewModel: WorkbenchViewModel,
        availableHeight: CGFloat? = nil,
        presentationMode: BottomPanelPresentationMode = .expanded,
        issueCount: Int = 0,
        style: WorkbenchBottomPanelStyle = .standard,
        usesLiveLayout: Bool = false,
        textScale: CGFloat? = nil
    ) {
        self.viewModel = viewModel
        self.availableHeight = availableHeight
        self.presentationMode = presentationMode
        self.issueCount = issueCount
        self.style = style
        self.usesLiveLayout = usesLiveLayout
        self.textScale = textScale
    }

    /// Shared panel chrome metrics used by the bottom panel and (through
    /// `MinkTypography.toolHeaderHeight(forTextScale:)`) the Properties
    /// inspector. Reference defaults reproduce the 36pt snapshot header;
    /// live defaults use the 28pt tool header.
    public struct LayoutMetrics: Sendable, Equatable {
        public let usesLiveLayout: Bool
        public let scale: CGFloat
        public let headerHeight: CGFloat
        public let headerControlHeight: CGFloat
        public let rowHeight: CGFloat
        public let hairlineThickness: CGFloat
        public let collapsedStripHeight: CGFloat
    }

    public static func layoutMetrics(
        usesLiveLayout: Bool,
        textScale: CGFloat = 1
    ) -> LayoutMetrics {
        let scale = MinkTypography.clampedTextScale(textScale)
        let headerBase: CGFloat = usesLiveLayout ? MinkTypography.toolHeaderHeight : 36
        let headerHeight = ceil(headerBase * scale)
        let headerFont = MinkTypography.nsFont(
            size: 13 * scale,
            weight: .medium,
            family: .ui
        )
        let headerControlHeight: CGFloat
        if usesLiveLayout {
            headerControlHeight = max(
                ceil(22 * scale),
                MinkTypography.lineHeight(for: headerFont) + ceil(4 * scale)
            )
        } else {
            headerControlHeight = ceil(23 * scale)
        }
        let consoleFont = MinkTypography.nsFont(
            size: 13 * scale,
            weight: .regular,
            family: .monospaced
        )
        let rowHeight = max(
            ceil(22 * scale),
            MinkTypography.lineHeight(for: consoleFont) + ceil(4 * scale)
        )
        return LayoutMetrics(
            usesLiveLayout: usesLiveLayout,
            scale: scale,
            headerHeight: headerHeight,
            headerControlHeight: headerControlHeight,
            rowHeight: rowHeight,
            hairlineThickness: 1,
            collapsedStripHeight: collapsedStripHeight(forTextScale: scale)
        )
    }

    /// Height of the collapsed command strip for a given text scale. Hosts
    /// should pass this when live text grows beyond the 32pt reference strip.
    public static func collapsedStripHeight(forTextScale scale: CGFloat) -> CGFloat {
        max(28, ceil(32 * MinkTypography.clampedTextScale(scale)))
    }

    private var resolvedTextScale: CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: textScale,
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    private var isReferenceGeometry: Bool {
        !usesLiveLayout && resolvedTextScale == 1
    }

    public var body: some View {
        if isReferenceGeometry {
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
        } else {
            adaptiveBody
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
                viewModel.toggleBottomPanel()
            }

            if isOutputActive, let buildRun = viewModel.buildRun {
                BuildRunOutputPanelView(
                    viewModel: viewModel,
                    buildRun: buildRun,
                    width: width,
                    height: height,
                    topInset: 38
                )
            } else {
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

    private var showsSourceIssues: Bool {
        viewModel.languageStatus.state != "idle" || viewModel.issuesFilter.isActive
            || viewModel.issues.contains { $0.path != nil || $0.source == "XML" }
    }

    private func checkpointIssuesBody(width: CGFloat, height: CGFloat) -> some View {
        let isPanelFocused = viewModel.focusedRegion == .bottomPanel
        let detailText = viewModel.selectedIssue?.detail
            ?? "Select a diagnostic to inspect its details."
        let showsIssuesFilterControls = showsSourceIssues
        let filterHighlighted = viewModel.isIssuesFilterBarVisible || viewModel.issuesFilter.isActive
        let navWidth: CGFloat = 272
        let navStartX = width - 402
        let showsNavigation = showsSourceIssues
            && !viewModel.isIssuesFilterBarVisible
            && !viewModel.filteredIssues.isEmpty
            && navStartX >= 370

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
                tint: filterHighlighted ? MinkPalette.link.color : MinkPalette.sub.color
            )
            if showsIssuesFilterControls {
                overridePanelButton(
                    id: "issuesFilter",
                    x: width - 84,
                    y: 5,
                    width: 30,
                    height: 30,
                    label: viewModel.isIssuesFilterBarVisible ? "Hide filter bar" : "Filter issues",
                    identifier: "workbench.issues.filter.toggle"
                ) {
                    viewModel.toggleIssueFilterBar()
                }
            }
            if showsNavigation {
                WorkbenchIssueNavigationControls(viewModel: viewModel, scale: 1)
                    .frame(width: navWidth, height: 25, alignment: .leading)
                    .offset(x: navStartX, y: 6)
            }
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
                viewModel.toggleBottomPanel()
            }

            if showsSourceIssues {
                // #64: Issues by source (`FvtJX` / `mOlId` / `blUQS`).
                WorkbenchIssuesBySourceBodyView(
                    viewModel: viewModel,
                    width: width,
                    height: height,
                    topInset: 38
                )
            } else {
                // Legacy demo Issues surface (hidden once a language service is active).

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

    // MARK: - Live / scaled adaptive layout (#765, #767, #794)

    private struct AdaptiveTabItem: Identifiable {
        let tab: BottomPanelTab
        let title: String
        let rect: CGRect
        let labelX: CGFloat
        let labelY: CGFloat
        let font: NSFont
        var id: String { tab.rawValue }
    }

    private struct AdaptiveTabLayout {
        let items: [AdaptiveTabItem]
        let fits: Bool
    }

    private struct AdaptiveCollapsedTab: Identifiable {
        let tab: BottomPanelTab
        let title: String
        let accessibilityLabel: String
        let x: CGFloat
        let width: CGFloat
        var id: String { tab.rawValue }
    }

    private static func adaptiveCollapsedTabs(
        font: NSFont,
        issueCount: Int,
        startX: CGFloat,
        padding: CGFloat,
        gap: CGFloat
    ) -> [AdaptiveCollapsedTab] {
        let entries: [(BottomPanelTab, String, String)] = [
            (.issues, "Issues    \(issueCount)", "Issues, \(issueCount)"),
            (.build, "Output", "Output"),
            (.terminal, "Terminal", "Terminal"),
            (.debugConsole, "Debug Console", "Debug Console"),
        ]
        var result: [AdaptiveCollapsedTab] = []
        var cursorX = startX
        for entry in entries {
            let labelWidth = ceil(MinkTypography.measuredTextWidth(entry.1, font: font))
            let width = max(labelWidth + 2 * padding, 1)
            result.append(
                AdaptiveCollapsedTab(
                    tab: entry.0,
                    title: entry.1,
                    accessibilityLabel: entry.2,
                    x: cursorX,
                    width: width
                )
            )
            cursorX += width + gap
        }
        return result
    }

    private struct AdaptiveTrailingLayout {
        let buttonSize: CGFloat
        let buttonY: CGFloat
        let iconSize: CGFloat
        let iconY: CGFloat
        let spacing: CGFloat
        let filterX: CGFloat
        let clearX: CGFloat
        let collapseX: CGFloat
        let closeX: CGFloat
        let reserveWidth: CGFloat

        func iconX(forButtonX buttonX: CGFloat) -> CGFloat {
            buttonX + round((buttonSize - iconSize) / 2)
        }
    }

    private static func adaptiveTrailingLayout(
        width: CGFloat,
        metrics: LayoutMetrics
    ) -> AdaptiveTrailingLayout {
        let scale = metrics.scale
        let buttonSize = metrics.headerControlHeight
        let spacing = ceil(32 * scale)
        let rightInset = ceil(12 * scale)
        let closeX = width - rightInset - buttonSize
        let collapseX = closeX - spacing
        let clearX = collapseX - spacing
        let filterX = clearX - spacing
        let iconSize = ceil(15 * scale)
        let buttonY = round((metrics.headerHeight - buttonSize) / 2)
        let iconY = buttonY + round((buttonSize - iconSize) / 2)
        let reserveWidth = rightInset + buttonSize + 3 * spacing + ceil(8 * scale)
        return AdaptiveTrailingLayout(
            buttonSize: buttonSize,
            buttonY: buttonY,
            iconSize: iconSize,
            iconY: iconY,
            spacing: spacing,
            filterX: filterX,
            clearX: clearX,
            collapseX: collapseX,
            closeX: closeX,
            reserveWidth: reserveWidth
        )
    }

    private static func adaptiveTabLayout(
        style: WorkbenchBottomPanelStyle,
        activeTab: BottomPanelTab,
        issueCount: Int,
        width: CGFloat,
        trailingReserve: CGFloat,
        metrics: LayoutMetrics
    ) -> AdaptiveTabLayout {
        let scale = metrics.scale
        let isCheckpoint = style == .checkpointOutput
        let baseSize: CGFloat = isCheckpoint ? 13 : 12
        let regularFont = MinkTypography.nsFont(
            size: baseSize * scale,
            weight: isCheckpoint ? .medium : .regular,
            family: .ui
        )
        let activeFont = isCheckpoint
            ? MinkTypography.nsFont(size: baseSize * scale, weight: .semibold, family: .ui)
            : regularFont
        let order: [BottomPanelTab] = isCheckpoint
            ? [.build, .issues, .terminal, .debugConsole, .debugTools]
            : [.debugConsole, .build, .issues, .terminal, .debugTools]
        let padding = ceil(12 * scale)
        let gap = ceil(5 * scale)
        let startX = ceil(10 * scale)
        let maxControlHeight = max(
            metrics.headerControlHeight,
            MinkTypography.lineHeight(for: activeFont) + ceil(4 * scale)
        )
        let controlHeight = min(maxControlHeight, max(metrics.headerHeight - ceil(4 * scale), 1))
        let controlY = round((metrics.headerHeight - controlHeight) / 2)

        var items: [AdaptiveTabItem] = []
        var cursorX = startX
        for tab in order {
            let title: String
            if isCheckpoint {
                switch tab {
                case .build:
                    title = "Output"
                case .issues:
                    title = issueCount > 0 ? "Issues   \(issueCount)" : "Issues"
                case .terminal, .debugConsole, .debugTools:
                    title = tab.title
                }
            } else {
                title = tab.title
            }
            // Measure with the active weight so tab widths never shift when
            // switching tools, keeping the header a stable common frame (#794).
            let measuredWidth = MinkTypography.measuredTextWidth(title, font: activeFont)
            let itemWidth = ceil(measuredWidth + 2 * padding)
            let rect = CGRect(x: cursorX, y: controlY, width: itemWidth, height: controlHeight)
            let font = (isCheckpoint && tab == activeTab) ? activeFont : regularFont
            let lineHeight = MinkTypography.lineHeight(for: font)
            let labelY = round(rect.midY - lineHeight / 2)
            items.append(
                AdaptiveTabItem(
                    tab: tab,
                    title: title,
                    rect: rect,
                    labelX: cursorX + padding,
                    labelY: labelY,
                    font: font
                )
            )
            cursorX += itemWidth + gap
        }
        let usedWidth = max(0, cursorX - gap)
        let availableWidth = max(0, width - trailingReserve)
        return AdaptiveTabLayout(items: items, fits: width > 0 && usedWidth <= availableWidth)
    }

    @ViewBuilder
    private var adaptiveBody: some View {
        let scale = resolvedTextScale
        let metrics = Self.layoutMetrics(usesLiveLayout: usesLiveLayout, textScale: scale)
        switch presentationMode {
        case .expanded:
            if style == .checkpointOutput {
                adaptiveCheckpointOutputBody(metrics: metrics, scale: scale)
            } else {
                adaptiveExpandedBody(metrics: metrics, scale: scale)
            }
        case .collapsedStrip:
            adaptiveCollapsedStripBody(metrics: metrics, scale: scale)
        }
    }

    private func adaptiveExpandedBody(metrics: LayoutMetrics, scale: CGFloat) -> some View {
        let headerHeight = metrics.headerHeight
        return GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let height = max(0, proxy.size.height)
            let trailing = Self.adaptiveTrailingLayout(width: width, metrics: metrics)
            let tabLayout = Self.adaptiveTabLayout(
                style: .standard,
                activeTab: viewModel.activeBottomPanelTab,
                issueCount: issueCount,
                width: width,
                trailingReserve: trailing.reserveWidth,
                metrics: metrics
            )
            let showsMenu = !tabLayout.fits
            let activeItem = tabLayout.items.first { $0.tab == viewModel.activeBottomPanelTab }

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.console.color)
                    .frame(width: width, height: height)

                // Header toolbar
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: headerHeight)

                if showsMenu {
                    Menu(viewModel.activeBottomPanelTab.title) {
                        ForEach(BottomPanelTab.allCases) { tab in
                            Button(tab.title) { viewModel.selectBottomPanelTab(tab) }
                        }
                    }
                    .frame(width: max(0, width - trailing.reserveWidth - ceil(20 * scale)))
                    .offset(
                        x: ceil(10 * scale),
                        y: round((headerHeight - metrics.headerControlHeight) / 2)
                    )
                    .accessibilityLabel("Bottom panel")
                    .help("Bottom panel")
                } else if let activeItem {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.selectedConsole.color)
                        .frame(width: activeItem.rect.width, height: activeItem.rect.height)
                        .offset(x: activeItem.rect.minX, y: activeItem.rect.minY)
                }

                // Single crisp top splitter hairline between editor and panel.
                Rectangle()
                    .fill(WorkbenchColors.tabDivider)
                    .frame(width: width, height: metrics.hairlineThickness)
                    .offset(x: 0, y: 0)
                    .accessibilityHidden(true)

                if !showsMenu {
                    ForEach(tabLayout.items) { item in
                        WorkbenchLabel(
                            text: item.title,
                            x: item.labelX,
                            y: item.labelY,
                            font: item.font,
                            color: item.tab == viewModel.activeBottomPanelTab
                                ? MinkPalette.ink.color
                                : MinkPalette.sub.color,
                            accessibilityHidden: true
                        )
                    }
                }

                adaptiveHoverPill(id: "filter", x: trailing.filterX, layout: trailing)
                adaptiveHoverPill(id: "clear", x: trailing.clearX, layout: trailing)
                adaptiveHoverPill(id: "collapse", x: trailing.collapseX, layout: trailing)
                adaptiveHoverPill(id: "close", x: trailing.closeX, layout: trailing)

                adaptiveActionIcon(.listFilter, buttonX: trailing.filterX, trailing: trailing)
                adaptiveActionIcon(.trash2, buttonX: trailing.clearX, trailing: trailing)
                adaptiveActionIcon(.chevronUp, buttonX: trailing.collapseX, trailing: trailing)
                adaptiveActionIcon(.x, buttonX: trailing.closeX, trailing: trailing)

                switch viewModel.activeBottomPanelTab {
                case .debugConsole:
                    if usesLiveLayout || rendersDebugConsoleController {
                        DebugConsoleImmediateView(
                            controller: viewModel.debugController,
                            legacyFallbackEntries: viewModel.consoleLogs
                        )
                        .frame(width: width, height: max(0, height - metrics.headerHeight), alignment: .topLeading)
                        .offset(x: 0, y: metrics.headerHeight)
                    } else {
                        adaptiveDebugConsoleBody(
                            width: width,
                            height: height,
                            metrics: metrics,
                            scale: scale
                        )
                    }
                case .debugTools:
                    debugToolsBody(topInset: metrics.headerHeight)
                case .build:
                    if let buildRun = viewModel.buildRun {
                        BuildRunOutputPanelView(
                            viewModel: viewModel,
                            buildRun: buildRun,
                            width: width,
                            height: height,
                            topInset: metrics.headerHeight,
                            scale: scale
                        )
                    } else {
                        adaptiveStandardBuildBody(
                            width: width,
                            height: height,
                            metrics: metrics,
                            scale: scale
                        )
                    }
                case .issues:
                    if showsSourceIssues {
                        WorkbenchIssuesBySourceBodyView(
                            viewModel: viewModel,
                            width: width,
                            height: height,
                            topInset: metrics.headerHeight,
                            scale: scale
                        )
                    } else {
                        adaptiveEmptyTabBody(
                            icon: .circleCheck,
                            title: "No issues detected",
                            subtitle: "0 errors, 0 warnings across the workspace.",
                            width: width,
                            height: height,
                            metrics: metrics,
                            scale: scale
                        )
                    }
                case .terminal:
                    adaptiveEmptyTabBody(
                        icon: .chevronRight,
                        title: "Terminal ready",
                        subtitle: "Start a shell session in the workspace directory.",
                        width: width,
                        height: height,
                        metrics: metrics,
                        scale: scale
                    )
                }

                if !showsMenu {
                    ForEach(tabLayout.items) { item in
                        tabButton(
                            item.tab,
                            x: item.rect.minX,
                            y: item.rect.minY,
                            width: item.rect.width,
                            height: item.rect.height
                        )
                    }
                }

                panelButton(
                    id: "filter",
                    x: trailing.filterX,
                    y: trailing.buttonY,
                    width: trailing.buttonSize,
                    height: trailing.buttonSize,
                    label: viewModel.activeBottomPanelTab == .issues ? "Filter issues" : "Filter console",
                    identifier: "workbench.bottomPanel.filter"
                ) {
                    if viewModel.activeBottomPanelTab == .issues {
                        viewModel.toggleIssueFilterBar()
                    }
                }

                panelButton(
                    id: "clear",
                    x: trailing.clearX,
                    y: trailing.buttonY,
                    width: trailing.buttonSize,
                    height: trailing.buttonSize,
                    label: "Clear console",
                    identifier: "workbench.bottomPanel.clear"
                ) {
                    clearActivePanelLogs()
                }

                panelButton(
                    id: "collapse",
                    x: trailing.collapseX,
                    y: trailing.buttonY,
                    width: trailing.buttonSize,
                    height: trailing.buttonSize,
                    label: "Collapse panel",
                    identifier: "workbench.bottomPanel.collapse"
                ) {
                    viewModel.toggleBottomPanel()
                }

                panelButton(
                    id: "close",
                    x: trailing.closeX,
                    y: trailing.buttonY,
                    width: trailing.buttonSize,
                    height: trailing.buttonSize,
                    label: "Close panel",
                    identifier: "workbench.bottomPanel.close"
                ) {
                    viewModel.toggleBottomPanel()
                }

                if width > 0 && height > 0 {
                    bottomPanelResizeHandle(width: width, height: height)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    @ViewBuilder
    private func adaptiveHoverPill(
        id: String,
        x: CGFloat,
        layout: AdaptiveTrailingLayout
    ) -> some View {
        if hoveredAction == id {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(MinkPalette.hoverHighlightFill.color)
                .frame(width: layout.buttonSize, height: layout.buttonSize)
                .offset(x: x, y: layout.buttonY)
        }
    }

    private func adaptiveActionIcon(
        _ icon: MinkIconName,
        buttonX: CGFloat,
        trailing: AdaptiveTrailingLayout
    ) -> some View {
        WorkbenchIcon(
            icon,
            x: trailing.iconX(forButtonX: buttonX),
            y: trailing.iconY,
            width: trailing.iconSize,
            height: trailing.iconSize,
            tint: MinkPalette.sub.color
        )
    }

    private func adaptiveCheckpointOutputBody(metrics: LayoutMetrics, scale: CGFloat) -> some View {
        let headerHeight = metrics.headerHeight
        return GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let height = max(0, proxy.size.height)
            let activeTab = viewModel.activeBottomPanelTab
            let isIssues = activeTab == .issues
            let showsIssuesFilterControls = isIssues && showsSourceIssues
            let headerFont = MinkTypography.nsFont(size: 13 * scale, weight: .medium, family: .ui)
            let closeSize = max(
                ceil(28 * scale),
                MinkTypography.lineHeight(for: headerFont) + ceil(8 * scale)
            )
            let rightInset = ceil(6 * scale)
            let filterReserve = showsIssuesFilterControls ? ceil(42 * scale) : 0
            let trailingReserve = rightInset + closeSize + ceil(8 * scale) + filterReserve
            let tabLayout = Self.adaptiveTabLayout(
                style: .checkpointOutput,
                activeTab: activeTab,
                issueCount: viewModel.issues.count,
                width: width,
                trailingReserve: trailingReserve,
                metrics: metrics
            )
            let activeItem = tabLayout.items.first { $0.tab == activeTab }
            let showsMenu = !tabLayout.fits
            let isPanelFocused = viewModel.focusedRegion == .bottomPanel
            let iconSize = ceil(16 * scale)
            let closeX = width - rightInset - closeSize
            let closeY = round((headerHeight - closeSize) / 2)
            let filterButtonX = closeX - ceil(42 * scale)
            let filterHighlighted = viewModel.isIssuesFilterBarVisible || viewModel.issuesFilter.isActive
            let navWidth = 272 * scale
            let navX = closeX - ceil(96 * scale) - navWidth
            let lastTabRight = tabLayout.items.last?.rect.maxX ?? 0
            let showsNavigation = showsIssuesFilterControls
                && !viewModel.isIssuesFilterBarVisible
                && !viewModel.filteredIssues.isEmpty
                && navX >= lastTabRight + ceil(12 * scale)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: height)

                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: width, height: metrics.hairlineThickness)
                    .offset(x: 0, y: 0)
                    .accessibilityHidden(true)

                switch activeTab {
                case .issues:
                    adaptiveCheckpointIssuesContent(
                        width: width,
                        height: height,
                        metrics: metrics,
                        scale: scale
                    )
                case .build:
                    adaptiveCheckpointBuildContent(
                        width: width,
                        height: height,
                        metrics: metrics,
                        scale: scale
                    )
                case .debugConsole:
                    if usesLiveLayout || rendersDebugConsoleController {
                        DebugConsoleImmediateView(
                            controller: viewModel.debugController,
                            legacyFallbackEntries: viewModel.consoleLogs
                        )
                        .frame(width: width, height: max(0, height - metrics.headerHeight), alignment: .topLeading)
                        .offset(x: 0, y: metrics.headerHeight)
                    } else {
                        adaptiveCheckpointBuildContent(
                            width: width,
                            height: height,
                            metrics: metrics,
                            scale: scale
                        )
                    }
                case .debugTools:
                    debugToolsBody(topInset: metrics.headerHeight)
                case .terminal:
                    if usesLiveLayout {
                        adaptiveEmptyTabBody(
                            icon: .chevronRight,
                            title: "Terminal ready",
                            subtitle: "Start a shell session in the workspace directory.",
                            width: width,
                            height: height,
                            metrics: metrics,
                            scale: scale
                        )
                    } else {
                        adaptiveCheckpointBuildContent(
                            width: width,
                            height: height,
                            metrics: metrics,
                            scale: scale
                        )
                    }
                }

                if showsMenu {
                    Menu(tabTitle(for: activeTab)) {
                        ForEach(BottomPanelTab.allCases) { tab in
                            Button(tabTitle(for: tab)) { viewModel.selectBottomPanelTab(tab) }
                        }
                    }
                    .frame(width: max(0, width - trailingReserve - ceil(20 * scale)))
                    .offset(
                        x: ceil(10 * scale),
                        y: round((headerHeight - metrics.headerControlHeight) / 2)
                    )
                    .accessibilityLabel("Bottom panel")
                    .help("Bottom panel")
                } else {
                    ForEach(tabLayout.items) { item in
                        WorkbenchLabel(
                            text: item.title,
                            x: item.labelX,
                            y: item.labelY,
                            font: item.font,
                            color: item.tab == activeTab ? MinkPalette.link.color : MinkPalette.sub.color,
                            accessibilityHidden: true
                        )
                    }
                }

                if !showsMenu, let activeItem {
                    Rectangle()
                        .fill(MinkPalette.link.color)
                        .frame(
                            width: max(0, activeItem.rect.width - ceil(21 * scale)),
                            height: 2
                        )
                        .offset(
                            x: activeItem.rect.minX + ceil(6 * scale),
                            y: max(0, headerHeight - 2)
                        )
                        .accessibilityHidden(true)

                    if isPanelFocused {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                            .frame(
                                width: max(0, activeItem.rect.width - 4),
                                height: max(0, activeItem.rect.height - 4)
                            )
                            .offset(x: activeItem.rect.minX + 2, y: activeItem.rect.minY + 2)
                            .accessibilityHidden(true)
                    }
                }

                if showsIssuesFilterControls {
                    WorkbenchIcon(
                        .listFilter,
                        x: filterButtonX + round((closeSize - iconSize) / 2),
                        y: closeY + round((closeSize - iconSize) / 2),
                        width: iconSize,
                        height: iconSize,
                        tint: filterHighlighted ? MinkPalette.link.color : MinkPalette.sub.color
                    )
                    overridePanelButton(
                        id: "issuesFilter",
                        x: filterButtonX,
                        y: closeY,
                        width: closeSize,
                        height: closeSize,
                        label: viewModel.isIssuesFilterBarVisible ? "Hide filter bar" : "Filter issues",
                        identifier: "workbench.issues.filter.toggle"
                    ) {
                        viewModel.toggleIssueFilterBar()
                    }
                }
                if showsNavigation {
                    WorkbenchIssueNavigationControls(viewModel: viewModel, scale: scale)
                        .frame(width: navWidth, height: 25 * scale, alignment: .leading)
                        .offset(
                            x: navX,
                            y: round((headerHeight - 25 * scale) / 2)
                        )
                }
                WorkbenchIcon(
                    .x,
                    x: closeX + round((closeSize - iconSize) / 2),
                    y: closeY + round((closeSize - iconSize) / 2),
                    width: iconSize,
                    height: iconSize,
                    tint: MinkPalette.sub.color
                )
                overridePanelButton(
                    id: isIssues ? "issuesClose" : "outputClose",
                    x: closeX,
                    y: closeY,
                    width: closeSize,
                    height: closeSize,
                    label: isIssues ? "Close issues" : "Close output",
                    identifier: "workbench.bottomPanel.close"
                ) {
                    viewModel.toggleBottomPanel()
                }

                if !showsMenu {
                    ForEach(tabLayout.items) { item in
                        overridePanelButton(
                            id: item.tab.rawValue,
                            x: item.rect.minX,
                            y: item.rect.minY,
                            width: item.rect.width,
                            height: item.rect.height,
                            label: item.tab.title,
                            identifier: item.tab.accessibilityIdentifier
                        ) {
                            viewModel.selectBottomPanelTab(item.tab)
                        }
                    }
                }

                if width > 0 && height > 0 {
                    bottomPanelResizeHandle(width: width, height: height)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    private func tabTitle(for tab: BottomPanelTab) -> String {
        tab == .build ? "Output" : tab.title
    }

    @ViewBuilder
    private func adaptiveStandardBuildBody(
        width: CGFloat,
        height: CGFloat,
        metrics: LayoutMetrics,
        scale: CGFloat
    ) -> some View {
        let tools = viewModel.workspaceTools
        let operationCount = tools?.operations.count ?? 0
        let hasOutput = !viewModel.outputLines.isEmpty
        if operationCount == 0 && !hasOutput {
            adaptiveEmptyTabBody(
                icon: .hammer,
                title: "No build output yet",
                subtitle: "Run a build to inspect compiler diagnostics and timing.",
                width: width,
                height: height,
                metrics: metrics,
                scale: scale
            )
        } else {
            let contentTop = metrics.headerHeight
            let contentHeight = max(0, height - contentTop)
            let operationsHeight: CGFloat = operationCount > 0
                ? min(CGFloat(operationCount) * 28, max(0, contentHeight * 0.55))
                : 0
            let font = MinkTypography.nsFont(size: 13 * scale, weight: .regular, family: .monospaced)
            VStack(alignment: .leading, spacing: 0) {
                if let tools, operationCount > 0 {
                    WorkspaceToolOperationsView(tools: tools)
                        .frame(height: operationsHeight, alignment: .topLeading)
                        .clipped()
                }
                if hasOutput {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: ceil(4 * scale)) {
                            ForEach(viewModel.outputLines.indices, id: \.self) { index in
                                let line = viewModel.outputLines[index]
                                MinkCrispText(
                                    line,
                                    font: font,
                                    color: checkpointOutputLineColor(line),
                                    horizontalAlignment: .leading,
                                    lineLimit: nil,
                                    truncationMode: .tail,
                                    accessibilityHidden: true
                                )
                            }
                        }
                        .padding(.horizontal, ceil(18 * scale))
                        .padding(.vertical, ceil(10 * scale))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(width: width, height: contentHeight, alignment: .topLeading)
            .offset(x: 0, y: contentTop)
        }
    }

    @ViewBuilder
    private func adaptiveCheckpointBuildContent(
        width: CGFloat,
        height: CGFloat,
        metrics: LayoutMetrics,
        scale: CGFloat
    ) -> some View {
        if viewModel.activeBottomPanelTab == .build, let buildRun = viewModel.buildRun {
            BuildRunOutputPanelView(
                viewModel: viewModel,
                buildRun: buildRun,
                width: width,
                height: height,
                topInset: metrics.headerHeight,
                scale: scale
            )
        } else {
            legacyAdaptiveCheckpointBuildContent(
                width: width,
                height: height,
                metrics: metrics,
                scale: scale
            )
        }
    }

    @ViewBuilder
    private func legacyAdaptiveCheckpointBuildContent(
        width: CGFloat,
        height: CGFloat,
        metrics: LayoutMetrics,
        scale: CGFloat
    ) -> some View {
        let contentTop = metrics.headerHeight
        let tools = viewModel.workspaceTools
        let operationCount = tools?.operations.count ?? 0
        let contentHeight = max(0, height - contentTop)
        let operationsHeight: CGFloat = operationCount > 0
            ? min(CGFloat(operationCount) * 28, max(0, contentHeight * 0.55))
            : 0
        Rectangle()
            .fill(MinkPalette.console.color)
            .frame(width: width, height: contentHeight)
            .offset(x: 0, y: contentTop)

        if let tools, operationCount > 0 {
            WorkspaceToolOperationsView(tools: tools)
                .frame(width: width, height: operationsHeight, alignment: .topLeading)
                .offset(x: 0, y: contentTop)
                .clipped()
        }

        if viewModel.activeBottomPanelTab == .build {
            let font = MinkTypography.nsFont(size: 13 * scale, weight: .regular, family: .monospaced)
            let rowPitch = max(
                ceil(24 * scale),
                MinkTypography.lineHeight(for: font) + ceil(4 * scale)
            )
            let inset = ceil(18 * scale)
            let firstY = contentTop + operationsHeight + ceil((operationCount > 0 ? 8 : 13) * scale)
            ForEach(Array(viewModel.outputLines.enumerated()), id: \.offset) { index, line in
                WorkbenchLabel(
                    text: line,
                    x: inset,
                    y: firstY + CGFloat(index) * rowPitch,
                    font: font,
                    color: checkpointOutputLineColor(line),
                    width: max(0, width - 2 * inset),
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
            }
        }
    }

    @ViewBuilder
    private func adaptiveCheckpointIssuesContent(
        width: CGFloat,
        height: CGFloat,
        metrics: LayoutMetrics,
        scale: CGFloat
    ) -> some View {
        if showsSourceIssues {
            // #64: Issues by source with live text scaling.
            WorkbenchIssuesBySourceBodyView(
                viewModel: viewModel,
                width: width,
                height: height,
                topInset: metrics.headerHeight,
                scale: scale
            )
        } else {
            adaptiveLegacyCheckpointIssuesContent(
                width: width,
                height: height,
                metrics: metrics,
                scale: scale
            )
        }
    }

    @ViewBuilder
    private func adaptiveLegacyCheckpointIssuesContent(
        width: CGFloat,
        height: CGFloat,
        metrics: LayoutMetrics,
        scale: CGFloat
    ) -> some View {
        let contentTop = metrics.headerHeight
        let font = MinkTypography.nsFont(size: 13 * scale, weight: .medium, family: .ui)
        let lineHeight = MinkTypography.lineHeight(for: font)
        let rowPitch = max(ceil(34 * scale), lineHeight + ceil(12 * scale))
        let rowHeight = max(ceil(32 * scale), rowPitch - ceil(2 * scale))
        let rowX = ceil(10 * scale)
        let rowWidth = max(0, width - 2 * rowX)
        let insetX = ceil(22 * scale)
        let iconSize = ceil(16 * scale)
        let firstRowY = contentTop + ceil(12 * scale)
        let codeX = insetX + iconSize + ceil(13 * scale)
        let maxCodeWidth = ceil(
            viewModel.issues.map { MinkTypography.measuredTextWidth($0.code, font: font) }.max() ?? 0
        )
        let maxLocationWidth = ceil(
            viewModel.issues.map {
                MinkTypography.measuredTextWidth($0.locationLabel, font: font)
            }.max() ?? 0
        )
        let messageX = codeX + maxCodeWidth + ceil(18 * scale)
        let rightAlignedLocationX = width - insetX - maxLocationWidth
        let locationX = max(messageX, min(rightAlignedLocationX, max(insetX, width - insetX)))
        let messageWidth = max(0, locationX - messageX - ceil(12 * scale))
        let locationWidth = max(0, width - insetX - locationX)
        let textYOffset = round((rowHeight - lineHeight) / 2)
        let isPanelFocused = viewModel.focusedRegion == .bottomPanel
        let detailDividerY = firstRowY
            + CGFloat(max(viewModel.issues.count, 1)) * rowPitch
            + ceil(8 * scale)
        let detailY = detailDividerY + ceil(16 * scale)
        let detailText = viewModel.selectedIssue?.detail
            ?? "Select a diagnostic to inspect its details."

        Rectangle()
            .fill(MinkPalette.console.color)
            .frame(width: width, height: max(0, height - contentTop))
            .offset(x: 0, y: contentTop)

        ForEach(Array(viewModel.issues.enumerated()), id: \.element.id) { index, issue in
            let rowY = firstRowY + CGFloat(index) * rowPitch
            let isSelected = viewModel.selectedIssueId == issue.id
            let markerTint: Color = issue.severity == .error
                ? MinkPalette.fail.color
                : (issue.severity == .warning ? MinkPalette.warn.color : MinkPalette.link.color)

            if isSelected {
                let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                shape
                    .fill(MinkPalette.checkpointSelection.color)
                    .frame(width: rowWidth, height: rowHeight)
                    .offset(x: rowX, y: rowY)
                if isPanelFocused {
                    shape
                        .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 1)
                        .frame(width: rowWidth, height: rowHeight)
                        .offset(x: rowX, y: rowY)
                }
            }

            WorkbenchIcon(
                .info,
                x: insetX,
                y: rowY + round((rowHeight - iconSize) / 2),
                width: iconSize,
                height: iconSize,
                tint: markerTint
            )

            WorkbenchLabel(
                text: issue.code,
                x: codeX,
                y: rowY + textYOffset,
                font: font,
                color: MinkPalette.sub.color,
                width: max(0, maxCodeWidth + ceil(4 * scale)),
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )

            WorkbenchLabel(
                text: issue.message,
                x: messageX,
                y: rowY + textYOffset,
                font: font,
                color: MinkPalette.ink.color,
                width: messageWidth,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )

            WorkbenchLabel(
                text: issue.locationLabel,
                x: locationX,
                y: rowY + textYOffset,
                font: font,
                color: MinkPalette.sub.color,
                width: locationWidth,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )

            Button {
                viewModel.selectIssue(issue.id)
            } label: {
                Color.clear
                    .frame(width: rowWidth, height: rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: rowX, y: rowY)
            .accessibilityLabel("\(issue.code): \(issue.message), \(issue.locationLabel)")
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.issues.row.\(issue.id)")
        }

        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(width: max(0, width - ceil(30 * scale)), height: metrics.hairlineThickness)
            .offset(x: ceil(15 * scale), y: detailDividerY)
            .accessibilityHidden(true)

        WorkbenchLabel(
            text: detailText,
            x: ceil(22 * scale),
            y: detailY,
            font: font,
            color: MinkPalette.sub.color,
            width: max(0, width - ceil(44 * scale)),
            alignment: .leading,
            truncationMode: .tail
        )
        .accessibilityIdentifier("workbench.issues.detail")
    }

    @ViewBuilder
    private func adaptiveDebugConsoleBody(
        width: CGFloat,
        height: CGFloat,
        metrics: LayoutMetrics,
        scale: CGFloat
    ) -> some View {
        let font = MinkTypography.nsFont(size: 13 * scale, weight: .regular, family: .monospaced)
        let lineHeight = MinkTypography.lineHeight(for: font)
        let rowHeight = max(metrics.rowHeight, lineHeight + ceil(4 * scale))
        let headerHeight = metrics.headerHeight
        let promptAreaHeight = max(ceil(28 * scale), lineHeight + ceil(10 * scale))
        let promptY = max(headerHeight + ceil(8 * scale), height - promptAreaHeight)
        let logsTop = headerHeight + ceil(4 * scale)
        let logsHeight = max(0, (promptY - ceil(5 * scale)) - logsTop)
        let logsContentHeight = max(
            logsHeight,
            ceil(4 * scale) + CGFloat(viewModel.consoleLogs.count) * rowHeight
        )
        let timestampX = ceil(19 * scale)
        let timestampWidth = ceil(
            viewModel.consoleLogs.map {
                MinkTypography.measuredTextWidth($0.timestamp, font: font)
            }.max() ?? 0
        )
        let categoryWidth = ceil(
            viewModel.consoleLogs.map {
                MinkTypography.measuredTextWidth($0.categoryLabel, font: font)
            }.max() ?? 0
        )
        let categoryX = timestampX + timestampWidth + ceil(14 * scale)
        let messageX = categoryX + categoryWidth + ceil(16 * scale)
        let messageWidth = max(0, width - messageX - ceil(19 * scale))
        let textYOffset = round((rowHeight - lineHeight) / 2)
        let promptIconSize = ceil(15 * scale)
        let promptFont = MinkTypography.font(size: 13 * scale, weight: .regular, family: .monospaced)
        let textX = ceil(43 * scale)

        ScrollView(.vertical) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(viewModel.consoleLogs.enumerated()), id: \.element.id) { index, entry in
                    let rowY = ceil(4 * scale) + CGFloat(index) * rowHeight
                    WorkbenchLabel(
                        text: entry.timestamp,
                        x: timestampX,
                        y: rowY + textYOffset,
                        font: font,
                        color: WorkbenchColors.consoleTimestamp,
                        width: max(0, timestampWidth + ceil(4 * scale)),
                        alignment: .leading,
                        truncationMode: .tail
                    )
                    WorkbenchLabel(
                        text: entry.categoryLabel,
                        x: categoryX,
                        y: rowY + textYOffset,
                        font: font,
                        color: categoryColor(entry.category),
                        width: max(0, categoryWidth + ceil(4 * scale)),
                        alignment: .leading,
                        truncationMode: .tail
                    )
                    WorkbenchLabel(
                        text: entry.message,
                        x: messageX,
                        y: rowY + textYOffset,
                        font: font,
                        color: entry.isEmphasized ? MinkPalette.iconCSharp.color : MinkPalette.ink.color,
                        width: messageWidth,
                        alignment: .leading,
                        truncationMode: .tail
                    )
                }
            }
            .frame(width: width, height: logsContentHeight, alignment: .topLeading)
        }
        .scrollIndicators(logsContentHeight > logsHeight ? .automatic : .never)
        .frame(width: width, height: logsHeight, alignment: .topLeading)
        .offset(x: 0, y: logsTop)

        WorkbenchIcon(
            .chevronRight,
            x: ceil(17 * scale),
            y: promptY + round((lineHeight - promptIconSize) / 2),
            width: promptIconSize,
            height: promptIconSize,
            tint: MinkPalette.iconProject.color
        )
        if !isPromptFocused && viewModel.consoleDraft.isEmpty {
            Rectangle()
                .fill(MinkPalette.iconProject.color)
                .frame(width: 1, height: lineHeight)
                .offset(x: textX - ceil(4 * scale), y: promptY)
        }
        if viewModel.consoleDraft.isEmpty {
            WorkbenchLabel(
                text: "Evaluate expression",
                x: textX,
                y: promptY,
                font: font,
                color: MinkPalette.sub.color,
                height: lineHeight,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)
        }
        TextField("", text: $viewModel.consoleDraft)
            .textFieldStyle(.plain)
            .font(promptFont)
            .foregroundStyle(MinkPalette.ink.color)
            .focused($isPromptFocused)
            .onSubmit {
                viewModel.evaluateExpression(viewModel.consoleDraft)
                viewModel.consoleDraft = ""
            }
            .onChange(of: isPromptFocused) { _, focused in
                if focused { viewModel.focusRegion(.bottomPanel) }
            }
            .frame(width: max(0, width - textX - ceil(17 * scale)), height: lineHeight)
            .offset(x: textX, y: promptY)
            .accessibilityLabel("Evaluate expression")
            .accessibilityIdentifier("workbench.bottomPanel.evaluate")
    }

    private func adaptiveEmptyTabBody(
        icon: MinkIconName,
        title: String,
        subtitle: String,
        width: CGFloat,
        height: CGFloat,
        metrics: LayoutMetrics,
        scale: CGFloat
    ) -> some View {
        let bodyHeight = max(0, height - metrics.headerHeight)
        let titleFont = MinkTypography.nsFont(size: 13 * scale, weight: .medium, family: .ui)
        let subtitleFont = MinkTypography.nsFont(size: 12 * scale, weight: .regular, family: .ui)
        return VStack(spacing: ceil(6 * scale)) {
            MinkIcon(
                icon,
                size: ceil(16 * scale),
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.sub.color
            )
            MinkCrispText(
                title,
                font: titleFont,
                color: MinkPalette.ink.color,
                horizontalAlignment: .center
            )
            MinkCrispText(
                subtitle,
                font: subtitleFont,
                color: MinkPalette.sub.color,
                horizontalAlignment: .center
            )
        }
        .frame(width: width, height: bodyHeight)
        .offset(x: 0, y: metrics.headerHeight)
    }

    private func adaptiveCollapsedStripBody(metrics: LayoutMetrics, scale: CGFloat) -> some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let height = max(0, proxy.size.height)
            let font = MinkTypography.nsFont(size: 12 * scale, weight: .regular, family: .ui)
            let lineHeight = MinkTypography.lineHeight(for: font)
            let expandButtonSize = min(
                max(ceil(23 * scale), lineHeight + ceil(2 * scale)),
                max(height - ceil(2 * scale), 1)
            )
            let expandX = ceil(11 * scale)
            let expandY = max(0, round((height - expandButtonSize) / 2))
            let iconSize = ceil(15 * scale)
            let buttonHeight = min(
                max(ceil(24 * scale), lineHeight + ceil(4 * scale)),
                max(height, 1)
            )
            let buttonY = max(0, round((height - buttonHeight) / 2))
            let labelY = round((height - lineHeight) / 2)
            let tabPadding = ceil(6 * scale)
            let tabGap = ceil(12 * scale)
            let collapsedTabs = Self.adaptiveCollapsedTabs(
                font: font,
                issueCount: issueCount,
                startX: expandX + expandButtonSize + ceil(13 * scale),
                padding: tabPadding,
                gap: tabGap
            )

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: height)

                if hoveredAction == "expand" {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: expandButtonSize, height: expandButtonSize)
                        .offset(x: expandX, y: expandY)
                }

                WorkbenchIcon(
                    .chevronUp,
                    x: expandX + round((expandButtonSize - iconSize) / 2),
                    y: expandY + round((expandButtonSize - iconSize) / 2),
                    width: iconSize,
                    height: iconSize,
                    tint: MinkPalette.sub.color
                )

                ForEach(collapsedTabs) { entry in
                    WorkbenchLabel(
                        text: entry.title,
                        x: entry.x + tabPadding,
                        y: labelY,
                        font: font,
                        color: MinkPalette.sub.color,
                        width: max(0, entry.width - 2 * tabPadding),
                        alignment: .leading,
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                }

                panelButton(
                    id: "expand",
                    x: expandX,
                    y: expandY,
                    width: expandButtonSize,
                    height: expandButtonSize,
                    label: "Expand bottom panel",
                    identifier: "workbench.bottomPanel.expand"
                ) {
                    viewModel.toggleBottomPanel()
                }

                ForEach(collapsedTabs) { entry in
                    Button {
                        viewModel.selectBottomPanelTab(entry.tab)
                        if !viewModel.bottomPanelVisible {
                            viewModel.toggleBottomPanel()
                        }
                    } label: {
                        Color.clear
                            .frame(width: entry.width, height: buttonHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: entry.x, y: buttonY)
                    .accessibilityLabel(entry.accessibilityLabel)
                    .accessibilityIdentifier("workbench.bottomPanel.collapsed.\(entry.tab.rawValue)")
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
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
        .help(label)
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
        .help(label)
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
                    .help("Bottom panel")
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
                    if let buildRun = viewModel.buildRun {
                        BuildRunOutputPanelView(
                            viewModel: viewModel,
                            buildRun: buildRun,
                            width: width,
                            height: height,
                            topInset: 36
                        )
                    } else {
                        emptyTabBody(
                            icon: .hammer,
                            title: "No build output yet",
                            subtitle: "Run a build to inspect compiler diagnostics and timing.",
                            width: width,
                            height: height
                        )
                    }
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
                case .debugTools:
                    debugToolsBody(topInset: 36)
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
                    clearActivePanelLogs()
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
        case .debugTools:
            return nil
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
        y: CGFloat = 7,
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
        .offset(x: x, y: y)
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
        .help(label)
        .accessibilityIdentifier(identifier)
    }

    func clearActivePanelLogs() {
        if viewModel.activeBottomPanelTab == .debugConsole {
            viewModel.debugController.clearConsole()
        }
        viewModel.clearConsoleLogs()
    }

    private var rendersDebugConsoleController: Bool {
        let controller = viewModel.debugController
        return controller.isBackendAttached
            || controller.activeSession != nil
            || controller.isHistoricalMode
            || !controller.consoleEntries.isEmpty
    }

    // MARK: - Debug tool windows (#118–#125, #248, #821, #822)

    @ViewBuilder
    private func debugToolsBody(topInset: CGFloat) -> some View {
        DebugToolWindowsPanelView(controller: viewModel.debugController)
            .padding(.top, topInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        if !isPromptFocused && viewModel.consoleDraft.isEmpty {
            Rectangle()
                .fill(MinkPalette.iconProject.color)
                .frame(width: 1, height: 17)
                .offset(x: 39, y: promptY + 1)
        }
        if viewModel.consoleDraft.isEmpty {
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
        TextField("", text: $viewModel.consoleDraft)
            .textFieldStyle(.plain)
            .font(WorkbenchFonts.mono13Regular)
            .foregroundStyle(MinkPalette.ink.color)
            .focused($isPromptFocused)
            .onSubmit {
                viewModel.evaluateExpression(viewModel.consoleDraft)
                viewModel.consoleDraft = ""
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


/// Horizontal Visual Studio–style Debug tool-window dock hosting all eight
/// debug tool surfaces inside the bottom panel. At wide widths (`>= 760pt`),
/// splits into Visual Studio's iconic dual-pane pair (`Autos | Locals | Watch`
/// beside `Call Stack | Threads | Breakpoints | Immediate | Exception Settings | Diagnostic Tools`).
@MainActor
private struct DebugToolWindowsPanelView: View {
    private enum PaneTab: Hashable, Identifiable {
        case toolWindow(DebugToolWindowTab)
        case immediate

        var id: String {
            switch self {
            case .toolWindow(let tab): return tab.rawValue
            case .immediate: return "immediate"
            }
        }

        var title: String {
            switch self {
            case .toolWindow(let tab): return tab.title
            case .immediate: return "Immediate"
            }
        }

        var accessibilityIdentifier: String {
            switch self {
            case .toolWindow(let tab): return tab.accessibilityIdentifier
            case .immediate: return "workbench.debug.tab.immediate"
            }
        }
    }

    @Bindable var controller: DebugController
    @State private var leftPaneTab: DebugToolWindowTab
    @State private var rightPaneTab: PaneTab

    private static let variablesTabs: [PaneTab] = [
        .toolWindow(.autos),
        .toolWindow(.locals),
        .toolWindow(.watch),
    ]
    private static let contextTabs: [PaneTab] = [
        .toolWindow(.callStack),
        .toolWindow(.threads),
        .toolWindow(.breakpoints),
        .immediate,
        .toolWindow(.exceptionSettings),
        .toolWindow(.diagnosticTools),
    ]
    private static let allTabs: [PaneTab] = variablesTabs + contextTabs

    init(controller: DebugController) {
        self.controller = controller
        let active = controller.activeToolWindowTab
        if active == .autos || active == .locals || active == .watch {
            _leftPaneTab = State(initialValue: active)
            _rightPaneTab = State(initialValue: .toolWindow(.callStack))
        } else {
            _leftPaneTab = State(initialValue: .locals)
            _rightPaneTab = State(initialValue: .toolWindow(active))
        }
    }

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 760 {
                let leftWidth = floor(proxy.size.width * 0.56)
                let rightWidth = max(0, proxy.size.width - leftWidth - 1)
                HStack(spacing: 0) {
                    pane(
                        tabs: Self.variablesTabs,
                        selectedTab: .toolWindow(leftPaneTab),
                        onSelect: { tab in
                            if case .toolWindow(let toolTab) = tab {
                                leftPaneTab = toolTab
                                controller.selectToolWindowTab(toolTab)
                            }
                        }
                    )
                    .frame(width: leftWidth, height: proxy.size.height, alignment: .topLeading)

                    Rectangle()
                        .fill(MinkPalette.line.color)
                        .frame(width: 1, height: proxy.size.height)
                        .accessibilityHidden(true)

                    pane(
                        tabs: Self.contextTabs,
                        selectedTab: rightPaneTab,
                        onSelect: { tab in
                            rightPaneTab = tab
                            if case .toolWindow(let toolTab) = tab {
                                controller.selectToolWindowTab(toolTab)
                            }
                        }
                    )
                    .frame(width: rightWidth, height: proxy.size.height, alignment: .topLeading)
                }
            } else {
                pane(
                    tabs: Self.allTabs,
                    selectedTab: rightPaneTab == .immediate ? .immediate : .toolWindow(controller.activeToolWindowTab),
                    onSelect: { tab in
                        switch tab {
                        case .toolWindow(let toolTab):
                            if rightPaneTab == .immediate {
                                rightPaneTab = .toolWindow(.callStack)
                            }
                            controller.selectToolWindowTab(toolTab)
                        case .immediate:
                            rightPaneTab = .immediate
                        }
                    }
                )
            }
        }
        .onChange(of: controller.activeToolWindowTab) { _, tab in
            if tab == .autos || tab == .locals || tab == .watch {
                leftPaneTab = tab
            } else {
                rightPaneTab = .toolWindow(tab)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.console.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.debug.toolWindows")
    }

    private func pane(
        tabs: [PaneTab],
        selectedTab: PaneTab,
        onSelect: @escaping (PaneTab) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            tabStrip(tabs: tabs, selectedTab: selectedTab, onSelect: onSelect)
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)
            content(for: selectedTab)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func tabStrip(
        tabs: [PaneTab],
        selectedTab: PaneTab,
        onSelect: @escaping (PaneTab) -> Void
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(tabs) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        onSelect(tab)
                    } label: {
                        Text(tab.title)
                            .font(MinkTypography.font(
                                size: 12,
                                weight: isSelected ? .semibold : .regular,
                                family: .ui
                            ))
                            .foregroundStyle(isSelected ? MinkPalette.ink.color : MinkPalette.sub.color)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(isSelected ? MinkPalette.selectedConsole.color : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier(tab.accessibilityIdentifier)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .frame(height: 34)
    }

    @ViewBuilder
    private func content(for tab: PaneTab) -> some View {
        switch tab {
        case .toolWindow(.autos):
            DebugAutosView(controller: controller)
        case .toolWindow(.locals):
            DebugLocalsView(controller: controller)
        case .toolWindow(.watch):
            DebugWatchView(controller: controller)
        case .toolWindow(.callStack):
            DebugCallStackView(controller: controller)
        case .toolWindow(.threads):
            DebugThreadsView(controller: controller)
        case .toolWindow(.breakpoints):
            DebugBreakpointsWindowView(controller: controller)
        case .immediate:
            DebugConsoleImmediateView(controller: controller)
        case .toolWindow(.exceptionSettings):
            DebugExceptionSettingsView(controller: controller)
        case .toolWindow(.diagnosticTools):
            DebugDiagnosticToolsView(controller: controller)
        }
    }
}
