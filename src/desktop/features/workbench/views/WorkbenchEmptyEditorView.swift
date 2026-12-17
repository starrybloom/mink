import MinkDesignSystem
import SwiftUI

/// Empty editor canvas shown when no documents are open. Opt-in workspace
/// actions (`o2a1B6` / `luMkv`) present the solution title and Open File /
/// Focus Navigator actions while preserving the legacy silhouette for older
/// shell snapshots.
@MainActor
public struct WorkbenchEmptyEditorView: View {
    @Environment(\.colorScheme) private var colorScheme

    public let showsWorkspaceActions: Bool
    public let workspaceTitle: String
    public let onOpenFile: (() -> Void)?
    public let onFocusNavigator: (() -> Void)?

    private static let ui24Semibold = MinkTypography.nsFont(size: 24, weight: .semibold, family: .ui)

    public init(
        showsWorkspaceActions: Bool = false,
        workspaceTitle: String = "",
        onOpenFile: (() -> Void)? = nil,
        onFocusNavigator: (() -> Void)? = nil
    ) {
        self.showsWorkspaceActions = showsWorkspaceActions
        self.workspaceTitle = workspaceTitle
        self.onOpenFile = onOpenFile
        self.onFocusNavigator = onFocusNavigator
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                Rectangle()
                    .fill(WorkbenchColors.emptyEditorSeparator)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: 0)

                if let silhouette = MinkAssets.silhouette {
                    if showsWorkspaceActions {
                        silhouette
                            .resizable()
                            .scaledToFit()
                            .frame(width: 218, height: 95)
                            .opacity(colorScheme == .dark ? 0.34 : 0.065)
                            .offset(x: 439, y: 364)
                            .accessibilityHidden(true)
                    } else {
                        silhouette
                            .resizable()
                            .scaledToFit()
                            .frame(width: 384, height: 166.5)
                            .opacity(colorScheme == .dark ? 0.34 : 0.065)
                            .frame(width: width, height: height)
                            .accessibilityHidden(true)
                    }
                }

                if showsWorkspaceActions {
                    workspaceActions
                        .offset(x: floor((width - 376) / 2), y: height >= 580 ? 484 : max(0, floor((height - 94) / 2)))
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private var workspaceActions: some View {
        ZStack(alignment: .topLeading) {
            WorkbenchLabel(
                text: workspaceTitle,
                x: 0,
                y: 1,
                font: Self.ui24Semibold,
                color: MinkPalette.ink.color,
                width: 376,
                alignment: .center
            )
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("workbench.empty.workspaceTitle")

            // Open File… (focused)
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(WorkbenchColors.checkpointSurfaceControl)
                .frame(width: 178, height: 36)
                .offset(x: 4, y: 53)

            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                .frame(width: 182, height: 40)
                .offset(x: 2, y: 51)
                .accessibilityHidden(true)

            WorkbenchIcon(
                .folderOpen,
                x: 20,
                y: 63,
                width: 16,
                height: 16,
                tint: MinkPalette.link.color
            )

            WorkbenchLabel(
                text: "Open File…",
                x: 47,
                y: 63,
                font: WorkbenchNSFonts.ui13Semibold,
                color: MinkPalette.ink.color,
                accessibilityHidden: true
            )

            Button {
                onOpenFile?()
            } label: {
                Color.clear
                    .frame(width: 178, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 4, y: 53)
            .accessibilityLabel("Open File…")
            .accessibilityIdentifier("workbench.empty.openFile")

            // Focus Navigator
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(WorkbenchColors.checkpointSurfaceControl)
                .frame(width: 178, height: 36)
                .offset(x: 194, y: 53)

            WorkbenchIcon(
                .panelLeft,
                x: 210,
                y: 63,
                width: 16,
                height: 16,
                tint: MinkPalette.link.color
            )

            WorkbenchLabel(
                text: "Focus Navigator",
                x: 237,
                y: 63,
                font: WorkbenchNSFonts.ui13Semibold,
                color: MinkPalette.ink.color,
                accessibilityHidden: true
            )

            Button {
                onFocusNavigator?()
            } label: {
                Color.clear
                    .frame(width: 178, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 194, y: 53)
            .accessibilityLabel("Focus Navigator")
            .accessibilityIdentifier("workbench.empty.focusNavigator")
        }
        .frame(width: 376, height: 100, alignment: .topLeading)
    }
}
