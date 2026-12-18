import AppKit
import MinkDesignSystem
import SwiftUI

/// Unified Workbench toolbar matching `toolbar-{ready,running,paused}-{dark,light}`.
@MainActor
public struct WorkbenchToolbarView: View {
    /// Live unified toolbar height matching the 52-point Pencil shell and the
    /// native macOS title bar so traffic lights and toolbar controls share the
    /// same vertical center.
    public static let liveToolbarHeight: CGFloat = MinkMetrics.toolbarHeight

    @Bindable private var viewModel: WorkbenchViewModel
    public let leadingSafeInset: CGFloat
    public let showsShellToggles: Bool
    public let isFullScreen: Bool
    public let isInspectorVisible: Bool
    public let isWindowToolbar: Bool
    public let showsTrafficLights: Bool
    public let isWindowActive: Bool
    public let isCheckpointChrome: Bool
    /// Unified toolbar height; reference fixtures and live windows both use
    /// the 52-point Pencil shell unless a compact caller passes a smaller value.
    public let toolbarHeight: CGFloat
    public let onToggleSidebar: (() -> Void)?
    public let onToggleInspector: (() -> Void)?
    public let onOverflowTapped: (() -> Void)?
    public let onExitFullScreen: (() -> Void)?
    @State private var hoveredButton: String?

    public init(
        viewModel: WorkbenchViewModel,
        leadingSafeInset: CGFloat = 0,
        showsShellToggles: Bool = false,
        isFullScreen: Bool = false,
        isInspectorVisible: Bool = false,
        isWindowToolbar: Bool = false,
        showsTrafficLights: Bool = false,
        isWindowActive: Bool = true,
        isCheckpointChrome: Bool = false,
        toolbarHeight: CGFloat = MinkMetrics.toolbarHeight,
        onToggleSidebar: (() -> Void)? = nil,
        onToggleInspector: (() -> Void)? = nil,
        onOverflowTapped: (() -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.leadingSafeInset = leadingSafeInset
        self.showsShellToggles = showsShellToggles
        self.isFullScreen = isFullScreen
        self.isInspectorVisible = isInspectorVisible
        self.isWindowToolbar = isWindowToolbar
        self.showsTrafficLights = showsTrafficLights
        self.isWindowActive = isWindowActive
        self.isCheckpointChrome = isCheckpointChrome
        self.toolbarHeight = toolbarHeight
        self.onToggleSidebar = onToggleSidebar
        self.onToggleInspector = onToggleInspector
        self.onOverflowTapped = onOverflowTapped
        self.onExitFullScreen = onExitFullScreen
    }

    public var body: some View {
        GeometryReader { proxy in
            toolbarContent(width: proxy.size.width)
        }
    }

    private struct ToolbarLayout {
        let exitFullScreenX: CGFloat?
        let sidebarToggleX: CGFloat?
        let baseX: CGFloat
        let titleX: CGFloat
        let showsBranch: Bool
        let branchTextMaxWidth: CGFloat
        let branchChevronX: CGFloat
        let pillX: CGFloat
        let pillWidth: CGFloat
        let showsTargetAndDestination: Bool
        let showsSegmented: Bool
        let segmentedX: CGFloat
        let runClusterX: CGFloat
        let searchX: CGFloat
        let inspectorToggleX: CGFloat?
        let overflowX: CGFloat?
    }

    private func computeLayout(width: CGFloat) -> ToolbarLayout {
        if isWindowToolbar {
            // Full Screen hides the traffic lights and slides Back/Forward and
            // the workspace title to the leading edge (Exit Full Screen sits
            // before them).
            let baseX: CGFloat = isFullScreen ? 40 : 82
            let titleX: CGFloat = baseX + 78
            let hasBranch = !viewModel.branchName.isEmpty
            let hasTargetOrDestination = !viewModel.targetName.isEmpty || !viewModel.destinationName.isEmpty
            let fullPillWidth: CGFloat = viewModel.runState == .ready ? 576 : 712
            let compactPillWidth: CGFloat = viewModel.runState == .ready ? 336 : 472
            // The unified toolbar uses the rails instead of sidebar toggles.
            let sidebarToggleX: CGFloat? = nil
            let trailingSearchX = max(0, width - 80)
            let pillX: CGFloat
            let pillWidth: CGFloat
            let showsTargetAndDestination: Bool
            let showsSegmented: Bool
            let segmentedX: CGFloat
            let runClusterX: CGFloat
            let searchX: CGFloat
            if hasTargetOrDestination {
                pillWidth = fullPillWidth
                pillX = max(0, floor((width - pillWidth) / 2))
                showsTargetAndDestination = true
                showsSegmented = true
                segmentedX = pillX + 242
                runClusterX = pillX + 408
                searchX = max(pillX + pillWidth + 24, trailingSearchX)
            } else {
                // Targetless workspace (`#778`): keep the compact configuration
                // and run group together and centered on the full window.
                showsTargetAndDestination = false
                pillWidth = compactPillWidth
                pillX = max(0, floor((width - compactPillWidth) / 2))
                let minWidthForSegmented: CGFloat = viewModel.runState == .ready ? 316 : 452
                showsSegmented = pillWidth >= minWidthForSegmented
                segmentedX = pillX + 10
                runClusterX = showsSegmented ? pillX + 168 : pillX + 6
                searchX = max(pillX + pillWidth + 24, trailingSearchX)
            }
            let branchTextX = titleX + 17
            let branchMaxWidth = max(24, pillX - branchTextX - 22)
            let branchFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
            let measuredBranchWidth = ceil(
                (viewModel.branchName as NSString).size(withAttributes: [.font: branchFont]).width
            )
            let clampedBranchWidth = min(measuredBranchWidth, branchMaxWidth)
            let branchChevronX = branchTextX + clampedBranchWidth + 6
            return ToolbarLayout(
                exitFullScreenX: isFullScreen ? 17 : nil,
                sidebarToggleX: sidebarToggleX,
                baseX: baseX,
                titleX: titleX,
                showsBranch: hasBranch,
                branchTextMaxWidth: branchMaxWidth,
                branchChevronX: branchChevronX,
                pillX: pillX,
                pillWidth: pillWidth,
                showsTargetAndDestination: showsTargetAndDestination,
                showsSegmented: showsSegmented,
                segmentedX: segmentedX,
                runClusterX: runClusterX,
                searchX: searchX,
                inspectorToggleX: nil,
                overflowX: width - 40
            )
        }
        let exitFullScreenX: CGFloat? = isFullScreen ? leadingSafeInset + 18 : nil
        let sidebarToggleX: CGFloat? = showsShellToggles
            ? (isFullScreen ? leadingSafeInset + 56 : leadingSafeInset + 14)
            : nil

        let leadingControlOffset: CGFloat
        switch (isFullScreen, showsShellToggles) {
        case (true, true):
            leadingControlOffset = 78
        case (true, false):
            leadingControlOffset = 40
        case (false, true):
            leadingControlOffset = 38
        case (false, false):
            leadingControlOffset = 0
        }

        let baseX = leadingSafeInset + leadingControlOffset
        let titleX = baseX + 78
        let overflowX: CGFloat? = showsShellToggles ? max(baseX + 196, width - 43) : nil
        let inspectorToggleX: CGFloat? = showsShellToggles ? max(baseX + 158, width - 81) : nil
        let searchX: CGFloat = showsShellToggles
            ? max(baseX + 120, width - 119)
            : max(baseX + 120, width - 40)
        let searchLeft = max(baseX + 100, searchX - 16)
        let hasBranch = !viewModel.branchName.isEmpty
        let hasTargetOrDestination = !viewModel.targetName.isEmpty || !viewModel.destinationName.isEmpty

        let fullPillWidth: CGFloat = viewModel.runState == .ready ? 576 : 712
        let compactPillWidth: CGFloat = viewModel.runState == .ready ? 336 : 472
        let preferredPillX = baseX + 164
        let availableFromPreferred = max(0, searchLeft - preferredPillX)

        let pillX: CGFloat
        let pillWidth: CGFloat
        let showsTargetAndDestination: Bool
        let showsSegmented: Bool
        let segmentedX: CGFloat
        let runClusterX: CGFloat

        if hasTargetOrDestination && availableFromPreferred >= fullPillWidth {
            pillX = preferredPillX
            pillWidth = fullPillWidth
            showsTargetAndDestination = true
            showsSegmented = true
            segmentedX = pillX + 242
            runClusterX = pillX + 408
        } else {
            showsTargetAndDestination = false
            let desiredWidth = compactPillWidth
            if availableFromPreferred >= desiredWidth {
                pillX = preferredPillX
                pillWidth = desiredWidth
            } else {
                pillX = max(titleX + 48, searchLeft - desiredWidth)
                pillWidth = max(0, min(desiredWidth, searchLeft - pillX))
            }
            let minWidthForSegmented: CGFloat = viewModel.runState == .ready ? 316 : 452
            showsSegmented = pillWidth >= minWidthForSegmented
            segmentedX = pillX + 10
            runClusterX = showsSegmented ? pillX + 168 : pillX + 6
        }

        let branchTextX = titleX + 17
        let branchMaxWidth = max(24, pillX - branchTextX - 22)
        let branchFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
        let measuredBranchWidth = ceil(
            (viewModel.branchName as NSString).size(withAttributes: [.font: branchFont]).width
        )
        let clampedBranchWidth = min(measuredBranchWidth, branchMaxWidth)
        let branchChevronX = branchTextX + clampedBranchWidth + 6

        return ToolbarLayout(
            exitFullScreenX: exitFullScreenX,
            sidebarToggleX: sidebarToggleX,
            baseX: baseX,
            titleX: titleX,
            showsBranch: hasBranch,
            branchTextMaxWidth: branchMaxWidth,
            branchChevronX: branchChevronX,
            pillX: pillX,
            pillWidth: pillWidth,
            showsTargetAndDestination: showsTargetAndDestination,
            showsSegmented: showsSegmented,
            segmentedX: segmentedX,
            runClusterX: runClusterX,
            searchX: searchX,
            inspectorToggleX: inspectorToggleX,
            overflowX: overflowX
        )
    }

    private var trimmedWorkspaceLocationPath: String {
        viewModel.workspaceLocationPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var workspaceTitleAccessibilityLabel: String {
        let path = trimmedWorkspaceLocationPath
        return path.isEmpty ? viewModel.workspaceTitle : "\(viewModel.workspaceTitle), \(path)"
    }

    private var workspaceTitleHelp: String {
        let path = trimmedWorkspaceLocationPath
        return path.isEmpty ? viewModel.workspaceTitle : "\(viewModel.workspaceTitle) — \(path)"
    }

    @ViewBuilder
    private func toolbarContent(width: CGFloat) -> some View {
        let layout = computeLayout(width: width)
        let availableTitleWidth = max(24, layout.pillX - layout.titleX - 10)
        let titleMaxWidth = isWindowToolbar
            ? min(availableTitleWidth, 82)
            : availableTitleWidth
        let locationPath = trimmedWorkspaceLocationPath
        let showsLocationPath = !locationPath.isEmpty
        let showsSecondaryTitleLine = layout.showsBranch || showsLocationPath
        let dy = (toolbarHeight - 52) / 2
        let pillHeight: CGFloat = toolbarHeight >= 52 ? 30 : 28
        let pillY = floor((toolbarHeight - pillHeight) / 2)

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: toolbarHeight)

            if isWindowToolbar && showsTrafficLights && !isFullScreen {
                WorkbenchWindowTrafficLights(
                    isWindowActive: isWindowActive,
                    toolbarHeight: toolbarHeight
                )
            }

            if isWindowToolbar && isFullScreen {
                hoverHighlight(id: "exitFullScreen", x: 13, y: 13 + dy, width: 26, height: 26)
                WorkbenchIcon(
                    .minimize2,
                    x: 17,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: MinkPalette.ink.color
                )
            } else if let exitX = layout.exitFullScreenX {
                hoverHighlight(id: "exitFullScreen", x: exitX - 4, y: 14 + dy, width: 26, height: 24)
                WorkbenchIcon(
                    .minimize2,
                    x: exitX,
                    y: 17 + dy,
                    width: 17,
                    height: 17,
                    tint: MinkPalette.sub.color
                )
            }

            if let sidebarX = layout.sidebarToggleX {
                hoverHighlight(id: "toggleSidebar", x: sidebarX - 4, y: 14 + dy, width: 26, height: 24)
                WorkbenchIcon(
                    .panelLeft,
                    x: sidebarX,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: viewModel.isSidebarVisible ? MinkPalette.ink.color : MinkPalette.sub.color
                )
            }

            // Navigation chevrons
            hoverHighlight(id: "back", x: layout.baseX + 10, y: 14 + dy, width: 26, height: 24)
            WorkbenchIcon(
                .chevronLeft,
                x: layout.baseX + 14,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: MinkPalette.ink.color
            )
            hoverHighlight(id: "forward", x: layout.baseX + 38, y: 14 + dy, width: 26, height: 24)
            WorkbenchIcon(
                .chevronRight,
                x: layout.baseX + 42,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: WorkbenchColors.chevronDisabled
            )

            // Workspace title and branch
            if !viewModel.workspaceTitle.isEmpty {
                WorkbenchLabel(
                    text: viewModel.workspaceTitle,
                    x: layout.titleX,
                    y: (showsSecondaryTitleLine ? 9 : 17) + dy,
                    font: WorkbenchNSFonts.ui14Semibold,
                    color: MinkPalette.ink.color,
                    width: titleMaxWidth,
                    alignment: .leading,
                    truncationMode: .tail
                )
                .accessibilityLabel(workspaceTitleAccessibilityLabel)
                .accessibilityIdentifier("workbench.toolbar.title")
                .help(workspaceTitleHelp)
                .onHover { hovering in
                    guard isCheckpointChrome else { return }
                    viewModel.isWorkspaceTitleTooltipVisible = hovering
                }

                if showsLocationPath, !layout.showsBranch {
                    WorkbenchLabel(
                        text: locationPath,
                        x: layout.titleX,
                        y: 28 + dy,
                        font: WorkbenchNSFonts.ui12Regular,
                        color: MinkPalette.sub.color,
                        width: max(24, layout.pillX - layout.titleX - 10),
                        alignment: .leading,
                        truncationMode: .tail
                    )
                    .accessibilityLabel(locationPath)
                    .accessibilityIdentifier("workbench.toolbar.locationPath")
                    .help(locationPath)
                }
            }

            if layout.showsBranch {
                hoverHighlight(
                    id: "branch",
                    x: layout.titleX - 4,
                    y: 23 + dy,
                    width: min(max(layout.branchChevronX + 16 - (layout.titleX - 4), 48), layout.pillX - layout.titleX),
                    height: 22
                )
                WorkbenchIcon(
                    .gitBranch,
                    x: layout.titleX,
                    y: 29 + dy,
                    width: 12,
                    height: 12,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: viewModel.branchName,
                    x: layout.titleX + 17,
                    y: 26 + dy,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color,
                    width: layout.branchTextMaxWidth,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    .chevronDown,
                    x: layout.branchChevronX,
                    y: 29 + dy,
                    width: 12,
                    height: 12,
                    tint: MinkPalette.sub.color
                )
            }

            // Scheme, destination, and configuration pill
            if layout.pillWidth > 0 {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.readyToolbarScheme.color)
                    .frame(width: layout.pillWidth, height: pillHeight)
                    .offset(x: layout.pillX, y: pillY)
            }

            if layout.showsTargetAndDestination {
                hoverHighlight(id: "target", x: layout.pillX + 6, y: 14 + dy, width: 100, height: 24)
                hoverHighlight(id: "destination", x: layout.pillX + 124, y: 14 + dy, width: 100, height: 24)

                WorkbenchIcon(
                    .box,
                    x: layout.pillX + 12,
                    y: 18 + dy,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.iconProject.color
                )
                WorkbenchLabel(
                    text: viewModel.targetName,
                    x: layout.pillX + 35,
                    y: 18 + dy,
                    font: WorkbenchNSFonts.ui13Medium,
                    color: MinkPalette.ink.color,
                    width: 72,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    .chevronRight,
                    x: layout.pillX + 110,
                    y: 20 + dy,
                    width: 12,
                    height: 12,
                    tint: MinkPalette.sub.color
                )
                WorkbenchIcon(
                    .laptop,
                    x: layout.pillX + 131,
                    y: 18 + dy,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: viewModel.destinationName,
                    x: layout.pillX + 154,
                    y: 18 + dy,
                    font: WorkbenchNSFonts.ui13Regular,
                    color: MinkPalette.ink.color,
                    width: 56,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    .chevronsUpDown,
                    x: layout.pillX + 211,
                    y: 19 + dy,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
            }

            if layout.showsSegmented {
                WorkbenchSegmentedControl(
                    titles: [BuildConfiguration.debug.title, BuildConfiguration.release.title],
                    selectedIndex: viewModel.buildConfiguration == .debug ? 0 : 1,
                    width: 144,
                    identifiers: [
                        "workbench.toolbar.config.debug",
                        "workbench.toolbar.config.release",
                    ],
                    font: WorkbenchNSFonts.ui12Medium,
                    activeText: WorkbenchColors.segmentActiveText,
                    inactiveText: WorkbenchColors.segmentInactiveText,
                    activeFill: WorkbenchColors.segmentActiveFill,
                    trackFill: WorkbenchColors.segmentTrack,
                    labelHorizontalOffsets: [-3, 1]
                ) { index in
                    viewModel.setBuildConfiguration(index == 0 ? .debug : .release)
                }
                .offset(x: layout.segmentedX, y: 14 + dy)
            }

            runAndDebugControls(xOffset: layout.runClusterX, yShift: dy)

            // Search
            hoverHighlight(id: "search", x: layout.searchX - 3, y: 14 + dy, width: 26, height: 24)
            WorkbenchIcon(
                .search,
                x: layout.searchX,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: MinkPalette.ink.color
            )

            if let inspectorX = layout.inspectorToggleX {
                hoverHighlight(id: "toggleInspector", x: inspectorX - 4, y: 14 + dy, width: 26, height: 24)
                WorkbenchIcon(
                    .panelRight,
                    x: inspectorX,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: isInspectorVisible ? MinkPalette.ink.color : MinkPalette.sub.color
                )
            }

            if let overflowX = layout.overflowX {
                hoverHighlight(id: "overflow", x: overflowX - 4, y: 14 + dy, width: 26, height: 24)
                WorkbenchIcon(
                    .ellipsis,
                    x: overflowX,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: MinkPalette.ink.color
                )
            }

            // Transparent hit targets with VoiceOver labels
            toolbarHitTargets(layout: layout)
        }
        .frame(width: width, height: toolbarHeight, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private func hoverHighlight(
        id: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        if hoveredButton == id {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.hoverHighlightFill.color)
                .frame(width: width, height: height)
                .offset(x: x, y: y)
        }
    }

    // MARK: - Run and debug cluster

    private var hasBuildTarget: Bool {
        !viewModel.targetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var areRunActionsAvailable: Bool {
        viewModel.isRunAvailable && hasBuildTarget
    }

    private var areBuildActionsAvailable: Bool {
        if viewModel.managesWorkspaceTools { return true }
        return areRunActionsAvailable
    }

    private var buildUnavailableReason: String {
        viewModel.runUnavailableExplanation
    }

    private var runStatusTitle: String {
        areRunActionsAvailable ? viewModel.runState.statusTitle : "Unavailable"
    }

    private var statusColor: Color {
        switch viewModel.runState {
        case .ready:
            return MinkPalette.iconCSharp.color
        case .running:
            return MinkPalette.running.color
        case .paused:
            return MinkPalette.paused.color
        }
    }

    private var statusIcon: MinkIconName {
        switch viewModel.runState {
        case .ready:
            return .circleCheck
        case .running:
            return .activity
        case .paused:
            return .pause
        }
    }

    private var runControlLabel: String {
        switch viewModel.runState {
        case .ready:
            return "Run"
        case .running:
            return "Pause"
        case .paused:
            return "Continue"
        }
    }

    private var runControlIdentifier: String { "workbench.toolbar.run" }

    @ViewBuilder
    private func runAndDebugControls(xOffset: CGFloat, yShift: CGFloat) -> some View {
        let state = viewModel.runState
        let stepsOpacity: Double = state == .running ? 0.35 : 1.0
        let runAvailable = areRunActionsAvailable
        let buildAvailable = areBuildActionsAvailable
        let statusTint: Color = runAvailable ? statusColor : WorkbenchColors.checkpointWarning
        let statusTitle = runStatusTitle
        let actionTint: Color = buildAvailable ? MinkPalette.ink.color : MinkPalette.checkpointDisabledText.color
        let runTint: Color = runAvailable ? statusColor : MinkPalette.checkpointDisabledText.color

        ZStack(alignment: .topLeading) {
            hoverHighlight(id: "build", x: 100, y: 14, width: 26, height: 24)
            hoverHighlight(id: "run", x: 132, y: 13, width: 28, height: 26)
            if state != .ready {
                hoverHighlight(id: "stop", x: 169, y: 14, width: 24, height: 24)
                hoverHighlight(id: "stepOver", x: 201, y: 13, width: 26, height: 26)
                hoverHighlight(id: "stepInto", x: 235, y: 13, width: 26, height: 26)
                hoverHighlight(id: "hotReload", x: 268, y: 13, width: 28, height: 26)
            }

            if runAvailable {
                WorkbenchIcon(
                    statusIcon,
                    x: 10,
                    y: 19,
                    width: 14,
                    height: 14,
                    tint: statusTint
                )
            } else {
                WorkbenchCircleAlertIcon(
                    x: 10,
                    y: 19,
                    width: 14,
                    height: 14,
                    tint: statusTint
                )
            }
            WorkbenchLabel(
                text: statusTitle,
                x: 30,
                y: 18,
                font: WorkbenchNSFonts.ui12Medium,
                color: statusTint,
                accessibilityHidden: true
            )

            Rectangle()
                .fill(WorkbenchColors.runDivider)
                .frame(width: 1, height: 18)
                .offset(x: 90, y: 17)

            WorkbenchIcon(
                .hammer,
                x: 104,
                y: 17,
                width: 18,
                height: 18,
                tint: actionTint
            )

            switch state {
            case .ready:
                WorkbenchIcon(
                    .run,
                    x: 140,
                    y: 18,
                    width: 14,
                    height: 16,
                    tint: runTint
                )
            case .running:
                runClusterVisibleControls(stepsOpacity: stepsOpacity)
                WorkbenchIcon(
                    .runPause,
                    x: 138,
                    y: 17,
                    width: 18,
                    height: 18,
                    tint: runTint
                )
            case .paused:
                runClusterVisibleControls(stepsOpacity: stepsOpacity)
                WorkbenchIcon(
                    .continueExecution,
                    x: 138,
                    y: 17,
                    width: 18,
                    height: 18,
                    tint: runTint
                )
            }

            // Hit targets
            WorkbenchToolbarHitButton(
                label: "Run status \(statusTitle)",
                identifier: "workbench.toolbar.status",
                width: 64,
                height: 26,
                onHoverChange: { _ in }
            ) {}
            .offset(x: 6, y: 13)

            transparentButton(
                id: "build",
                x: 100,
                y: 14,
                width: 26,
                height: 24,
                label: "Build",
                identifier: "workbench.toolbar.build",
                isEnabled: buildAvailable,
                disabledReason: buildAvailable ? nil : buildUnavailableReason
            ) {
                viewModel.triggerBuild()
            }

            transparentButton(
                id: "run",
                x: 132,
                y: 13,
                width: 28,
                height: 26,
                label: runControlLabel,
                identifier: runControlIdentifier,
                isEnabled: runAvailable,
                disabledReason: runAvailable ? nil : buildUnavailableReason
            ) {
                viewModel.toggleRunPause()
            }

            if state != .ready {
                transparentButton(
                    id: "stop",
                    x: 169,
                    y: 14,
                    width: 24,
                    height: 24,
                    label: "Stop",
                    identifier: "workbench.toolbar.stop"
                ) {
                    viewModel.stop()
                }

                transparentButton(
                    id: "stepOver",
                    x: 201,
                    y: 13,
                    width: 26,
                    height: 26,
                    label: "Step Over",
                    identifier: "workbench.toolbar.stepOver"
                ) {
                    viewModel.stepOver()
                }

                transparentButton(
                    id: "stepInto",
                    x: 235,
                    y: 13,
                    width: 26,
                    height: 26,
                    label: "Step Into",
                    identifier: "workbench.toolbar.stepInto"
                ) {
                    viewModel.stepInto()
                }

                transparentButton(
                    id: "hotReload",
                    x: 268,
                    y: 13,
                    width: 28,
                    height: 26,
                    label: "Hot Reload",
                    identifier: "workbench.toolbar.hotReload"
                ) {
                    viewModel.hotReload()
                }
            }
        }
        .frame(width: 302, height: 52, alignment: .topLeading)
        .offset(x: xOffset, y: yShift)
    }

    @ViewBuilder
    private func runClusterVisibleControls(stepsOpacity: Double) -> some View {
        // Stop
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(MinkPalette.stop.color)
            .frame(width: 12, height: 12)
            .offset(x: 175, y: 20)

        // Step Over
        stepOverIcon
            .opacity(stepsOpacity)
            .offset(x: 204, y: 16)

        // Step Into
        stepIntoIcon
            .opacity(stepsOpacity)
            .offset(x: 238, y: 16)

        // Hot Reload
        WorkbenchIcon(
            .localFireDepartment,
            x: 271.5,
            y: 15.5,
            width: 21,
            height: 21,
            tint: MinkPalette.hotReload.color
        )
    }

    private var stepOverIcon: some View {
        ZStack(alignment: .topLeading) {
            MinkIcon(
                .stepDirection,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: WorkbenchColors.stepFill
            )
            .frame(width: 20, height: 20)

            Circle()
                .fill(WorkbenchColors.stepFill)
                .frame(width: 4, height: 4)
                .offset(x: 8, y: 12)
        }
        .frame(width: 20, height: 20, alignment: .topLeading)
    }

    private var stepIntoIcon: some View {
        ZStack(alignment: .topLeading) {
            MinkSVGPathParser.path(from: "M10 2v10m-4.5-4.5l4.5 4.5 4.5-4.5")
                .stroke(
                    WorkbenchColors.stepFill,
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 20, height: 20)

            Circle()
                .fill(WorkbenchColors.stepFill)
                .frame(width: 4, height: 4)
                .offset(x: 8, y: 15)
        }
        .frame(width: 20, height: 20, alignment: .topLeading)
    }

    // MARK: - Hit targets

    @ViewBuilder
    private func toolbarHitTargets(layout: ToolbarLayout) -> some View {
        let dy = (toolbarHeight - 52) / 2

        if isWindowToolbar && isFullScreen {
            transparentButton(
                id: "exitFullScreen",
                x: 13,
                y: 13 + dy,
                width: 26,
                height: 26,
                label: "Exit Full Screen",
                identifier: "workbench.toolbar.exitFullScreen"
            ) {
                onExitFullScreen?()
            }
        } else if let exitX = layout.exitFullScreenX {
            transparentButton(
                id: "exitFullScreen",
                x: exitX - 4,
                y: 14 + dy,
                width: 26,
                height: 24,
                label: "Exit Full Screen",
                identifier: "workbench.toolbar.exitFullScreen"
            ) {
                onExitFullScreen?()
            }
        }

        if let sidebarX = layout.sidebarToggleX {
            transparentButton(
                id: "toggleSidebar",
                x: sidebarX - 4,
                y: 14 + dy,
                width: 26,
                height: 24,
                label: viewModel.isSidebarVisible ? "Hide Navigator" : "Show Navigator",
                identifier: "workbench.toolbar.toggleSidebar"
            ) {
                if let onToggleSidebar {
                    onToggleSidebar()
                } else {
                    viewModel.toggleSidebar()
                }
            }
        }

        transparentButton(
            id: "back",
            x: layout.baseX + 10,
            y: 14 + dy,
            width: 26,
            height: 24,
            label: "Back",
            identifier: "workbench.toolbar.back"
        ) {}

        transparentButton(
            id: "forward",
            x: layout.baseX + 38,
            y: 14 + dy,
            width: 26,
            height: 24,
            label: "Forward",
            identifier: "workbench.toolbar.forward"
        ) {}

        if layout.showsBranch {
            transparentButton(
                id: "branch",
                x: layout.titleX - 4,
                y: 22 + dy,
                width: max(48, layout.branchChevronX + 16 - (layout.titleX - 4)),
                height: 26,
                label: "Branch \(viewModel.branchName)",
                identifier: "workbench.toolbar.branch"
            ) {}
        }

        if layout.showsTargetAndDestination {
            transparentButton(
                id: "target",
                x: layout.pillX + 6,
                y: 14 + dy,
                width: 100,
                height: 24,
                label: "Target \(viewModel.targetName)",
                identifier: "workbench.toolbar.target"
            ) {}

            transparentButton(
                id: "destination",
                x: layout.pillX + 124,
                y: 14 + dy,
                width: 100,
                height: 24,
                label: "Destination \(viewModel.destinationName)",
                identifier: "workbench.toolbar.destination"
            ) {}
        }

        transparentButton(
            id: "search",
            x: layout.searchX - 3,
            y: 14 + dy,
            width: 26,
            height: 24,
            label: "Search",
            identifier: "workbench.toolbar.search"
        ) {
            viewModel.requestSearch()
        }

        if let inspectorX = layout.inspectorToggleX {
            transparentButton(
                id: "toggleInspector",
                x: inspectorX - 4,
                y: 14 + dy,
                width: 26,
                height: 24,
                label: isInspectorVisible ? "Hide Inspector" : "Show Inspector",
                identifier: "workbench.toolbar.toggleInspector"
            ) {
                onToggleInspector?()
            }
        }

        if let overflowX = layout.overflowX {
            transparentButton(
                id: "overflow",
                x: overflowX - 4,
                y: 14 + dy,
                width: 26,
                height: 24,
                label: "More Toolbar Actions",
                identifier: "workbench.toolbar.overflow"
            ) {
                onOverflowTapped?()
            }
        }
    }

    private func transparentButton(
        id: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        label: String,
        identifier: String,
        isEnabled: Bool = true,
        disabledReason: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        WorkbenchToolbarHitButton(
            label: label,
            identifier: identifier,
            width: width,
            height: height,
            isEnabled: isEnabled,
            disabledReason: disabledReason,
            onHoverChange: { hovering in
                if hovering {
                    hoveredButton = id
                } else if hoveredButton == id {
                    hoveredButton = nil
                }
            },
            action: action
        )
        .offset(x: x, y: y)
    }
}

/// Shared transparent toolbar hit target with pointer tooltip, VoiceOver
/// purpose, disabled explanation, and a keyboard focus ring.
@MainActor
struct WorkbenchToolbarHitButton: View {
    let label: String
    let identifier: String
    let width: CGFloat
    let height: CGFloat
    let isEnabled: Bool
    let disabledReason: String?
    let onHoverChange: (Bool) -> Void
    let action: () -> Void

    @FocusState private var isFocused: Bool

    init(
        label: String,
        identifier: String,
        width: CGFloat,
        height: CGFloat,
        isEnabled: Bool = true,
        disabledReason: String? = nil,
        onHoverChange: @escaping (Bool) -> Void,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.identifier = identifier
        self.width = width
        self.height = height
        self.isEnabled = isEnabled
        self.disabledReason = disabledReason
        self.onHoverChange = onHoverChange
        self.action = action
    }

    private var resolvedHelp: String {
        if !isEnabled {
            let reason = disabledReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !reason.isEmpty {
                return "\(label) — \(reason)"
            }
        }
        return label
    }

    private var resolvedHint: String {
        guard !isEnabled else { return "" }
        return disabledReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var body: some View {
        Button(action: action) {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .focused($isFocused)
        .focusEffectDisabled()
        .overlay {
            if isFocused && isEnabled {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onHover { hovering in
            if isEnabled {
                onHoverChange(hovering)
            } else if !hovering {
                onHoverChange(false)
            }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .accessibilityValue(resolvedHint)
        .accessibilityHint(resolvedHint)
        .help(resolvedHelp)
    }
}
