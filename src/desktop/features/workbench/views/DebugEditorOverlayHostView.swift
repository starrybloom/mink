import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Pure Overlay Visibility & Geometry Helpers

public enum DebugEditorOverlayHostLayout {
    /// Returns the 1-indexed line where the inline PerfTip pill should render
    /// in `filePath`, or `nil` when not paused or in another file.
    @MainActor
    public static func perfTipLine(
        controller: DebugController,
        filePath: String
    ) -> UInt32? {
        guard controller.activePerfTipElapsedMs != nil else { return nil }
        let isPausedOrHistorical = controller.isHistoricalMode || controller.activeSession?.stage == .paused
        guard isPausedOrHistorical else { return nil }
        guard let frame = controller.activeExecutionFrame,
              let frameFile = frame.sourceFile,
              let frameLine = frame.sourceLine,
              DiagnosticTargetIdentity.pathsMatch(frameFile, filePath) else {
            return nil
        }
        return frameLine
    }

    /// Returns the 1-indexed line where the Breakpoint Settings inline peek
    /// should anchor in `filePath`, or `nil` if inactive or for another file.
    @MainActor
    public static func breakpointPeekLine(
        controller: DebugController,
        filePath: String
    ) -> UInt32? {
        guard let location = controller.editingBreakpointLocation,
              location.line > 0,
              DiagnosticTargetIdentity.pathsMatch(location.filePath, filePath) else {
            return nil
        }
        return location.line
    }

    /// Returns the 1-indexed throwing line where the Exception Helper card
    /// should anchor in `filePath`, or `nil` if inactive or for another file.
    @MainActor
    public static func exceptionHelperLine(
        controller: DebugController,
        filePath: String
    ) -> UInt32? {
        guard let helper = controller.activeExceptionHelper else { return nil }
        let exFile = helper.sourceFile ?? controller.activeExecutionFrame?.sourceFile
        let exLine = helper.sourceLine ?? controller.activeExecutionFrame?.sourceLine
        guard let exFile, let exLine,
              DiagnosticTargetIdentity.pathsMatch(exFile, filePath) else {
            return nil
        }
        return exLine
    }

    /// Returns the 1-indexed line where the hover DataTip popover should anchor
    /// in `filePath`, or `nil` if inactive or for another file.
    @MainActor
    public static func hoverDataTipLine(
        controller: DebugController,
        filePath: String
    ) -> UInt32? {
        guard controller.activeHoverDataTip != nil,
              let anchor = controller.hoverDataTipAnchor,
              DiagnosticTargetIdentity.pathsMatch(anchor.filePath, filePath) else {
            return nil
        }
        return anchor.line
    }

    /// Clamps a floating overlay's top-left origin so it remains comfortably
    /// inside `viewportSize`.
    public static func clampedOrigin(
        proposed: CGPoint,
        overlaySize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 12
    ) -> CGPoint {
        let maxX = max(padding, viewportSize.width - overlaySize.width - padding)
        let maxY = max(padding, viewportSize.height - overlaySize.height - padding)
        let x = min(max(padding, proposed.x), maxX)
        let y = min(max(padding, proposed.y), maxY)
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Inline PerfTip Pill (`NigaE` / `mIFFc`, #253)

/// Clickable inline PerfTip pill shown at the end of the paused line while
/// debugging (`<= N ms elapsed`). Clicking focuses Diagnostic Tools -> Events.
@MainActor
public struct DebugPerfTipPillView: View {
    public let elapsedMs: UInt64
    public let onActivate: () -> Void

    @State private var isHovered = false

    public init(elapsedMs: UInt64, onActivate: @escaping () -> Void) {
        self.elapsedMs = elapsedMs
        self.onActivate = onActivate
    }

    public var formattedLabel: String {
        DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: elapsedMs)
    }

    public var body: some View {
        Button(action: onActivate) {
            HStack(spacing: 4) {
                MinkIcon(
                    .activity,
                    size: 10.5,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: DebugOverlayPalette.perfTipIcon.color
                )
                Text(formattedLabel)
                    .font(MinkTypography.font(size: 11, weight: .medium, family: .monospaced))
                    .foregroundStyle(DebugOverlayPalette.perfTipText.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isHovered
                            ? MinkPalette.hoverHighlightFill.color
                            : DebugOverlayPalette.perfTipFill.color
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isHovered
                            ? MinkPalette.link.color.opacity(0.6)
                            : DebugOverlayPalette.perfTipBorder.color,
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(DebugGutterOverlayHelpers.perfTipTooltip)
        .accessibilityLabel("PerfTip: \(formattedLabel). Click to open Diagnostic Tools.")
        .accessibilityIdentifier("debug.perfTip.pill")
    }
}

// MARK: - Editor Overlay Host (`#118, #119, #242, #253, #819, #822, #823, #142`)

/// Coordinates all inline and floating debugging overlays above an editor
/// viewport without obstructing editor hit-testing on empty canvas regions.
@MainActor
public struct DebugEditorOverlayHostView: View {
    @Bindable private var controller: DebugController
    public let filePath: String
    public let lineYPosition: (UInt32) -> CGFloat?
    public let lineHeight: CGFloat
    public let lineEndX: ((UInt32) -> CGFloat?)?
    public let gutterWidth: CGFloat
    public let hoveredGutterLine: UInt32?
    public let showModalSheets: Bool
    public let onDataTipHoverChange: ((Bool) -> Void)?
    public let onGutterHoverBarHoverChange: ((Bool) -> Void)?

    public init(
        controller: DebugController,
        filePath: String,
        lineYPosition: @escaping (UInt32) -> CGFloat?,
        lineHeight: CGFloat = 21,
        lineEndX: ((UInt32) -> CGFloat?)? = nil,
        gutterWidth: CGFloat = 56,
        hoveredGutterLine: UInt32? = nil,
        showModalSheets: Bool = true,
        onDataTipHoverChange: ((Bool) -> Void)? = nil,
        onGutterHoverBarHoverChange: ((Bool) -> Void)? = nil
    ) {
        self.controller = controller
        self.filePath = filePath
        self.lineYPosition = lineYPosition
        self.lineHeight = lineHeight
        self.lineEndX = lineEndX
        self.gutterWidth = gutterWidth
        self.hoveredGutterLine = hoveredGutterLine
        self.showModalSheets = showModalSheets
        self.onDataTipHoverChange = onDataTipHoverChange
        self.onGutterHoverBarHoverChange = onGutterHoverBarHoverChange
    }

    private var filePinnedDataTips: [PinnedDataTipRecord] {
        controller.pinnedDataTipsForFile(filePath)
    }

    private var hoveredBreakpointRecord: BreakpointRecord? {
        guard let line = hoveredGutterLine else { return nil }
        return controller.breakpointsForFile(filePath).first {
            $0.boundLine == line || $0.requestedLine == line
        }
    }

    public var body: some View {
        GeometryReader { geometry in
            let viewport = geometry.size

            ZStack(alignment: .topLeading) {
                // Transparent hit-test-transparent canvas anchor so editor input
                // (typing, scrolling, selection) remains 100% responsive.
                Color.clear
                    .allowsHitTesting(false)

                // 1. Inline PerfTip pill at end of active execution line (#253)
                if let elapsedMs = controller.activePerfTipElapsedMs,
                   let perfLine = DebugEditorOverlayHostLayout.perfTipLine(controller: controller, filePath: filePath),
                   let lineY = lineYPosition(perfLine) {
                    let proposedX = (lineEndX?(perfLine)).map { $0 + 18 } ?? max(gutterWidth + 240, viewport.width - 175)
                    let origin = DebugEditorOverlayHostLayout.clampedOrigin(
                        proposed: CGPoint(x: proposedX, y: lineY + max(0, (lineHeight - 20) / 2)),
                        overlaySize: CGSize(width: 156, height: 22),
                        viewportSize: viewport,
                        padding: 8
                    )
                    DebugPerfTipPillView(elapsedMs: elapsedMs) {
                        controller.focusDiagnosticToolsForPerfTip()
                    }
                    .offset(x: origin.x, y: origin.y)
                }

                // 2. Optional gutter hover bar & Run to Click glyph (#118, #822)
                if let hoveredLine = hoveredGutterLine, let lineY = lineYPosition(hoveredLine) {
                    if let record = hoveredBreakpointRecord {
                        let origin = DebugEditorOverlayHostLayout.clampedOrigin(
                            proposed: CGPoint(x: gutterWidth + 4, y: lineY - 2),
                            overlaySize: CGSize(width: 56, height: 26),
                            viewportSize: viewport,
                            padding: 4
                        )
                        DebugGutterHoverBarView(
                            record: record,
                            onOpenSettings: {
                                controller.openBreakpointSettingsPeek(breakpointID: record.id)
                            },
                            onToggleEnabled: {
                                controller.setBreakpointEnabled(id: record.id, enabled: !record.enabled)
                            }
                        )
                        .onHover { hovering in
                            onGutterHoverBarHoverChange?(hovering)
                        }
                        .offset(x: origin.x, y: origin.y)
                    } else if controller.activeSession?.stage == .paused,
                              !controller.isHistoricalMode,
                              controller.activeExecutionFrame?.sourceLine != hoveredLine {
                        DebugRunToClickGlyphView(line: hoveredLine) {
                            controller.runToClick(filePath: filePath, line: hoveredLine)
                        }
                        .onHover { hovering in
                            onGutterHoverBarHoverChange?(hovering)
                        }
                        .offset(x: gutterWidth + 4, y: lineY + max(0, (lineHeight - 18) / 2))
                    }
                }

                // 3. Pinned DataTip cards beside source (#242)
                ForEach(filePinnedDataTips) { record in
                    if let lineY = lineYPosition(record.line) {
                        let baseX = max(gutterWidth + 160, viewport.width - DebugPinnedDataTipCardView.preferredWidth - 20)
                        let proposed = CGPoint(
                            x: baseX + CGFloat(record.offsetX),
                            y: lineY + CGFloat(record.offsetY)
                        )
                        let origin = DebugEditorOverlayHostLayout.clampedOrigin(
                            proposed: proposed,
                            overlaySize: CGSize(width: DebugPinnedDataTipCardView.preferredWidth, height: record.collapsed ? 30 : 96),
                            viewportSize: viewport,
                            padding: 8
                        )
                        DebugPinnedDataTipCardView(controller: controller, record: record)
                            .offset(x: origin.x, y: origin.y)
                    }
                }

                // 4. Inline Breakpoint Settings peek beneath breakpoint line (#119)
                if let bpLine = DebugEditorOverlayHostLayout.breakpointPeekLine(controller: controller, filePath: filePath),
                   let lineY = lineYPosition(bpLine) {
                    let peekWidth = min(DebugBreakpointSettingsPeekView.preferredWidth, max(340, viewport.width - 24))
                    let origin = DebugEditorOverlayHostLayout.clampedOrigin(
                        proposed: CGPoint(x: gutterWidth + 8, y: lineY + lineHeight + 4),
                        overlaySize: CGSize(width: peekWidth, height: 220),
                        viewportSize: viewport,
                        padding: 12
                    )
                    DebugBreakpointSettingsPeekView(
                        controller: controller,
                        availableWidth: viewport.width
                    )
                    .offset(x: origin.x, y: origin.y)
                }

                // 5. Inline Exception Helper card beside throwing line (#819)
                if let helper = controller.activeExceptionHelper,
                   let exLine = DebugEditorOverlayHostLayout.exceptionHelperLine(controller: controller, filePath: filePath),
                   let lineY = lineYPosition(exLine) {
                    let origin = DebugEditorOverlayHostLayout.clampedOrigin(
                        proposed: CGPoint(x: gutterWidth + 24, y: lineY + lineHeight + 6),
                        overlaySize: CGSize(width: DebugExceptionHelperCardView.preferredWidth, height: 260),
                        viewportSize: viewport,
                        padding: 12
                    )
                    DebugExceptionHelperCardView(controller: controller, helper: helper)
                        .offset(x: origin.x, y: origin.y)
                }

                // 6. Hover DataTip popover beside hovered token line (#823)
                if let evalResult = controller.activeHoverDataTip,
                   let tipLine = DebugEditorOverlayHostLayout.hoverDataTipLine(controller: controller, filePath: filePath),
                   let lineY = lineYPosition(tipLine) {
                    let origin = DebugEditorOverlayHostLayout.clampedOrigin(
                        proposed: CGPoint(x: gutterWidth + 32, y: lineY + lineHeight + 4),
                        overlaySize: CGSize(width: DebugDataTipPopoverView.preferredWidth, height: 140),
                        viewportSize: viewport,
                        padding: 10
                    )
                    DebugDataTipPopoverView(
                        controller: controller,
                        result: evalResult,
                        anchor: controller.hoverDataTipAnchor
                    )
                    .onHover { hovering in
                        onDataTipHoverChange?(hovering)
                    }
                    .offset(x: origin.x, y: origin.y)
                }

                // 7. AI Context Preview modal overlay (#142)
                if let aiPreview = controller.activeAIContextPreview {
                    DebugAIContextPreviewView(
                        controller: controller,
                        preview: aiPreview,
                        presentsBackdrop: true
                    )
                    .frame(width: viewport.width, height: viewport.height)
                }

                // 8. Optional New Function Breakpoint sheet (#120)
                if showModalSheets && controller.isNewFunctionBreakpointOpen {
                    DebugNewFunctionBreakpointSheetView(
                        controller: controller,
                        presentsBackdrop: true
                    )
                    .frame(width: viewport.width, height: viewport.height)
                }
            }
            .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.editorOverlayHost")
    }
}
