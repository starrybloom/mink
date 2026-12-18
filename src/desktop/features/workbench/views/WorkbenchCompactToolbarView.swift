import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// Actions available in the compact toolbar overflow menu (`sbLZH` / `S4ZHT` & `yojXH` / `QLIcp`).
public enum WorkbenchOverflowAction: String, CaseIterable, Sendable, Hashable, Identifiable {
    case runDestination
    case switchBranch
    case toggleNavigator
    case toggleInspector
    case toggleTerminal
    case customizeToolbar

    public var id: String { rawValue }

    public var iconName: MinkIconName {
        switch self {
        case .runDestination:
            return .laptop
        case .switchBranch:
            return .gitBranch
        case .toggleNavigator:
            return .panelLeft
        case .toggleInspector:
            return .panelRight
        case .toggleTerminal:
            return .terminal
        case .customizeToolbar:
            return .settings2
        }
    }

    public func title(
        isNavigatorVisible: Bool = false,
        isInspectorVisible: Bool = false,
        isTerminalVisible: Bool = false
    ) -> String {
        switch self {
        case .runDestination:
            return "Run Destination"
        case .switchBranch:
            return "Switch Branch…"
        case .toggleNavigator:
            return isNavigatorVisible ? "Hide Navigator" : "Show Navigator"
        case .toggleInspector:
            return isInspectorVisible ? "Hide Inspector" : "Show Inspector"
        case .toggleTerminal:
            return isTerminalVisible ? "Hide Terminal" : "Show Terminal"
        case .customizeToolbar:
            return "Customize Toolbar…"
        }
    }

    public var accessibilityIdentifier: String {
        "workbench.overflow.\(rawValue)"
    }
}

/// Compact 720x52 unified toolbar for narrow workspaces matching Board 06
/// (`gXmi7` / `nf5ZN`) and Domain 12 (`k41uPq` / `G16VHO`, `yojXH` / `QLIcp`).
@MainActor
public struct WorkbenchCompactToolbarView: View {
    /// Live compact toolbar height matching the 40-point Pencil `Shell / Compact toolbar`.
    public static let liveToolbarHeight: CGFloat = 40

    public let workspaceTitle: String
    private let locationPath: String
    public let branchName: String
    public let targetName: String
    public let buildConfiguration: BuildConfiguration
    public let runState: ToolbarRunState
    public let isSidebarVisible: Bool
    public let isOverflowOpen: Bool
    public let showsTrafficLights: Bool
    public let isFullScreen: Bool
    public let isWindowActive: Bool
    /// Reference fixtures keep the 52-point toolbar; live windows pass 40.
    public let toolbarHeight: CGFloat
    public let isRunAvailable: Bool
    public let runUnavailableReason: String?
    public let canBuildWithWorkspaceTools: Bool
    public let onToggleSidebar: (() -> Void)?
    public let onSelectTarget: (() -> Void)?
    public let onSelectConfiguration: (() -> Void)?
    public let onBuild: (() -> Void)?
    public let onRun: (() -> Void)?
    public let onSearch: (() -> Void)?
    public let onToggleOverflow: (() -> Void)?
    public let onExitFullScreen: (() -> Void)?

    @State private var hoveredControl: String?

    public init(
        workspaceTitle: String = SampleHarborWorkspace.workspaceTitle,
        locationPath: String = "",
        branchName: String = SampleHarborWorkspace.branchName,
        targetName: String = SampleHarborWorkspace.targetName,
        buildConfiguration: BuildConfiguration = .debug,
        runState: ToolbarRunState = .ready,
        isSidebarVisible: Bool = false,
        isOverflowOpen: Bool = false,
        showsTrafficLights: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        toolbarHeight: CGFloat = MinkMetrics.toolbarHeight,
        isRunAvailable: Bool = true,
        runUnavailableReason: String? = nil,
        onToggleSidebar: (() -> Void)? = nil,
        onSelectTarget: (() -> Void)? = nil,
        onSelectConfiguration: (() -> Void)? = nil,
        onBuild: (() -> Void)? = nil,
        onRun: (() -> Void)? = nil,
        onSearch: (() -> Void)? = nil,
        onToggleOverflow: (() -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil,
        canBuildWithWorkspaceTools: Bool = false
    ) {
        self.workspaceTitle = workspaceTitle
        self.locationPath = locationPath
        self.branchName = branchName
        self.targetName = targetName
        self.buildConfiguration = buildConfiguration
        self.runState = runState
        self.isSidebarVisible = isSidebarVisible
        self.isOverflowOpen = isOverflowOpen
        self.showsTrafficLights = showsTrafficLights
        self.isFullScreen = isFullScreen
        self.isWindowActive = isWindowActive
        self.toolbarHeight = toolbarHeight
        self.isRunAvailable = isRunAvailable
        self.runUnavailableReason = runUnavailableReason
        self.canBuildWithWorkspaceTools = canBuildWithWorkspaceTools
        self.onToggleSidebar = onToggleSidebar
        self.onSelectTarget = onSelectTarget
        self.onSelectConfiguration = onSelectConfiguration
        self.onBuild = onBuild
        self.onRun = onRun
        self.onSearch = onSearch
        self.onToggleOverflow = onToggleOverflow
        self.onExitFullScreen = onExitFullScreen
    }

    public init(
        viewModel: WorkbenchViewModel,
        isOverflowOpen: Bool = false,
        showsTrafficLights: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        toolbarHeight: CGFloat = MinkMetrics.toolbarHeight,
        onToggleSidebar: (() -> Void)? = nil,
        onSelectTarget: (() -> Void)? = nil,
        onSelectConfiguration: (() -> Void)? = nil,
        onToggleOverflow: (() -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil
    ) {
        self.init(
            workspaceTitle: viewModel.workspaceTitle,
            locationPath: viewModel.workspaceLocationPath,
            branchName: viewModel.branchName,
            targetName: viewModel.targetName,
            buildConfiguration: viewModel.buildConfiguration,
            runState: viewModel.runState,
            isSidebarVisible: viewModel.isSidebarVisible,
            isOverflowOpen: isOverflowOpen,
            showsTrafficLights: showsTrafficLights,
            isFullScreen: isFullScreen,
            isWindowActive: isWindowActive,
            toolbarHeight: toolbarHeight,
            isRunAvailable: viewModel.isRunAvailable,
            runUnavailableReason: viewModel.isRunAvailable ? nil : viewModel.runUnavailableExplanation,
            onToggleSidebar: onToggleSidebar ?? { viewModel.toggleSidebar() },
            onSelectTarget: onSelectTarget,
            onSelectConfiguration: onSelectConfiguration ?? {
                viewModel.setBuildConfiguration(
                    viewModel.buildConfiguration == .debug ? .release : .debug
                )
            },
            onBuild: { viewModel.triggerBuild() },
            onRun: { viewModel.toggleRunPause() },
            onSearch: { viewModel.requestSearch() },
            onToggleOverflow: onToggleOverflow,
            onExitFullScreen: onExitFullScreen,
            canBuildWithWorkspaceTools: viewModel.managesWorkspaceTools
        )
    }

    private var hasBuildTarget: Bool {
        !targetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var buildActionsAvailable: Bool {
        isRunAvailable && hasBuildTarget
    }

    private var buildUnavailableExplanation: String {
        let trimmed = runUnavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty
            ? "Select an executable project to build and run this target."
            : trimmed
    }

    private var statusTitle: String {
        buildActionsAvailable ? runState.statusTitle : "Unavailable"
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let dy = (toolbarHeight - 52) / 2
            let pillHeight: CGFloat = toolbarHeight >= 52 ? 32 : 28
            let pillY = floor((toolbarHeight - pillHeight) / 2)
            let searchX = max(590, width - 81)
            let overflowHighlightX = max(620, width - 51)
            let overflowX = max(628, width - 43)
            let sidebarToggleX: CGFloat = isFullScreen ? 56 : 94
            let available = buildActionsAvailable
            let buildEnabled = available || canBuildWithWorkspaceTools
            let statusTint: Color = available ? statusColor : WorkbenchColors.checkpointWarning
            let actionTint: Color = buildEnabled
                ? MinkPalette.ink.color
                : MinkPalette.checkpointDisabledText.color
            let runTint: Color = available ? statusColor : MinkPalette.checkpointDisabledText.color

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: toolbarHeight)

                if showsTrafficLights && !isFullScreen {
                    WorkbenchWindowTrafficLights(
                        isWindowActive: isWindowActive,
                        toolbarHeight: toolbarHeight
                    )
                }

                if isFullScreen {
                    hoverRect(id: "exitFullScreen", x: 14, y: 14 + dy, width: 26, height: 24)
                    WorkbenchIcon(
                        .minimize2,
                        x: 18,
                        y: 17 + dy,
                        width: 17,
                        height: 17,
                        tint: MinkPalette.sub.color
                    )
                    hitButton(
                        id: "exitFullScreen",
                        x: 14,
                        y: 14 + dy,
                        width: 26,
                        height: 24,
                        label: "Exit Full Screen",
                        identifier: "workbench.compactToolbar.exitFullScreen"
                    ) {
                        onExitFullScreen?()
                    }
                }

                // Leading sidebar toggle
                hoverRect(id: "toggleSidebar", x: sidebarToggleX - 4, y: 14 + dy, width: 26, height: 24)
                WorkbenchIcon(
                    .panelLeft,
                    x: sidebarToggleX,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "toggleSidebar",
                    x: sidebarToggleX - 4,
                    y: 14 + dy,
                    width: 26,
                    height: 24,
                    label: isSidebarVisible ? "Hide Navigator" : "Show Navigator",
                    identifier: "workbench.compactToolbar.toggleSidebar"
                ) {
                    onToggleSidebar?()
                }

                // Workspace title + branch metadata
                WorkbenchLabel(
                    text: workspaceTitle,
                    x: 139,
                    y: (branchName.isEmpty ? 17 : 8) + dy,
                    font: WorkbenchNSFonts.ui14Semibold,
                    color: MinkPalette.ink.color,
                    width: 82,
                    alignment: .leading,
                    truncationMode: .tail
                )
                .accessibilityIdentifier("workbench.compactToolbar.title")
                .accessibilityLabel(locationPath.isEmpty ? workspaceTitle : "\(workspaceTitle), \(locationPath)")
                .help(locationPath.isEmpty ? workspaceTitle : locationPath)

                if !branchName.isEmpty {
                    WorkbenchIcon(
                        .gitBranch,
                        x: 139,
                        y: 29 + dy,
                        width: 12,
                        height: 12,
                        tint: MinkPalette.sub.color
                    )
                    WorkbenchLabel(
                        text: branchName,
                        x: 156,
                        y: 26 + dy,
                        font: WorkbenchNSFonts.ui12Regular,
                        color: MinkPalette.sub.color,
                        width: 66,
                        alignment: .leading,
                        truncationMode: .tail
                    )
                    .accessibilityLabel("Branch \(branchName)")
                    .accessibilityIdentifier("workbench.compactToolbar.branch")
                }

                // Compact scheme, configuration, status, Build & Run pill
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.readyToolbarScheme.color)
                    .frame(width: 353, height: pillHeight)
                    .offset(x: 228, y: pillY)

                hoverRect(id: "target", x: 234, y: 13 + dy, width: 124, height: 26)
                WorkbenchIcon(
                    .box,
                    x: 240,
                    y: 18 + dy,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.link.color
                )
                WorkbenchLabel(
                    text: targetName,
                    x: 264,
                    y: 18 + dy,
                    font: WorkbenchNSFonts.ui13Medium,
                    color: MinkPalette.ink.color,
                    width: 72,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    .chevronDown,
                    x: 339,
                    y: 20 + dy,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "target",
                    x: 234,
                    y: 13 + dy,
                    width: 124,
                    height: 26,
                    label: "Target \(targetName)",
                    identifier: "workbench.compactToolbar.target"
                ) {
                    onSelectTarget?()
                }

                hoverRect(id: "config", x: 364, y: 13 + dy, width: 68, height: 26)
                WorkbenchLabel(
                    text: buildConfiguration.title,
                    x: 370,
                    y: 18 + dy,
                    font: WorkbenchNSFonts.ui13Regular,
                    color: MinkPalette.ink.color,
                    width: 42,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    .chevronDown,
                    x: 413,
                    y: 20 + dy,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "config",
                    x: 364,
                    y: 13 + dy,
                    width: 68,
                    height: 26,
                    label: "Build Configuration \(buildConfiguration.title)",
                    identifier: "workbench.compactToolbar.config"
                ) {
                    onSelectConfiguration?()
                }

                if available {
                    WorkbenchIcon(
                        statusIcon,
                        x: 443,
                        y: 19 + dy,
                        width: 14,
                        height: 14,
                        tint: statusTint
                    )
                } else {
                    WorkbenchCircleAlertIcon(
                        x: 443,
                        y: 19 + dy,
                        width: 14,
                        height: 14,
                        tint: statusTint
                    )
                }
                WorkbenchLabel(
                    text: statusTitle,
                    x: 462,
                    y: 18 + dy,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: statusTint,
                    accessibilityHidden: true
                )
                WorkbenchToolbarHitButton(
                    label: "Run status \(statusTitle)",
                    identifier: "workbench.compactToolbar.status",
                    width: 64,
                    height: 26,
                    onHoverChange: { _ in }
                ) {}
                .offset(x: 440, y: 13 + dy)

                hoverRect(id: "build", x: 516, y: 14 + dy, width: 26, height: 24)
                WorkbenchIcon(
                    .hammer,
                    x: 521,
                    y: 17 + dy,
                    width: 17,
                    height: 17,
                    tint: actionTint
                )
                hitButton(
                    id: "build",
                    x: 516,
                    y: 14 + dy,
                    width: 26,
                    height: 24,
                    label: "Build",
                    identifier: "workbench.compactToolbar.build",
                    isEnabled: buildEnabled,
                    disabledReason: buildEnabled ? nil : buildUnavailableExplanation
                ) {
                    onBuild?()
                }

                hoverRect(id: "run", x: 547, y: 13 + dy, width: 26, height: 26)
                WorkbenchIcon(
                    runActionIcon,
                    x: 553,
                    y: 18 + dy,
                    width: runState == .ready ? 14 : 16,
                    height: 16,
                    tint: runTint
                )
                hitButton(
                    id: "run",
                    x: 547,
                    y: 13 + dy,
                    width: 26,
                    height: 26,
                    label: runActionLabel,
                    identifier: "workbench.compactToolbar.run",
                    isEnabled: available,
                    disabledReason: available ? nil : buildUnavailableExplanation
                ) {
                    onRun?()
                }

                // Trailing search + overflow menu trigger
                hoverRect(id: "search", x: searchX - 4, y: 14 + dy, width: 26, height: 24)
                WorkbenchIcon(
                    .search,
                    x: searchX,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "search",
                    x: searchX - 4,
                    y: 14 + dy,
                    width: 26,
                    height: 24,
                    label: "Search",
                    identifier: "workbench.compactToolbar.search"
                ) {
                    onSearch?()
                }

                if isOverflowOpen {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.selection.color)
                        .frame(width: 34, height: 30)
                        .offset(x: overflowHighlightX, y: 11 + dy)
                } else {
                    hoverRect(id: "overflow", x: overflowHighlightX, y: 11 + dy, width: 34, height: 30)
                }
                WorkbenchIcon(
                    .ellipsis,
                    x: overflowX,
                    y: 17 + dy,
                    width: 18,
                    height: 18,
                    tint: isOverflowOpen ? MinkPalette.ink.color : MinkPalette.sub.color
                )
                hitButton(
                    id: "overflow",
                    x: overflowHighlightX,
                    y: 11 + dy,
                    width: 34,
                    height: 30,
                    label: "More Toolbar Actions",
                    identifier: "workbench.compactToolbar.overflow"
                ) {
                    onToggleOverflow?()
                }
            }
            .frame(width: width, height: toolbarHeight, alignment: .topLeading)
            .clipped()
        }
        .frame(height: toolbarHeight)
    }

    private var statusColor: Color {
        switch runState {
        case .ready:
            return MinkPalette.pass.color
        case .running:
            return MinkPalette.running.color
        case .paused:
            return MinkPalette.paused.color
        }
    }

    private var statusIcon: MinkIconName {
        switch runState {
        case .ready:
            return .circleCheck
        case .running:
            return .activity
        case .paused:
            return .pause
        }
    }

    private var runActionIcon: MinkIconName {
        switch runState {
        case .ready:
            return .run
        case .running:
            return .runPause
        case .paused:
            return .continueExecution
        }
    }

    private var runActionLabel: String {
        switch runState {
        case .ready:
            return "Run"
        case .running:
            return "Pause"
        case .paused:
            return "Continue"
        }
    }

    @ViewBuilder
    private func hoverRect(id: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        if hoveredControl == id {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.hoverHighlightFill.color)
                .frame(width: width, height: height)
                .offset(x: x, y: y)
        }
    }

    private func hitButton(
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
                    hoveredControl = id
                } else if hoveredControl == id {
                    hoveredControl = nil
                }
            },
            action: action
        )
        .offset(x: x, y: y)
    }
}

/// Visual variants for the 264pt toolbar overflow menu. Standard is the
/// 264x246 Domain 12 menu with six rows; `compactCheckpoint` is the 264x210
/// Board 10 Compact actions menu (`X8zom` / `ALQkF`) with five rows.
public enum WorkbenchOverflowMenuStyle: Sendable, Equatable {
    case standard
    case compactCheckpoint
}

/// 264x246 toolbar overflow popover matching Board 06 (`sbLZH` / `S4ZHT`) and
/// Domain 12 (`yojXH` / `QLIcp`), holding destination, branch switching, panel
/// toggles, and toolbar customization commands.
@MainActor
public struct WorkbenchToolbarOverflowMenuView: View {
    public static let referenceSize = CGSize(width: 264, height: 246)
    public static let compactCheckpointSize = CGSize(width: 264, height: 210)

    public let destinationName: String
    public let isNavigatorVisible: Bool
    public let isInspectorVisible: Bool
    public let isTerminalVisible: Bool
    public let highlightedAction: WorkbenchOverflowAction?
    public let style: WorkbenchOverflowMenuStyle
    public let onSelectAction: ((WorkbenchOverflowAction) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    public init(
        destinationName: String = SampleHarborWorkspace.destinationName,
        isNavigatorVisible: Bool = false,
        isInspectorVisible: Bool = false,
        isTerminalVisible: Bool = false,
        highlightedAction: WorkbenchOverflowAction? = nil,
        style: WorkbenchOverflowMenuStyle = .standard,
        onSelectAction: ((WorkbenchOverflowAction) -> Void)? = nil
    ) {
        self.destinationName = destinationName
        self.isNavigatorVisible = isNavigatorVisible
        self.isInspectorVisible = isInspectorVisible
        self.isTerminalVisible = isTerminalVisible
        self.highlightedAction = highlightedAction
        self.style = style
        self.onSelectAction = onSelectAction
    }

    private var menuSize: CGSize {
        style == .compactCheckpoint ? Self.compactCheckpointSize : Self.referenceSize
    }

    public var body: some View {
        let size = menuSize

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .fill(MinkPalette.controlFace.color)
                .frame(width: size.width, height: size.height)

            WorkbenchOverflowMenuRows(
                style: style,
                destinationName: destinationName,
                isNavigatorVisible: isNavigatorVisible,
                isInspectorVisible: isInspectorVisible,
                isTerminalVisible: isTerminalVisible,
                highlightedAction: highlightedAction,
                onSelectAction: onSelectAction
            )

            overflowLabelsCanvas()

            RoundedRectangle(cornerRadius: 10, style: .circular)
                .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
        }
        .frame(
            width: size.width,
            height: size.height,
            alignment: .topLeading
        )
        .background(
            WorkbenchPopoverSoftShadow(
                shapeSize: size,
                cornerRadius: 10,
                color: Color.black.opacity(Double(0x38) / 255.0),
                blurRadius: 22,
                offsetY: 8,
                padding: 56
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Toolbar Overflow Menu")
        .accessibilityIdentifier("workbench.overflow.menu")
    }

    private func overflowLabelsCanvas() -> some View {
        let scheme = colorScheme
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let resolveCGColor: (Color) -> CGColor = { color in
            var resolved = NSColor.labelColor.cgColor
            appearance?.performAsCurrentDrawingAppearance {
                let nsColor = NSColor(color)
                resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
            }
            return resolved
        }

        let inkCG = resolveCGColor(MinkPalette.ink.color)
        let subCG = resolveCGColor(MinkPalette.sub.color)
        let titleFont = WorkbenchNSFonts.ui13Regular
        let metaFont = WorkbenchNSFonts.ui12Regular

        let rows: [(title: String, y: CGFloat, trailing: String?)]
        if style == .compactCheckpoint {
            rows = [
                (
                    WorkbenchOverflowAction.runDestination.title(),
                    17,
                    destinationName
                ),
                (
                    WorkbenchOverflowAction.switchBranch.title(),
                    53,
                    nil
                ),
                (
                    WorkbenchOverflowAction.toggleInspector.title(isInspectorVisible: isInspectorVisible),
                    98,
                    nil
                ),
                (
                    WorkbenchOverflowAction.toggleTerminal.title(isTerminalVisible: isTerminalVisible),
                    134,
                    nil
                ),
                (
                    WorkbenchOverflowAction.customizeToolbar.title(),
                    179,
                    nil
                ),
            ]
        } else {
            rows = [
                (
                    WorkbenchOverflowAction.runDestination.title(),
                    17,
                    destinationName
                ),
                (
                    WorkbenchOverflowAction.switchBranch.title(),
                    53,
                    nil
                ),
                (
                    WorkbenchOverflowAction.toggleNavigator.title(isNavigatorVisible: isNavigatorVisible),
                    98,
                    nil
                ),
                (
                    WorkbenchOverflowAction.toggleInspector.title(isInspectorVisible: isInspectorVisible),
                    134,
                    nil
                ),
                (
                    WorkbenchOverflowAction.toggleTerminal.title(isTerminalVisible: isTerminalVisible),
                    170,
                    nil
                ),
                (
                    WorkbenchOverflowAction.customizeToolbar.title(),
                    215,
                    nil
                ),
            ]
        }

        return Canvas { context, size in
            context.withCGContext { cgContext in
                cgContext.saveGState()
                cgContext.setAllowsAntialiasing(true)
                cgContext.setShouldAntialias(true)
                cgContext.setAllowsFontSmoothing(false)
                cgContext.setShouldSmoothFonts(false)
                cgContext.setAllowsFontSubpixelPositioning(true)
                cgContext.setShouldSubpixelPositionFonts(true)

                cgContext.translateBy(x: 0, y: size.height)
                cgContext.scaleBy(x: 1, y: -1)
                cgContext.textMatrix = .identity

                func drawText(
                    _ text: String,
                    font: NSFont,
                    color: CGColor,
                    x: CGFloat,
                    topY: CGFloat
                ) {
                    let ctFont = font as CTFont
                    let ascent = CTFontGetAscent(ctFont)
                    let descent = CTFontGetDescent(ctFont)
                    let lineHeight = max(1, ceil(ascent + descent))
                    let verticalOffset = (lineHeight - (ascent + descent)) / 2
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: color,
                    ]
                    let ctLine = CTLineCreateWithAttributedString(
                        NSAttributedString(string: text, attributes: attrs)
                    )
                    let baselineY = size.height - (topY + verticalOffset + ascent)
                    cgContext.textPosition = CGPoint(x: x + 0.125, y: baselineY)
                    CTLineDraw(ctLine, cgContext)
                }

                for row in rows {
                    drawText(row.title, font: titleFont, color: inkCG, x: 44, topY: row.y)
                    if let trailing = row.trailing {
                        drawText(trailing, font: metaFont, color: subCG, x: 179, topY: row.y)
                    }
                }

                cgContext.restoreGState()
            }
        }
        .frame(width: menuSize.width, height: menuSize.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Decorative macOS traffic lights matching Domain 12 window frames (`19/39/59, y: 20, 12x12`).
@MainActor
struct WorkbenchWindowTrafficLights: View {
    var isWindowActive: Bool = true
    var toolbarHeight: CGFloat = MinkMetrics.toolbarHeight

    private var lightY: CGFloat {
        floor((toolbarHeight - 12) / 2)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(isWindowActive ? MinkPalette.windowControlClose.color : WorkbenchColors.inactiveTrafficLight)
                .frame(width: 12, height: 12)
                .offset(x: 19, y: lightY)
            Circle()
                .fill(isWindowActive ? MinkPalette.windowControlMinimize.color : WorkbenchColors.inactiveTrafficLight)
                .frame(width: 12, height: 12)
                .offset(x: 39, y: lightY)
            Circle()
                .fill(isWindowActive ? MinkPalette.windowControlZoom.color : WorkbenchColors.inactiveTrafficLight)
                .frame(width: 12, height: 12)
                .offset(x: 59, y: lightY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Canvas-backed soft drop shadow matching Pencil's outer shadow effect in
/// headless AppKit snapshot captures without `.shadow` clipping artifacts.
@MainActor
struct WorkbenchPopoverSoftShadow: View {
    let shapeSize: CGSize
    let cornerRadius: CGFloat
    let color: Color
    let blurRadius: CGFloat
    let offsetY: CGFloat
    let padding: CGFloat

    var body: some View {
        Canvas { context, _ in
            var shadowContext = context
            shadowContext.addFilter(.blur(radius: blurRadius))
            let rect = CGRect(
                x: padding,
                y: padding + offsetY,
                width: shapeSize.width,
                height: shapeSize.height
            )
            shadowContext.fill(
                Path(roundedRect: rect, cornerRadius: cornerRadius),
                with: .color(color)
            )
        }
        .frame(
            width: shapeSize.width + padding * 2,
            height: shapeSize.height + padding * 2
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Application Shell checkpoint compact toolbar (40pt)

/// 720x40 compact toolbar matching `Shell / Compact toolbar · Dark` (`OW0Qa`)
/// and the Board 10 Compact navigator/editor/actions/run-unavailable frames.
@MainActor
public struct WorkbenchCheckpointCompactToolbarView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let showsTrafficLights: Bool
    public let isFullScreen: Bool
    public let isWindowActive: Bool
    public let onToggleSidebar: (() -> Void)?
    public let onSelectTarget: (() -> Void)?
    public let onSelectConfiguration: (() -> Void)?
    public let onBuild: (() -> Void)?
    public let onRun: (() -> Void)?
    public let onSearch: (() -> Void)?
    public let onToggleOverflow: (() -> Void)?
    public let onExitFullScreen: (() -> Void)?
    @State private var hoveredControl: String?

    public static let height: CGFloat = 40

    public init(
        viewModel: WorkbenchViewModel,
        showsTrafficLights: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        onToggleSidebar: (() -> Void)? = nil,
        onSelectTarget: (() -> Void)? = nil,
        onSelectConfiguration: (() -> Void)? = nil,
        onBuild: (() -> Void)? = nil,
        onRun: (() -> Void)? = nil,
        onSearch: (() -> Void)? = nil,
        onToggleOverflow: (() -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.showsTrafficLights = showsTrafficLights
        self.isFullScreen = isFullScreen
        self.isWindowActive = isWindowActive
        self.onToggleSidebar = onToggleSidebar
        self.onSelectTarget = onSelectTarget
        self.onSelectConfiguration = onSelectConfiguration
        self.onBuild = onBuild
        self.onRun = onRun
        self.onSearch = onSearch
        self.onToggleOverflow = onToggleOverflow
        self.onExitFullScreen = onExitFullScreen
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

    private var statusColor: Color {
        switch viewModel.runState {
        case .ready:
            return MinkPalette.pass.color
        case .running:
            return MinkPalette.running.color
        case .paused:
            return MinkPalette.paused.color
        }
    }

    private var runActionLabel: String {
        switch viewModel.runState {
        case .ready:
            return "Run"
        case .running:
            return "Pause"
        case .paused:
            return "Continue"
        }
    }

    private var hasBuildTarget: Bool {
        !viewModel.targetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var buildActionsAvailable: Bool {
        viewModel.isRunAvailable && hasBuildTarget
    }

    private var buildUnavailableExplanation: String {
        viewModel.runUnavailableExplanation
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let available = buildActionsAvailable
            let buildEnabled = available || viewModel.managesWorkspaceTools

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: Self.height)

                if showsTrafficLights && !isFullScreen {
                    compactTrafficLight(
                        color: isWindowActive ? MinkPalette.windowControlClose.color : WorkbenchColors.inactiveTrafficLight,
                        x: 19
                    )
                    compactTrafficLight(
                        color: isWindowActive ? MinkPalette.windowControlMinimize.color : WorkbenchColors.inactiveTrafficLight,
                        x: 39
                    )
                    compactTrafficLight(
                        color: isWindowActive ? MinkPalette.windowControlZoom.color : WorkbenchColors.inactiveTrafficLight,
                        x: 59
                    )
                }

                if isFullScreen {
                    hoverRect(id: "exitFullScreen", x: 13, y: 8, width: 26, height: 24)
                    WorkbenchIcon(
                        .minimize2,
                        x: 17,
                        y: 11,
                        width: 18,
                        height: 18,
                        tint: MinkPalette.ink.color
                    )
                    hitButton(
                        id: "exitFullScreen",
                        x: 13,
                        y: 8,
                        width: 26,
                        height: 24,
                        label: "Exit Full Screen",
                        identifier: "workbench.compactToolbar.exitFullScreen"
                    ) {
                        onExitFullScreen?()
                    }
                }

                // Sidebar toggle
                hoverRect(id: "toggleSidebar", x: 92, y: 8, width: 26, height: 24)
                WorkbenchIcon(
                    .panelLeft,
                    x: 96,
                    y: 11,
                    width: 18,
                    height: 18,
                    tint: viewModel.isSidebarVisible ? MinkPalette.link.color : MinkPalette.ink.color
                )
                hitButton(
                    id: "toggleSidebar",
                    x: 92,
                    y: 8,
                    width: 26,
                    height: 24,
                    label: viewModel.isSidebarVisible ? "Hide Navigator" : "Show Navigator",
                    identifier: "workbench.compactToolbar.toggleSidebar"
                ) {
                    if let onToggleSidebar {
                        onToggleSidebar()
                    } else {
                        viewModel.toggleSidebar()
                    }
                }

                // Workspace title
                WorkbenchLabel(
                    text: viewModel.workspaceTitle,
                    x: 135,
                    y: 12,
                    font: WorkbenchNSFonts.ui13Semibold,
                    color: MinkPalette.ink.color,
                    width: 105,
                    alignment: .leading,
                    truncationMode: .tail
                )
                .accessibilityLabel(viewModel.workspaceTitle)
                .accessibilityIdentifier("workbench.compactToolbar.title")

                // Target and activity pill
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(WorkbenchColors.checkpointSurfaceControl)
                    .frame(width: 320, height: 28)
                    .offset(x: 256, y: 6)

                WorkbenchIcon(
                    .box,
                    x: 268,
                    y: 12,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: viewModel.targetName,
                    x: 292,
                    y: 12,
                    font: WorkbenchNSFonts.ui13Medium,
                    color: MinkPalette.ink.color,
                    width: 72,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    .chevronDown,
                    x: 366,
                    y: 14,
                    width: 12,
                    height: 12,
                    tint: MinkPalette.sub.color
                )

                WorkbenchLabel(
                    text: viewModel.buildConfiguration.title,
                    x: 397,
                    y: 12,
                    font: WorkbenchNSFonts.ui13Medium,
                    color: MinkPalette.sub.color,
                    width: 42,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    .chevronDown,
                    x: 444,
                    y: 14,
                    width: 12,
                    height: 12,
                    tint: MinkPalette.sub.color
                )

                if available {
                    WorkbenchIcon(
                        statusIcon,
                        x: 472,
                        y: 13,
                        width: 14,
                        height: 14,
                        tint: statusColor
                    )
                } else {
                    WorkbenchCircleAlertIcon(
                        x: 472,
                        y: 13,
                        width: 14,
                        height: 14,
                        tint: WorkbenchColors.checkpointWarning
                    )
                }

                workbenchToolbarIcon(
                    .hammer,
                    x: 511,
                    y: 12,
                    width: 16,
                    height: 16,
                    tint: buildEnabled ? MinkPalette.sub.color : MinkPalette.checkpointDisabledText.color
                )
                workbenchToolbarIcon(
                    .play,
                    x: 547,
                    y: 12,
                    width: 16,
                    height: 16,
                    tint: available ? MinkPalette.pass.color : MinkPalette.checkpointDisabledText.color
                )

                // Search + overflow menu
                WorkbenchIcon(
                    .search,
                    x: max(590, width - 78),
                    y: 11,
                    width: 18,
                    height: 18,
                    tint: MinkPalette.ink.color
                )
                WorkbenchIcon(
                    .ellipsis,
                    x: max(600, width - 41),
                    y: 11,
                    width: 18,
                    height: 18,
                    tint: MinkPalette.ink.color
                )

                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: Self.height - 1)

                // Hit targets
                hitButton(
                    id: "target",
                    x: 256,
                    y: 6,
                    width: 128,
                    height: 28,
                    label: "Target \(viewModel.targetName)",
                    identifier: "workbench.compactToolbar.target"
                ) {
                    onSelectTarget?()
                }
                hitButton(
                    id: "config",
                    x: 384,
                    y: 6,
                    width: 76,
                    height: 28,
                    label: "Build Configuration \(viewModel.buildConfiguration.title)",
                    identifier: "workbench.compactToolbar.config"
                ) {
                    if let onSelectConfiguration {
                        onSelectConfiguration()
                    } else {
                        viewModel.toggleBuildConfiguration()
                    }
                }
                WorkbenchToolbarHitButton(
                    label: "Run status \(available ? viewModel.runState.statusTitle : "Unavailable")",
                    identifier: "workbench.compactToolbar.status",
                    width: 76,
                    height: 28,
                    onHoverChange: { _ in }
                ) {}
                .offset(x: 466, y: 6)

                hitButton(
                    id: "build",
                    x: 503,
                    y: 6,
                    width: 32,
                    height: 28,
                    label: "Build",
                    identifier: "workbench.compactToolbar.build",
                    isEnabled: buildEnabled,
                    disabledReason: buildEnabled ? nil : buildUnavailableExplanation
                ) {
                    if let onBuild {
                        onBuild()
                    } else {
                        viewModel.triggerBuild()
                    }
                }
                hitButton(
                    id: "run",
                    x: 539,
                    y: 6,
                    width: 28,
                    height: 28,
                    label: runActionLabel,
                    identifier: "workbench.compactToolbar.run",
                    isEnabled: available,
                    disabledReason: available ? nil : buildUnavailableExplanation
                ) {
                    if let onRun {
                        onRun()
                    } else {
                        viewModel.toggleRunPause()
                    }
                }
                hitButton(
                    id: "search",
                    x: max(590, width - 82),
                    y: 8,
                    width: 26,
                    height: 24,
                    label: "Search",
                    identifier: "workbench.compactToolbar.search"
                ) {
                    if let onSearch {
                        onSearch()
                    } else {
                        viewModel.requestSearch()
                    }
                }
                hitButton(
                    id: "overflow",
                    x: max(600, width - 45),
                    y: 6,
                    width: 34,
                    height: 28,
                    label: "More Toolbar Actions",
                    identifier: "workbench.compactToolbar.overflow"
                ) {
                    if let onToggleOverflow {
                        onToggleOverflow()
                    } else {
                        viewModel.toggleOverflowMenu()
                    }
                }
            }
            .frame(width: width, height: Self.height, alignment: .topLeading)
            .clipped()
        }
        .frame(height: Self.height)
    }

    private func workbenchToolbarIcon(
        _ name: MinkIconName,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        tint: Color
    ) -> some View {
        WorkbenchIcon(name, x: x, y: y, width: width, height: height, tint: tint)
    }

    private func compactTrafficLight(color: Color, x: CGFloat) -> some View {
        Circle()
            .fill(color)
            .frame(width: 12, height: 12)
            .offset(x: x, y: 14)
    }

    @ViewBuilder
    private func hoverRect(id: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        if hoveredControl == id {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.hoverHighlightFill.color)
                .frame(width: width, height: height)
                .offset(x: x, y: y)
        }
    }

    private func hitButton(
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
                    hoveredControl = id
                } else if hoveredControl == id {
                    hoveredControl = nil
                }
            },
            action: action
        )
        .offset(x: x, y: y)
    }
}

/// Hover tracking and row hit targets are isolated in a child so hover updates
/// only re-render the lightweight row icons and highlight shape, not the
/// menu's text Canvas or blurred shadow.
@MainActor
private struct WorkbenchOverflowMenuRows: View {
    let style: WorkbenchOverflowMenuStyle
    let destinationName: String
    let isNavigatorVisible: Bool
    let isInspectorVisible: Bool
    let isTerminalVisible: Bool
    let highlightedAction: WorkbenchOverflowAction?
    let onSelectAction: ((WorkbenchOverflowAction) -> Void)?

    @State private var hoveredAction: WorkbenchOverflowAction?

    private var menuSize: CGSize {
        style == .compactCheckpoint
            ? WorkbenchToolbarOverflowMenuView.compactCheckpointSize
            : WorkbenchToolbarOverflowMenuView.referenceSize
    }

    var body: some View {
        let activeHighlight = hoveredAction ?? highlightedAction

        ZStack(alignment: .topLeading) {
            menuRow(
                action: .runDestination,
                rowY: 9,
                contentY: 17,
                trailingText: destinationName,
                showsChevron: true,
                isHighlighted: activeHighlight == .runDestination
            )

            menuRow(
                action: .switchBranch,
                rowY: 45,
                contentY: 53,
                isHighlighted: activeHighlight == .switchBranch
            )

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 240, height: 1)
                .offset(x: 12, y: 83)

            if style == .compactCheckpoint {
                menuRow(
                    action: .toggleInspector,
                    rowY: 90,
                    contentY: 98,
                    isHighlighted: activeHighlight == .toggleInspector
                )
                menuRow(
                    action: .toggleTerminal,
                    rowY: 126,
                    contentY: 134,
                    isHighlighted: activeHighlight == .toggleTerminal
                )
                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: 240, height: 1)
                    .offset(x: 12, y: 164)
                menuRow(
                    action: .customizeToolbar,
                    rowY: 171,
                    contentY: 179,
                    isHighlighted: activeHighlight == .customizeToolbar
                )
            } else {
                menuRow(
                    action: .toggleNavigator,
                    rowY: 90,
                    contentY: 98,
                    isHighlighted: activeHighlight == .toggleNavigator
                )

                menuRow(
                    action: .toggleInspector,
                    rowY: 126,
                    contentY: 134,
                    isHighlighted: activeHighlight == .toggleInspector
                )

                menuRow(
                    action: .toggleTerminal,
                    rowY: 162,
                    contentY: 170,
                    isHighlighted: activeHighlight == .toggleTerminal
                )

                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: 240, height: 1)
                    .offset(x: 12, y: 200)

                menuRow(
                    action: .customizeToolbar,
                    rowY: 207,
                    contentY: 215,
                    isHighlighted: activeHighlight == .customizeToolbar
                )
            }
        }
        .frame(width: menuSize.width, height: menuSize.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func menuRow(
        action: WorkbenchOverflowAction,
        rowY: CGFloat,
        contentY: CGFloat,
        trailingText: String? = nil,
        showsChevron: Bool = false,
        isHighlighted: Bool
    ) -> some View {
        let title = action.title(
            isNavigatorVisible: isNavigatorVisible,
            isInspectorVisible: isInspectorVisible,
            isTerminalVisible: isTerminalVisible
        )

        if isHighlighted {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.selection.color)
                .frame(width: 252, height: 31)
                .offset(x: 6, y: rowY)
        }

        WorkbenchIcon(
            action.iconName,
            x: 16,
            y: contentY,
            width: 16,
            height: 16,
            tint: MinkPalette.ink.color
        )

        if showsChevron {
            WorkbenchIcon(
                .chevronRight,
                x: 234,
                y: contentY,
                width: 14,
                height: 14,
                tint: MinkPalette.sub.color
            )
        }

        Button {
            onSelectAction?(action)
        } label: {
            Color.clear
                .frame(width: 252, height: 31)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredAction = action
            } else if hoveredAction == action {
                hoveredAction = nil
            }
        }
        .offset(x: 6, y: rowY)
        .accessibilityLabel(trailingText.map { "\(title), \($0)" } ?? title)
        .accessibilityIdentifier(action.accessibilityIdentifier)
    }
}
