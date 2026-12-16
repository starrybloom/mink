import AppKit
import MinkDesignSystem
import SwiftUI

/// 296x94 `Status / Zoom controls` popover (`C8n7U7`) with independent App and
/// Text editor steppers, percentage readouts, and Reset actions.
@MainActor
public struct WorkbenchZoomPopoverView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let showsShadow: Bool

    public static let referenceSize = MinkMetrics.zoomPopoverSize

    public init(viewModel: WorkbenchViewModel, showsShadow: Bool = true) {
        self.viewModel = viewModel
        self.showsShadow = showsShadow
    }

    public var body: some View {
        let width = Self.referenceSize.width
        let height = Self.referenceSize.height

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MinkPalette.zoomControlSurface.color)
                .frame(width: width, height: height)

            zoomRow(
                icon: .lucideMonitor,
                title: "App",
                percent: viewModel.appZoomPercent,
                baseY: 0,
                isTextEditorScope: false
            )
            zoomRow(
                icon: .lucideType,
                title: "Text editor",
                percent: viewModel.editorZoomPercent,
                baseY: 42,
                isTextEditorScope: true
            )

            // Scope divider
            Rectangle()
                .fill(MinkPalette.zoomControlDivider.color)
                .frame(width: 272, height: 1)
                .offset(x: 12, y: 46)

            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(MinkPalette.zoomControlDivider.color, lineWidth: 1)
                .frame(width: width, height: height)
                .allowsHitTesting(false)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background {
            if showsShadow {
                WorkbenchPopoverSoftShadow(
                    shapeSize: Self.referenceSize,
                    cornerRadius: 11,
                    color: Color.black.opacity(Double(0x28) / 255.0),
                    blurRadius: 18,
                    offsetY: 4,
                    padding: 56
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status / Zoom controls")
        .accessibilityIdentifier("workbench.zoom.popover")
    }

    @ViewBuilder
    private func zoomRow(
        icon: MinkIconName,
        title: String,
        percent: Int,
        baseY: CGFloat,
        isTextEditorScope: Bool
    ) -> some View {
        let scopeKey = isTextEditorScope ? "editor" : "app"
        let scopeLabel = isTextEditorScope ? "Text editor" : "App"

        WorkbenchIcon(
            icon,
            x: 14,
            y: baseY + 17,
            width: 16,
            height: 16,
            tint: MinkPalette.sub.color
        )

        WorkbenchLabel(
            text: title,
            x: 38,
            y: baseY + 16,
            font: WorkbenchNSFonts.ui13Medium,
            color: MinkPalette.ink.color,
            accessibilityHidden: true
        )

        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(MinkPalette.zoomStepperFill.color)
            .frame(width: 106, height: 28)
            .offset(x: 120, y: baseY + 11)

        WorkbenchIcon(
            .minus,
            x: 127,
            y: baseY + 18,
            width: 14,
            height: 14,
            tint: MinkPalette.ink.color
        )
        WorkbenchLabel(
            text: "\(percent)%",
            x: 156,
            y: baseY + 17,
            font: WorkbenchNSFonts.ui13Medium,
            color: MinkPalette.ink.color,
            accessibilityHidden: true
        )
        .accessibilityLabel("\(scopeLabel) zoom \(percent)%")
        .accessibilityIdentifier("workbench.zoom.\(scopeKey).value")

        WorkbenchIcon(
            .plus,
            x: 204,
            y: baseY + 18,
            width: 14,
            height: 14,
            tint: MinkPalette.ink.color
        )

        WorkbenchLabel(
            text: "Reset",
            x: 243,
            y: baseY + 17,
            font: WorkbenchNSFonts.ui13Medium,
            color: MinkPalette.zoomResetText.color,
            accessibilityHidden: true
        )

        Button {
            viewModel.applyZoomStep(delta: -WorkbenchViewModel.zoomStepPercent, isTextEditorScope: isTextEditorScope)
        } label: {
            Color.clear
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 120, y: baseY + 11)
        .accessibilityLabel("Decrease \(scopeLabel) zoom")
        .accessibilityIdentifier("workbench.zoom.\(scopeKey).decrease")

        Button {
            viewModel.applyZoomStep(delta: WorkbenchViewModel.zoomStepPercent, isTextEditorScope: isTextEditorScope)
        } label: {
            Color.clear
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 197, y: baseY + 11)
        .accessibilityLabel("Increase \(scopeLabel) zoom")
        .accessibilityIdentifier("workbench.zoom.\(scopeKey).increase")

        Button {
            viewModel.resetZoom(isTextEditorScope: isTextEditorScope)
        } label: {
            Color.clear
                .frame(width: 44, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 238, y: baseY + 11)
        .accessibilityLabel("Reset \(scopeLabel) zoom to 100%")
        .accessibilityIdentifier("workbench.zoom.\(scopeKey).reset")
    }
}

/// 720x162 composed Zoom popover scene (`Lb9xZ` / `OkCXS`): canvas, 24pt
/// compact status strip with the 125% editor zoom selected, and the zoom
/// settings popover anchored above the status zoom control.
@MainActor
public struct WorkbenchZoomPopoverSceneView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public static let referenceSize = CGSize(width: 720, height: 162)

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let width = Self.referenceSize.width
        let height = Self.referenceSize.height

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.canvas.color)
                .frame(width: width, height: height)

            WorkbenchStatusStripView(
                viewModel: viewModel,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight,
                metricsText: viewModel.compactStatusMetricsText,
                metricsX: 522,
                isZoomHighlighted: true
            )
            .frame(width: width, height: MinkMetrics.checkpointStatusStripHeight)
            .offset(x: 0, y: height - MinkMetrics.checkpointStatusStripHeight)

            WorkbenchZoomPopoverView(viewModel: viewModel, showsShadow: true)
                .offset(x: 183, y: 36)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
