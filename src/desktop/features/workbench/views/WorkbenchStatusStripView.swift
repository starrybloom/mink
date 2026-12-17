import AppKit
import MinkDesignSystem
import SwiftUI

/// Selects the legacy 26pt Domain 03/04 status strip or the interactive
/// checkpoint status strip (`ZJ0vq`, 24pt default with Output/Properties/Zoom
/// controls and status-detail trigger).
public enum WorkbenchStatusStripStyle: Sendable, Equatable {
    case legacy
    case checkpoint
}

/// Full-width global status bar. Legacy mode matches the 26pt `Shell / Status`
/// component (`ZJ0vq` / `I1REy2`); checkpoint mode matches the 24pt Board 10
/// strip with live Output, Properties, Zoom, and status-detail controls.
@MainActor
public struct WorkbenchStatusStripView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let style: WorkbenchStatusStripStyle
    public let height: CGFloat
    public let metricsText: String?
    public let metricsX: CGFloat?
    public let isZoomHighlighted: Bool

    public init(
        viewModel: WorkbenchViewModel,
        style: WorkbenchStatusStripStyle = .legacy,
        height: CGFloat = MinkMetrics.statusStripHeight,
        metricsText: String? = nil,
        metricsX: CGFloat? = nil,
        isZoomHighlighted: Bool = false
    ) {
        self.viewModel = viewModel
        self.style = style
        self.height = height
        self.metricsText = metricsText
        self.metricsX = metricsX
        self.isZoomHighlighted = isZoomHighlighted
    }

    public var body: some View {
        switch style {
        case .legacy:
            legacyBody
        case .checkpoint:
            checkpointBody
        }
    }

    // MARK: - Legacy 26pt status strip

    private var legacyBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height: CGFloat = self.height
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

    // MARK: - Checkpoint 24pt status strip

    private var checkpointBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = self.height
            let hasDocument = viewModel.activeDocument != nil
            let zoomIcon: MinkIconName = hasDocument ? .lucideType : .lucideMonitor
            let zoomHighlighted = isZoomHighlighted || viewModel.isZoomPopoverOpen
            let outputActive = viewModel.bottomPanelVisible
            let inspectorActive = viewModel.isInspectorVisible && viewModel.selectedRightRailTab == .properties

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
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
                    tint: outputActive ? MinkPalette.link.color : MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "Output",
                    x: 120,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                checkpointButton(
                    x: 94,
                    y: 0,
                    width: 68,
                    height: height,
                    label: "Output",
                    identifier: "workbench.status.output"
                ) {
                    viewModel.toggleOutputPanel()
                }

                // Properties toggle
                WorkbenchIcon(
                    .panelRight,
                    x: 186,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: inspectorActive ? MinkPalette.link.color : MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "Properties",
                    x: 208,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                checkpointButton(
                    x: 182,
                    y: 0,
                    width: 106,
                    height: height,
                    label: "Properties",
                    identifier: "workbench.status.properties"
                ) {
                    viewModel.selectInspector(.properties)
                }

                // 84pt zoom control (Status / Zoom · L32jP)
                if zoomHighlighted {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.selection.color)
                        .frame(width: 84, height: 24)
                        .offset(x: 289, y: 0)
                }
                WorkbenchIcon(
                    zoomIcon,
                    x: 295,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "\(viewModel.displayedZoomPercent)%",
                    x: 315,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    zoomHighlighted ? .chevronDown : .chevronUp,
                    x: 354,
                    y: 6,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                checkpointButton(
                    x: 289,
                    y: 0,
                    width: 84,
                    height: 24,
                    label: "Zoom \(viewModel.displayedZoomPercent)%",
                    identifier: "workbench.status.zoom"
                ) {
                    viewModel.toggleZoomPopover()
                }
                .accessibilityValue(zoomHighlighted ? "Expanded" : "Collapsed")

                // Document metrics (hidden when the last tab closes)
                if hasDocument {
                    let text = metricsText ?? viewModel.statusMetricsText
                    let metricsFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
                    let measuredWidth = ceil((text as NSString).size(withAttributes: [.font: metricsFont]).width)
                    let cursorLabel = viewModel.activeDocument?.cursorLabel ?? ""
                    let extraCursorCharacters = max(0, cursorLabel.count - "Ln 8, Col 1".count)
                    let resolvedX = metricsX
                        ?? max(240, width - 350 - CGFloat(extraCursorCharacters) * 8)

                    WorkbenchLabel(
                        text: text,
                        x: resolvedX,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Medium,
                        color: MinkPalette.sub.color
                    )
                    .accessibilityLabel(text)
                    .accessibilityIdentifier("workbench.status.metrics")

                    Button {
                        viewModel.toggleStatusDetail()
                    } label: {
                        Color.clear
                            .frame(
                                width: min(max(measuredWidth, 40), max(40, width - resolvedX)),
                                height: height
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: resolvedX, y: 0)
                    .accessibilityLabel("Document status details")
                    .accessibilityValue(viewModel.isStatusDetailOpen ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("workbench.status.details")
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    private func checkpointButton(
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
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
