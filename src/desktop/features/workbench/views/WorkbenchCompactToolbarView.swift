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
    public let workspaceTitle: String
    public let branchName: String
    public let targetName: String
    public let buildConfiguration: BuildConfiguration
    public let runState: ToolbarRunState
    public let isSidebarVisible: Bool
    public let isOverflowOpen: Bool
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

    public init(
        workspaceTitle: String = SampleHarborWorkspace.workspaceTitle,
        branchName: String = SampleHarborWorkspace.branchName,
        targetName: String = SampleHarborWorkspace.targetName,
        buildConfiguration: BuildConfiguration = .debug,
        runState: ToolbarRunState = .ready,
        isSidebarVisible: Bool = false,
        isOverflowOpen: Bool = false,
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
        self.workspaceTitle = workspaceTitle
        self.branchName = branchName
        self.targetName = targetName
        self.buildConfiguration = buildConfiguration
        self.runState = runState
        self.isSidebarVisible = isSidebarVisible
        self.isOverflowOpen = isOverflowOpen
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

    public init(
        viewModel: WorkbenchViewModel,
        isOverflowOpen: Bool = false,
        showsTrafficLights: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        onToggleSidebar: (() -> Void)? = nil,
        onSelectTarget: (() -> Void)? = nil,
        onSelectConfiguration: (() -> Void)? = nil,
        onToggleOverflow: (() -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil
    ) {
        self.init(
            workspaceTitle: viewModel.workspaceTitle,
            branchName: viewModel.branchName,
            targetName: viewModel.targetName,
            buildConfiguration: viewModel.buildConfiguration,
            runState: viewModel.runState,
            isSidebarVisible: viewModel.isSidebarVisible,
            isOverflowOpen: isOverflowOpen,
            showsTrafficLights: showsTrafficLights,
            isFullScreen: isFullScreen,
            isWindowActive: isWindowActive,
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
            onExitFullScreen: onExitFullScreen
        )
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let searchX = max(590, width - 81)
            let overflowHighlightX = max(620, width - 51)
            let overflowX = max(628, width - 43)
            let sidebarToggleX: CGFloat = isFullScreen ? 56 : 94

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: MinkMetrics.toolbarHeight)

                if showsTrafficLights && !isFullScreen {
                    WorkbenchWindowTrafficLights(isWindowActive: isWindowActive)
                }

                if isFullScreen {
                    hoverRect(id: "exitFullScreen", x: 14, y: 14, width: 26, height: 24)
                    WorkbenchIcon(
                        .minimize2,
                        x: 18,
                        y: 17,
                        width: 17,
                        height: 17,
                        tint: MinkPalette.sub.color
                    )
                    hitButton(
                        id: "exitFullScreen",
                        x: 14,
                        y: 14,
                        width: 26,
                        height: 24,
                        label: "Exit Full Screen",
                        identifier: "workbench.compactToolbar.exitFullScreen"
                    ) {
                        onExitFullScreen?()
                    }
                }

                // Leading sidebar toggle
                hoverRect(id: "toggleSidebar", x: sidebarToggleX - 4, y: 14, width: 26, height: 24)
                WorkbenchIcon(
                    .panelLeft,
                    x: sidebarToggleX,
                    y: 17,
                    width: 18,
                    height: 18,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "toggleSidebar",
                    x: sidebarToggleX - 4,
                    y: 14,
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
                    y: branchName.isEmpty ? 17 : 8,
                    font: WorkbenchNSFonts.ui14Semibold,
                    color: MinkPalette.ink.color,
                    width: 82,
                    alignment: .leading,
                    truncationMode: .tail
                )
                .accessibilityIdentifier("workbench.compactToolbar.title")

                if !branchName.isEmpty {
                    WorkbenchIcon(
                        .gitBranch,
                        x: 139,
                        y: 29,
                        width: 12,
                        height: 12,
                        tint: MinkPalette.sub.color
                    )
                    WorkbenchLabel(
                        text: branchName,
                        x: 156,
                        y: 26,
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
                    .frame(width: 353, height: 32)
                    .offset(x: 228, y: 10)

                hoverRect(id: "target", x: 234, y: 13, width: 124, height: 26)
                WorkbenchIcon(
                    .box,
                    x: 240,
                    y: 18,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.link.color
                )
                WorkbenchLabel(
                    text: targetName,
                    x: 264,
                    y: 18,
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
                    y: 20,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "target",
                    x: 234,
                    y: 13,
                    width: 124,
                    height: 26,
                    label: "Target \(targetName)",
                    identifier: "workbench.compactToolbar.target"
                ) {
                    onSelectTarget?()
                }

                hoverRect(id: "config", x: 364, y: 13, width: 68, height: 26)
                WorkbenchLabel(
                    text: buildConfiguration.title,
                    x: 370,
                    y: 18,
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
                    y: 20,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "config",
                    x: 364,
                    y: 13,
                    width: 68,
                    height: 26,
                    label: "Build Configuration \(buildConfiguration.title)",
                    identifier: "workbench.compactToolbar.config"
                ) {
                    onSelectConfiguration?()
                }

                WorkbenchIcon(
                    statusIcon,
                    x: 443,
                    y: 19,
                    width: 14,
                    height: 14,
                    tint: statusColor
                )
                WorkbenchLabel(
                    text: runState.statusTitle,
                    x: 462,
                    y: 18,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: statusColor,
                    accessibilityHidden: true
                )
                Button {} label: {
                    Color.clear.frame(width: 64, height: 26)
                }
                .buttonStyle(.plain)
                .offset(x: 440, y: 13)
                .accessibilityLabel("Run status \(runState.statusTitle)")
                .accessibilityIdentifier("workbench.compactToolbar.status")

                hoverRect(id: "build", x: 516, y: 14, width: 26, height: 24)
                WorkbenchIcon(
                    .hammer,
                    x: 521,
                    y: 17,
                    width: 17,
                    height: 17,
                    tint: MinkPalette.ink.color
                )
                hitButton(
                    id: "build",
                    x: 516,
                    y: 14,
                    width: 26,
                    height: 24,
                    label: "Build",
                    identifier: "workbench.compactToolbar.build"
                ) {
                    onBuild?()
                }

                hoverRect(id: "run", x: 547, y: 13, width: 26, height: 26)
                WorkbenchIcon(
                    runActionIcon,
                    x: 553,
                    y: 18,
                    width: runState == .ready ? 14 : 16,
                    height: 16,
                    tint: statusColor
                )
                hitButton(
                    id: "run",
                    x: 547,
                    y: 13,
                    width: 26,
                    height: 26,
                    label: runActionLabel,
                    identifier: "workbench.compactToolbar.run"
                ) {
                    onRun?()
                }

                // Trailing search + overflow menu trigger
                hoverRect(id: "search", x: searchX - 4, y: 14, width: 26, height: 24)
                WorkbenchIcon(
                    .search,
                    x: searchX,
                    y: 17,
                    width: 18,
                    height: 18,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "search",
                    x: searchX - 4,
                    y: 14,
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
                        .offset(x: overflowHighlightX, y: 11)
                } else {
                    hoverRect(id: "overflow", x: overflowHighlightX, y: 11, width: 34, height: 30)
                }
                WorkbenchIcon(
                    .ellipsis,
                    x: overflowX,
                    y: 17,
                    width: 18,
                    height: 18,
                    tint: isOverflowOpen ? MinkPalette.ink.color : MinkPalette.sub.color
                )
                hitButton(
                    id: "overflow",
                    x: overflowHighlightX,
                    y: 11,
                    width: 34,
                    height: 30,
                    label: "More Toolbar Actions",
                    identifier: "workbench.compactToolbar.overflow"
                ) {
                    onToggleOverflow?()
                }
            }
            .frame(width: width, height: MinkMetrics.toolbarHeight, alignment: .topLeading)
            .clipped()
        }
        .frame(height: MinkMetrics.toolbarHeight)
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
                hoveredControl = id
            } else if hoveredControl == id {
                hoveredControl = nil
            }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// 264x246 toolbar overflow popover matching Board 06 (`sbLZH` / `S4ZHT`) and
/// Domain 12 (`yojXH` / `QLIcp`), holding destination, branch switching, panel
/// toggles, and toolbar customization commands.
@MainActor
public struct WorkbenchToolbarOverflowMenuView: View {
    public static let referenceSize = CGSize(width: 264, height: 246)

    public let destinationName: String
    public let isNavigatorVisible: Bool
    public let isInspectorVisible: Bool
    public let isTerminalVisible: Bool
    public let highlightedAction: WorkbenchOverflowAction?
    public let onSelectAction: ((WorkbenchOverflowAction) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredAction: WorkbenchOverflowAction?

    public init(
        destinationName: String = SampleHarborWorkspace.destinationName,
        isNavigatorVisible: Bool = false,
        isInspectorVisible: Bool = false,
        isTerminalVisible: Bool = false,
        highlightedAction: WorkbenchOverflowAction? = .runDestination,
        onSelectAction: ((WorkbenchOverflowAction) -> Void)? = nil
    ) {
        self.destinationName = destinationName
        self.isNavigatorVisible = isNavigatorVisible
        self.isInspectorVisible = isInspectorVisible
        self.isTerminalVisible = isTerminalVisible
        self.highlightedAction = highlightedAction
        self.onSelectAction = onSelectAction
    }

    public var body: some View {
        let activeHighlight = hoveredAction ?? highlightedAction

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .fill(MinkPalette.controlFace.color)
                .frame(width: Self.referenceSize.width, height: Self.referenceSize.height)

            // Menu rows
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

            overflowLabelsCanvas()

            RoundedRectangle(cornerRadius: 10, style: .circular)
                .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                .frame(width: Self.referenceSize.width, height: Self.referenceSize.height)
                .allowsHitTesting(false)
        }
        .frame(
            width: Self.referenceSize.width,
            height: Self.referenceSize.height,
            alignment: .topLeading
        )
        .background(
            WorkbenchPopoverSoftShadow(
                shapeSize: Self.referenceSize,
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
        .offset(x: 6, y: rowY)
        .onHover { hovering in
            if hovering {
                hoveredAction = action
            } else if hoveredAction == action {
                hoveredAction = nil
            }
        }
        .accessibilityLabel(trailingText.map { "\(title), \($0)" } ?? title)
        .accessibilityIdentifier(action.accessibilityIdentifier)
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

        let rows: [(title: String, y: CGFloat, trailing: String?)] = [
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
        .frame(width: Self.referenceSize.width, height: Self.referenceSize.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Decorative macOS traffic lights matching Domain 12 window frames (`19/39/59, y: 20, 12x12`).
@MainActor
struct WorkbenchWindowTrafficLights: View {
    var isWindowActive: Bool = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(isWindowActive ? MinkPalette.windowControlClose.color : WorkbenchColors.inactiveTrafficLight)
                .frame(width: 12, height: 12)
                .offset(x: 19, y: 20)
            Circle()
                .fill(isWindowActive ? MinkPalette.windowControlMinimize.color : WorkbenchColors.inactiveTrafficLight)
                .frame(width: 12, height: 12)
                .offset(x: 39, y: 20)
            Circle()
                .fill(isWindowActive ? MinkPalette.windowControlZoom.color : WorkbenchColors.inactiveTrafficLight)
                .frame(width: 12, height: 12)
                .offset(x: 59, y: 20)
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
