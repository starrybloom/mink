import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// A caret position in a source document using 1-based line and column
/// coordinates (`#789`).
public struct EditorCaret: Equatable, Hashable, Sendable {
    public var line: Int
    public var column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }
}

/// An anchor/head selection in reading order. A collapsed selection is a caret.
public struct EditorSelection: Equatable, Sendable {
    public var anchor: EditorCaret
    public var head: EditorCaret

    public init(anchor: EditorCaret, head: EditorCaret) {
        self.anchor = anchor
        self.head = head
    }

    public init(caret: EditorCaret) {
        self.anchor = caret
        self.head = caret
    }

    public var isCollapsed: Bool { anchor == head }

    /// Start (lower) and end (upper) positions in document reading order.
    public var normalized: (start: EditorCaret, end: EditorCaret) {
        if anchor.line != head.line {
            return anchor.line < head.line ? (anchor, head) : (head, anchor)
        }
        return anchor.column <= head.column ? (anchor, head) : (head, anchor)
    }
}

/// Per-document presentation state owned by the live code editor: selection,
/// caret, and vertical/horizontal scroll offset (`#789`).
public struct EditorDocumentState: Equatable, Sendable {
    public var selection: EditorSelection
    public var scrollOffset: CGPoint

    public init(selection: EditorSelection, scrollOffset: CGPoint = .zero) {
        self.selection = selection
        self.scrollOffset = scrollOffset
    }

    public init(document: WorkbenchDocument) {
        self.init(
            selection: EditorSelection(
                caret: EditorCaret(
                    line: max(1, document.cursorLine),
                    column: max(1, document.cursorColumn)
                )
            ),
            scrollOffset: CGPoint(x: 0, y: max(0, document.scrollOffset))
        )
    }

    public var caret: EditorCaret { selection.head }
}

/// Keyed store of per-document editor presentation state. Entries survive
/// document switches inside the live editor and are seeded from the document
/// model the first time a document is shown (`#789`).
public struct EditorDocumentStateStore: Equatable, Sendable {
    private var states: [String: EditorDocumentState] = [:]

    public init() {}

    /// Returns the stored state for `document`, seeding it from the document's
    /// cursor and scroll offset when no state exists yet.
    @discardableResult
    public mutating func register(_ document: WorkbenchDocument) -> EditorDocumentState {
        if let existing = states[document.id] {
            return existing
        }
        let seeded = EditorDocumentState(document: document)
        states[document.id] = seeded
        return seeded
    }

    public func state(for documentId: String) -> EditorDocumentState? {
        states[documentId]
    }

    public mutating func save(_ state: EditorDocumentState, for documentId: String) {
        states[documentId] = state
    }

    public mutating func removeState(for documentId: String) {
        states.removeValue(forKey: documentId)
    }

    /// Drops state for documents that are no longer open so a removed
    /// document cannot reappear from stale presentation state.
    public mutating func prune(keeping documentIds: Set<String>) {
        states = states.filter { documentIds.contains($0.key) }
    }

    public var documentIds: Set<String> { Set(states.keys) }
}

/// Pure viewport geometry for culling, scroll restoration, resize clamping,
/// and pointer hit testing in the live source editor.
public enum EditorViewportGeometry {
    // Reuse a strip during short scrolls without allocating a surface for the entire line.
    static func canvasRange(textWidth: CGFloat, scrollX: CGFloat, viewportWidth: CGFloat) -> Range<CGFloat> {
        let tile: CGFloat = 256
        let left = min(textWidth, max(0, floor(scrollX / tile) * tile))
        let width = (ceil(max(0, viewportWidth) / tile) + 1) * tile
        return left..<min(textWidth, left + width)
    }

    /// Line indices whose vertical extent intersects the scrolled viewport,
    /// using binary search over monotonically increasing line tops (`#789`).
    public static func visibleLineIndices(
        lineTops: [CGFloat],
        lineHeight: CGFloat,
        scrollY: CGFloat,
        viewportHeight: CGFloat,
        overscan: CGFloat = 0
    ) -> Range<Int> {
        guard !lineTops.isEmpty, viewportHeight > 0, lineHeight >= 0 else {
            return 0..<0
        }
        let visibleTop = scrollY - overscan
        let visibleBottom = scrollY + viewportHeight + overscan
        let lowerBound = visibleTop - lineHeight

        var low = 0
        var high = lineTops.count
        while low < high {
            let mid = low + (high - low) / 2
            if lineTops[mid] < lowerBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let start = low

        var upperLow = start
        var upperHigh = lineTops.count
        while upperLow < upperHigh {
            let mid = upperLow + (upperHigh - upperLow) / 2
            if lineTops[mid] <= visibleBottom {
                upperLow = mid + 1
            } else {
                upperHigh = mid
            }
        }
        return start..<upperLow
    }

    /// Clamps a proposed content offset to the scrollable range.
    public static func clampedScrollOffset(
        _ offset: CGPoint,
        contentSize: CGSize,
        viewportSize: CGSize
    ) -> CGPoint {
        let maxX = max(0, contentSize.width - viewportSize.width)
        let maxY = max(0, contentSize.height - viewportSize.height)
        return CGPoint(
            x: min(max(0, offset.x), maxX),
            y: min(max(0, offset.y), maxY)
        )
    }

    /// Clamps the scroll offset after a layout change and, when a caret rect
    /// is supplied, scrolls just enough to keep it inside the viewport with a
    /// small margin. Used when a neighboring panel resizes (`#789`).
    public static func adjustedScrollOffset(
        current: CGPoint,
        viewportSize: CGSize,
        contentSize: CGSize,
        caretRect: CGRect? = nil,
        margin: CGFloat = 8
    ) -> CGPoint {
        var offset = clampedScrollOffset(current, contentSize: contentSize, viewportSize: viewportSize)
        guard let caretRect,
              viewportSize.width > 0,
              viewportSize.height > 0,
              caretRect.minX.isFinite, caretRect.minY.isFinite,
              caretRect.maxX.isFinite, caretRect.maxY.isFinite
        else {
            return offset
        }
        let effectiveMargin = min(
            max(0, margin),
            min(viewportSize.width, viewportSize.height) / 4
        )
        let visible = CGRect(origin: offset, size: viewportSize)
            .insetBy(dx: effectiveMargin, dy: effectiveMargin)

        if caretRect.maxX > visible.maxX {
            offset.x = caretRect.maxX - viewportSize.width + effectiveMargin
        } else if caretRect.minX < visible.minX {
            offset.x = caretRect.minX - effectiveMargin
        }

        if caretRect.maxY > visible.maxY {
            offset.y = caretRect.maxY - viewportSize.height + effectiveMargin
        } else if caretRect.minY < visible.minY {
            offset.y = caretRect.minY - effectiveMargin
        }

        return clampedScrollOffset(offset, contentSize: contentSize, viewportSize: viewportSize)
    }

    /// Caret rectangle in document content coordinates.
    public static func caretRect(
        lineTop: CGFloat,
        column: Int,
        codeLeading: CGFloat,
        characterAdvance: CGFloat,
        caretHeight: CGFloat = 18
    ) -> CGRect {
        let resolvedColumn = max(1, column)
        let x = codeLeading
            + CGFloat(resolvedColumn - 1) * characterAdvance
            - (resolvedColumn <= 1 ? 1 : 0)
        return CGRect(x: x, y: lineTop, width: 2, height: caretHeight)
    }

    /// Maps a pointer location in content coordinates to the nearest caret
    /// position, clamping the column to the clicked line's length.
    public static func hitTestCaret(
        at point: CGPoint,
        lineNumbers: [Int],
        lineTops: [CGFloat],
        lineLengths: [Int],
        lineHeight: CGFloat,
        codeLeading: CGFloat,
        characterAdvance: CGFloat
    ) -> EditorCaret? {
        guard !lineNumbers.isEmpty,
              lineNumbers.count == lineTops.count,
              lineNumbers.count == lineLengths.count
        else {
            return nil
        }

        let lineIndex: Int
        if point.y < lineTops[0] {
            lineIndex = 0
        } else {
            var low = 0
            var high = lineTops.count
            while low < high {
                let mid = low + (high - low) / 2
                if lineTops[mid] <= point.y {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            lineIndex = max(0, low - 1)
        }

        let lineLength = max(0, lineLengths[lineIndex])
        let rawColumn = characterAdvance > 0
            ? (point.x - codeLeading) / characterAdvance
            : 0
        let columnIndex = min(max(Int(rawColumn.rounded()), 0), lineLength)
        return EditorCaret(line: lineNumbers[lineIndex], column: columnIndex + 1)
    }
}

/// Invisible AppKit probe placed inside the SwiftUI scroll content. It finds
/// the enclosing `NSScrollView`, reports scroll offsets back to SwiftUI state,
/// and applies programmatic scroll offsets when a document is restored or the
/// viewport resizes (`#789`).
@MainActor
struct EditorScrollViewportProbe: NSViewRepresentable {
    let targetOffset: CGPoint
    let requestToken: Int
    let contentSize: CGSize
    let viewportSize: CGSize
    let onScroll: (CGPoint) -> Void

    func makeNSView(context: Context) -> EditorScrollProbeView {
        let view = EditorScrollProbeView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: EditorScrollProbeView, context: Context) {
        nsView.onScroll = onScroll
        nsView.apply(
            targetOffset: targetOffset,
            token: requestToken,
            contentSize: contentSize,
            viewportSize: viewportSize
        )
    }
}

@MainActor
final class EditorScrollProbeView: NSView {
    var onScroll: ((CGPoint) -> Void)?

    private weak var observedClipView: NSClipView?
    private var lastAppliedToken: Int?
    private var pendingScroll: (target: CGPoint, contentSize: CGSize, viewportSize: CGSize)?
    private var lastReportedOffset = CGPoint.zero
    private var hasAppliedTarget = false
    private var isApplyingTarget = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attach()
        Task { @MainActor [weak self] in self?.attach() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        attach()
    }

    private func attach() {
        guard let scrollView = enclosingScrollView else { return }
        // The probe drives `clipView.scroll(to:)` with left-to-right origin
        // math; force the scroll view to never mirror in RTL environments.
        scrollView.userInterfaceLayoutDirection = .leftToRight
        let clipView = scrollView.contentView
        guard observedClipView !== clipView else { return }
        if let observedClipView {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.boundsDidChangeNotification,
                object: observedClipView
            )
        }
        observedClipView = clipView
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipBoundsDidChange),
            name: NSView.boundsDidChangeNotification,
            object: clipView
        )
        if pendingScroll != nil {
            Task { @MainActor [weak self] in self?.performPendingScroll() }
        }
    }

    func apply(
        targetOffset: CGPoint,
        token: Int,
        contentSize: CGSize,
        viewportSize: CGSize
    ) {
        attach()
        guard token != lastAppliedToken else { return }
        lastAppliedToken = token
        hasAppliedTarget = false
        pendingScroll = (targetOffset, contentSize, viewportSize)
        Task { @MainActor [weak self] in self?.performPendingScroll() }
    }

    private func performPendingScroll() {
        attach()
        guard let pending = pendingScroll else { return }
        guard let scrollView = enclosingScrollView else {
            lastAppliedToken = nil
            return
        }
        pendingScroll = nil
        let clamped = EditorViewportGeometry.clampedScrollOffset(
            pending.target,
            contentSize: pending.contentSize,
            viewportSize: pending.viewportSize
        )
        let clipView = scrollView.contentView
        let documentView = scrollView.documentView
        let isFlipped = documentView?.isFlipped ?? true
        let point: NSPoint
        if isFlipped {
            point = NSPoint(x: clamped.x, y: clamped.y)
        } else {
            let documentHeight = documentView?.bounds.height ?? pending.contentSize.height
            point = NSPoint(
                x: clamped.x,
                y: max(0, documentHeight - clipView.bounds.height - clamped.y)
            )
        }
        isApplyingTarget = true
        clipView.scroll(to: point)
        scrollView.reflectScrolledClipView(clipView)
        isApplyingTarget = false
        hasAppliedTarget = true
        reportCurrentOffset(force: true)
    }

    @objc private func clipBoundsDidChange() {
        guard hasAppliedTarget, !isApplyingTarget else { return }
        Task { @MainActor [weak self] in
            self?.reportCurrentOffset(force: false)
        }
    }

    private func currentOffset() -> CGPoint? {
        guard let scrollView = enclosingScrollView else { return nil }
        let clipView = scrollView.contentView
        let origin = clipView.bounds.origin
        let documentView = scrollView.documentView
        if documentView?.isFlipped ?? true {
            return CGPoint(x: origin.x, y: origin.y)
        }
        let documentHeight = documentView?.bounds.height ?? 0
        return CGPoint(
            x: origin.x,
            y: max(0, documentHeight - clipView.bounds.height - origin.y)
        )
    }

    private func reportCurrentOffset(force: Bool) {
        guard hasAppliedTarget, let offset = currentOffset() else { return }
        if !force,
           abs(offset.x - lastReportedOffset.x) < 0.5,
           abs(offset.y - lastReportedOffset.y) < 0.5 {
            return
        }
        lastReportedOffset = offset
        onScroll?(offset)
    }
}
