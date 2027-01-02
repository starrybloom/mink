import AppKit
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

    /// Whether Run to Click is suppressed at `line` in `filePath` because that
    /// canonical location is the active execution line or exception line (#848).
    @MainActor
    public static func isRunToClickSuppressed(
        line: UInt32,
        filePath: String,
        controller: DebugController
    ) -> Bool {
        if let frame = controller.activeExecutionFrame,
           frame.sourceLine == line,
           let frameFile = frame.sourceFile,
           DiagnosticTargetIdentity.pathsMatch(frameFile, filePath) {
            return true
        }
        if let helper = controller.activeExceptionHelper,
           let helperLine = helper.sourceLine ?? controller.activeExecutionFrame?.sourceLine,
           helperLine == line,
           let helperFile = helper.sourceFile ?? controller.activeExecutionFrame?.sourceFile,
           DiagnosticTargetIdentity.pathsMatch(helperFile, filePath) {
            return true
        }
        return false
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

    /// Whether an overlay anchored at `lineY` may be drawn. A partly scrolled line counts as
    /// hidden, so nothing is shifted off its own line (#974).
    public static func isLineVisible(lineY: CGFloat, lineHeight: CGFloat, viewportHeight: CGFloat) -> Bool {
        lineY >= -0.5 && lineY + lineHeight <= viewportHeight + 0.5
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

    /// Clamps a pinned DataTip's saved offset relative to its anchor using the
    /// same origin clamp as drawing (#871).
    public static func clampedPinnedDataTipOffset(
        proposedOffset: CGPoint,
        baseOrigin: CGPoint,
        overlaySize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 8
    ) -> CGPoint {
        let origin = clampedOrigin(
            proposed: CGPoint(
                x: baseOrigin.x + proposedOffset.x,
                y: baseOrigin.y + proposedOffset.y
            ),
            overlaySize: overlaySize,
            viewportSize: viewportSize,
            padding: padding
        )
        return CGPoint(x: origin.x - baseOrigin.x, y: origin.y - baseOrigin.y)
    }

    /// A pinned DataTip card to place: where its line anchors it, how tall it is
    /// drawn, and where the user dragged it (`.zero` if they did not).
    public struct PinnedDataTipCard: Equatable, Sendable {
        public let id: String
        public let anchor: CGPoint
        public let height: CGFloat
        public let savedOffset: CGPoint

        public init(id: String, anchor: CGPoint, height: CGFloat, savedOffset: CGPoint = .zero) {
            self.id = id
            self.anchor = anchor
            self.height = height
            self.savedOffset = savedOffset
        }
    }

    /// Top-left origin of each card. Dragged cards stay where the user put them.
    /// The others stack below their line, or above it when there is no room
    /// below, so they cover no other card (#1087).
    public static func pinnedDataTipOrigins(
        _ cards: [PinnedDataTipCard],
        width: CGFloat,
        viewportSize: CGSize,
        gap: CGFloat = 6,
        padding: CGFloat = 8
    ) -> [String: CGPoint] {
        var origins: [String: CGPoint] = [:]
        var taken: [CGRect] = []
        func place(_ card: PinnedDataTipCard, at origin: CGPoint) {
            origins[card.id] = origin
            taken.append(CGRect(origin: origin, size: CGSize(width: width, height: card.height)))
        }
        func clamped(_ card: PinnedDataTipCard, _ proposed: CGPoint) -> CGPoint {
            clampedOrigin(
                proposed: proposed, overlaySize: CGSize(width: width, height: card.height),
                viewportSize: viewportSize, padding: padding
            )
        }
        for card in cards where card.savedOffset != .zero {
            place(card, at: clamped(card, CGPoint(
                x: card.anchor.x + card.savedOffset.x, y: card.anchor.y + card.savedOffset.y
            )))
        }
        for card in cards where card.savedOffset == .zero {
            let start = clamped(card, card.anchor)
            let below = [start.y] + taken.map { $0.maxY + gap }.filter { $0 > start.y }.sorted()
            let above = taken.map { $0.minY - gap - card.height }.filter { $0 < start.y }.sorted(by: >)
            let free = (below + above).first { y in
                let rect = CGRect(x: start.x, y: y, width: width, height: card.height)
                return clamped(card, rect.origin).y == y && !taken.contains(where: rect.intersects)
            }
            place(card, at: CGPoint(x: start.x, y: free ?? start.y))
        }
        return origins
    }

    /// Placement of a floating editor overlay after shared clamping/flipping (#868).
    public struct DebugOverlayPlacement: Equatable, Sendable {
        public let origin: CGPoint
        public let size: CGSize
        public let flippedAbove: Bool

        public init(origin: CGPoint, size: CGSize, flippedAbove: Bool) {
            self.origin = origin
            self.size = size
            self.flippedAbove = flippedAbove
        }
    }

    /// Shared clamp-and-flip placement for inline cards anchored to an editor line.
    /// Breakpoint Settings and the Exception Helper both use measured content sizes.
    public static func clampedFlippedOrigin(
        anchorLineY: CGFloat,
        lineHeight: CGFloat,
        gap: CGFloat = 4,
        proposedX: CGFloat,
        overlaySize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 12
    ) -> DebugOverlayPlacement {
        let size = CGSize(
            width: min(max(0, overlaySize.width), max(0, viewportSize.width - padding * 2)),
            height: min(max(0, overlaySize.height), max(0, viewportSize.height - padding * 2))
        )
        let belowY = anchorLineY + lineHeight + gap
        let aboveY = anchorLineY - gap - size.height
        let fitsBelow = belowY + size.height <= viewportSize.height - padding
        let fitsAbove = aboveY >= padding
        let flippedAbove = !fitsBelow && fitsAbove
        let proposedY: CGFloat
        if fitsBelow {
            proposedY = belowY
        } else if fitsAbove {
            proposedY = aboveY
        } else {
            proposedY = belowY
        }
        let origin = clampedOrigin(
            proposed: CGPoint(x: proposedX, y: proposedY),
            overlaySize: size,
            viewportSize: viewportSize,
            padding: padding
        )
        return DebugOverlayPlacement(origin: origin, size: size, flippedAbove: flippedAbove)
    }

    /// Places a hover DataTip tightly below `tokenRect`, flipping above if the
    /// bottom edge would clip, and clamping comfortably within `viewportSize`.
    public static func dataTipOrigin(
        tokenRect: CGRect?,
        fallbackLineY: CGFloat,
        lineHeight: CGFloat,
        gutterWidth: CGFloat,
        overlaySize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 8
    ) -> CGPoint {
        if let tokenRect, !tokenRect.isEmpty {
            let belowY = tokenRect.maxY + 1
            let fitsBelow = belowY + overlaySize.height <= viewportSize.height - padding
            let aboveY = tokenRect.minY - overlaySize.height - 1
            let y = fitsBelow || aboveY < padding ? belowY : aboveY
            return clampedOrigin(
                proposed: CGPoint(x: tokenRect.minX, y: y),
                overlaySize: overlaySize,
                viewportSize: viewportSize,
                padding: padding
            )
        }
        let belowY = fallbackLineY + lineHeight + 1
        let fitsBelow = belowY + overlaySize.height <= viewportSize.height - padding
        let aboveY = fallbackLineY - overlaySize.height - 1
        let y = fitsBelow || aboveY < padding ? belowY : aboveY
        return clampedOrigin(
            proposed: CGPoint(x: gutterWidth + 28, y: y),
            overlaySize: overlaySize,
            viewportSize: viewportSize,
            padding: padding
        )
    }
}

// MARK: - Inline PerfTip Pill (`NigaE` / `mIFFc`, #253)

/// Clickable inline PerfTip pill shown at the end of the paused line while
/// debugging (`≤ N ms elapsed`). Clicking focuses Diagnostic Tools -> Events.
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

    /// The pill's drawn width: text, icon, spacing and padding.
    static func width(elapsedMs: UInt64) -> CGFloat {
        let text = DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: elapsedMs)
        let font = MinkTypography.nsFont(size: 11, weight: .medium, family: .monospaced)
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        return ceil(textWidth + 10.5 + 4 + 14)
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
                            ? MinkPalette.link.color
                            : DebugOverlayPalette.perfTipBorder.color,
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(DebugGutterOverlayHelpers.perfTipTooltip(elapsedMs: elapsedMs))
        .accessibilityLabel("PerfTip: \(formattedLabel). Click to open Diagnostic Tools.")
        .accessibilityIdentifier("debug.perfTip.pill")
    }
}

// MARK: - Subtle Inline Variable Value Pill (Visual Studio 2022+)

@MainActor
private struct DebugInlineValuesPillView: View {
    let annotation: DebugInlineLineAnnotation
    let onInspect: (String, UInt32) -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            if let first = annotation.items.first {
                onInspect(first.name, annotation.line)
            }
        } label: {
            Text(annotation.formattedText)
                .font(MinkTypography.font(size: 11, weight: annotation.hasChangedValue ? .medium : .regular, family: .monospaced))
                .foregroundStyle(
                    annotation.hasChangedValue
                        ? DebugOverlayPalette.changedValueInk.color
                        : MinkPalette.inlineDebug.color
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(
                            isHovered
                                ? MinkPalette.hoverHighlightFill.color
                                : (annotation.hasChangedValue ? DebugOverlayPalette.changedValueFill.color.opacity(0.75) : Color.clear)
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(annotation.items.map { "\($0.name) = \($0.fullValue)" }.joined(separator: "\n"))
        .accessibilityLabel("Inline values line \(annotation.line): \(annotation.formattedText)")
        .accessibilityIdentifier("debug.inlineValues.\(annotation.line)")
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
    public let hoveredEditorLine: UInt32?
    public let hoverDataTipTokenRect: CGRect?
    public let isControlTransparent: Bool
    public let sourceText: String
    public let showModalSheets: Bool
    private var inlineValues: DebugInlineValuesCache?
    private var textRevision = 0
    private var lineStarts: (@MainActor () -> [Int]?)?
    public let onDataTipHoverChange: ((Bool) -> Void)?
    public let onDataTipFrameChange: ((CGRect) -> Void)?
    public let onDataTipInteractionLockChange: ((Bool) -> Void)?
    public let onGutterHoverBarHoverChange: ((Bool) -> Void)?
    public let onGutterHoverBarFrameChange: ((CGRect) -> Void)?
    public let onRunToClickHoverChange: ((Bool) -> Void)?
    public let onRunToClickFrameChange: ((CGRect) -> Void)?
    public let onInspectInlineValue: ((String, UInt32, CGRect) -> Void)?

    @State private var measuredDataTipSize = CGSize(width: 300, height: 34)
    @State private var measuredBreakpointPeekSize = CGSize.zero
    @State private var measuredExceptionHelperSize = CGSize.zero
    @State private var measuredPinnedHeights: [String: CGFloat] = [:]
    @State private var localControlHeld = false
    @State private var controlMonitor: Any?
    @State private var isHoveringDataTip = false
    @State private var isDataTipInteractionLocked = false

    public init(
        controller: DebugController,
        filePath: String,
        lineYPosition: @escaping (UInt32) -> CGFloat?,
        lineHeight: CGFloat = 21,
        lineEndX: ((UInt32) -> CGFloat?)? = nil,
        gutterWidth: CGFloat = 56,
        hoveredGutterLine: UInt32? = nil,
        hoveredEditorLine: UInt32? = nil,
        hoverDataTipTokenRect: CGRect? = nil,
        isControlTransparent: Bool = false,
        sourceText: String = "",
        showModalSheets: Bool = true,
        inlineValues: DebugInlineValuesCache? = nil,
        textRevision: Int = 0,
        lineStarts: (@MainActor () -> [Int]?)? = nil,
        onDataTipHoverChange: ((Bool) -> Void)? = nil,
        onDataTipFrameChange: ((CGRect) -> Void)? = nil,
        onDataTipInteractionLockChange: ((Bool) -> Void)? = nil,
        onGutterHoverBarHoverChange: ((Bool) -> Void)? = nil,
        onGutterHoverBarFrameChange: ((CGRect) -> Void)? = nil,
        onRunToClickHoverChange: ((Bool) -> Void)? = nil,
        onRunToClickFrameChange: ((CGRect) -> Void)? = nil,
        onInspectInlineValue: ((String, UInt32, CGRect) -> Void)? = nil
    ) {
        self.controller = controller
        self.filePath = filePath
        self.lineYPosition = lineYPosition
        self.lineHeight = lineHeight
        self.lineEndX = lineEndX
        self.gutterWidth = gutterWidth
        self.hoveredGutterLine = hoveredGutterLine
        self.hoveredEditorLine = hoveredEditorLine
        self.hoverDataTipTokenRect = hoverDataTipTokenRect
        self.isControlTransparent = isControlTransparent
        self.sourceText = sourceText
        self.showModalSheets = showModalSheets
        self.inlineValues = inlineValues
        self.textRevision = textRevision
        self.lineStarts = lineStarts
        self.onDataTipHoverChange = onDataTipHoverChange
        self.onDataTipFrameChange = onDataTipFrameChange
        self.onDataTipInteractionLockChange = onDataTipInteractionLockChange
        self.onGutterHoverBarHoverChange = onGutterHoverBarHoverChange
        self.onGutterHoverBarFrameChange = onGutterHoverBarFrameChange
        self.onRunToClickHoverChange = onRunToClickHoverChange
        self.onRunToClickFrameChange = onRunToClickFrameChange
        self.onInspectInlineValue = onInspectInlineValue
    }

    private var filePinnedDataTips: [PinnedDataTipRecord] {
        controller.pinnedDataTipsForFile(filePath)
    }

    private var hoveredBreakpointRecord: SessionBreakpoint? {
        guard let line = hoveredGutterLine else { return nil }
        return controller.breakpointsForFile(filePath).first {
            $0.boundLine == line || $0.requestedLine == line
        }
    }

    private var effectiveControlTransparent: Bool {
        isControlTransparent || localControlHeld
    }

    private var shouldMonitorControlKey: Bool {
        controller.activeHoverDataTip != nil
            || controller.activeExceptionHelper != nil
            || !filePinnedDataTips.isEmpty
    }

    private var activeInlineAnnotations: [UInt32: DebugInlineLineAnnotation] {
        guard !sourceText.isEmpty,
              controller.isHistoricalMode || controller.activeSession?.stage == .paused,
              let frame = controller.activeExecutionFrame,
              let frameFile = frame.sourceFile,
              let frameLine = frame.sourceLine,
              DiagnosticTargetIdentity.pathsMatch(frameFile, filePath) else {
            return [:]
        }
        let resolve = {
            DebugInlineValuesResolver.resolve(
                sourceText: sourceText,
                lineStarts: lineStarts?(),
                pausedLine: frameLine,
                locals: controller.locals,
                autos: controller.autos
            )
        }
        guard let inlineValues else { return resolve() }
        let key = DebugInlineValuesCache.Key(
            textRevision: textRevision, filePath: filePath, pausedLine: frameLine,
            locals: controller.locals, autos: controller.autos
        )
        return inlineValues.annotations(for: key, resolve: resolve)
    }

    public var body: some View {
        let perfLine = DebugEditorOverlayHostLayout.perfTipLine(controller: controller, filePath: filePath)
        let pinnedLines = Set(filePinnedDataTips.map(\.line))
        let inlineAnnotations = activeInlineAnnotations
        let gutterBarLine = hoveredBreakpointRecord != nil ? hoveredGutterLine : nil
        let runToClickLine: UInt32? = {
            guard controller.activeSession?.stage == .paused,
                  !controller.isHistoricalMode else { return nil }
            let candidate = hoveredEditorLine ?? (hoveredBreakpointRecord == nil ? hoveredGutterLine : nil)
            guard let candidate,
                  !DebugEditorOverlayHostLayout.isRunToClickSuppressed(
                      line: candidate,
                      filePath: filePath,
                      controller: controller
                  ),
                  candidate != gutterBarLine else {
                return nil
            }
            return candidate
        }()

        GeometryReader { geometry in
            let viewport = geometry.size
            let perfTipWidth = controller.activePerfTipElapsedMs.map(DebugPerfTipPillView.width(elapsedMs:)) ?? 0
            let perfTipOrigin: CGPoint? = {
                guard controller.activePerfTipElapsedMs != nil,
                      let perfLine,
                      let lineY = lineYPosition(perfLine),
                      DebugEditorOverlayHostLayout.isLineVisible(
                          lineY: lineY, lineHeight: lineHeight, viewportHeight: viewport.height
                      ) else { return nil }
                let proposedX = (lineEndX?(perfLine)).map { $0 + 18 } ?? max(gutterWidth + 240, viewport.width - 175)
                return DebugEditorOverlayHostLayout.clampedOrigin(
                    proposed: CGPoint(x: proposedX, y: lineY + max(0, (lineHeight - 20) / 2)),
                    overlaySize: CGSize(width: perfTipWidth, height: 22),
                    viewportSize: viewport,
                    padding: 8
                )
            }()

            let dataTipOrigin: CGPoint? = {
                guard controller.activeHoverDataTip != nil,
                      let tipLine = DebugEditorOverlayHostLayout.hoverDataTipLine(controller: controller, filePath: filePath),
                      let lineY = lineYPosition(tipLine) else {
                    return nil
                }
                return DebugEditorOverlayHostLayout.dataTipOrigin(
                    tokenRect: hoverDataTipTokenRect,
                    fallbackLineY: lineY,
                    lineHeight: lineHeight,
                    gutterWidth: gutterWidth,
                    overlaySize: measuredDataTipSize,
                    viewportSize: viewport,
                    padding: 8
                )
            }()

            let dataTipFrame: CGRect = {
                guard let dataTipOrigin else { return .zero }
                return CGRect(origin: dataTipOrigin, size: measuredDataTipSize)
            }()

            let gutterHoverBarFrame: CGRect = {
                guard let hoveredLine = gutterBarLine,
                      hoveredBreakpointRecord != nil,
                      let lineY = lineYPosition(hoveredLine) else {
                    return .zero
                }
                let origin = DebugEditorOverlayHostLayout.clampedOrigin(
                    proposed: CGPoint(x: max(2, gutterWidth - 2), y: lineY - 2),
                    overlaySize: CGSize(width: 56, height: 26),
                    viewportSize: viewport,
                    padding: 4
                )
                return CGRect(origin: origin, size: CGSize(width: 56, height: 26))
            }()

            let runToClickFrame: CGRect = {
                guard let line = runToClickLine, let lineY = lineYPosition(line) else {
                    return .zero
                }
                let origin = CGPoint(x: gutterWidth + 4, y: lineY + max(0, (lineHeight - 18) / 2))
                return CGRect(origin: origin, size: CGSize(width: 18, height: 18))
            }()

            ZStack(alignment: .topLeading) {
                Color.clear
                    .allowsHitTesting(false)

                // 1. Subtle inline variable values on visible lines <= pausedLine
                ForEach(inlineAnnotations.keys.sorted(), id: \.self) { line in
                    if let annotation = inlineAnnotations[line],
                       !pinnedLines.contains(line),
                       let lineY = lineYPosition(line),
                       DebugEditorOverlayHostLayout.isLineVisible(
                           lineY: lineY, lineHeight: lineHeight, viewportHeight: viewport.height
                       ) {
                        let baseX: CGFloat = {
                            if line == perfLine, let perfTipOrigin {
                                return perfTipOrigin.x + perfTipWidth + 12
                            }
                            return (lineEndX?(line)).map { $0 + 18 } ?? (gutterWidth + 240)
                        }()
                        let remainingWidth = viewport.width - baseX - 12
                        // With soft wrap off, a line scrolled sideways can end left of the gutter.
                        if remainingWidth >= 80 && baseX >= gutterWidth {
                            let pillRect = CGRect(
                                x: baseX,
                                y: lineY,
                                width: min(remainingWidth, 160),
                                height: lineHeight
                            )
                            DebugInlineValuesPillView(annotation: annotation) { expr, targetLine in
                                if let onInspectInlineValue {
                                    onInspectInlineValue(expr, targetLine, pillRect)
                                } else {
                                    controller.requestHoverDataTip(
                                        expression: expr,
                                        filePath: filePath,
                                        line: targetLine,
                                        suppressErrors: true
                                    )
                                }
                            }
                            .frame(maxWidth: remainingWidth, alignment: .leading)
                            .padding(.leading, max(0, baseX))
                            .padding(.top, max(0, lineY + max(0, (lineHeight - 18) / 2)))
                        }
                    }
                }

                // 2. Inline PerfTip pill at end of active execution line (#253)
                if let elapsedMs = controller.activePerfTipElapsedMs,
                   let session = controller.activeSession,
                   let perfTipOrigin {
                    DebugPerfTipPillView(elapsedMs: elapsedMs) {
                        controller.focusDiagnosticToolsForPerfTip(sessionID: session.sessionId, stopGeneration: session.stopGeneration)
                    }
                    .padding(.leading, max(0, perfTipOrigin.x))
                    .padding(.top, max(0, perfTipOrigin.y))
                }

                // 3. Zero-gap gutter breakpoint hover bar (#118)
                if let record = hoveredBreakpointRecord,
                   !gutterHoverBarFrame.isEmpty {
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
                    .onDisappear {
                        onGutterHoverBarHoverChange?(false)
                        onGutterHoverBarFrameChange?(.zero)
                    }
                    .padding(.leading, max(0, gutterHoverBarFrame.minX))
                    .padding(.top, max(0, gutterHoverBarFrame.minY))
                }

                // 4. Visual Studio editor-line-hover Run to Click glyph (#822)
                if let line = runToClickLine, !runToClickFrame.isEmpty {
                    DebugRunToClickGlyphView(line: line) {
                        controller.runToClick(filePath: filePath, line: line)
                    }
                    .onHover { hovering in
                        onRunToClickHoverChange?(hovering)
                    }
                    .onDisappear {
                        onRunToClickHoverChange?(false)
                        onRunToClickFrameChange?(.zero)
                    }
                    .padding(.leading, max(0, runToClickFrame.minX))
                    .padding(.top, max(0, runToClickFrame.minY))
                }

                // 5. Pinned DataTip cards beside source (#242)
                let pinnedX = max(gutterWidth + 160, viewport.width - DebugPinnedDataTipCardView.preferredWidth - 20)
                // Only cards on a shown line take room from each other.
                let pinnedOrigins = DebugEditorOverlayHostLayout.pinnedDataTipOrigins(
                    filePinnedDataTips.compactMap { record in
                        guard let lineY = lineYPosition(record.line),
                              DebugEditorOverlayHostLayout.isLineVisible(
                                  lineY: lineY, lineHeight: lineHeight, viewportHeight: viewport.height
                              ) else { return nil }
                        return DebugEditorOverlayHostLayout.PinnedDataTipCard(
                            id: record.id,
                            anchor: CGPoint(x: pinnedX, y: lineY),
                            height: measuredPinnedHeights[record.id]
                                ?? DebugPinnedDataTipPresentation.overlaySize(collapsed: record.collapsed).height,
                            savedOffset: CGPoint(x: record.offsetX, y: record.offsetY)
                        )
                    },
                    width: DebugPinnedDataTipCardView.preferredWidth,
                    viewportSize: viewport
                )
                ForEach(filePinnedDataTips) { record in
                    if let lineY = lineYPosition(record.line) {
                        // The card stays mounted while hidden, keeping its note draft and open rows.
                        let shownOrigin = pinnedOrigins[record.id]
                        let isLineShown = shownOrigin != nil
                        let baseOrigin = CGPoint(x: pinnedX, y: lineY)
                        let origin = shownOrigin ?? baseOrigin
                        DebugPinnedDataTipCardView(
                            controller: controller,
                            record: record,
                            viewportSize: viewport,
                            baseOrigin: baseOrigin,
                            overlaySize: DebugPinnedDataTipPresentation.overlaySize(collapsed: record.collapsed),
                            drawnOffset: CGPoint(x: origin.x - baseOrigin.x, y: origin.y - baseOrigin.y)
                        )
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                measuredPinnedHeights[record.id] = height
                            }
                            .opacity(!isLineShown ? 0 : effectiveControlTransparent ? 0.15 : 1.0)
                            .allowsHitTesting(isLineShown && !effectiveControlTransparent)
                            .accessibilityHidden(!isLineShown)
                            .animation(.easeOut(duration: 0.12), value: effectiveControlTransparent)
                            .padding(.leading, max(0, origin.x))
                            .padding(.top, max(0, origin.y))
                    }
                }

                // 6. Inline Breakpoint Settings peek beneath breakpoint line (#119, #868)
                if let bpLine = DebugEditorOverlayHostLayout.breakpointPeekLine(controller: controller, filePath: filePath),
                   let lineY = lineYPosition(bpLine) {
                    let overlayPadding: CGFloat = 12
                    let maxOverlayHeight = max(160, viewport.height - overlayPadding * 2)
                    let peekWidth = min(
                        DebugBreakpointSettingsPeekView.preferredWidth,
                        max(340, viewport.width - overlayPadding * 2)
                    )
                    let measuredPeek = measuredBreakpointPeekSize.width > 0 && measuredBreakpointPeekSize.height > 0
                        ? measuredBreakpointPeekSize
                        : CGSize(
                            width: peekWidth,
                            height: min(maxOverlayHeight, max(120, viewport.height * 0.45))
                        )
                    let placement = DebugEditorOverlayHostLayout.clampedFlippedOrigin(
                        anchorLineY: lineY,
                        lineHeight: lineHeight,
                        gap: 4,
                        proposedX: gutterWidth + 8,
                        overlaySize: CGSize(width: min(measuredPeek.width, peekWidth), height: measuredPeek.height),
                        viewportSize: viewport,
                        padding: overlayPadding
                    )
                    DebugBreakpointSettingsPeekView(
                        controller: controller,
                        availableWidth: viewport.width,
                        maxHeight: maxOverlayHeight
                    )
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                        guard newSize.width > 0, newSize.height > 0 else { return }
                        if abs(newSize.width - measuredBreakpointPeekSize.width) > 0.5
                            || abs(newSize.height - measuredBreakpointPeekSize.height) > 0.5 {
                            measuredBreakpointPeekSize = newSize
                        }
                    }
                    .padding(.leading, max(0, placement.origin.x))
                    .padding(.top, max(0, placement.origin.y))
                }

                // 7. Inline Exception Helper card beside throwing line (#819, #868)
                if let helper = controller.activeExceptionHelper,
                   let exLine = DebugEditorOverlayHostLayout.exceptionHelperLine(controller: controller, filePath: filePath),
                   let lineY = lineYPosition(exLine) {
                    let overlayPadding: CGFloat = 12
                    let maxOverlayHeight = max(160, viewport.height - overlayPadding * 2)
                    let measuredHelper = measuredExceptionHelperSize.width > 0 && measuredExceptionHelperSize.height > 0
                        ? measuredExceptionHelperSize
                        : CGSize(
                            width: DebugExceptionHelperCardView.preferredWidth,
                            height: min(maxOverlayHeight, max(120, viewport.height * 0.45))
                        )
                    let placement = DebugEditorOverlayHostLayout.clampedFlippedOrigin(
                        anchorLineY: lineY,
                        lineHeight: lineHeight,
                        gap: 6,
                        proposedX: gutterWidth + 24,
                        overlaySize: measuredHelper,
                        viewportSize: viewport,
                        padding: overlayPadding
                    )
                    DebugExceptionHelperCardView(
                        controller: controller,
                        helper: helper,
                        maxHeight: maxOverlayHeight
                    )
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                        guard newSize.width > 0, newSize.height > 0 else { return }
                        if abs(newSize.width - measuredExceptionHelperSize.width) > 0.5
                            || abs(newSize.height - measuredExceptionHelperSize.height) > 0.5 {
                            measuredExceptionHelperSize = newSize
                        }
                    }
                    .opacity(effectiveControlTransparent ? 0.15 : 1.0)
                    .allowsHitTesting(!effectiveControlTransparent)
                    .animation(.easeOut(duration: 0.12), value: effectiveControlTransparent)
                    .padding(.leading, max(0, placement.origin.x))
                    .padding(.top, max(0, placement.origin.y))
                }

                // 8. Token-anchored hover DataTip popover (#823)
                if let evalResult = controller.activeHoverDataTip,
                   let dataTipOrigin {
                    DebugDataTipPopoverView(
                        controller: controller,
                        result: evalResult,
                        anchor: controller.hoverDataTipAnchor,
                        isTransparent: effectiveControlTransparent,
                        onInteractionLockChange: { locked in
                            isDataTipInteractionLocked = locked
                            onDataTipInteractionLockChange?(locked)
                            onDataTipHoverChange?(isHoveringDataTip || locked)
                        }
                    )
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                        measuredDataTipSize = newSize
                    }
                    .onHover { hovering in
                        isHoveringDataTip = hovering
                        onDataTipHoverChange?(hovering || isDataTipInteractionLocked)
                    }
                    .onDisappear {
                        isHoveringDataTip = false
                        isDataTipInteractionLocked = false
                        onDataTipInteractionLockChange?(false)
                        onDataTipHoverChange?(false)
                        onDataTipFrameChange?(.zero)
                    }
                    .padding(.leading, max(0, dataTipOrigin.x))
                    .padding(.top, max(0, dataTipOrigin.y))
                }

                // 9. AI Context Preview modal overlay (#142)
                if showModalSheets, let aiPreview = controller.activeAIContextPreview {
                    DebugAIContextPreviewView(
                        controller: controller,
                        preview: aiPreview,
                        presentsBackdrop: true
                    )
                    .frame(width: viewport.width, height: viewport.height)
                }

                // 10. Optional New Function Breakpoint sheet (#120)
                if showModalSheets && controller.isNewFunctionBreakpointOpen {
                    DebugNewFunctionBreakpointSheetView(
                        controller: controller,
                        presentsBackdrop: true
                    )
                    .frame(width: viewport.width, height: viewport.height)
                }
            }
            .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
            .onChange(of: dataTipFrame) { _, newFrame in
                onDataTipFrameChange?(newFrame)
            }
            .onChange(of: gutterHoverBarFrame) { _, newFrame in
                onGutterHoverBarFrameChange?(newFrame)
            }
            .onChange(of: runToClickFrame) { _, newFrame in
                onRunToClickFrameChange?(newFrame)
            }
            .onAppear {
                onDataTipFrameChange?(dataTipFrame)
                onGutterHoverBarFrameChange?(gutterHoverBarFrame)
                onRunToClickFrameChange?(runToClickFrame)
                updateControlMonitor(enabled: shouldMonitorControlKey)
            }
            .onChange(of: shouldMonitorControlKey) { _, enabled in
                updateControlMonitor(enabled: enabled)
            }
            .onDisappear {
                updateControlMonitor(enabled: false)
                onDataTipFrameChange?(.zero)
                onGutterHoverBarFrameChange?(.zero)
                onRunToClickFrameChange?(.zero)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.editorOverlayHost")
    }

    private func updateControlMonitor(enabled: Bool) {
        if enabled {
            guard controlMonitor == nil else { return }
            localControlHeld = NSEvent.modifierFlags.contains(.control)
            controlMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                let held = event.modifierFlags.contains(.control)
                if held != localControlHeld {
                    localControlHeld = held
                }
                return event
            }
        } else {
            if let monitor = controlMonitor {
                NSEvent.removeMonitor(monitor)
                controlMonitor = nil
            }
            if localControlHeld {
                localControlHeld = false
            }
        }
    }
}
