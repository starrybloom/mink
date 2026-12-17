import AppKit
import MinkDesignSystem
import SwiftUI

/// 940x560 targetless empty workspace window matching Domain 12
/// `workbench-empty-workspace-{dark,light}` (`a0Di37` / `lSbWn`, `#775–776`).
///
/// Shown when no active solution is loaded: omits inactive build/run controls
/// and offers Open Project…, Open File…, and New File directly over the
/// monochrome Mink silhouette.
@MainActor
public struct WorkbenchEmptyWorkspaceView: View {
    /// Live unified toolbar height matching the 52-point Pencil shell and
    /// native title bar.
    public static let liveToolbarHeight: CGFloat = MinkMetrics.toolbarHeight

    /// Centered toolbar metrics. The default 52pt toolbar reproduces the
    /// reference snapshot exactly; a 40pt live toolbar centers every control
    /// and moves the hairline to its bottom edge.
    struct ToolbarMetrics: Sendable, Equatable {
        let controlY: CGFloat
        let iconY: CGFloat
        let titleY: CGFloat
        let hairlineY: CGFloat
    }

    static func toolbarMetrics(toolbarHeight: CGFloat) -> ToolbarMetrics {
        let centerY = toolbarHeight / 2
        return ToolbarMetrics(
            controlY: floor(centerY - 12),
            iconY: floor(centerY - 9),
            titleY: floor(centerY - 9),
            hairlineY: max(0, toolbarHeight - MinkMetrics.hairlineThickness)
        )
    }

    public let windowTitle: String
    public let showsWindowChrome: Bool
    public let isFullScreen: Bool
    public let isWindowActive: Bool
    public let sidebarWidth: CGFloat
    public let toolbarHeight: CGFloat
    public let onToggleSidebar: (() -> Void)?
    public let onSearch: (() -> Void)?
    public let onOverflowTapped: (() -> Void)?
    public let onExitFullScreen: (() -> Void)?
    public let onOpenProject: (() -> Void)?
    public let onOpenFile: (() -> Void)?
    public let onNewFile: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var hoveredControl: String?

    public init(
        windowTitle: String = "Mink",
        showsWindowChrome: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        onToggleSidebar: (() -> Void)? = nil,
        onSearch: (() -> Void)? = nil,
        onOverflowTapped: (() -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil,
        onOpenProject: (() -> Void)? = nil,
        onOpenFile: (() -> Void)? = nil,
        onNewFile: (() -> Void)? = nil,
        sidebarWidth: CGFloat = 0,
        toolbarHeight: CGFloat = MinkMetrics.toolbarHeight
    ) {
        self.windowTitle = windowTitle
        self.showsWindowChrome = showsWindowChrome
        self.isFullScreen = isFullScreen
        self.isWindowActive = isWindowActive
        self.sidebarWidth = sidebarWidth
        self.toolbarHeight = toolbarHeight
        self.onToggleSidebar = onToggleSidebar
        self.onSearch = onSearch
        self.onOverflowTapped = onOverflowTapped
        self.onExitFullScreen = onExitFullScreen
        self.onOpenProject = onOpenProject
        self.onOpenFile = onOpenFile
        self.onNewFile = onNewFile
    }

    private var sidebarToggleLabel: String {
        sidebarWidth > 0 ? "Hide Navigator" : "Show Navigator"
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let verticalShift = floor((height - WorkbenchWindowMode.emptyWorkspace.referenceWindowSize.height) / 2)
            let silhouetteX = floor((width + sidebarWidth - 228) / 2)
            let silhouetteY = max(toolbarHeight + 36, 195 + verticalShift)
            let buttonsY = silhouetteY + 159
            let openProjectX = floor((width + sidebarWidth) / 2) - 144
            let openFileX = floor((width + sidebarWidth) / 2) + 5
            let newFileY = buttonsY + 51

            let shell = ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                emptyToolbar(width: width)
                    .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                    .frame(width: width, height: toolbarHeight)
                    .workbenchRegion(.toolbar)

                if let silhouette = MinkAssets.silhouette {
                    silhouette
                        .resizable()
                        .scaledToFit()
                        .frame(width: 228, height: 99)
                        .opacity(colorScheme == .dark ? 0.34 : 0.065)
                        .offset(x: silhouetteX, y: silhouetteY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                // Primary action: Open Project…
                Button {
                    onOpenProject?()
                } label: {
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.dialogPrimaryButtonFill.color)
                            .frame(width: 139, height: 28)

                        MinkCrispText(
                            "Open Project…",
                            font: WorkbenchNSFonts.ui13Medium,
                            color: MinkPalette.onPrimary.color,
                            horizontalAlignment: .center,
                            verticalAlignment: .top,
                            lineLimit: 1,
                            accessibilityHidden: true
                        )
                        .frame(width: 139, height: 18, alignment: .center)
                        .offset(x: 0, y: 6)
                    }
                    .frame(width: 139, height: 28, alignment: .topLeading)
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .workbenchRegion(.editor)
                .offset(x: openProjectX, y: buttonsY)
                .accessibilityLabel("Open Project…")
                .accessibilityIdentifier("workbench.emptyWorkspace.openProject")

                // Secondary action: Open File…
                Button {
                    onOpenFile?()
                } label: {
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.controlBorder.color)
                            .frame(width: 139, height: 28)

                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.controlFace.color)
                            .frame(width: 137, height: 26)
                            .offset(x: 1, y: 1)

                        MinkCrispText(
                            "Open File…",
                            font: WorkbenchNSFonts.ui13Medium,
                            color: MinkPalette.ink.color,
                            horizontalAlignment: .center,
                            verticalAlignment: .top,
                            lineLimit: 1,
                            accessibilityHidden: true
                        )
                        .frame(width: 139, height: 18, alignment: .center)
                        .offset(x: 0, y: 6)
                    }
                    .frame(width: 139, height: 28, alignment: .topLeading)
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .offset(x: openFileX, y: buttonsY)
                .accessibilityLabel("Open File…")
                .accessibilityIdentifier("workbench.emptyWorkspace.openFile")

                // Tertiary link action: New File ⌘N
                Button {
                    onNewFile?()
                } label: {
                    MinkCrispText(
                        "New File     ⌘N",
                        font: WorkbenchNSFonts.ui13Medium,
                        color: MinkPalette.link.color,
                        horizontalAlignment: .center,
                        verticalAlignment: .top,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .frame(width: width - sidebarWidth, height: 20, alignment: .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: sidebarWidth, y: newFileY)
                .accessibilityLabel("New File, Command N")
                .accessibilityIdentifier("workbench.emptyWorkspace.newFile")
            }
            .frame(width: width, height: height, alignment: .topLeading)

            if showsWindowChrome && !isFullScreen {
                shell
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: WorkbenchWindowMode.emptyWorkspace.cornerRadius,
                            style: .continuous
                        )
                    )
                    .overlay(
                        RoundedRectangle(
                            cornerRadius: WorkbenchWindowMode.emptyWorkspace.cornerRadius,
                            style: .continuous
                        )
                        .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            } else {
                shell
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyToolbar(width: CGFloat) -> some View {
        let sidebarToggleX: CGFloat = isFullScreen ? 56 : 94
        let searchX = max(200, width - 81)
        let overflowX = max(238, width - 43)
        let titleFont = MinkTypography.nsFont(size: 15, weight: .semibold, family: .ui)
        let metrics = Self.toolbarMetrics(toolbarHeight: toolbarHeight)
        let resolvedScale = max(displayScale, 1)
        let hairlineY = floor(metrics.hairlineY * resolvedScale) / resolvedScale

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: toolbarHeight)

            if showsWindowChrome && !isFullScreen {
                WorkbenchWindowTrafficLights(
                    isWindowActive: isWindowActive,
                    toolbarHeight: toolbarHeight
                )
            }

            if isFullScreen {
                hoverRect(id: "exitFullScreen", x: 14, y: metrics.controlY, width: 26, height: 24)
                WorkbenchIcon(
                    .minimize2,
                    x: 18,
                    y: metrics.iconY,
                    width: 17,
                    height: 17,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "exitFullScreen",
                    x: 14,
                    y: metrics.controlY,
                    width: 26,
                    height: 24,
                    label: "Exit Full Screen",
                    identifier: "workbench.emptyWorkspace.exitFullScreen"
                ) {
                    onExitFullScreen?()
                }
            }

            // Leading sidebar toggle (label names the next action, #776)
            hoverRect(id: "toggleSidebar", x: sidebarToggleX - 4, y: metrics.controlY, width: 26, height: 24)
            WorkbenchIcon(
                .panelLeft,
                x: sidebarToggleX,
                y: metrics.iconY,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "toggleSidebar",
                x: sidebarToggleX - 4,
                y: metrics.controlY,
                width: 26,
                height: 24,
                label: sidebarToggleLabel,
                identifier: "workbench.emptyWorkspace.toggleSidebar"
            ) {
                onToggleSidebar?()
            }

            // Centered window title
            MinkCrispText(
                windowTitle,
                font: titleFont,
                color: MinkPalette.ink.color,
                horizontalAlignment: .center,
                verticalAlignment: .top,
                lineLimit: 1
            )
            .frame(width: width, height: 20, alignment: .center)
            .offset(x: 0, y: metrics.titleY)
            .accessibilityIdentifier("workbench.emptyWorkspace.title")

            // Trailing search & overflow triggers
            hoverRect(id: "search", x: searchX - 4, y: metrics.controlY, width: 26, height: 24)
            WorkbenchIcon(
                .search,
                x: searchX,
                y: metrics.iconY,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "search",
                x: searchX - 4,
                y: metrics.controlY,
                width: 26,
                height: 24,
                label: "Search",
                identifier: "workbench.emptyWorkspace.search"
            ) {
                onSearch?()
            }

            hoverRect(id: "overflow", x: overflowX - 4, y: metrics.controlY, width: 26, height: 24)
            WorkbenchIcon(
                .ellipsis,
                x: overflowX,
                y: metrics.iconY,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "overflow",
                x: overflowX - 4,
                y: metrics.controlY,
                width: 26,
                height: 24,
                label: "More Workspace Actions",
                identifier: "workbench.emptyWorkspace.overflow"
            ) {
                onOverflowTapped?()
            }

            // Bottom hairline rule aligned to the pixel grid
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: MinkMetrics.hairlineThickness)
                .offset(x: 0, y: hairlineY)
        }
        .frame(width: width, height: toolbarHeight, alignment: .topLeading)
        .clipped()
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
        .help(label)
        .accessibilityIdentifier(identifier)
    }
}
