import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// Source editor surface: JetBrains Mono syntax tokens, gutters, CodeLens
/// metadata, inline debugger hints, paused statement wash and context pill.
@MainActor
public struct WorkbenchCodeEditorView: View {
    @Environment(\.alignsTextToScreen) private var alignsText
    public let document: WorkbenchDocument
    private let openDocumentIds: [String]?
    public let showsCaret: Bool
    /// Reports caret moves so the shell can persist per-document selection
    /// state (`#789`). The first argument is the document identifier.
    public let onCaretChange: ((String, Int, Int) -> Void)?
    /// Reports vertical scroll changes for per-document scroll restoration
    /// (`#789`). The first argument is the document identifier.
    public let onScrollChange: ((String, CGFloat) -> Void)?

    public init(
        document: WorkbenchDocument,
        openDocumentIds: [String]? = nil,
        showsCaret: Bool = false,
        onCaretChange: ((String, Int, Int) -> Void)? = nil,
        onScrollChange: ((String, CGFloat) -> Void)? = nil
    ) {
        self.document = document
        self.openDocumentIds = openDocumentIds
        self.showsCaret = showsCaret
        self.onCaretChange = onCaretChange
        self.onScrollChange = onScrollChange
        let initialState = EditorDocumentState(document: document)
        var initialStore = EditorDocumentStateStore()
        initialStore.register(document)
        _documentStateStore = State(initialValue: initialStore)
        _selection = State(initialValue: initialState.selection)
        _liveScrollOffset = State(initialValue: initialState.scrollOffset)
        _scrollTarget = State(initialValue: initialState.scrollOffset)
        _activeDocumentId = State(initialValue: document.id)
        _lastObservedDocumentState = State(initialValue: initialState)
    }

    private static let lineHeight: CGFloat = 20
    private static let codeLensSpacing: CGFloat = 30
    private static let codeLeading: CGFloat = 80
    private static let characterAdvance: CGFloat = 9
    private static let cullingOverscan: CGFloat = 80

    @State private var documentStateStore: EditorDocumentStateStore
    @State private var selection: EditorSelection
    @State private var liveScrollOffset: CGPoint
    @State private var scrollTarget: CGPoint
    @State private var scrollRequestToken: Int = 0
    @State private var activeDocumentId: String?
    @State private var lastObservedDocumentState: EditorDocumentState
    @State private var dragAnchor: EditorCaret?

    // Keep only the active layout. Cursor and scroll updates share the source arrays.
    @State private var layoutCache = LayoutCache()

    @MainActor final class LayoutCache {
        private var current: SourceLayout?

        func layout(for document: WorkbenchDocument) -> SourceLayout {
            if let current, current.lines == document.codeLines, current.lenses == document.codeLensLines {
                return current
            }
            let layout = SourceLayout(document)
            current = layout
            return layout
        }
    }

    final class SourceLayout {
        let lines: [CodeLine]
        let lenses: [CodeLensLine]
        let tops: [Int: CGFloat]
        let numbers: [Int]
        let offsets: [CGFloat]
        let lengths: [Int]
        let longest: Int

        @MainActor init(_ document: WorkbenchDocument) {
            lines = document.codeLines
            lenses = document.codeLensLines
            let positions = WorkbenchCodeEditorView.lineTops(for: document)
            tops = positions
            numbers = lines.map(\.number)
            offsets = numbers.map { positions[$0] ?? 0 }
            lengths = lines.map { $0.tokens.reduce(0) { $0 + $1.characterCount } }
            longest = lengths.max() ?? 0
        }
    }

    public var body: some View {
        let layout = layoutCache.layout(for: document)
        let tops = layout.tops
        let lineNumbers = layout.numbers
        let lineTops = layout.offsets
        let lineLengths = layout.lengths
        let maxLineBottom = (lineTops.last ?? 0) + Self.lineHeight + 11
        let maxCodeEndX = Self.codeLeading + CGFloat(layout.longest) * Self.characterAdvance + 40
        let maxHintEndX = document.inlineDebugHints.reduce(CGFloat.zero) {
            max($0, $1.xOffset + CGFloat($1.text.count) * 8 + 40)
        }
        let textWidth = max(maxCodeEndX, maxHintEndX)

        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let effectiveState: EditorDocumentState = activeDocumentId == document.id
                ? EditorDocumentState(selection: selection, scrollOffset: liveScrollOffset)
                : EditorDocumentState(document: document)
            let effectiveSelection = effectiveState.selection
            let effectiveScroll = effectiveState.scrollOffset
            let pausedPillRight: CGFloat = {
                guard let pausedLine = document.pausedLine else { return 0 }
                let pillX = Self.pausedPillX(for: document, pausedLine: pausedLine, viewportWidth: width)
                return pillX + 230
            }()
            let contentWidth = max(width, max(textWidth, pausedPillRight))
            let contentHeight = max(height, maxLineBottom)
            let showsScrollThumb = !document.codeLines.isEmpty
                && (document.codeLines.count >= 20 || maxLineBottom > height)
            let visibleRange = EditorViewportGeometry.visibleLineIndices(
                lineTops: lineTops,
                lineHeight: Self.lineHeight,
                scrollY: effectiveScroll.y,
                viewportHeight: height,
                overscan: Self.cullingOverscan
            )
            let visibleTop = effectiveScroll.y - Self.cullingOverscan
            let visibleBottom = effectiveScroll.y + height + Self.cullingOverscan
            let visibleLines = document.codeLines[visibleRange]
            let gutterLines = visibleLines.filter {
                $0.isFoldable
                    || $0.number == document.breakpointLine
                    || $0.number == document.pausedLine
            }
            let visibleGuides = document.editorGuides.filter {
                $0.y + $0.height >= visibleTop && $0.y <= visibleBottom
            }
            let visibleLenses = document.codeLensLines.filter { lens in
                guard let anchorTop = tops[lens.anchorAfterLine] else { return false }
                return anchorTop + Self.codeLensSpacing >= visibleTop
                    && anchorTop <= visibleBottom
            }
            let pausedLineIsVisible: Bool = {
                guard let pausedLine = document.pausedLine, let pausedTop = tops[pausedLine] else {
                    return false
                }
                return pausedTop + Self.lineHeight >= visibleTop && pausedTop <= visibleBottom
            }()
            let horizontal = EditorViewportGeometry.canvasRange(
                textWidth: textWidth, scrollX: effectiveScroll.x, viewportWidth: width
            )
            let canvasTop = visibleLines.first.flatMap { tops[$0.number] } ?? 0
            let canvasBottom = (visibleLines.last.flatMap { tops[$0.number] } ?? 0) + Self.lineHeight + 11

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                ScrollView([.vertical, .horizontal], showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        // Indentation guides
                        ForEach(visibleGuides) { guide in
                            Rectangle()
                                .fill(
                                    guide.kind == .scope
                                        ? MinkPalette.indentGuide.color
                                        : MinkPalette.initializerGuide.color
                                )
                                .frame(width: 1, height: guide.height)
                                .offset(x: guide.x, y: guide.y)
                        }

                        // Paused statement wash + execution edge
                        if pausedLineIsVisible,
                           let pausedLine = document.pausedLine,
                           let pausedTop = tops[pausedLine] {
                            pausedWash(width: contentWidth, y: pausedTop)
                        }

                        // Lines (gutter, fold chevrons, breakpoints, tokens, hints)
                        SourceCanvas(
                            lines: visibleLines,
                            originX: horizontal.lowerBound,
                            lineTops: lineTops[visibleRange],
                            lengths: lineLengths[visibleRange],
                            hints: document.inlineDebugHints,
                            pausedLine: document.pausedLine,
                            selection: effectiveSelection,
                            showsCaret: showsCaret,
                            scheme: colorScheme,
                            alignsText: alignsText
                        )
                        .equatable()
                        .frame(width: horizontal.upperBound - horizontal.lowerBound, height: canvasBottom - canvasTop, alignment: .topLeading)
                        .offset(x: horizontal.lowerBound, y: canvasTop)
                        .allowsHitTesting(false)

                        ForEach(gutterLines) { line in
                            let top = tops[line.number] ?? 0
                            foldChevronView(line: line, top: top)
                            breakpointView(line: line, top: top)
                            nextStatementView(line: line, top: top)
                        }

                        // CodeLens rows
                        ForEach(visibleLenses) { lens in
                            codeLensView(lens: lens, tops: tops)
                        }

                        // Paused context pill
                        if pausedLineIsVisible,
                           let pausedLine = document.pausedLine,
                           let pausedTop = tops[pausedLine] {
                            let pillX = Self.pausedPillX(
                                for: document,
                                pausedLine: pausedLine,
                                viewportWidth: width
                            )
                            pausedContextPill(x: pillX, top: pausedTop)
                        }
                    }
                    .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .gesture(
                        editorSelectionGesture(
                            lineNumbers: lineNumbers,
                            lineTops: lineTops,
                            lineLengths: lineLengths
                        )
                    )
                    .background(
                        EditorScrollViewportProbe(
                            targetOffset: scrollTarget,
                            requestToken: scrollRequestToken,
                            contentSize: CGSize(width: contentWidth, height: contentHeight),
                            viewportSize: CGSize(width: width, height: height),
                            onScroll: handleScroll
                        )
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                    )
                }
                .frame(width: width, height: height, alignment: .topLeading)

                // Custom scroll thumb pinned to viewport trailing edge
                if showsScrollThumb {
                    let thumbGeometry = Self.scrollThumbGeometry(
                        viewportHeight: height,
                        contentHeight: maxLineBottom
                    )
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(MinkPalette.scrollThumb.color)
                        .frame(width: 6, height: thumbGeometry.height)
                        .offset(x: max(0, width - 10), y: thumbGeometry.y)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .onChange(of: proxy.size) { oldSize, newSize in
                handleViewportResize(
                    from: oldSize,
                    to: newSize,
                    textWidth: textWidth,
                    maxLineBottom: maxLineBottom,
                    tops: tops
                )
            }
        }
        .onChange(of: openDocumentIds) { _, ids in
            if let ids { documentStateStore.prune(keeping: Set(ids)) }
        }
        .onChange(of: document.id, initial: true) { _, _ in
            activateDocumentIfNeeded()
        }
        .onChange(of: document.cursorLine) { _, _ in
            adoptDocumentPropsIfNeeded()
        }
        .onChange(of: document.cursorColumn) { _, _ in
            adoptDocumentPropsIfNeeded()
        }
        .onChange(of: document.scrollOffset) { _, _ in
            adoptDocumentPropsIfNeeded()
        }
    }

    // MARK: - Per-document presentation state

    private var currentSelection: EditorSelection {
        activeDocumentId == document.id
            ? selection
            : EditorDocumentState(document: document).selection
    }

    private func activateDocumentIfNeeded() {
        guard activeDocumentId != document.id else { return }
        activeDocumentId = document.id
        let state = documentStateStore.register(document)
        selection = state.selection
        liveScrollOffset = state.scrollOffset
        scrollTarget = state.scrollOffset
        scrollRequestToken += 1
        lastObservedDocumentState = EditorDocumentState(document: document)
        dragAnchor = nil
    }

    private func adoptDocumentPropsIfNeeded() {
        let incoming = EditorDocumentState(document: document)
        guard incoming != lastObservedDocumentState else { return }
        lastObservedDocumentState = incoming
        guard activeDocumentId == document.id else { return }

        var state = documentStateStore.state(for: document.id) ?? incoming
        var changed = false

        if incoming.selection.head != state.selection.head {
            selection = incoming.selection
            state.selection = incoming.selection
            changed = true
        }

        if abs(incoming.scrollOffset.y - liveScrollOffset.y) > 0.5 {
            let targetOffset = CGPoint(x: liveScrollOffset.x, y: incoming.scrollOffset.y)
            liveScrollOffset = targetOffset
            scrollTarget = targetOffset
            scrollRequestToken += 1
            state.scrollOffset = targetOffset
            changed = true
        }

        if changed {
            documentStateStore.save(state, for: document.id)
        }
    }

    private func updateSelection(_ newSelection: EditorSelection) {
        let previousHead = currentSelection.head
        if activeDocumentId != document.id {
            activateDocumentIfNeeded()
        }
        selection = newSelection
        var state = documentStateStore.state(for: document.id)
            ?? EditorDocumentState(document: document)
        state.selection = newSelection
        state.scrollOffset = liveScrollOffset
        documentStateStore.save(state, for: document.id)
        if newSelection.head != previousHead {
            onCaretChange?(document.id, newSelection.head.line, newSelection.head.column)
        }
    }

    private func handleScroll(_ offset: CGPoint) {
        guard activeDocumentId == document.id else { return }
        if abs(offset.x - liveScrollOffset.x) < 0.5,
           abs(offset.y - liveScrollOffset.y) < 0.5 {
            return
        }
        liveScrollOffset = offset
        var state = documentStateStore.state(for: document.id)
            ?? EditorDocumentState(document: document)
        state.scrollOffset = offset
        documentStateStore.save(state, for: document.id)
        onScrollChange?(document.id, offset.y)
    }

    private func handleViewportResize(
        from oldSize: CGSize,
        to newSize: CGSize,
        textWidth: CGFloat,
        maxLineBottom: CGFloat,
        tops: [Int: CGFloat]
    ) {
        guard activeDocumentId == document.id else { return }
        let newContentSize = contentSize(
            forViewportSize: newSize,
            textWidth: textWidth,
            maxLineBottom: maxLineBottom
        )
        let activeSelection = currentSelection
        let caretRect = tops[activeSelection.head.line].map {
            EditorViewportGeometry.caretRect(
                lineTop: $0,
                column: activeSelection.head.column,
                codeLeading: Self.codeLeading,
                characterAdvance: Self.characterAdvance
            )
        }
        // Only keep a caret that was visible before the resize visible; if the
        // reader scrolled elsewhere, preserve their location and just clamp.
        let oldViewport = CGRect(origin: liveScrollOffset, size: oldSize)
        let caretWasVisible = caretRect.map { oldViewport.intersects($0) } ?? false
        let adjusted = EditorViewportGeometry.adjustedScrollOffset(
            current: liveScrollOffset,
            viewportSize: newSize,
            contentSize: newContentSize,
            caretRect: caretWasVisible ? caretRect : nil
        )
        scrollTarget = adjusted
        if abs(adjusted.x - liveScrollOffset.x) > 0.5
            || abs(adjusted.y - liveScrollOffset.y) > 0.5 {
            scrollRequestToken += 1
        }
    }

    private func contentSize(
        forViewportSize size: CGSize,
        textWidth: CGFloat,
        maxLineBottom: CGFloat
    ) -> CGSize {
        let pausedPillRight: CGFloat = {
            guard let pausedLine = document.pausedLine else { return 0 }
            let pillX = Self.pausedPillX(for: document, pausedLine: pausedLine, viewportWidth: size.width)
            return pillX + 230
        }()
        return CGSize(
            width: max(size.width, max(textWidth, pausedPillRight)),
            height: max(size.height, maxLineBottom)
        )
    }

    private func editorSelectionGesture(
        lineNumbers: [Int],
        lineTops: [CGFloat],
        lineLengths: [Int]
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let caret = EditorViewportGeometry.hitTestCaret(
                    at: value.location,
                    lineNumbers: lineNumbers,
                    lineTops: lineTops,
                    lineLengths: lineLengths,
                    lineHeight: Self.lineHeight,
                    codeLeading: Self.codeLeading,
                    characterAdvance: Self.characterAdvance
                ) else {
                    return
                }
                let anchor: EditorCaret
                if let existingAnchor = dragAnchor {
                    anchor = existingAnchor
                } else {
                    let base = currentSelection
                    anchor = NSEvent.modifierFlags.contains(.shift) ? base.anchor : caret
                    dragAnchor = anchor
                }
                let newSelection = EditorSelection(anchor: anchor, head: caret)
                if newSelection != currentSelection {
                    updateSelection(newSelection)
                }
            }
            .onEnded { _ in
                dragAnchor = nil
            }
    }

    private static func pausedPillX(
        for document: WorkbenchDocument,
        pausedLine: Int,
        viewportWidth: CGFloat
    ) -> CGFloat {
        let pausedLineChars = document.codeLines.first(where: { $0.number == pausedLine })?.text.count ?? 0
        let pausedLineEndX = Self.codeLeading + CGFloat(pausedLineChars) * Self.characterAdvance
        return max(pausedLineEndX + 24, viewportWidth - 230)
    }

    private static func scrollThumbGeometry(
        viewportHeight: CGFloat,
        contentHeight: CGFloat
    ) -> (y: CGFloat, height: CGFloat) {
        guard viewportHeight > 40 else {
            return (y: 4, height: max(0, viewportHeight - 8))
        }
        if contentHeight > viewportHeight {
            let ratio = viewportHeight / max(contentHeight, 1)
            let thumbHeight = max(32, min(viewportHeight - 24, round(viewportHeight * ratio)))
            let thumbY = min(max(8, round(viewportHeight * (83.0 / 778.0))), max(8, viewportHeight - thumbHeight - 8))
            return (y: thumbY, height: thumbHeight)
        }
        let thumbHeight = min(284, max(32, round(viewportHeight * (284.0 / 778.0))))
        let thumbY = min(83, max(8, round(viewportHeight * (83.0 / 778.0))))
        return (y: min(thumbY, max(8, viewportHeight - thumbHeight - 8)), height: thumbHeight)
    }

    // MARK: - Line layout

    private static func lineTops(for document: WorkbenchDocument) -> [Int: CGFloat] {
        var lensCounts: [Int: Int] = [:]
        for lens in document.codeLensLines {
            lensCounts[lens.anchorAfterLine, default: 0] += 1
        }
        var tops: [Int: CGFloat] = [:]
        var y: CGFloat = 7
        for line in document.codeLines {
            tops[line.number] = y
            y += lineHeight
            if let count = lensCounts[line.number] {
                y += codeLensSpacing * CGFloat(count)
            }
        }
        return tops
    }

    private func lineTop(_ number: Int, in tops: [Int: CGFloat]) -> CGFloat {
        tops[number] ?? 0
    }

    // MARK: - Paused line

    @ViewBuilder
    private func pausedWash(width: CGFloat, y: CGFloat) -> some View {
        let positions = MinkPalette.pausedLineStopPositions
        let tokens = MinkPalette.pausedLineStops
        let stops = zip(positions, tokens).map { position, token in
            Gradient.Stop(color: token.color, location: CGFloat(position))
        }
        LinearGradient(
            gradient: Gradient(stops: stops),
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: width, height: 20)
        .offset(x: 0, y: y)

        Rectangle()
            .fill(MinkPalette.pausedEdge.color)
            .frame(width: 3, height: 20)
            .offset(x: 0, y: y)
    }

    @ViewBuilder
    private func pausedContextPill(x: CGFloat, top: CGFloat) -> some View {
        WorkbenchIcon(
            .pause,
            x: x,
            y: top + 3,
            width: 14,
            height: 14,
            tint: WorkbenchColors.pausedThreadText
        )
        WorkbenchLabel(
            text: "Thread 1",
            x: x + 20,
            y: top + 2,
            font: WorkbenchNSFonts.ui12Medium,
            color: WorkbenchColors.pausedThreadText
        )
        Rectangle()
            .fill(MinkPalette.contextSeparator.color)
            .frame(width: 1, height: 12)
            .offset(x: x + 84, y: top + 4)
        Circle()
            .fill(MinkPalette.breakpointIndicator.color)
            .frame(width: 6, height: 6)
            .offset(x: x + 100, y: top + 7)
        WorkbenchLabel(
            text: "Breakpoint 1",
            x: x + 115,
            y: top + 2,
            font: WorkbenchNSFonts.ui12Medium,
            color: WorkbenchColors.breakpointLabel
        )
    }

    // MARK: - Code text canvas

    @Environment(\.colorScheme) private var colorScheme

    // Keep the backing canvas bounded by the visible rows even for very long files.
    private struct SourceCanvas: View, Equatable {
        let lines: ArraySlice<CodeLine>
        let originX: CGFloat
        let lineTops: ArraySlice<CGFloat>
        let lengths: ArraySlice<Int>
        let hints: [InlineDebugHint]
        let pausedLine: Int?
        let selection: EditorSelection
        let showsCaret: Bool
        let scheme: ColorScheme
        let alignsText: Bool

        var body: some View {
            let hintsByLine = Dictionary(grouping: hints, by: \.lineNumber)
            let normalizedSelection = selection.normalized
            let hasSelection = !selection.isCollapsed
            let mono15 = MinkTypography.nsFont(size: 15, weight: .regular, family: .monospaced)
            let mono13 = MinkTypography.nsFont(size: 13, weight: .regular, family: .monospaced)
            let mono13Semibold = MinkTypography.nsFont(size: 13, weight: .semibold, family: .monospaced)
            let mono15Ascent = CTFontGetAscent(mono15)
            let mono13Ascent = CTFontGetAscent(mono13)
            let mono13SemiAscent = CTFontGetAscent(mono13Semibold)

            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let resolveCGColor: (Color) -> CGColor = { color in
                var result = NSColor.white.cgColor
                appearance?.performAsCurrentDrawingAppearance {
                    result = NSColor(color).cgColor
                }
                return result
            }

            let pausedCG = resolveCGColor(MinkPalette.paused.color)
            let gutterCG = resolveCGColor(MinkPalette.gutter.color)
            let hintCG = resolveCGColor(MinkPalette.inlineDebug.color)
            let selectionCG = resolveCGColor(MinkPalette.selection.color)
            let caretCG = resolveCGColor(MinkPalette.link.color)
            let tokenColors: [SyntaxToken.Kind: CGColor] = [
                .plain: resolveCGColor(MinkPalette.code.color),
                .keyword: resolveCGColor(MinkPalette.keyword.color),
                .activeKeyword: resolveCGColor(WorkbenchColors.activeKeyword),
                .type: resolveCGColor(MinkPalette.type.color),
                .symbol: resolveCGColor(MinkPalette.symbol.color),
                .interface: resolveCGColor(MinkPalette.interface.color),
                .method: resolveCGColor(MinkPalette.method.color),
                .flow: resolveCGColor(MinkPalette.flow.color),
                .number: resolveCGColor(MinkPalette.number.color),
                .string: resolveCGColor(MinkPalette.string.color),
                .comment: resolveCGColor(MinkPalette.comment.color),
            ]

            return Canvas { context, size in
                context.withCGContext { cgContext in
                    cgContext.saveGState()
                    cgContext.setAllowsAntialiasing(true)
                    cgContext.setShouldAntialias(true)
                    cgContext.setAllowsFontSmoothing(false)
                    cgContext.setShouldSmoothFonts(false)
                    cgContext.setAllowsFontSubpixelPositioning(true)
                    cgContext.setShouldSubpixelPositionFonts(true)

                    // Flip into standard CoreText Y-up coordinates within the canvas
                    cgContext.translateBy(x: -originX, y: size.height)
                    cgContext.scaleBy(x: 1, y: -1)
                    cgContext.textMatrix = .identity

                    var tokenLines: [SyntaxToken: CTLine] = [:]
                    func drawText(
                        _ string: String,
                        font: NSFont,
                        ascent: CGFloat,
                        color: CGColor,
                        x: CGFloat,
                        topY: CGFloat,
                        rightAlign: Bool = false,
                        token: SyntaxToken? = nil
                    ) {
                        let line: CTLine
                        if let token, let cached = tokenLines[token] {
                            line = cached
                        } else {
                            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                            line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
                            if let token, tokenLines.count < 1024 { tokenLines[token] = line }
                        }
                        let drawX: CGFloat
                        if rightAlign {
                            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                            drawX = x - width
                        } else {
                            drawX = x
                        }
                        let baselineY = size.height - (topY + ascent - 0.5)
                        cgContext.textPosition = CGPoint(x: drawX, y: alignsText ? cgContext.alignedBaseline(baselineY) : baselineY)
                        CTLineDraw(line, cgContext)
                    }

                    for index in lines.indices {
                        let line = lines[index]
                        let top = lineTops[index] - (lineTops.first ?? 0)
                        let isPaused = pausedLine == line.number

                        if hasSelection,
                           line.number >= normalizedSelection.start.line,
                           line.number <= normalizedSelection.end.line {
                            let lineLength = lengths[index]
                            let rawStart = line.number == normalizedSelection.start.line
                                ? normalizedSelection.start.column
                                : 1
                            let rawEnd = line.number == normalizedSelection.end.line
                                ? normalizedSelection.end.column
                                : lineLength + 1
                            let startColumn = min(max(1, rawStart), lineLength + 1)
                            let endColumn = min(max(startColumn, rawEnd), lineLength + 1)
                            let selectionWidth = CGFloat(endColumn - startColumn) * WorkbenchCodeEditorView.characterAdvance
                            if selectionWidth > 0 {
                                let selectionX = WorkbenchCodeEditorView.codeLeading
                                    + CGFloat(startColumn - 1) * WorkbenchCodeEditorView.characterAdvance
                                cgContext.setFillColor(selectionCG)
                                cgContext.fill(
                                    CGRect(
                                        x: selectionX,
                                        y: size.height - top - WorkbenchCodeEditorView.lineHeight,
                                        width: selectionWidth,
                                        height: WorkbenchCodeEditorView.lineHeight
                                    )
                                )
                            }
                        }

                        drawText(
                            "\(line.number)",
                            font: isPaused ? mono13Semibold : mono13,
                            ascent: isPaused ? mono13SemiAscent : mono13Ascent,
                            color: isPaused ? pausedCG : gutterCG,
                            x: 55,
                            topY: top + 1,
                            rightAlign: true
                        )

                        var column = 0
                        for token in line.tokens {
                            let x = WorkbenchCodeEditorView.codeLeading + CGFloat(column) * WorkbenchCodeEditorView.characterAdvance
                            if x > originX + size.width { break }
                            column += token.characterCount
                            let endX = WorkbenchCodeEditorView.codeLeading + CGFloat(column) * WorkbenchCodeEditorView.characterAdvance
                            if !token.text.isEmpty && endX >= originX {
                                let color = tokenColors[token.kind] ?? gutterCG
                                drawText(
                                    token.text,
                                    font: mono15,
                                    ascent: mono15Ascent,
                                    color: color,
                                    x: x,
                                    topY: top,
                                    token: token
                                )
                            }
                        }

                        if let hints = hintsByLine[line.number] {
                            for hint in hints {
                                drawText(
                                    hint.text,
                                    font: mono13,
                                    ascent: mono13Ascent,
                                    color: hintCG,
                                    x: hint.xOffset,
                                    topY: top + 1
                                )
                            }
                        }

                        if showsCaret, selection.head.line == line.number {
                            let caretRect = EditorViewportGeometry.caretRect(
                                lineTop: top,
                                column: selection.head.column,
                                codeLeading: WorkbenchCodeEditorView.codeLeading,
                                characterAdvance: WorkbenchCodeEditorView.characterAdvance
                            )
                            cgContext.setFillColor(caretCG)
                            cgContext.fill(
                                CGRect(
                                    x: caretRect.minX,
                                    y: size.height - caretRect.maxY,
                                    width: caretRect.width,
                                    height: caretRect.height
                                )
                            )
                        }
                    }

                    cgContext.restoreGState()
                }
            }
        }
    }

    // MARK: - Gutter

    @ViewBuilder
    private func foldChevronView(line: CodeLine, top: CGFloat) -> some View {
        if line.isFoldable {
            WorkbenchIcon(
                .chevronDown,
                x: 61,
                y: top + 4,
                width: 12,
                height: 12,
                tint: MinkPalette.sub.color
            )
        }
    }

    @ViewBuilder
    private func breakpointView(line: CodeLine, top: CGFloat) -> some View {
        if document.breakpointLine == line.number {
            ZStack(alignment: .topLeading) {
                Circle()
                    .fill(MinkPalette.breakpointFill.color)
                Circle()
                    .strokeBorder(MinkPalette.breakpointStroke.color, lineWidth: 1)
            }
            .frame(width: 11, height: 11)
            .offset(x: 13, y: top + 4.5)
        }
    }

    @ViewBuilder
    private func nextStatementView(line: CodeLine, top: CGFloat) -> some View {
        if document.pausedLine == line.number {
            WorkbenchIcon(
                .nextStatementPointer,
                x: 78,
                y: top + 3,
                width: 17,
                height: 14,
                tint: MinkPalette.paused.color
            )
        }
    }

    // MARK: - CodeLens

    @ViewBuilder
    private func codeLensView(lens: CodeLensLine, tops: [Int: CGFloat]) -> some View {
        let anchorTop = lineTop(lens.anchorAfterLine, in: tops)
        let y = anchorTop + (lens.testsPassedText == nil ? 27 : 26)
        let xBase = Self.codeLeading + CGFloat(lens.indentColumns) * Self.characterAdvance

        if let testsPassed = lens.testsPassedText {
            WorkbenchLabel(
                text: lens.leadingText,
                x: xBase,
                y: y,
                font: WorkbenchNSFonts.ui12Regular,
                color: WorkbenchColors.codeLensRefs
            )
            WorkbenchIcon(
                .circleCheck,
                x: xBase + 100,
                y: y + 1,
                width: 14,
                height: 14,
                tint: WorkbenchColors.codeLensTestsIcon
            )
            WorkbenchLabel(
                text: testsPassed,
                x: xBase + 120,
                y: y,
                font: WorkbenchNSFonts.ui12Regular,
                color: WorkbenchColors.codeLensPass
            )
            if let actions = lens.actionsText {
                WorkbenchLabel(
                    text: actions,
                    x: xBase + 229,
                    y: y,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: WorkbenchColors.codeLensActions
                )
            }
        } else {
            WorkbenchLabel(
                text: lens.leadingText,
                x: xBase,
                y: y,
                font: WorkbenchNSFonts.ui12Regular,
                color: WorkbenchColors.codeLensMuted
            )
        }
    }
}
