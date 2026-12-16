import AppKit
import MinkDesignSystem
import SwiftUI

/// 26pt global status strip. Document-specific metrics are hidden while the
/// empty editor canvas is showing.
@MainActor
public struct WorkbenchStatusStripView: View {
    @Bindable private var viewModel: WorkbenchViewModel

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let metricsFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.statusBar.color)
                    .frame(width: width, height: 26)

                WorkbenchIcon(
                    .circleCheck,
                    x: 14,
                    y: 6,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.iconCSharp.color
                )
                WorkbenchLabel(
                    text: "Build succeeded",
                    x: 35,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color
                )
                .accessibilityLabel("Build succeeded")
                .accessibilityIdentifier("workbench.status.build")

                WorkbenchIcon(
                    .circleX,
                    x: 153,
                    y: 6,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "0",
                    x: 173,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color
                )
                .accessibilityLabel("0 errors")
                .accessibilityIdentifier("workbench.status.errors")

                WorkbenchIcon(
                    .triangleAlert,
                    x: 196,
                    y: 6,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "0",
                    x: 217,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color
                )
                .accessibilityLabel("0 warnings")
                .accessibilityIdentifier("workbench.status.warnings")

                if viewModel.showsDocumentMetrics {
                    let metrics = viewModel.statusDocumentMetrics
                    let text = metrics.joined(separator: String(repeating: " ", count: 8))
                    let measuredWidth = ceil((text as NSString).size(withAttributes: [.font: metricsFont]).width)
                    let trailingMargin = min(74, max(14, width - 240 - measuredWidth))
                    let metricsX = max(240, floor(width - trailingMargin - measuredWidth))
                    let availableWidth = max(0, width - metricsX - 12)

                    WorkbenchLabel(
                        text: text,
                        x: metricsX,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Regular,
                        color: MinkPalette.sub.color,
                        width: availableWidth < measuredWidth ? availableWidth : nil,
                        alignment: .leading,
                        truncationMode: .head
                    )
                    .accessibilityLabel(metrics.joined(separator: ", "))
                    .accessibilityIdentifier("workbench.status.metrics")
                } else {
                    let sdkLabel = viewModel.activeDocument?.sdkLabel ?? ".NET 9.0"
                    let measuredWidth = ceil((sdkLabel as NSString).size(withAttributes: [.font: metricsFont]).width)
                    let trailingMargin = min(21, max(12, width - 240 - measuredWidth))
                    let sdkX = max(240, floor(width - trailingMargin - measuredWidth))
                    let availableWidth = max(0, width - sdkX - 10)

                    WorkbenchLabel(
                        text: sdkLabel,
                        x: sdkX,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Regular,
                        color: MinkPalette.sub.color,
                        width: availableWidth < measuredWidth ? availableWidth : nil,
                        alignment: .leading
                    )
                    .accessibilityIdentifier("workbench.status.sdk")
                }
            }
            .frame(width: width, height: 26, alignment: .topLeading)
            .clipped()
        }
    }
}
