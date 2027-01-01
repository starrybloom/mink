import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Breakpoint Glyph & Line Highlight Models (#118, #119, #122, #123, #253, #822)

/// Visual classification of a source breakpoint glyph drawn in the editor gutter.
public enum DebugGutterGlyphKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case verified
    case pending
    case disabled
    case warning
    case rejected
    case conditionalVerified
    case conditionalPending
    case conditionalDisabled
    case relocatedSource
    case relocatedTarget

    public var isConditional: Bool {
        switch self {
        case .conditionalVerified, .conditionalPending, .conditionalDisabled:
            return true
        default:
            return false
        }
    }

    public var isEnabledAppearance: Bool {
        switch self {
        case .disabled, .conditionalDisabled, .relocatedSource:
            return false
        default:
            return true
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .verified: return "Breakpoint"
        case .pending: return "Pending breakpoint"
        case .disabled: return "Disabled breakpoint"
        case .warning: return "Unbound breakpoint warning"
        case .rejected: return "Rejected breakpoint"
        case .conditionalVerified: return "Conditional breakpoint"
        case .conditionalPending: return "Pending conditional breakpoint"
        case .conditionalDisabled: return "Disabled conditional breakpoint"
        case .relocatedSource: return "Relocated breakpoint original line"
        case .relocatedTarget: return "Relocated breakpoint bound line"
        }
    }
}

/// Semantic line highlight wash rendered behind source code while debugging.
public enum DebugLineHighlightKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case none
    case nextStatement
    case callerFrame
    case exceptionThrown
}

/// Resolved per-line gutter & highlight state for one editor line.
public struct DebugGutterLineState: Sendable, Equatable, Hashable {
    public let line: UInt32
    public let breakpointGlyph: DebugGutterGlyphKind?
    public let breakpointRecord: SessionBreakpoint?
    public let highlight: DebugLineHighlightKind
    public let showNextStatementArrow: Bool
    public let showCallerArrow: Bool
    public let showExceptionBadge: Bool
    public let showRunToClickGlyph: Bool
    public let tooltip: String?

    public init(
        line: UInt32,
        breakpointGlyph: DebugGutterGlyphKind? = nil,
        breakpointRecord: SessionBreakpoint? = nil,
        highlight: DebugLineHighlightKind = .none,
        showNextStatementArrow: Bool = false,
        showCallerArrow: Bool = false,
        showExceptionBadge: Bool = false,
        showRunToClickGlyph: Bool = false,
        tooltip: String? = nil
    ) {
        self.line = line
        self.breakpointGlyph = breakpointGlyph
        self.breakpointRecord = breakpointRecord
        self.highlight = highlight
        self.showNextStatementArrow = showNextStatementArrow
        self.showCallerArrow = showCallerArrow
        self.showExceptionBadge = showExceptionBadge
        self.showRunToClickGlyph = showRunToClickGlyph
        self.tooltip = tooltip
    }
}

// MARK: - Adaptive Debug Surface Palette Tokens

/// Adaptive light/dark semantic color tokens for editor debugging overlays.
public enum DebugOverlayPalette {
    // Next statement (Visual Studio yellow arrow + amber wash)
    public static let nextStatementArrowFill = MinkColorToken(lightHex: "#F2C94C", darkHex: "#F5CA5C")
    public static let nextStatementArrowStroke = MinkColorToken(lightHex: "#9A6700", darkHex: "#A87414")
    public static let nextStatementLineWash = MinkColorToken(lightHex: "#FFF0C2B8", darkHex: "#FFBD5022")

    // Selected caller frame (Visual Studio curved green arrow + subtle green wash)
    public static let callerFrameArrowFill = MinkColorToken(lightHex: "#319B6B", darkHex: "#5AD19A")
    public static let callerFrameArrowStroke = MinkColorToken(lightHex: "#146F59", darkHex: "#24865C")
    public static let callerFrameLineWash = MinkColorToken(lightHex: "#DDF5E9B8", darkHex: "#4EC9901E")
    public static let callerFrameLineEdge = MinkColorToken(lightHex: "#146F59", darkHex: "#5AD19A")

    // Exception throwing line (distinct rose/red wash + exception badge)
    public static let exceptionLineWash = MinkColorToken(lightHex: "#FCE3E6C4", darkHex: "#F4747426")
    public static let exceptionLineEdge = MinkColorToken(lightHex: "#C53D3E", darkHex: "#F47474")
    public static let exceptionHeaderFill = MinkColorToken(lightHex: "#FCECEE", darkHex: "#3A2327")
    public static let exceptionBadgeFill = MinkColorToken(lightHex: "#C53D3E", darkHex: "#E85D63")

    // Run to Click inline green play glyph
    public static let runToClickFill = MinkColorToken(lightHex: "#146F59", darkHex: "#52C793")
    public static let runToClickHoverBg = MinkColorToken(lightHex: "#146F591F", darkHex: "#52C79329")

    // Breakpoint warning / badge accents
    public static let warningBadgeFill = MinkColorToken(lightHex: "#D48A11", darkHex: "#F5C451")
    public static let warningBadgeInk = MinkColorToken(lightHex: "#1E2228", darkHex: "#1A1D22")
    public static let relocatedAccent = MinkColorToken(lightHex: "#B82D37", darkHex: "#F4847E")

    // Changed value highlight in DataTips & Pinned cards
    public static let changedValueFill = MinkColorToken(lightHex: "#FFF2D6", darkHex: "#4A3A1E")
    public static let changedValueInk = MinkColorToken(lightHex: "#8D5207", darkHex: "#FFD17A")

    // PerfTip pill beside paused line (#253)
    public static let perfTipFill = MinkColorToken(lightHex: "#EEF2F7", darkHex: "#2C313B")
    public static let perfTipBorder = MinkColorToken(lightHex: "#647183", darkHex: "#8A95A5")
    public static let perfTipText = MinkColorToken(lightHex: "#465466", darkHex: "#B4BECE")
    public static let perfTipIcon = MinkColorToken(lightHex: "#92520B", darkHex: "#EDAB78")
}

// MARK: - Pure Resolvers & PerfTip Formatter

public enum DebugGutterOverlayHelpers {
    /// Tooltip explaining wall-clock execution time for PerfTips (#253, #883).
    public static let perfTipTooltip = "Elapsed ≤ 42 ms wall-clock, including I/O and waits"

    public static func perfTipTooltip(elapsedMs: UInt64) -> String {
        "Elapsed \(perfTipBoundText(elapsedMs)) wall-clock, including I/O and waits"
    }

    /// Formats an elapsed bound as `≤ 42 ms` or `≤ 1.25 s`, saturating without overflow (#883).
    public static func perfTipBoundText(_ elapsedMs: UInt64) -> String {
        if elapsedMs < 1_000 {
            return "≤ \(elapsedMs) ms"
        }
        // Quotient/remainder rounding never overflows near UInt64.max.
        let centiseconds = elapsedMs / 10 + (elapsedMs % 10 >= 5 ? 1 : 0)
        let whole = centiseconds / 100
        let fraction = centiseconds % 100
        return String(
            format: "≤ %llu.%02llu s",
            locale: Locale(identifier: "en_US_POSIX"),
            whole,
            fraction
        )
    }

    /// Formats elapsed milliseconds into a concise PerfTip label (`#253`, `#883`).
    public static func formatPerfTipText(elapsedMs: UInt64) -> String {
        "\(perfTipBoundText(elapsedMs)) elapsed"
    }

    /// Classifies a `SessionBreakpoint` into its gutter glyph kind, taking
    /// condition/hit-count settings, enabled state, verification state, and
    /// relocation between `requestedLine` and `boundLine` into account.
    public static func glyphKind(
        for record: SessionBreakpoint,
        atLine line: UInt32? = nil,
        isSessionActive: Bool = true
    ) -> DebugGutterGlyphKind {
        let isConditional = hasConditionOrHitCount(record)

        if let requested = record.requestedLine,
           let bound = record.boundLine,
           requested != bound,
           record.enabled,
           record.verificationState != .disabled {
            if let line {
                if line == requested {
                    return .relocatedSource
                }
                if line == bound {
                    return .relocatedTarget
                }
            }
        }

        if !record.enabled || record.verificationState == .disabled {
            return isConditional ? .conditionalDisabled : .disabled
        }

        switch record.verificationState {
        case .verified:
            return isConditional ? .conditionalVerified : .verified
        case .pending:
            if !isSessionActive {
                return isConditional ? .conditionalVerified : .verified
            }
            return isConditional ? .conditionalPending : .pending
        case .rejected:
            return .rejected
        case .warning, .unbound:
            return .warning
        case .disabled:
            return isConditional ? .conditionalDisabled : .disabled
        }
    }

    /// Returns whether a breakpoint has an active condition or hit count.
    public static func hasConditionOrHitCount(_ record: SessionBreakpoint) -> Bool {
        if let condition = record.condition?.trimmingCharacters(in: .whitespacesAndNewlines),
           !condition.isEmpty {
            return true
        }
        if record.hitCountOperator != nil, record.hitCountValue != nil {
            return true
        }
        return false
    }

    /// Resolves the line highlight kind for `(filePath, line)` with precedence:
    /// exception throwing line > active next-statement frame > selected caller frame.
    public static func lineHighlight(
        for filePath: String,
        line: UInt32,
        activeExecutionFrame: DebugStackFrame?,
        selectedCallerFrame: DebugStackFrame?,
        activeException: ExceptionHelperInfo?
    ) -> DebugLineHighlightKind {
        if let activeException {
            let exFile = activeException.sourceFile ?? activeExecutionFrame?.sourceFile
            let exLine = activeException.sourceLine ?? activeExecutionFrame?.sourceLine
            if let exFile, let exLine,
               exLine == line,
               DiagnosticTargetIdentity.pathsMatch(exFile, filePath) {
                return .exceptionThrown
            }
        }

        if let active = activeExecutionFrame,
           let activeFile = active.sourceFile,
           let activeLine = active.sourceLine,
           activeLine == line,
           DiagnosticTargetIdentity.pathsMatch(activeFile, filePath) {
            return .nextStatement
        }

        if let caller = selectedCallerFrame,
           let callerFile = caller.sourceFile,
           let callerLine = caller.sourceLine,
           callerLine == line,
           DiagnosticTargetIdentity.pathsMatch(callerFile, filePath) {
            return .callerFrame
        }

        return .none
    }

    /// Resolves full gutter & highlight decoration state for a single line.
    public static func lineState(
        for filePath: String,
        line: UInt32,
        breakpoints: [SessionBreakpoint],
        activeExecutionFrame: DebugStackFrame?,
        selectedCallerFrame: DebugStackFrame?,
        activeException: ExceptionHelperInfo?,
        isPaused: Bool,
        hoveredLine: UInt32?,
        isSessionActive: Bool = true
    ) -> DebugGutterLineState {
        let matchingRecord = breakpoints.first { record in
            guard record.kind == .source, let path = record.canonicalPath else { return false }
            guard DiagnosticTargetIdentity.pathsMatch(path, filePath) else { return false }
            return record.boundLine == line || record.requestedLine == line
        }
        let glyph = matchingRecord.map {
            glyphKind(for: $0, atLine: line, isSessionActive: isSessionActive)
        }
        let highlight = lineHighlight(
            for: filePath,
            line: line,
            activeExecutionFrame: activeExecutionFrame,
            selectedCallerFrame: selectedCallerFrame,
            activeException: activeException
        )

        let showNextArrow = highlight == .nextStatement
        let showCallerArrow = highlight == .callerFrame
        let showExceptionBadge = highlight == .exceptionThrown
        let showRunToClick = isPaused
            && hoveredLine == line
            && highlight != .nextStatement
            && highlight != .exceptionThrown

        let tooltip = buildTooltip(
            record: matchingRecord,
            glyph: glyph,
            highlight: highlight,
            activeException: activeException
        )

        return DebugGutterLineState(
            line: line,
            breakpointGlyph: glyph,
            breakpointRecord: matchingRecord,
            highlight: highlight,
            showNextStatementArrow: showNextArrow,
            showCallerArrow: showCallerArrow,
            showExceptionBadge: showExceptionBadge,
            showRunToClickGlyph: showRunToClick,
            tooltip: tooltip
        )
    }

    private static func buildTooltip(
        record: SessionBreakpoint?,
        glyph: DebugGutterGlyphKind?,
        highlight: DebugLineHighlightKind,
        activeException: ExceptionHelperInfo?
    ) -> String? {
        var parts: [String] = []
        if let record, let glyph {
            var lineText = glyph.accessibilityLabel
            if let condition = record.condition?.trimmingCharacters(in: .whitespacesAndNewlines),
               !condition.isEmpty {
                lineText += " (when \(condition))"
            }
            if let op = record.hitCountOperator, let value = record.hitCountValue {
                lineText += " (hit count \(op.displayName) \(value))"
            }
            if let msg = record.verificationMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !msg.isEmpty {
                lineText += " — \(msg)"
            }
            parts.append(lineText)
        }
        switch highlight {
        case .exceptionThrown:
            if let ex = activeException {
                parts.append("Exception thrown: \(ex.exceptionType)")
            } else {
                parts.append("Exception thrown on this line")
            }
        case .nextStatement:
            parts.append("Next statement to execute")
        case .callerFrame:
            parts.append("Selected caller stack frame")
        case .none:
            break
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

// MARK: - AppKit NSBezierPath Drawing Helpers

/// AppKit drawing primitives for `NativeDocumentEditor` gutter ruler and text
/// background decoration without shifting source line numbers.
public enum DebugGutterAppKitDrawing {
    /// Draws a line highlight wash and leading accent bar in `rect`.
    public static func drawLineHighlight(_ kind: DebugLineHighlightKind, in rect: NSRect) {
        guard kind != .none, rect.width > 0, rect.height > 0 else { return }
        switch kind {
        case .none:
            return
        case .nextStatement:
            DebugOverlayPalette.nextStatementLineWash.dynamicNSColor.setFill()
            NSBezierPath(rect: rect).fill()
            MinkPalette.pausedEdge.dynamicNSColor.setFill()
            NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: 2.5, height: rect.height)).fill()
        case .callerFrame:
            DebugOverlayPalette.callerFrameLineWash.dynamicNSColor.setFill()
            NSBezierPath(rect: rect).fill()
            DebugOverlayPalette.callerFrameLineEdge.dynamicNSColor.setFill()
            NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: 2.5, height: rect.height)).fill()
        case .exceptionThrown:
            DebugOverlayPalette.exceptionLineWash.dynamicNSColor.setFill()
            NSBezierPath(rect: rect).fill()
            DebugOverlayPalette.exceptionLineEdge.dynamicNSColor.setFill()
            NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height)).fill()
        }
    }

    /// Draws any of the 10 breakpoint glyph states into `rect`.
    public static func drawBreakpointGlyph(
        _ kind: DebugGutterGlyphKind,
        in rect: NSRect,
        isConditional: Bool = false
    ) {
        let side = min(rect.width, rect.height)
        guard side > 2 else { return }
        let circleRect = NSRect(
            x: rect.midX - side / 2,
            y: rect.midY - side / 2,
            width: side,
            height: side
        )
        let fillColor = MinkPalette.breakpointFill.dynamicNSColor
        let strokeColor = MinkPalette.breakpointStroke.dynamicNSColor
        let innerMark = MinkPalette.canvas.dynamicNSColor
        let showsPlus = isConditional || kind.isConditional

        switch kind {
        case .verified, .conditionalVerified:
            fillColor.setFill()
            NSBezierPath(ovalIn: circleRect).fill()
            strokeColor.setStroke()
            let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
            if showsPlus { drawPlusMark(in: circleRect, color: innerMark) }

        case .pending, .conditionalPending:
            fillColor.withAlphaComponent(0.22).setFill()
            NSBezierPath(ovalIn: circleRect).fill()
            strokeColor.setStroke()
            let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.5
            ring.stroke()
            if showsPlus { drawPlusMark(in: circleRect, color: strokeColor) }

        case .disabled, .conditionalDisabled:
            strokeColor.setStroke()
            let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.5
            ring.stroke()
            if showsPlus { drawPlusMark(in: circleRect, color: strokeColor) }

        case .warning:
            strokeColor.setStroke()
            let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.5
            ring.stroke()
            if showsPlus { drawPlusMark(in: circleRect, color: strokeColor) }
            drawWarningBadge(in: circleRect, isRejected: false)

        case .rejected:
            strokeColor.setStroke()
            let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.5
            ring.stroke()
            if showsPlus { drawPlusMark(in: circleRect, color: strokeColor) }
            drawWarningBadge(in: circleRect, isRejected: true)

        case .relocatedSource:
            DebugOverlayPalette.relocatedAccent.dynamicNSColor.withAlphaComponent(0.75).setStroke()
            let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: 1.25, dy: 1.25))
            ring.lineWidth = 1.25
            let pattern: [CGFloat] = [2.2, 1.8]
            ring.setLineDash(pattern, count: pattern.count, phase: 0)
            ring.stroke()
            if showsPlus { drawPlusMark(in: circleRect, color: strokeColor) }

        case .relocatedTarget:
            fillColor.setFill()
            NSBezierPath(ovalIn: circleRect).fill()
            let inner = circleRect.insetBy(dx: side * 0.30, dy: side * 0.30)
            innerMark.setFill()
            NSBezierPath(ovalIn: inner).fill()
        }
    }

    /// Draws the Visual Studio yellow next-statement right-pointing arrow.
    public static func drawNextStatementArrow(in rect: NSRect) {
        let path = nextStatementArrowPath(in: rect)
        DebugOverlayPalette.nextStatementArrowFill.dynamicNSColor.setFill()
        path.fill()
        DebugOverlayPalette.nextStatementArrowStroke.dynamicNSColor.setStroke()
        path.lineWidth = 1.1
        path.lineJoinStyle = .round
        path.stroke()
    }

    /// Draws the Visual Studio curved green caller-frame arrow.
    public static func drawCallerFrameArrow(in rect: NSRect) {
        let path = callerFrameArrowPath(in: rect)
        DebugOverlayPalette.callerFrameArrowFill.dynamicNSColor.setFill()
        path.fill()
        DebugOverlayPalette.callerFrameArrowStroke.dynamicNSColor.setStroke()
        path.lineWidth = 1.0
        path.lineJoinStyle = .round
        path.stroke()
    }

    /// Draws a rose/red exception lightning badge inside `rect`.
    public static func drawExceptionBadge(in rect: NSRect) {
        let side = min(rect.width, rect.height)
        guard side > 2 else { return }
        let badgeRect = NSRect(
            x: rect.midX - side / 2,
            y: rect.midY - side / 2,
            width: side,
            height: side
        )
        DebugOverlayPalette.exceptionBadgeFill.dynamicNSColor.setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: side * 0.25, yRadius: side * 0.25).fill()

        let bolt = NSBezierPath()
        bolt.move(to: NSPoint(x: badgeRect.minX + side * 0.56, y: badgeRect.minY + side * 0.14))
        bolt.line(to: NSPoint(x: badgeRect.minX + side * 0.26, y: badgeRect.minY + side * 0.54))
        bolt.line(to: NSPoint(x: badgeRect.minX + side * 0.50, y: badgeRect.minY + side * 0.54))
        bolt.line(to: NSPoint(x: badgeRect.minX + side * 0.42, y: badgeRect.minY + side * 0.86))
        bolt.line(to: NSPoint(x: badgeRect.minX + side * 0.74, y: badgeRect.minY + side * 0.44))
        bolt.line(to: NSPoint(x: badgeRect.minX + side * 0.50, y: badgeRect.minY + side * 0.44))
        bolt.close()
        NSColor.white.setFill()
        bolt.fill()
    }

    /// Draws the hovered inline green Run to Click play glyph (`#822`).
    public static func drawRunToClickGlyph(in rect: NSRect, isHovered: Bool = false) {
        let side = min(rect.width, rect.height)
        guard side > 2 else { return }
        let target = NSRect(
            x: rect.midX - side / 2,
            y: rect.midY - side / 2,
            width: side,
            height: side
        )
        if isHovered {
            DebugOverlayPalette.runToClickHoverBg.dynamicNSColor.setFill()
            NSBezierPath(roundedRect: target, xRadius: 3, yRadius: 3).fill()
        }
        let play = NSBezierPath()
        play.move(to: NSPoint(x: target.minX + side * 0.28, y: target.minY + side * 0.20))
        play.line(to: NSPoint(x: target.minX + side * 0.82, y: target.midY))
        play.line(to: NSPoint(x: target.minX + side * 0.28, y: target.minY + side * 0.80))
        play.close()
        DebugOverlayPalette.runToClickFill.dynamicNSColor.setFill()
        play.fill()
    }

    // MARK: Private AppKit geometry helpers

    private static func drawPlusMark(in circleRect: NSRect, color: NSColor) {
        let arm = circleRect.width * 0.24
        let path = NSBezierPath()
        path.move(to: NSPoint(x: circleRect.midX - arm, y: circleRect.midY))
        path.line(to: NSPoint(x: circleRect.midX + arm, y: circleRect.midY))
        path.move(to: NSPoint(x: circleRect.midX, y: circleRect.midY - arm))
        path.line(to: NSPoint(x: circleRect.midX, y: circleRect.midY + arm))
        color.setStroke()
        path.lineWidth = max(1.25, circleRect.width * 0.13)
        path.lineCapStyle = .round
        path.stroke()
    }

    private static func drawWarningBadge(in circleRect: NSRect, isRejected: Bool) {
        let badgeSize = circleRect.width * 0.56
        let badgeRect = NSRect(
            x: circleRect.maxX - badgeSize * 0.78,
            y: circleRect.maxY - badgeSize * 0.78,
            width: badgeSize,
            height: badgeSize
        )
        let tri = NSBezierPath()
        tri.move(to: NSPoint(x: badgeRect.midX, y: badgeRect.minY))
        tri.line(to: NSPoint(x: badgeRect.maxX, y: badgeRect.maxY))
        tri.line(to: NSPoint(x: badgeRect.minX, y: badgeRect.maxY))
        tri.close()

        let fill = isRejected
            ? MinkPalette.breakpointFill.dynamicNSColor
            : DebugOverlayPalette.warningBadgeFill.dynamicNSColor
        fill.setFill()
        tri.fill()

        let ink = isRejected ? MinkPalette.canvas.dynamicNSColor : DebugOverlayPalette.warningBadgeInk.dynamicNSColor
        let mark = NSBezierPath()
        mark.move(to: NSPoint(x: badgeRect.midX, y: badgeRect.minY + badgeSize * 0.34))
        mark.line(to: NSPoint(x: badgeRect.midX, y: badgeRect.minY + badgeSize * 0.64))
        ink.setStroke()
        mark.lineWidth = max(1, badgeSize * 0.16)
        mark.lineCapStyle = .round
        mark.stroke()
    }

    private static func nextStatementArrowPath(in rect: NSRect) -> NSBezierPath {
        let side = min(rect.width, rect.height)
        let r = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: r.minX + side * 0.08, y: r.minY + side * 0.30))
        path.line(to: NSPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.30))
        path.line(to: NSPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.12))
        path.line(to: NSPoint(x: r.minX + side * 0.94, y: r.midY))
        path.line(to: NSPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.88))
        path.line(to: NSPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.70))
        path.line(to: NSPoint(x: r.minX + side * 0.08, y: r.minY + side * 0.70))
        path.close()
        return path
    }

    private static func callerFrameArrowPath(in rect: NSRect) -> NSBezierPath {
        let side = min(rect.width, rect.height)
        let r = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: r.minX + side * 0.14, y: r.minY + side * 0.78))
        path.curve(
            to: NSPoint(x: r.minX + side * 0.54, y: r.minY + side * 0.34),
            controlPoint1: NSPoint(x: r.minX + side * 0.14, y: r.minY + side * 0.42),
            controlPoint2: NSPoint(x: r.minX + side * 0.30, y: r.minY + side * 0.34)
        )
        path.line(to: NSPoint(x: r.minX + side * 0.54, y: r.minY + side * 0.16))
        path.line(to: NSPoint(x: r.minX + side * 0.92, y: r.minY + side * 0.46))
        path.line(to: NSPoint(x: r.minX + side * 0.54, y: r.minY + side * 0.76))
        path.line(to: NSPoint(x: r.minX + side * 0.54, y: r.minY + side * 0.58))
        path.curve(
            to: NSPoint(x: r.minX + side * 0.32, y: r.minY + side * 0.78),
            controlPoint1: NSPoint(x: r.minX + side * 0.38, y: r.minY + side * 0.58),
            controlPoint2: NSPoint(x: r.minX + side * 0.32, y: r.minY + side * 0.66)
        )
        path.close()
        return path
    }
}

// MARK: - SwiftUI Shapes & Gutter Views

/// Visual Studio yellow next-statement right-pointing arrow shape.
public struct DebugNextStatementArrowShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let r = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        var path = Path()
        path.move(to: CGPoint(x: r.minX + side * 0.08, y: r.minY + side * 0.30))
        path.addLine(to: CGPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.30))
        path.addLine(to: CGPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.12))
        path.addLine(to: CGPoint(x: r.minX + side * 0.94, y: r.midY))
        path.addLine(to: CGPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.88))
        path.addLine(to: CGPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.70))
        path.addLine(to: CGPoint(x: r.minX + side * 0.08, y: r.minY + side * 0.70))
        path.closeSubpath()
        return path
    }
}

/// Visual Studio curved green caller-frame arrow shape.
public struct DebugCallerFrameArrowShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let r = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        var path = Path()
        path.move(to: CGPoint(x: r.minX + side * 0.14, y: r.minY + side * 0.78))
        path.addCurve(
            to: CGPoint(x: r.minX + side * 0.54, y: r.minY + side * 0.34),
            control1: CGPoint(x: r.minX + side * 0.14, y: r.minY + side * 0.42),
            control2: CGPoint(x: r.minX + side * 0.30, y: r.minY + side * 0.34)
        )
        path.addLine(to: CGPoint(x: r.minX + side * 0.54, y: r.minY + side * 0.16))
        path.addLine(to: CGPoint(x: r.minX + side * 0.92, y: r.minY + side * 0.46))
        path.addLine(to: CGPoint(x: r.minX + side * 0.54, y: r.minY + side * 0.76))
        path.addLine(to: CGPoint(x: r.minX + side * 0.54, y: r.minY + side * 0.58))
        path.addCurve(
            to: CGPoint(x: r.minX + side * 0.32, y: r.minY + side * 0.78),
            control1: CGPoint(x: r.minX + side * 0.38, y: r.minY + side * 0.58),
            control2: CGPoint(x: r.minX + side * 0.32, y: r.minY + side * 0.66)
        )
        path.closeSubpath()
        return path
    }
}

/// Lightning bolt icon shape for inline exception badges.
public struct DebugExceptionBoltShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let r = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        var path = Path()
        path.move(to: CGPoint(x: r.minX + side * 0.56, y: r.minY + side * 0.12))
        path.addLine(to: CGPoint(x: r.minX + side * 0.24, y: r.minY + side * 0.54))
        path.addLine(to: CGPoint(x: r.minX + side * 0.48, y: r.minY + side * 0.54))
        path.addLine(to: CGPoint(x: r.minX + side * 0.40, y: r.minY + side * 0.88))
        path.addLine(to: CGPoint(x: r.minX + side * 0.76, y: r.minY + side * 0.44))
        path.addLine(to: CGPoint(x: r.minX + side * 0.52, y: r.minY + side * 0.44))
        path.closeSubpath()
        return path
    }
}

/// Single SwiftUI glyph view shared by the gutter overlays, Breakpoints window and peek (#867).
@MainActor
public struct DebugBreakpointGlyphView: View {
    public let kind: DebugGutterGlyphKind
    public let isConditional: Bool
    public let isSessionActive: Bool
    public let size: CGFloat

    public init(
        kind: DebugGutterGlyphKind,
        isConditional: Bool = false,
        isSessionActive: Bool = true,
        size: CGFloat = 12
    ) {
        self.kind = kind
        self.isConditional = isConditional
        self.isSessionActive = isSessionActive
        self.size = size
    }

    private var effectiveKind: DebugGutterGlyphKind {
        guard !isSessionActive else { return kind }
        switch kind {
        case .pending: return isConditional || kind.isConditional ? .conditionalVerified : .verified
        case .conditionalPending: return .conditionalVerified
        default: return kind
        }
    }

    private var showsPlus: Bool {
        isConditional || kind.isConditional
    }

    private var innerMarkColor: Color { MinkPalette.canvas.color }

    public var body: some View {
        let resolved = effectiveKind
        ZStack {
            switch resolved {
            case .verified, .conditionalVerified:
                Circle()
                    .fill(MinkPalette.breakpointFill.color)
                    .overlay(Circle().strokeBorder(MinkPalette.breakpointStroke.color, lineWidth: 1))
                if showsPlus { plusOverlay(color: innerMarkColor) }

            case .pending, .conditionalPending:
                Circle()
                    .fill(MinkPalette.breakpointFill.color.opacity(0.22))
                    .overlay(Circle().strokeBorder(MinkPalette.breakpointStroke.color, lineWidth: 1.5))
                if showsPlus { plusOverlay(color: MinkPalette.breakpointStroke.color) }

            case .disabled, .conditionalDisabled:
                Circle()
                    .strokeBorder(MinkPalette.breakpointStroke.color, lineWidth: 1.5)
                if showsPlus { plusOverlay(color: MinkPalette.breakpointStroke.color) }

            case .warning:
                Circle()
                    .strokeBorder(MinkPalette.breakpointStroke.color, lineWidth: 1.5)
                if showsPlus { plusOverlay(color: MinkPalette.breakpointStroke.color) }
                warningTriangle(isRejected: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)

            case .rejected:
                Circle()
                    .strokeBorder(MinkPalette.breakpointStroke.color, lineWidth: 1.5)
                if showsPlus { plusOverlay(color: MinkPalette.breakpointStroke.color) }
                warningTriangle(isRejected: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)

            case .relocatedSource:
                Circle()
                    .strokeBorder(
                        DebugOverlayPalette.relocatedAccent.color.opacity(0.8),
                        style: StrokeStyle(lineWidth: 1.25, dash: [2.2, 1.8])
                    )
                if showsPlus { plusOverlay(color: MinkPalette.breakpointStroke.color) }

            case .relocatedTarget:
                Circle()
                    .fill(MinkPalette.breakpointFill.color)
                    .overlay(
                        Circle()
                            .fill(innerMarkColor)
                            .frame(width: size * 0.4, height: size * 0.4)
                    )
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(resolved.accessibilityLabel)
        .accessibilityIdentifier("debug.gutter.bp.\(resolved.rawValue)")
    }

    private func plusOverlay(color: Color) -> some View {
        ZStack {
            Capsule()
                .fill(color)
                .frame(width: size * 0.48, height: max(1.25, size * 0.14))
            Capsule()
                .fill(color)
                .frame(width: max(1.25, size * 0.14), height: size * 0.48)
        }
    }

    private func warningTriangle(isRejected: Bool) -> some View {
        ZStack {
            Triangle()
                .fill(isRejected ? MinkPalette.breakpointFill.color : DebugOverlayPalette.warningBadgeFill.color)
                .frame(width: size * 0.6, height: size * 0.56)
            Text(isRejected ? "×" : "!")
                .font(.system(size: max(6, size * 0.4), weight: .bold))
                .foregroundStyle(isRejected ? innerMarkColor : DebugOverlayPalette.warningBadgeInk.color)
        }
        .offset(x: size * 0.12, y: size * 0.12)
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Inline green play glyph shown on hover while paused (`#822`).
@MainActor
public struct DebugRunToClickGlyphView: View {
    public let line: UInt32
    public let onRunToClick: () -> Void

    @State private var isHovered = false

    public init(line: UInt32, onRunToClick: @escaping () -> Void) {
        self.line = line
        self.onRunToClick = onRunToClick
    }

    public var body: some View {
        Button(action: onRunToClick) {
            MinkIcon(
                .play,
                size: 11,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: DebugOverlayPalette.runToClickFill.color
            )
            .frame(width: 18, height: 18)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isHovered ? DebugOverlayPalette.runToClickHoverBg.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Run execution to line \(line)")
        .accessibilityLabel("Run execution to line \(line)")
        .accessibilityIdentifier("debug.gutter.runToClick")
    }
}

/// Compact floating hover control bar beside a gutter breakpoint (`#118`):
/// Settings gear (opens inline peek) and Disable/Enable toggle.
@MainActor
public struct DebugGutterHoverBarView: View {
    public let record: SessionBreakpoint
    public let onOpenSettings: () -> Void
    public let onToggleEnabled: () -> Void

    @State private var hoveredButton: String?

    public init(
        record: SessionBreakpoint,
        onOpenSettings: @escaping () -> Void,
        onToggleEnabled: @escaping () -> Void
    ) {
        self.record = record
        self.onOpenSettings = onOpenSettings
        self.onToggleEnabled = onToggleEnabled
    }

    public var body: some View {
        HStack(spacing: 2) {
            Button(action: onOpenSettings) {
                MinkIcon(
                    .settings,
                    size: 12,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.popoverTextPrimary.color
                )
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(hoveredButton == "settings" ? MinkPalette.hoverHighlightFill.color : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveredButton = $0 ? "settings" : nil }
            .help("Breakpoint Settings…")
            .accessibilityLabel("Breakpoint Settings")
            .accessibilityIdentifier("debug.gutter.hoverBar.settings")

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 1, height: 12)
                .accessibilityHidden(true)

            Button(action: onToggleEnabled) {
                MinkIcon(
                    record.enabled ? .circleMinus : .circleCheck,
                    size: 12,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: record.enabled ? MinkPalette.sub.color : MinkPalette.pass.color
                )
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(hoveredButton == "toggle" ? MinkPalette.hoverHighlightFill.color : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveredButton = $0 ? "toggle" : nil }
            .help(record.enabled ? "Disable Breakpoint" : "Enable Breakpoint")
            .accessibilityLabel(record.enabled ? "Disable Breakpoint" : "Enable Breakpoint")
            .accessibilityIdentifier("debug.gutter.hoverBar.toggle")
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.gutter.hoverBar")
    }
}

// MARK: - Inline Variable Values Resolver (Visual Studio 2022+, Zero Extra DAP Calls)

public struct DebugInlineValueItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let displayValue: String
    public let fullValue: String
    public let typeName: String
    public let changed: Bool

    public init(
        id: String,
        name: String,
        displayValue: String,
        fullValue: String,
        typeName: String,
        changed: Bool
    ) {
        self.id = id
        self.name = name
        self.displayValue = displayValue
        self.fullValue = fullValue
        self.typeName = typeName
        self.changed = changed
    }
}

public struct DebugInlineLineAnnotation: Sendable, Equatable {
    public let line: UInt32
    public let items: [DebugInlineValueItem]
    public let formattedText: String
    public let hasChangedValue: Bool

    public init(line: UInt32, items: [DebugInlineValueItem], formattedText: String, hasChangedValue: Bool) {
        self.line = line
        self.items = items
        self.formattedText = formattedText
        self.hasChangedValue = hasChangedValue
    }
}

public enum DebugInlineValuesResolver {
    /// Extracts subtle end-of-line variable value annotations for lines
    /// `max(1, pausedLine - maxLinesAbove)...pausedLine` using already-fetched
    /// `locals` and `autos` with zero additional DAP traffic.
    public static func resolve(
        sourceText: String,
        lineStarts: [Int]? = nil,
        pausedLine: UInt32,
        locals: [DebugVariableNode],
        autos: [DebugVariableNode],
        maxLinesAbove: Int = 20,
        maxItemsPerLine: Int = 3,
        maxCharsPerLine: Int = 56
    ) -> [UInt32: DebugInlineLineAnnotation] {
        guard pausedLine > 0, !sourceText.isEmpty, (!locals.isEmpty || !autos.isEmpty) else {
            return [:]
        }
        var byName: [String: DebugVariableNode] = [:]
        for node in locals + autos {
            let name = node.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  !name.hasPrefix("$"),
                  !name.hasPrefix("<"),
                  !name.contains("."),
                  node.errorMessage == nil,
                  !node.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            if byName[name] == nil || node.changed {
                byName[name] = node
            }
        }
        guard !byName.isEmpty else { return [:] }

        // CRLF is one break here, and only the lines near the pause are read.
        let text = sourceText as NSString
        let starts = lineStarts ?? DocumentEditorText.lineStarts(in: text)
        let startLine = max(1, Int(pausedLine) - max(0, maxLinesAbove))
        let endLine = min(Int(pausedLine), starts.count)
        guard startLine <= endLine else { return [:] }

        var result: [UInt32: DebugInlineLineAnnotation] = [:]
        for lineNumber in startLine...endLine {
            let start = min(starts[lineNumber - 1], text.length)
            let next = lineNumber < starts.count ? min(starts[lineNumber], text.length) : text.length
            let rawLine = text.substring(with: NSRange(location: start, length: max(0, next - start)))
                .trimmingCharacters(in: .newlines)
            let stripped = stripCommentsAndLiterals(from: rawLine)
            let identifiers = extractIdentifiers(from: stripped)
            var seen = Set<String>()
            var items: [DebugInlineValueItem] = []
            var totalChars = 0

            for ident in identifiers {
                guard seen.insert(ident).inserted,
                      let node = byName[ident] else {
                    continue
                }
                let concise = DebugValueFormatting.conciseDisplayValue(node.value, typeName: node.typeName)
                let clipped = concise.count > 24 ? String(concise.prefix(23)) + "…" : concise
                let segment = "\(ident): \(clipped)"
                let projected = totalChars + (items.isEmpty ? 0 : 3) + segment.count
                if !items.isEmpty && projected > maxCharsPerLine {
                    break
                }
                items.append(
                    DebugInlineValueItem(
                        id: "\(lineNumber):\(ident)",
                        name: ident,
                        displayValue: clipped,
                        fullValue: node.value,
                        typeName: node.typeName,
                        changed: node.changed
                    )
                )
                totalChars = projected
                if items.count >= maxItemsPerLine {
                    break
                }
            }

            if !items.isEmpty {
                let formatted = items.map { "\($0.name): \($0.displayValue)" }.joined(separator: "  ·  ")
                result[UInt32(lineNumber)] = DebugInlineLineAnnotation(
                    line: UInt32(lineNumber),
                    items: items,
                    formattedText: formatted,
                    hasChangedValue: items.contains(where: \.changed)
                )
            }
        }
        return result
    }

    private static func stripCommentsAndLiterals(from line: String) -> String {
        let chars = Array(line)
        var out = String()
        out.reserveCapacity(chars.count)
        var i = 0
        var inDouble = false
        var inSingle = false
        while i < chars.count {
            let ch = chars[i]
            if !inDouble && !inSingle && ch == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                break
            }
            if !inSingle && ch == "\"" {
                inDouble.toggle()
                out.append(" ")
                i += 1
                continue
            }
            if !inDouble && ch == "'" {
                inSingle.toggle()
                out.append(" ")
                i += 1
                continue
            }
            if inDouble || inSingle {
                if ch == "\\" && i + 1 < chars.count {
                    i += 2
                    continue
                }
                out.append(" ")
                i += 1
                continue
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    private static func extractIdentifiers(from line: String) -> [String] {
        var result: [String] = []
        var current = ""
        for scalar in line.unicodeScalars {
            let v = scalar.value
            let isStart = (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95
            let isCont = isStart || (v >= 48 && v <= 57)
            if current.isEmpty {
                if isStart { current.unicodeScalars.append(scalar) }
            } else if isCont {
                current.unicodeScalars.append(scalar)
            } else {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}

/// Remembers inline values until the text, paused line or variables change (#859).
@MainActor
public final class DebugInlineValuesCache {
    public struct Key: Equatable {
        let textRevision: Int
        let filePath: String
        let pausedLine: UInt32
        let locals: [DebugVariableNode]
        let autos: [DebugVariableNode]
    }

    private var key: Key?
    private var value: [UInt32: DebugInlineLineAnnotation] = [:]
    public private(set) var resolveCount = 0

    public init() {}

    func annotations(
        for key: Key, resolve: () -> [UInt32: DebugInlineLineAnnotation]
    ) -> [UInt32: DebugInlineLineAnnotation] {
        if key == self.key { return value }
        self.key = key
        value = resolve()
        resolveCount += 1
        return value
    }
}
