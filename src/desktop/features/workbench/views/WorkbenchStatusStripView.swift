import AppKit
import MinkDesignSystem
import SwiftUI

/// Full-width 26pt global status bar matching the `Shell / Status` component
/// (`ZJ0vq` / `I1REy2`): readiness and tools on the left, zoom scope, build
/// diagnostics, and document metrics on the trailing edge.
@MainActor
public struct WorkbenchStatusStripView: View {
    @Bindable private var viewModel: WorkbenchViewModel

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height: CGFloat = 26
            let hasDocument = viewModel.activeDocument != nil
            let zoomIcon: MinkIconName = hasDocument ? .lucideType : .lucideMonitor

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.statusBar.color)
                    .frame(width: width, height: height)

                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: 0)

                // Readiness
                WorkbenchIcon(
                    .circleCheck,
                    x: 14,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.pass.color
                )
                WorkbenchLabel(
                    text: "Ready",
                    x: 35,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color
                )
                .accessibilityLabel("Ready")
                .accessibilityIdentifier("workbench.status.ready")

                // Output toggle
                WorkbenchIcon(
                    .lucidePanelBottom,
                    x: 98,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "Output",
                    x: 120,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color
                )

                // Properties toggle
                WorkbenchIcon(
                    .panelRight,
                    x: 186,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "Properties",
                    x: 208,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color
                )

                // 84pt zoom control
                Rectangle()
                    .fill(MinkPalette.statusBar.color)
                    .frame(width: 84, height: 24)
                    .offset(x: 289, y: 0)
                WorkbenchIcon(
                    zoomIcon,
                    x: 295,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "100%",
                    x: 315,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color
                )
                WorkbenchIcon(
                    .chevronUp,
                    x: 354,
                    y: 6,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                Button {} label: {
                    Color.clear.frame(width: 84, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: 289, y: 0)
                .accessibilityLabel("Zoom 100%")
                .accessibilityIdentifier("workbench.status.zoom")

                // Build result and diagnostics
                WorkbenchIcon(
                    .circleCheck,
                    x: 398,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.pass.color
                )
                WorkbenchLabel(
                    text: "Build succeeded",
                    x: 419,
                    y: 4,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color
                )
                .accessibilityLabel("Build succeeded")
                .accessibilityIdentifier("workbench.status.build")

                WorkbenchIcon(
                    .circleX,
                    x: 537,
                    y: 5,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "0",
                    x: 557,
                    y: 4,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color
                )
                .accessibilityLabel("0 errors")
                .accessibilityIdentifier("workbench.status.errors")

                WorkbenchIcon(
                    .triangleAlert,
                    x: 580,
                    y: 5,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "0",
                    x: 601,
                    y: 4,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color
                )
                .accessibilityLabel("0 warnings")
                .accessibilityIdentifier("workbench.status.warnings")

                if viewModel.showsDocumentMetrics {
                    let metrics = viewModel.statusDocumentMetrics
                    let text = metrics.joined(separator: String(repeating: " ", count: 7))
                    let metricsFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
                    let measuredWidth = ceil((text as NSString).size(withAttributes: [.font: metricsFont]).width)
                    let metricsX = max(240, width - 405)
                    let availableWidth = max(0, width - metricsX - 12)

                    WorkbenchLabel(
                        text: text,
                        x: metricsX,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Medium,
                        color: MinkPalette.sub.color,
                        width: availableWidth < measuredWidth ? availableWidth : nil,
                        alignment: .leading,
                        truncationMode: .head
                    )
                    .accessibilityLabel(metrics.joined(separator: ", "))
                    .accessibilityIdentifier("workbench.status.metrics")
                } else {
                    let sdkLabel = viewModel.activeDocument?.sdkLabel ?? ".NET 9.0"
                    let metricsFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
                    let measuredWidth = ceil((sdkLabel as NSString).size(withAttributes: [.font: metricsFont]).width)
                    let sdkX = max(240, width - 75)
                    let availableWidth = max(0, width - sdkX - 10)

                    WorkbenchLabel(
                        text: sdkLabel,
                        x: sdkX,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Medium,
                        color: MinkPalette.sub.color,
                        width: availableWidth < measuredWidth ? availableWidth : nil,
                        alignment: .leading
                    )
                    .accessibilityIdentifier("workbench.status.sdk")
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }
}
