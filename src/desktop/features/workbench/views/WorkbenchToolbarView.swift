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
    /// True in the live desktop workbench; reference fixtures keep their
    /// exported geometry untouched when false.
    public let usesLiveLayout: Bool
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
        usesLiveLayout: Bool = false,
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
        self.usesLiveLayout = usesLiveLayout
        self.onToggleSidebar = onToggleSidebar
        self.onToggleInspector = onToggleInspector
        self.onOverflowTapped = onOverflowTapped
        self.onExitFullScreen = onExitFullScreen
    }

    public var body: some View {
        GeometryReader { proxy in
            toolbarContent(width: proxy.size.width)
        }
        .onDisappear {
            viewModel.isNavigationForwardTooltipVisible = false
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

    private var showsDebugToolbarCluster: Bool {
        guard usesLiveLayout else { return false }
        let controller = viewModel.debugController
        return controller.hasLiveSession
            || controller.isHistoricalMode
            || controller.isUnavailableDiagnosticOpen
    }

    @ViewBuilder
    private func toolbarContent(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if let buildRun = viewModel.buildRun {
                buildRunToolbarContent(width: width, buildRun: buildRun)
            } else {
                legacyToolbarContent(width: width)
            }
        }
        .frame(width: width, height: toolbarHeight, alignment: .topLeading)
    }

    /// Where the drawn workspace title, path or branch ends.
    private func titleEndX(titleX: CGFloat, maxWidth: CGFloat, showsBranch: Bool) -> CGFloat {
        guard !viewModel.workspaceTitle.isEmpty else { return titleX }
        let title = MinkTypography.measuredTextWidth(viewModel.workspaceTitle, font: WorkbenchNSFonts.ui14Semibold)
        let detail = showsBranch
            ? MinkTypography.measuredTextWidth(viewModel.branchName, font: WorkbenchNSFonts.ui12Regular) + 35
            : MinkTypography.measuredTextWidth(trimmedWorkspaceLocationPath, font: WorkbenchNSFonts.ui12Regular)
        return titleX + min(maxWidth, ceil(max(title, detail)))
    }

    /// Room kept at the trailing edge for the window's Search and More buttons.
    private static let windowButtonsWidth: CGFloat = 92
    /// The narrowest debug cluster; below this much room it starts over the title.
    private static let minimumDebugClusterWidth: CGFloat = 540

    /// Centred in the room after the workspace title and path (#881), never over
    /// Search and More. The cluster compacts to the width it is given (#868).
    @ViewBuilder
    private func debugToolbarOverlay(width: CGFloat, titleEndX: CGFloat) -> some View {
        if showsDebugToolbarCluster {
            let leading = max(0, min(titleEndX + 12, width - Self.windowButtonsWidth - Self.minimumDebugClusterWidth))
            debugToolbarCluster
                .padding(.leading, leading)
                .padding(.trailing, Self.windowButtonsWidth)
                .frame(width: width, height: toolbarHeight)
        }
    }

    private var debugToolbarCluster: some View {
        DebugToolbarClusterView(
            controller: viewModel.debugController,
            onApplyCodeChanges: {
                viewModel.debugController.applyCodeChanges(
                    updatedFiles: viewModel.collectHotReloadUpdatedFiles()
                )
            },
            onOpenDebuggerSettings: {
                NotificationCenter.default.post(
                    name: Notification.Name("MinkShowDebuggerSettings"),
                    object: nil
                )
            },
            onOpenAttachDialog: {
                viewModel.debugController.openAttachProcessDialog()
            },
            onStartDebugging: {
                viewModel.debugController.requestStartDebugging()
            }
        )
    }

    // MARK: - Build / Toolbar section 42 (`m9d3CY`)

    private struct BuildRunToolbarLayout {
        let exitFullScreenX: CGFloat?
        let sidebarToggleX: CGFloat?
        let baseX: CGFloat
        let titleX: CGFloat
        let showsBranch: Bool
        let branchTextMaxWidth: CGFloat
        let branchChevronX: CGFloat
        let pillX: CGFloat
        let pillWidth: CGFloat
        let pillHeight: CGFloat
        let pillY: CGFloat
        let projectTextWidth: CGFloat
        let targetSegmentWidth: CGFloat
        let profileX: CGFloat?
        let profileWidth: CGFloat
        let profileTextWidth: CGFloat
        let destinationX: CGFloat?
        let destinationWidth: CGFloat
        let destinationTextWidth: CGFloat
        let segmentedX: CGFloat?
        let runX: CGFloat
        let runClusterWidth: CGFloat
        let statusTextWidth: CGFloat
        let dividerX: CGFloat
        let buildX: CGFloat
        let primaryX: CGFloat
        let searchX: CGFloat
        let inspectorToggleX: CGFloat?
        let overflowX: CGFloat
    }

    /// Computes the horizontal origin of the default 680pt Section 42 toolbar
    /// pill for callers without a live `BuildRunController`.
    public static func buildRunPillOriginX(
        width: CGFloat,
        isWindowToolbar: Bool = true,
        isFullScreen: Bool = false,
        showsShellToggles: Bool = false,
        leadingSafeInset: CGFloat = 0
    ) -> CGFloat {
        computeBuildRunPillMetrics(
            width: width,
            isWindowToolbar: isWindowToolbar,
            isFullScreen: isFullScreen,
            showsShellToggles: showsShellToggles,
            leadingSafeInset: leadingSafeInset
        ).pillX
    }

    /// Computes the exact live horizontal anchors for the Target Picker and
    /// Launch Profile popovers based on the current measured toolbar segments.
    public static func buildRunPopoverAnchors(
        width: CGFloat,
        buildRun: BuildRunController,
        workspaceTitle: String,
        branchName: String,
        isWindowToolbar: Bool = true,
        isFullScreen: Bool = false,
        showsShellToggles: Bool = false,
        leadingSafeInset: CGFloat = 0
    ) -> (pillX: CGFloat, profileX: CGFloat) {
        let selectedTarget = buildRun.selectedTarget
        let projectName = selectedTarget?.name ?? "Select target"
        let profileName = buildRun.selectedProfileName ?? "Profile"
        let destinationName = buildRun.selection?.framework ?? "Local"
        let statusLabel = buildRun.toolbarStatus.label
        let layout = computeAdaptiveBuildRunLayout(
            width: width,
            toolbarHeight: MinkMetrics.toolbarHeight,
            isWindowToolbar: isWindowToolbar,
            isFullScreen: isFullScreen,
            showsShellToggles: showsShellToggles,
            leadingSafeInset: leadingSafeInset,
            workspaceTitle: workspaceTitle,
            branchName: branchName,
            projectName: projectName,
            profileName: profileName,
            destinationName: destinationName,
            statusLabel: statusLabel
        )
        return (layout.pillX, layout.profileX ?? (layout.pillX + 44))
    }

    private static func computeBuildRunBaseMetrics(
        width: CGFloat,
        isWindowToolbar: Bool,
        isFullScreen: Bool,
        showsShellToggles: Bool,
        leadingSafeInset: CGFloat
    ) -> (baseX: CGFloat, titleX: CGFloat, trailingSearchX: CGFloat) {
        let baseX: CGFloat
        if isWindowToolbar {
            baseX = isFullScreen ? 40 : 82
        } else {
            let offset: CGFloat
            switch (isFullScreen, showsShellToggles) {
            case (true, true): offset = 78
            case (true, false): offset = 40
            case (false, true): offset = 38
            case (false, false): offset = 0
            }
            baseX = leadingSafeInset + offset
        }
        let titleX = baseX + 78
        let trailingSearchX = max(0, width - 80)
        return (baseX, titleX, trailingSearchX)
    }

    private static func computeBuildRunPillMetrics(
        width: CGFloat,
        isWindowToolbar: Bool,
        isFullScreen: Bool,
        showsShellToggles: Bool,
        leadingSafeInset: CGFloat
    ) -> (baseX: CGFloat, titleX: CGFloat, pillX: CGFloat, pillWidth: CGFloat, trailingSearchX: CGFloat) {
        let base = computeBuildRunBaseMetrics(
            width: width,
            isWindowToolbar: isWindowToolbar,
            isFullScreen: isFullScreen,
            showsShellToggles: showsShellToggles,
            leadingSafeInset: leadingSafeInset
        )
        let maxPillRight = base.trailingSearchX - 24
        let preferredMinX = base.titleX + 110
        let centered = max(0, floor((width - 680) / 2))
        let pillWidth: CGFloat
        let pillX: CGFloat
        if width >= 1080 {
            pillWidth = 680
            var x = max(centered, preferredMinX)
            if x + pillWidth > maxPillRight {
                x = max(0, maxPillRight - pillWidth)
            }
            pillX = x
        } else {
            let available = max(0, maxPillRight - preferredMinX)
            if available >= 286 {
                pillWidth = min(680, available)
                pillX = preferredMinX
            } else {
                let minX = base.titleX + 100
                let narrowAvailable = max(0, maxPillRight - minX)
                let resolvedWidth = min(286, narrowAvailable)
                pillWidth = resolvedWidth
                pillX = max(0, maxPillRight - resolvedWidth)
            }
        }
        return (base.baseX, base.titleX, pillX, pillWidth, base.trailingSearchX)
    }

    private static func computeAdaptiveBuildRunLayout(
        width: CGFloat,
        toolbarHeight: CGFloat,
        isWindowToolbar: Bool,
        isFullScreen: Bool,
        showsShellToggles: Bool,
        leadingSafeInset: CGFloat,
        workspaceTitle: String,
        branchName: String,
        projectName: String,
        profileName: String,
        destinationName: String,
        statusLabel: String
    ) -> BuildRunToolbarLayout {
        let exitFullScreenX: CGFloat? = isFullScreen ? (isWindowToolbar ? 17 : leadingSafeInset + 18) : nil
        // Unified window toolbars use the rails instead of sidebar/inspector toggles.
        let sidebarToggleX: CGFloat? = (showsShellToggles && !isWindowToolbar)
            ? (isFullScreen ? leadingSafeInset + 56 : leadingSafeInset + 14)
            : nil
        let base = computeBuildRunBaseMetrics(
            width: width,
            isWindowToolbar: isWindowToolbar,
            isFullScreen: isFullScreen,
            showsShellToggles: showsShellToggles,
            leadingSafeInset: leadingSafeInset
        )
        let baseX = base.baseX
        let titleX = base.titleX
        let trailingSearchX = base.trailingSearchX
        let maxPillRight = trailingSearchX - 24
        let inspectorX: CGFloat? = (showsShellToggles && !isWindowToolbar)
            ? max(baseX + 158, width - 81)
            : nil
        let overflowX = width - 40
        let pillHeight: CGFloat = toolbarHeight >= 52 ? 30 : 28
        let pillY = floor((toolbarHeight - pillHeight) / 2)

        let titleFont = WorkbenchNSFonts.ui14Semibold
        let branchFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
        let projectFont = WorkbenchNSFonts.ui13Medium
        let profileFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
        let destFont = WorkbenchNSFonts.ui13Regular
        let statusFont = WorkbenchNSFonts.ui12Medium

        let measuredTitle = ceil(MinkTypography.measuredTextWidth(workspaceTitle, font: titleFont))
        let measuredBranch = ceil(MinkTypography.measuredTextWidth(branchName, font: branchFont))
        let titleReserve = max(110, min(220, max(measuredTitle, branchName.isEmpty ? 0 : measuredBranch + 36) + 16))
        let minPillX = titleX + titleReserve
        let maxAvailablePill = max(0, maxPillRight - minPillX)

        var projectTextW = max(64, min(240, ceil(MinkTypography.measuredTextWidth(projectName, font: projectFont)) + 4))
        var profileTextW = max(48, min(140, ceil(MinkTypography.measuredTextWidth(profileName, font: profileFont)) + 4))
        var destTextW = max(44, min(140, ceil(MinkTypography.measuredTextWidth(destinationName, font: destFont)) + 4))
        let statusTextW = max(48, ceil(MinkTypography.measuredTextWidth(statusLabel, font: statusFont)) + 6)
        let dividerX = 10 + 14 + 6 + statusTextW + 8
        let buildX = dividerX + 12
        let primaryX = buildX + 34
        let runClusterW = primaryX + 26
        let segmentedW: CGFloat = 144

        let targetW: (CGFloat) -> CGFloat = { 61 + $0 }
        let profileW: (CGFloat) -> CGFloat = { 52 + $0 }
        let destW: (CGFloat) -> CGFloat = { 52 + $0 }

        var showsProfile = true
        var showsDest = true
        var showsSegmented = true

        func totalPillWidth() -> CGFloat {
            var total = targetW(projectTextW)
            if showsProfile { total += profileW(profileTextW) + 6 }
            if showsDest { total += destW(destTextW) + 6 }
            if showsSegmented { total += segmentedW + 10 }
            total += runClusterW
            return total
        }

        if totalPillWidth() > maxAvailablePill {
            let minProject: CGFloat = 70
            let minProfile: CGFloat = 52
            let minDest: CGFloat = 48
            var excess = totalPillWidth() - maxAvailablePill
            let destShrink = min(excess, max(0, destTextW - minDest))
            destTextW -= destShrink
            excess -= destShrink
            let profileShrink = min(excess, max(0, profileTextW - minProfile))
            profileTextW -= profileShrink
            excess -= profileShrink
            let projectShrink = min(excess, max(0, projectTextW - minProject))
            projectTextW -= projectShrink
        }
        if totalPillWidth() > maxAvailablePill {
            showsProfile = false
        }
        if totalPillWidth() > maxAvailablePill {
            showsDest = false
        }
        if totalPillWidth() > maxAvailablePill {
            showsSegmented = false
        }

        let pillWidth = min(maxAvailablePill > 0 ? maxAvailablePill : totalPillWidth(), totalPillWidth())
        let minAllowedPillX = width >= 1080 ? minPillX : titleX + 100
        let centered = max(0, floor((width - pillWidth) / 2))
        var pillX = max(centered, minAllowedPillX)
        if pillX + pillWidth > maxPillRight {
            pillX = max(0, maxPillRight - pillWidth)
        }
        let searchX = max(pillX + pillWidth + 24, trailingSearchX)

        let rawTargetSegW = targetW(projectTextW)
        let targetSegW = min(rawTargetSegW, max(72, pillWidth - runClusterW))
        projectTextW = max(24, targetSegW - 61)
        var cursor = pillX + targetSegW
        let profileX: CGFloat?
        let resolvedProfileW: CGFloat
        if showsProfile {
            resolvedProfileW = profileW(profileTextW)
            profileX = cursor
            cursor += resolvedProfileW + 6
        } else {
            resolvedProfileW = 0
            profileX = nil
        }
        let destinationX: CGFloat?
        let resolvedDestW: CGFloat
        if showsDest {
            resolvedDestW = destW(destTextW)
            destinationX = cursor
            cursor += resolvedDestW + 6
        } else {
            resolvedDestW = 0
            destinationX = nil
        }
        let segmentedX: CGFloat?
        if showsSegmented {
            segmentedX = cursor
            cursor += segmentedW + 10
        } else {
            segmentedX = nil
        }
        let runX = max(pillX + targetSegW, pillX + pillWidth - runClusterW)

        let branchTextX = titleX + 17
        let branchMaxWidth = max(24, pillX - branchTextX - 22)
        let clampedBranchWidth = min(measuredBranch, branchMaxWidth)
        let branchChevronX = branchTextX + clampedBranchWidth + 6

        return BuildRunToolbarLayout(
            exitFullScreenX: exitFullScreenX,
            sidebarToggleX: sidebarToggleX,
            baseX: baseX,
            titleX: titleX,
            showsBranch: !branchName.isEmpty,
            branchTextMaxWidth: branchMaxWidth,
            branchChevronX: branchChevronX,
            pillX: pillX,
            pillWidth: pillWidth,
            pillHeight: pillHeight,
            pillY: pillY,
            projectTextWidth: projectTextW,
            targetSegmentWidth: targetSegW,
            profileX: profileX,
            profileWidth: resolvedProfileW,
            profileTextWidth: profileTextW,
            destinationX: destinationX,
            destinationWidth: resolvedDestW,
            destinationTextWidth: destTextW,
            segmentedX: segmentedX,
            runX: runX,
            runClusterWidth: runClusterW,
            statusTextWidth: statusTextW,
            dividerX: dividerX,
            buildX: buildX,
            primaryX: primaryX,
            searchX: searchX,
            inspectorToggleX: inspectorX,
            overflowX: overflowX
        )
    }

    private func computeBuildRunLayout(
        width: CGFloat,
        buildRun: BuildRunController,
        projectName: String,
        profileName: String,
        destinationName: String,
        statusLabel: String
    ) -> BuildRunToolbarLayout {
        Self.computeAdaptiveBuildRunLayout(
            width: width,
            toolbarHeight: toolbarHeight,
            isWindowToolbar: isWindowToolbar,
            isFullScreen: isFullScreen,
            showsShellToggles: showsShellToggles,
            leadingSafeInset: leadingSafeInset,
            workspaceTitle: viewModel.workspaceTitle,
            branchName: viewModel.branchName,
            projectName: projectName,
            profileName: profileName,
            destinationName: destinationName,
            statusLabel: statusLabel
        )
    }

    private struct BuildRunStatusStyle {
        let label: String
        let icon: MinkIconName
        let tint: Color
        let isActive: Bool
    }

    private func buildRunStatusStyle(_ status: BuildRunToolbarStatus) -> BuildRunStatusStyle {
        switch status {
        case .ready:
            return BuildRunStatusStyle(label: status.label, icon: .circleCheck, tint: MinkPalette.pass.color, isActive: false)
        case .library:
            return BuildRunStatusStyle(label: status.label, icon: .info, tint: MinkPalette.sub.color, isActive: false)
        case .restoring:
            return BuildRunStatusStyle(label: status.label, icon: .loader, tint: MinkPalette.readyToolbarRunning.color, isActive: true)
        case .restoreFailed:
            return BuildRunStatusStyle(label: status.label, icon: .circleX, tint: MinkPalette.fail.color, isActive: false)
        case .restoreCancelled:
            return BuildRunStatusStyle(label: status.label, icon: .circleMinus, tint: MinkPalette.readyToolbarHotReload.color, isActive: false)
        case .building:
            return BuildRunStatusStyle(label: status.label, icon: .loader, tint: MinkPalette.readyToolbarRunning.color, isActive: true)
        case .buildFailed:
            return BuildRunStatusStyle(label: status.label, icon: .circleX, tint: MinkPalette.fail.color, isActive: false)
        case .buildCancelled:
            return BuildRunStatusStyle(label: status.label, icon: .circleMinus, tint: MinkPalette.readyToolbarHotReload.color, isActive: false)
        case .running:
            return BuildRunStatusStyle(label: status.label, icon: .play, tint: MinkPalette.link.color, isActive: true)
        case .runEnded:
            return BuildRunStatusStyle(label: status.label, icon: .circleCheck, tint: MinkPalette.pass.color, isActive: false)
        case .launchFailed:
            return BuildRunStatusStyle(label: status.label, icon: .circleX, tint: MinkPalette.fail.color, isActive: false)
        }
    }

    private func buildRunActiveLabel(_ status: BuildRunToolbarStatus) -> String {
        switch status {
        case .restoring: return "Cancel Restore"
        case .building: return "Cancel Build"
        case .running: return "Stop"
        default: return "Stop"
        }
    }

    @ViewBuilder
    private func buildRunToolbarContent(width: CGFloat, buildRun: BuildRunController) -> some View {
        let dy = (toolbarHeight - 52) / 2
        let status = buildRun.toolbarStatus
        let statusStyle = buildRunStatusStyle(status)
        let selectedTarget = buildRun.selectedTarget
        let selectedFramework = buildRun.selection?.framework
        let selectedConfig = buildRun.selection?.configuration ?? viewModel.buildConfiguration
        let isProfileEnabled = selectedTarget?.isRunnable == true
        let profileName = buildRun.selectedProfileName ?? "Profile"
        let projectName = selectedTarget?.name ?? (viewModel.targetName.isEmpty ? "Select target" : viewModel.targetName)
        let destinationName = selectedFramework
            ?? (viewModel.destinationName.isEmpty ? "Local" : viewModel.destinationName)
        let showsFramework = selectedFramework != nil
        let layout = computeBuildRunLayout(
            width: width,
            buildRun: buildRun,
            projectName: projectName,
            profileName: profileName,
            destinationName: destinationName,
            statusLabel: statusStyle.label
        )
        let locationPath = trimmedWorkspaceLocationPath
        let showsLocationPath = !locationPath.isEmpty
        let showsSecondaryTitleLine = layout.showsBranch || showsLocationPath
        // A debug session truncates the title before its toolbar would reach it (#868).
        let debugTitleLimit = showsDebugToolbarCluster
            ? width - Self.windowButtonsWidth - Self.minimumDebugClusterWidth - 12 - layout.titleX
            : .greatestFiniteMagnitude
        let titleMaxWidth = max(24, min(layout.pillX - layout.titleX - 12, debugTitleLimit))

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: toolbarHeight)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: 1)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .accessibilityHidden(true)

            if isWindowToolbar && showsTrafficLights && !isFullScreen {
                WorkbenchWindowTrafficLights(
                    isWindowActive: isWindowActive,
                    toolbarHeight: toolbarHeight
                )
            }

            if isWindowToolbar && isFullScreen {
                WorkbenchIcon(.minimize2, x: 17, y: 17 + dy, width: 18, height: 18, tint: MinkPalette.ink.color)
            } else if let exitX = layout.exitFullScreenX {
                WorkbenchIcon(.minimize2, x: exitX, y: 17 + dy, width: 17, height: 17, tint: MinkPalette.sub.color)
            }

            if let sidebarX = layout.sidebarToggleX {
                WorkbenchIcon(
                    .panelLeft,
                    x: sidebarX,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: viewModel.isSidebarVisible ? MinkPalette.ink.color : MinkPalette.sub.color
                )
            }

            WorkbenchIcon(
                .chevronLeft,
                x: layout.baseX + 14,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: viewModel.canGoBack ? MinkPalette.ink.color : WorkbenchColors.chevronDisabled
            )
            WorkbenchIcon(
                .chevronRight,
                x: layout.baseX + 42,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: viewModel.canGoForward ? MinkPalette.ink.color : WorkbenchColors.chevronDisabled
            )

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

            if !showsDebugToolbarCluster {
            // Scheme / project / launch profile / destination / config pill
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.readyToolbarScheme.color)
                .frame(width: layout.pillWidth, height: layout.pillHeight)
                .offset(x: layout.pillX, y: layout.pillY)

            WorkbenchIcon(
                .box,
                x: layout.pillX + 12,
                y: layout.pillY + 7,
                width: 16,
                height: 16,
                tint: MinkPalette.iconProject.color
            )
            WorkbenchLabel(
                text: projectName,
                x: layout.pillX + 35,
                y: layout.pillY + 7,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.ink.color,
                width: layout.projectTextWidth,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            WorkbenchIcon(
                .chevronRight,
                x: layout.pillX + 35 + layout.projectTextWidth + 6,
                y: layout.pillY + 9,
                width: 12,
                height: 12,
                tint: MinkPalette.sub.color
            )

            if let profileX = layout.profileX {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.readyToolbarSegment.color)
                        .frame(width: layout.profileWidth, height: 25)
                    WorkbenchIcon(
                        .rocket,
                        x: 8,
                        y: 5,
                        width: 14,
                        height: 14,
                        tint: MinkPalette.readyToolbarRunning.color
                    )
                    WorkbenchLabel(
                        text: profileName,
                        x: 27,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Medium,
                        color: MinkPalette.ink.color,
                        width: layout.profileTextWidth,
                        alignment: .leading,
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                    WorkbenchIcon(
                        .chevronsUpDown,
                        x: layout.profileWidth - 20,
                        y: 6,
                        width: 13,
                        height: 13,
                        tint: MinkPalette.readyToolbarSecondary.color
                    )
                }
                .frame(width: layout.profileWidth, height: 25, alignment: .topLeading)
                .opacity(isProfileEnabled ? 1 : 0.45)
                .offset(x: profileX, y: layout.pillY + 3)
            }

            if let destinationX = layout.destinationX {
                WorkbenchIcon(
                    showsFramework ? .layers : .laptop,
                    x: destinationX + 6,
                    y: layout.pillY + 7,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.readyToolbarSecondary.color
                )
                WorkbenchLabel(
                    text: destinationName,
                    x: destinationX + 28,
                    y: layout.pillY + 7,
                    font: WorkbenchNSFonts.ui13Regular,
                    color: MinkPalette.ink.color,
                    width: layout.destinationTextWidth,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    .chevronsUpDown,
                    x: destinationX + 28 + layout.destinationTextWidth + 4,
                    y: layout.pillY + 8,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.readyToolbarSecondary.color
                )
            }

            if let segmentedX = layout.segmentedX {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.readyToolbarSegment.color)
                        .frame(width: 144, height: 25)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.readyToolbarChosen.color)
                        .frame(width: 70, height: 21)
                        .offset(x: selectedConfig == .debug ? 2 : 72, y: 2)
                    WorkbenchLabel(
                        text: BuildConfiguration.debug.title,
                        x: 15,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Medium,
                        color: selectedConfig == .debug ? MinkPalette.readyToolbarDebug.color : MinkPalette.readyToolbarRelease.color,
                        accessibilityHidden: true
                    )
                    WorkbenchLabel(
                        text: BuildConfiguration.release.title,
                        x: 85,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Medium,
                        color: selectedConfig == .release ? MinkPalette.readyToolbarDebug.color : MinkPalette.readyToolbarRelease.color,
                        accessibilityHidden: true
                    )
                }
                .frame(width: 144, height: 25, alignment: .topLeading)
                .offset(x: segmentedX, y: layout.pillY + 3)
            }

            buildRunControls(
                buildRun: buildRun,
                statusStyle: statusStyle,
                layout: layout,
                xOffset: layout.runX,
                yShift: dy
            )
            }

            WorkbenchIcon(
                .search,
                x: layout.searchX,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: MinkPalette.ink.color
            )

            if let inspectorX = layout.inspectorToggleX {
                WorkbenchIcon(
                    .panelRight,
                    x: inspectorX,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: isInspectorVisible ? MinkPalette.ink.color : MinkPalette.sub.color
                )
            }

            WorkbenchIcon(
                .ellipsis,
                x: layout.overflowX,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: MinkPalette.ink.color
            )

            buildRunToolbarHitTargets(
                layout: layout,
                buildRun: buildRun,
                status: status,
                statusStyle: statusStyle,
                isProfileEnabled: isProfileEnabled,
                projectName: projectName,
                profileName: profileName,
                destinationName: destinationName,
                showsFramework: showsFramework
            )

            debugToolbarOverlay(
                width: width,
                titleEndX: titleEndX(titleX: layout.titleX, maxWidth: titleMaxWidth, showsBranch: layout.showsBranch)
            )
        }
        .frame(width: width, height: toolbarHeight, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private func buildRunControls(
        buildRun: BuildRunController,
        statusStyle: BuildRunStatusStyle,
        layout: BuildRunToolbarLayout,
        xOffset: CGFloat,
        yShift: CGFloat
    ) -> some View {
        let buildX: CGFloat = layout.buildX
        let primaryX: CGFloat = layout.primaryX
        let dividerX: CGFloat = layout.dividerX
        let hasTarget = buildRun.selectedTarget != nil
        let buildAvailable = hasTarget
        let runAvailable = buildRun.canRunSelectedTarget
        let playTint: Color = runAvailable ? MinkPalette.pass.color : MinkPalette.checkpointDisabledText.color

        ZStack(alignment: .topLeading) {
            WorkbenchIcon(
                statusStyle.icon,
                x: 10,
                y: 19,
                width: 14,
                height: 14,
                tint: statusStyle.tint
            )
            WorkbenchLabel(
                text: statusStyle.label,
                x: 30,
                y: 18,
                font: WorkbenchNSFonts.ui12Medium,
                color: statusStyle.tint,
                width: layout.statusTextWidth,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            Rectangle()
                .fill(MinkPalette.readyToolbarDivider.color)
                .frame(width: 1, height: 18)
                .offset(x: dividerX, y: 17)
                .accessibilityHidden(true)
            WorkbenchIcon(
                .hammer,
                x: buildX,
                y: 17,
                width: 18,
                height: 18,
                tint: buildAvailable
                    ? (statusStyle.isActive ? MinkPalette.ink.color.opacity(0.45) : MinkPalette.ink.color)
                    : MinkPalette.checkpointDisabledText.color
            )

            if statusStyle.isActive {
                WorkbenchIcon(
                    .square,
                    x: primaryX,
                    y: 19,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.stop.color
                )
            } else {
                WorkbenchIcon(
                    .run,
                    x: primaryX,
                    y: 18,
                    width: 14,
                    height: 16,
                    tint: playTint
                )
            }
        }
        .frame(width: layout.runClusterWidth, height: 52, alignment: .topLeading)
        .offset(x: xOffset, y: yShift)
    }

    @ViewBuilder
    private func buildRunToolbarHitTargets(
        layout: BuildRunToolbarLayout,
        buildRun: BuildRunController,
        status: BuildRunToolbarStatus,
        statusStyle: BuildRunStatusStyle,
        isProfileEnabled: Bool,
        projectName: String,
        profileName: String,
        destinationName: String,
        showsFramework: Bool
    ) -> some View {
        let dy = (toolbarHeight - 52) / 2
        let buildX: CGFloat = layout.buildX
        let primaryX: CGFloat = layout.primaryX

        if isWindowToolbar && isFullScreen {
            transparentButton(
                id: "exitFullScreen", x: 13, y: 13 + dy, width: 26, height: 26,
                label: "Exit Full Screen", identifier: "workbench.toolbar.exitFullScreen"
            ) { onExitFullScreen?() }
        } else if let exitX = layout.exitFullScreenX {
            transparentButton(
                id: "exitFullScreen", x: exitX - 4, y: 14 + dy, width: 26, height: 24,
                label: "Exit Full Screen", identifier: "workbench.toolbar.exitFullScreen"
            ) { onExitFullScreen?() }
        }

        if let sidebarX = layout.sidebarToggleX {
            transparentButton(
                id: "toggleSidebar", x: sidebarX - 4, y: 14 + dy, width: 26, height: 24,
                label: viewModel.isSidebarVisible ? "Hide Navigator" : "Show Navigator",
                identifier: "workbench.toolbar.toggleSidebar"
            ) {
                if let onToggleSidebar { onToggleSidebar() } else { viewModel.toggleSidebar() }
            }
        }

        transparentButton(
            id: "back", x: layout.baseX + 10, y: 14 + dy, width: 26, height: 24,
            label: viewModel.canGoBack ? (viewModel.navigationBackwardDestinationLabel ?? "Back") : "Back",
            identifier: "workbench.toolbar.back",
            isEnabled: viewModel.canGoBack
        ) { Task { await viewModel.goBack() } }

        transparentButton(
            id: "forward", x: layout.baseX + 38, y: 14 + dy, width: 26, height: 24,
            label: viewModel.canGoForward ? (viewModel.navigationForwardDestinationLabel ?? "Forward") : "Forward",
            identifier: "workbench.toolbar.forward",
            isEnabled: viewModel.canGoForward
        ) { Task { await viewModel.goForward() } }

        if layout.showsBranch {
            transparentButton(
                id: "branch", x: layout.titleX - 4, y: 22 + dy,
                width: max(48, layout.branchChevronX + 16 - (layout.titleX - 4)), height: 26,
                label: "Branch \(viewModel.branchName)", identifier: "workbench.toolbar.branch"
            ) {}
        }

        if !showsDebugToolbarCluster {
        transparentButton(
            id: "target", x: layout.pillX + 4, y: layout.pillY + 2, width: max(48, layout.targetSegmentWidth - 8), height: 26,
            label: "Target \(projectName)", identifier: "workbench.toolbar.target"
        ) { buildRun.toggleTargetPicker() }

        if let profileX = layout.profileX {
            transparentButton(
                id: "profile", x: profileX, y: layout.pillY + 3, width: layout.profileWidth, height: 25,
                label: "Launch profile \(profileName)",
                identifier: "workbench.toolbar.profile",
                isEnabled: isProfileEnabled,
                disabledReason: isProfileEnabled ? nil : (buildRun.runUnavailableReason ?? "Select a runnable project")
            ) { buildRun.toggleLaunchProfilePopover() }
        }

        if let destinationX = layout.destinationX {
            transparentButton(
                id: "framework", x: destinationX, y: layout.pillY + 2, width: layout.destinationWidth, height: 26,
                label: showsFramework ? "Framework \(destinationName)" : "Destination \(destinationName)",
                identifier: "workbench.toolbar.framework"
            ) { buildRun.toggleTargetPicker() }
        }

        if let segmentedX = layout.segmentedX {
            transparentButton(
                id: "debug", x: segmentedX + 2, y: layout.pillY + 3, width: 70, height: 25,
                label: BuildConfiguration.debug.title,
                identifier: "workbench.toolbar.config.debug"
            ) {
                buildRun.selectConfiguration(.debug)
                viewModel.setBuildConfiguration(.debug)
            }
            transparentButton(
                id: "release", x: segmentedX + 72, y: layout.pillY + 3, width: 70, height: 25,
                label: BuildConfiguration.release.title,
                identifier: "workbench.toolbar.config.release"
            ) {
                buildRun.selectConfiguration(.release)
                viewModel.setBuildConfiguration(.release)
            }
        }

        WorkbenchToolbarHitButton(
            label: statusStyle.label,
            identifier: "workbench.toolbar.status",
            width: max(48, layout.dividerX - 6),
            height: 26,
            onHoverChange: { _ in }
        ) {}
        .offset(x: layout.runX + 6, y: 13 + dy)

        transparentButton(
            id: "build", x: layout.runX + buildX - 4, y: 14 + dy, width: 26, height: 24,
            label: "Build",
            identifier: "workbench.toolbar.build",
            isEnabled: buildRun.selectedTarget != nil,
            disabledReason: buildRun.selectedTarget == nil ? "Select a target to build." : nil
        ) { buildRun.requestBuild() }

        let primaryLabel = statusStyle.isActive ? buildRunActiveLabel(status) : "Run"
        let primaryIdentifier = statusStyle.isActive ? "workbench.toolbar.stop" : "workbench.toolbar.run"
        let primaryEnabled = statusStyle.isActive || buildRun.canRunSelectedTarget
        let primaryDisabledReason: String? = (statusStyle.isActive || primaryEnabled)
            ? nil
            : buildRun.runUnavailableReason
        transparentButton(
            id: "primaryAction", x: layout.runX + primaryX - 8, y: 13 + dy, width: 30, height: 26,
            label: primaryLabel,
            identifier: primaryIdentifier,
            isEnabled: primaryEnabled,
            disabledReason: primaryDisabledReason
        ) {
            if statusStyle.isActive {
                switch status {
                case .restoring:
                    if let restore = buildRun.activeRestoreOperation {
                        buildRun.cancelOperation(id: restore.id)
                    }
                case .building:
                    if let build = buildRun.activeBuildOperation {
                        buildRun.cancelOperation(id: build.id)
                    }
                case .running:
                    buildRun.stopActiveRun()
                default:
                    break
                }
            } else {
                buildRun.requestRun()
            }
        }
        }

        transparentButton(
            id: "search", x: layout.searchX - 3, y: 14 + dy, width: 26, height: 24,
            label: "Search", identifier: "workbench.toolbar.search"
        ) { viewModel.requestSearch() }

        if let inspectorX = layout.inspectorToggleX {
            transparentButton(
                id: "toggleInspector", x: inspectorX - 4, y: 14 + dy, width: 26, height: 24,
                label: isInspectorVisible ? "Hide Inspector" : "Show Inspector",
                identifier: "workbench.toolbar.toggleInspector"
            ) { onToggleInspector?() }
        }

        transparentButton(
            id: "overflow", x: layout.overflowX - 4, y: 14 + dy, width: 26, height: 24,
            label: "More Toolbar Actions", identifier: "workbench.toolbar.overflow"
        ) { onOverflowTapped?() }
    }

    @ViewBuilder
    private func legacyToolbarContent(width: CGFloat) -> some View {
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

            // Navigation chevrons (#73)
            let canGoBack = viewModel.canGoBack
            let canGoForward = viewModel.canGoForward
            if hoveredButton == "back", canGoBack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.controlHoverFill.color)
                    .frame(width: 26, height: 24)
                    .offset(x: layout.baseX + 10, y: 14 + dy)
            }
            WorkbenchIcon(
                .chevronLeft,
                x: layout.baseX + 14,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: canGoBack ? MinkPalette.ink.color : WorkbenchColors.chevronDisabled
            )
            if hoveredButton == "forward", canGoForward {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.controlHoverFill.color)
                    .frame(width: 26, height: 24)
                    .offset(x: layout.baseX + 38, y: 14 + dy)
            }
            WorkbenchIcon(
                .chevronRight,
                x: layout.baseX + 42,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: canGoForward ? MinkPalette.ink.color : WorkbenchColors.chevronDisabled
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

            if !showsDebugToolbarCluster {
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
            }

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

            debugToolbarOverlay(
                width: width,
                titleEndX: titleEndX(titleX: layout.titleX, maxWidth: titleMaxWidth, showsBranch: layout.showsBranch)
            )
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

    private var areRunActionsAvailable: Bool { viewModel.runActionsAvailable }

    private var areBuildActionsAvailable: Bool {
        if viewModel.managesWorkspaceTools { return true }
        return areRunActionsAvailable
    }

    private var buildUnavailableReason: String {
        viewModel.runUnavailableExplanation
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
        let activity = viewModel.workspaceActivity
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

            WorkspaceActivityLabel(activity: activity, width: 80)
                .offset(x: 10, y: 13)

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
                label: "Run status \(activity.rawValue)",
                identifier: "workbench.toolbar.status",
                width: 82,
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
            label: viewModel.canGoBack ? (viewModel.navigationBackwardDestinationLabel ?? "Back") : "Back",
            identifier: "workbench.toolbar.back",
            isEnabled: viewModel.canGoBack
        ) {
            Task { await viewModel.goBack() }
        }

        transparentButton(
            id: "forward",
            x: layout.baseX + 38,
            y: 14 + dy,
            width: 26,
            height: 24,
            label: viewModel.canGoForward ? (viewModel.navigationForwardDestinationLabel ?? "Forward") : "Forward",
            identifier: "workbench.toolbar.forward",
            isEnabled: viewModel.canGoForward
        ) {
            Task { await viewModel.goForward() }
        }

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

        if !showsDebugToolbarCluster && layout.showsTargetAndDestination {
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
                if id == "forward" {
                    viewModel.isNavigationForwardTooltipVisible = hovering && viewModel.canGoForward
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
