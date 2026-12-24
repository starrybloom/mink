import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// Source editor surface: JetBrains Mono syntax tokens, gutters, CodeLens
/// metadata, inline debugger hints, paused statement wash and context pill.
@MainActor
public struct WorkbenchCodeEditorView: View {
    @Environment(\.alignsTextToScreen) private var alignsText
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.minkTextScale) private var environmentTextScale
    public let document: WorkbenchDocument
    private let openDocumentIds: [String]?
    public let showsCaret: Bool
    /// When true, the live desktop source default applies (14pt, #765).
    /// The default keeps the exported 15pt reference geometry so existing
    /// snapshot tests stay pixel-stable.
    public let usesLiveTypography: Bool
    /// Optional text scale override; nil resolves the app environment scale
    /// plus SwiftUI's dynamic type size.
    public let textScale: CGFloat?
    /// Reports caret moves so the shell can persist per-document selection
    /// state (`#789`). The first argument is the document identifier.
    public let onCaretChange: ((String, Int, Int) -> Void)?
    /// Reports vertical scroll changes for per-document scroll restoration
    /// (`#789`). The first argument is the document identifier.
    public let onScrollChange: ((String, CGFloat) -> Void)?
    /// Completion and Quick Info controllers shared with the workbench (#67–#71).
    public let completionController: CompletionController?
    public let quickInfoController: QuickInfoController?
    public let onAcceptCompletion: ((CompletionAcceptance) -> Void)?
    /// False when the C# plugin's Roslyn contributions are switched off (#60).
    public let isAssistanceEnabled: Bool

    public init(
        document: WorkbenchDocument,
        openDocumentIds: [String]? = nil,
        showsCaret: Bool = false,
        onCaretChange: ((String, Int, Int) -> Void)? = nil,
        onScrollChange: ((String, CGFloat) -> Void)? = nil,
        usesLiveTypography: Bool = false,
        textScale: CGFloat? = nil,
        completionController: CompletionController? = nil,
        quickInfoController: QuickInfoController? = nil,
        onAcceptCompletion: ((CompletionAcceptance) -> Void)? = nil,
        isAssistanceEnabled: Bool = true
    ) {
        self.document = document
        self.openDocumentIds = openDocumentIds
        self.showsCaret = showsCaret
        self.usesLiveTypography = usesLiveTypography
        self.textScale = textScale
        self.completionController = completionController
        self.quickInfoController = quickInfoController
        self.onAcceptCompletion = onAcceptCompletion
        self.isAssistanceEnabled = isAssistanceEnabled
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

    /// Resolved layout metrics for the editor canvas, gutters, carets, and
    /// CodeLens rows. Reference defaults reproduce the exported 15pt geometry;
    /// live defaults use the 14pt source size and grow every row with text.
    public struct Metrics: Sendable, Equatable {
        public let usesLiveTypography: Bool
        public let scale: CGFloat
        public let codePointSize: CGFloat
        public let gutterPointSize: CGFloat
        public let codeLensPointSize: CGFloat
        public let hintPointSize: CGFloat
        public let lineHeight: CGFloat
        public let codeLensSpacing: CGFloat
        public let characterAdvance: CGFloat
        public let hintCharacterAdvance: CGFloat
        public let codeLeading: CGFloat
        public let gutterRightX: CGFloat
        public let foldChevronX: CGFloat
        public let breakpointX: CGFloat
        public let nextStatementX: CGFloat
        public let topInset: CGFloat
        public let caretHeight: CGFloat
        public let lensTopOffset: CGFloat
        public let lensTopOffsetWithTests: CGFloat
        public let trailingPadding: CGFloat
    }

    public static func metrics(
        usesLiveTypography: Bool = false,
        textScale: CGFloat = 1
    ) -> Metrics {
        let scale = MinkTypography.clampedTextScale(textScale)
        let isReferenceDefault = !usesLiveTypography && scale == 1
        let codeBase: CGFloat = usesLiveTypography ? MinkTypography.liveSourcePointSize : 15
        let advanceBase: CGFloat = usesLiveTypography ? 8.4 : 9
        let codePointSize = codeBase * scale
        let codeFont = MinkTypography.nsFont(
            size: codePointSize,
            weight: .regular,
            family: .monospaced
        )
        let lineHeight: CGFloat
        if isReferenceDefault {
            lineHeight = 20
        } else {
            lineHeight = max(
                ceil(20 * scale),
                MinkTypography.lineHeight(for: codeFont)
            )
        }
        let codeLeading = ceil(80 * scale)
        return Metrics(
            usesLiveTypography: usesLiveTypography,
            scale: scale,
            codePointSize: codePointSize,
            gutterPointSize: 13 * scale,
            codeLensPointSize: 12 * scale,
            hintPointSize: 13 * scale,
            lineHeight: lineHeight,
            codeLensSpacing: ceil(30 * scale),
            characterAdvance: advanceBase * scale,
            hintCharacterAdvance: 8 * scale,
            codeLeading: codeLeading,
            gutterRightX: isReferenceDefault ? 55 : codeLeading - ceil(25 * scale),
            foldChevronX: ceil(61 * scale),
            breakpointX: ceil(13 * scale),
            nextStatementX: ceil(78 * scale),
            topInset: ceil(7 * scale),
            caretHeight: isReferenceDefault ? 18 : min(lineHeight, ceil(18 * scale)),
            lensTopOffset: ceil(27 * scale),
            lensTopOffsetWithTests: ceil(26 * scale),
            trailingPadding: ceil(11 * scale)
        )
    }

    private var resolvedTextScale: CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: textScale,
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
    }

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

        func layout(
            for document: WorkbenchDocument,
            metrics: WorkbenchCodeEditorView.Metrics? = nil
        ) -> SourceLayout {
            let resolvedMetrics = metrics ?? WorkbenchCodeEditorView.metrics()
            if let current,
               current.lines == document.codeLines,
               current.lenses == document.codeLensLines,
               current.metrics == resolvedMetrics {
                return current
            }
            let layout = SourceLayout(document, metrics: resolvedMetrics)
            current = layout
            return layout
        }
    }

    final class SourceLayout {
        let lines: [CodeLine]
        let lenses: [CodeLensLine]
        let metrics: Metrics
        let tops: [Int: CGFloat]
        let numbers: [Int]
        let offsets: [CGFloat]
        let lengths: [Int]
        let longest: Int

        @MainActor init(_ document: WorkbenchDocument, metrics: Metrics) {
            lines = document.codeLines
            lenses = document.codeLensLines
            self.metrics = metrics
            let positions = WorkbenchCodeEditorView.lineTops(for: document, metrics: metrics)
            tops = positions
            numbers = lines.map(\.number)
            offsets = numbers.map { positions[$0] ?? 0 }
            lengths = lines.map { $0.tokens.reduce(0) { $0 + $1.characterCount } }
            longest = lengths.max() ?? 0
        }
    }

    public var body: some View {
        let metrics = Self.metrics(
            usesLiveTypography: usesLiveTypography,
            textScale: resolvedTextScale
        )
        let layout = layoutCache.layout(for: document, metrics: metrics)
        let tops = layout.tops
        let lineNumbers = layout.numbers
        let lineTops = layout.offsets
        let lineLengths = layout.lengths
        let maxLineBottom = (lineTops.last ?? 0) + metrics.lineHeight + metrics.trailingPadding
        let maxCodeEndX = metrics.codeLeading
            + CGFloat(layout.longest) * metrics.characterAdvance
            + 40 * metrics.scale
        let maxHintEndX = document.inlineDebugHints.reduce(CGFloat.zero) {
            max(
                $0,
                $1.xOffset * metrics.scale
                    + CGFloat($1.text.count) * metrics.hintCharacterAdvance
                    + 40 * metrics.scale
            )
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
                let pillX = Self.pausedPillX(
                    for: document,
                    pausedLine: pausedLine,
                    viewportWidth: width,
                    metrics: metrics
                )
                return pillX + Self.pausedPillWidth(metrics)
            }()
            let contentWidth = max(width, max(textWidth, pausedPillRight))
            let contentHeight = max(height, maxLineBottom)
            let showsScrollThumb = !document.codeLines.isEmpty
                && (document.codeLines.count >= 20 || maxLineBottom > height)
            let visibleRange = EditorViewportGeometry.visibleLineIndices(
                lineTops: lineTops,
                lineHeight: metrics.lineHeight,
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
                return anchorTop + metrics.codeLensSpacing >= visibleTop
                    && anchorTop <= visibleBottom
            }
            let pausedLineIsVisible: Bool = {
                guard let pausedLine = document.pausedLine, let pausedTop = tops[pausedLine] else {
                    return false
                }
                return pausedTop + metrics.lineHeight >= visibleTop && pausedTop <= visibleBottom
            }()
            let horizontal = EditorViewportGeometry.canvasRange(
                textWidth: textWidth, scrollX: effectiveScroll.x, viewportWidth: width
            )
            let canvasTop = visibleLines.first.flatMap { tops[$0.number] } ?? 0
            let canvasBottom = (visibleLines.last.flatMap { tops[$0.number] } ?? 0)
                + metrics.lineHeight + metrics.trailingPadding

            let editorSurface = ZStack(alignment: .topLeading) {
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
                            pausedWash(width: contentWidth, y: pausedTop, height: metrics.lineHeight)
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
                            usesCompanionPalette: NativeEditorSyntaxHighlighter.usesCompanionPalette(
                                for: document.documentLanguage
                            ),
                            scheme: colorScheme,
                            alignsText: alignsText,
                            metrics: metrics
                        )
                        .equatable()
                        .frame(width: horizontal.upperBound - horizontal.lowerBound, height: canvasBottom - canvasTop, alignment: .topLeading)
                        .offset(x: horizontal.lowerBound, y: canvasTop)
                        .allowsHitTesting(false)

                        ForEach(gutterLines) { line in
                            let top = tops[line.number] ?? 0
                            foldChevronView(line: line, top: top, metrics: metrics)
                            breakpointView(line: line, top: top, metrics: metrics)
                            nextStatementView(line: line, top: top, metrics: metrics)
                        }

                        // CodeLens rows
                        ForEach(visibleLenses) { lens in
                            codeLensView(lens: lens, tops: tops, metrics: metrics)
                        }

                        // Paused context pill
                        if pausedLineIsVisible,
                           let pausedLine = document.pausedLine,
                           let pausedTop = tops[pausedLine] {
                            let pillX = Self.pausedPillX(
                                for: document,
                                pausedLine: pausedLine,
                                viewportWidth: width,
                                metrics: metrics
                            )
                            pausedContextPill(x: pillX, top: pausedTop, metrics: metrics)
                        }
                    }
                    .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .gesture(
                        editorSelectionGesture(
                            lineNumbers: lineNumbers,
                            lineTops: lineTops,
                            lineLengths: lineLengths,
                            metrics: metrics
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

                if completionController != nil || quickInfoController != nil {
                    EditorAssistanceOverlay(
                        completionController: completionController,
                        quickInfoController: quickInfoController,
                        onAcceptCompletion: { index in
                            completionController?.select(index: index)
                            if let onAcceptCompletion { completionController?.acceptWhenReady(onAcceptCompletion) }
                        }
                    )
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
                    tops: tops,
                    metrics: metrics
                )
            }

            if completionController != nil || quickInfoController != nil {
                editorSurface
                    .onChange(of: effectiveSelection.head, initial: true) { _, _ in
                        synchronizeAssistanceAfterCaretChange(
                            metrics: metrics,
                            tops: tops,
                            scroll: effectiveScroll
                        )
                    }
                    .onChange(of: effectiveScroll) { _, _ in
                        guard completionController?.hasActiveSession == true
                            || completionController?.signatureHelp.isActive == true
                            || quickInfoController?.symbolRange != nil else { return }
                        updateAssistanceGeometry(
                            text: DocumentEditorText.resolvedText(for: document).text,
                            metrics: metrics,
                            tops: tops,
                            scroll: effectiveScroll
                        )
                    }
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let location):
                            handleAssistanceHover(
                                at: location,
                                metrics: metrics,
                                tops: tops,
                                lineNumbers: lineNumbers,
                                lineTops: lineTops,
                                lineLengths: lineLengths,
                                scroll: effectiveScroll
                            )
                        case .ended:
                            quickInfoController?.dismiss()
                        }
                    }
            } else {
                editorSurface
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
        // Source code is always left-to-right: pin the editor regardless of
        // the app's layout direction so the scroll origin and canvas culling
        // never mirror (documents must open at the left edge).
        .environment(\.layoutDirection, .leftToRight)
    }

    // MARK: - Editor assistance (#67–#69, #71)

    private func synchronizeAssistanceAfterCaretChange(
        metrics: Metrics,
        tops: [Int: CGFloat],
        scroll: CGPoint
    ) {
        guard (document.documentLanguage == .csharp
            || CompanionLanguageFamily.family(for: document.documentLanguage) != nil),
              isAssistanceEnabled else {
            completionController?.dismiss()
            quickInfoController?.dismiss()
            return
        }
        let text = DocumentEditorText.resolvedText(for: document).text
        let lspDocument = LspDocument(
            uri: "untitled:\(document.id)",
            languageId: document.documentLanguage.lspLanguageIdentifier,
            version: document.recoveryRevision,
            text: text
        )
        let head = currentSelection.head
        let offset = DocumentEditorText.utf16Location(
            line: head.line,
            column: head.column,
            in: text
        )
        completionController?.update(document: lspDocument, caretUTF16Location: offset, typing: false)
        quickInfoController?.caretDidMove(toUTF16Location: offset, document: lspDocument)
        updateAssistanceGeometry(text: text, metrics: metrics, tops: tops, scroll: scroll)
    }

    private func updateAssistanceGeometry(
        text: String,
        metrics: Metrics,
        tops: [Int: CGFloat],
        scroll: CGPoint
    ) {
        let head = currentSelection.head
        if completionController?.hasActiveSession == true || completionController?.signatureHelp.isActive == true,
           let top = tops[head.line] {
            let caretRect = EditorViewportGeometry.caretRect(
                lineTop: top,
                column: head.column,
                codeLeading: metrics.codeLeading,
                characterAdvance: metrics.characterAdvance,
                caretHeight: metrics.caretHeight
            )
            completionController?.updateAnchorRect(
                caretRect.offsetBy(dx: -scroll.x, dy: -scroll.y)
            )
        }
        if let quickInfoController,
           let range = quickInfoController.symbolRange {
            let length = (text as NSString).length
            let location = min(max(0, range.location), length)
            let end = min(max(location, range.end), length)
            let startPosition = DocumentEditorText.lineColumn(
                forUTF16Location: location,
                in: text
            )
            let endPosition = DocumentEditorText.lineColumn(
                forUTF16Location: end,
                in: text
            )
            if let top = tops[startPosition.line] {
                let startColumn = max(0, startPosition.column - 1)
                let endColumn = endPosition.line == startPosition.line
                    ? max(startColumn + 1, endPosition.column - 1)
                    : startColumn + 1
                let width = CGFloat(max(1, endColumn - startColumn))
                    * metrics.characterAdvance
                let rect = CGRect(
                    x: metrics.codeLeading
                        + CGFloat(startColumn) * metrics.characterAdvance
                        - scroll.x,
                    y: top - scroll.y,
                    width: width,
                    height: metrics.lineHeight
                )
                quickInfoController.updateAnchorRect(rect)
            }
        }
    }

    private func handleAssistanceHover(
        at location: CGPoint,
        metrics: Metrics,
        tops: [Int: CGFloat],
        lineNumbers: [Int],
        lineTops: [CGFloat],
        lineLengths: [Int],
        scroll: CGPoint
    ) {
        guard (document.documentLanguage == .csharp
            || CompanionLanguageFamily.family(for: document.documentLanguage) != nil),
              isAssistanceEnabled,
              let quickInfoController else {
            return
        }
        let text = DocumentEditorText.resolvedText(for: document).text
        let lspDocument = LspDocument(
            uri: "untitled:\(document.id)",
            languageId: document.documentLanguage.lspLanguageIdentifier,
            version: document.recoveryRevision,
            text: text
        )
        let contentPoint = CGPoint(x: location.x + scroll.x, y: location.y + scroll.y)
        guard let firstTop = lineTops.first,
              let lastTop = lineTops.last,
              contentPoint.x >= metrics.codeLeading,
              contentPoint.y >= firstTop,
              contentPoint.y <= lastTop + metrics.lineHeight,
              let caret = EditorViewportGeometry.hitTestCaret(
                  at: contentPoint,
                  lineNumbers: lineNumbers,
                  lineTops: lineTops,
                  lineLengths: lineLengths,
                  lineHeight: metrics.lineHeight,
                  codeLeading: metrics.codeLeading,
                  characterAdvance: metrics.characterAdvance
              ),
              let lineIndex = lineNumbers.firstIndex(of: caret.line) else {
            quickInfoController.pointerDidHover(characterOffset: nil, document: lspDocument)
            return
        }
        let lineLength = lineLengths[lineIndex]
        let rawColumn = metrics.characterAdvance > 0
            ? Int(floor((contentPoint.x - metrics.codeLeading) / metrics.characterAdvance))
            : 0
        guard rawColumn >= 0, rawColumn < lineLength else {
            quickInfoController.pointerDidHover(characterOffset: nil, document: lspDocument)
            return
        }
        let offset = DocumentEditorText.utf16Location(
            line: caret.line,
            column: rawColumn + 1,
            in: text
        )
        quickInfoController.pointerDidHover(characterOffset: offset, document: lspDocument)
        updateAssistanceGeometry(text: text, metrics: metrics, tops: tops, scroll: scroll)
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
        completionController?.dismiss()
        quickInfoController?.dismiss()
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
        tops: [Int: CGFloat],
        metrics: Metrics
    ) {
        guard activeDocumentId == document.id else { return }
        let newContentSize = contentSize(
            forViewportSize: newSize,
            textWidth: textWidth,
            maxLineBottom: maxLineBottom,
            metrics: metrics
        )
        let activeSelection = currentSelection
        let caretRect = tops[activeSelection.head.line].map {
            EditorViewportGeometry.caretRect(
                lineTop: $0,
                column: activeSelection.head.column,
                codeLeading: metrics.codeLeading,
                characterAdvance: metrics.characterAdvance,
                caretHeight: metrics.caretHeight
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
        maxLineBottom: CGFloat,
        metrics: Metrics
    ) -> CGSize {
        let pausedPillRight: CGFloat = {
            guard let pausedLine = document.pausedLine else { return 0 }
            let pillX = Self.pausedPillX(
                for: document,
                pausedLine: pausedLine,
                viewportWidth: size.width,
                metrics: metrics
            )
            return pillX + Self.pausedPillWidth(metrics)
        }()
        return CGSize(
            width: max(size.width, max(textWidth, pausedPillRight)),
            height: max(size.height, maxLineBottom)
        )
    }

    private func editorSelectionGesture(
        lineNumbers: [Int],
        lineTops: [CGFloat],
        lineLengths: [Int],
        metrics: Metrics
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let caret = EditorViewportGeometry.hitTestCaret(
                    at: value.location,
                    lineNumbers: lineNumbers,
                    lineTops: lineTops,
                    lineLengths: lineLengths,
                    lineHeight: metrics.lineHeight,
                    codeLeading: metrics.codeLeading,
                    characterAdvance: metrics.characterAdvance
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

    private static func pausedPillWidth(_ metrics: Metrics) -> CGFloat {
        230 * metrics.scale
    }

    private static func pausedPillX(
        for document: WorkbenchDocument,
        pausedLine: Int,
        viewportWidth: CGFloat,
        metrics: Metrics
    ) -> CGFloat {
        let pausedLineChars = document.codeLines.first(where: { $0.number == pausedLine })?.text.count ?? 0
        let pausedLineEndX = metrics.codeLeading
            + CGFloat(pausedLineChars) * metrics.characterAdvance
        return max(
            pausedLineEndX + 24 * metrics.scale,
            viewportWidth - pausedPillWidth(metrics)
        )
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

    private static func lineTops(
        for document: WorkbenchDocument,
        metrics: Metrics
    ) -> [Int: CGFloat] {
        var lensCounts: [Int: Int] = [:]
        for lens in document.codeLensLines {
            lensCounts[lens.anchorAfterLine, default: 0] += 1
        }
        var tops: [Int: CGFloat] = [:]
        var y: CGFloat = metrics.topInset
        for line in document.codeLines {
            tops[line.number] = y
            y += metrics.lineHeight
            if let count = lensCounts[line.number] {
                y += metrics.codeLensSpacing * CGFloat(count)
            }
        }
        return tops
    }

    private func lineTop(_ number: Int, in tops: [Int: CGFloat]) -> CGFloat {
        tops[number] ?? 0
    }

    // MARK: - Paused line

    @ViewBuilder
    private func pausedWash(width: CGFloat, y: CGFloat, height: CGFloat) -> some View {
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
        .frame(width: width, height: height)
        .offset(x: 0, y: y)

        Rectangle()
            .fill(MinkPalette.pausedEdge.color)
            .frame(width: 3, height: height)
            .offset(x: 0, y: y)
    }

    @ViewBuilder
    private func pausedContextPill(x: CGFloat, top: CGFloat, metrics: Metrics) -> some View {
        let scale = metrics.scale
        WorkbenchIcon(
            .pause,
            x: x,
            y: top + 3 * scale,
            width: 14 * scale,
            height: 14 * scale,
            tint: WorkbenchColors.pausedThreadText
        )
        WorkbenchLabel(
            text: "Thread 1",
            x: x + 20 * scale,
            y: top + 2 * scale,
            font: MinkTypography.nsFont(for: .label, scale: scale),
            color: WorkbenchColors.pausedThreadText
        )
        Rectangle()
            .fill(MinkPalette.contextSeparator.color)
            .frame(width: 1, height: 12 * scale)
            .offset(x: x + 84 * scale, y: top + 4 * scale)
        Circle()
            .fill(MinkPalette.breakpointIndicator.color)
            .frame(width: 6 * scale, height: 6 * scale)
            .offset(x: x + 100 * scale, y: top + 7 * scale)
        WorkbenchLabel(
            text: "Breakpoint 1",
            x: x + 115 * scale,
            y: top + 2 * scale,
            font: MinkTypography.nsFont(for: .label, scale: scale),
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
        let usesCompanionPalette: Bool
        let scheme: ColorScheme
        let alignsText: Bool
        let metrics: WorkbenchCodeEditorView.Metrics

        var body: some View {
            let hintsByLine = Dictionary(grouping: hints, by: \.lineNumber)
            let normalizedSelection = selection.normalized
            let hasSelection = !selection.isCollapsed
            let codeFont = metrics.usesLiveTypography
                ? MinkTypography.nsFont(for: .source, scale: metrics.scale)
                : MinkTypography.nsFont(for: .code, scale: metrics.scale)
            let gutterFont = MinkTypography.nsFont(for: .gutter, scale: metrics.scale)
            let gutterSemibold = MinkTypography.nsFont(
                size: metrics.gutterPointSize,
                weight: .semibold,
                family: .monospaced
            )
            let hintFont = MinkTypography.nsFont(for: .gutter, scale: metrics.scale)
            let codeAscent = CTFontGetAscent(codeFont)
            let gutterAscent = CTFontGetAscent(gutterFont)
            let gutterSemiAscent = CTFontGetAscent(gutterSemibold)
            let hintAscent = CTFontGetAscent(hintFont)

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
            let diffAddBgCG = resolveCGColor(MinkPalette.vscDiffAddBg.color)
            let diffDelBgCG = resolveCGColor(MinkPalette.vscDiffDelBg.color)
            let tokenColors: [SyntaxToken.Kind: CGColor]
            if usesCompanionPalette {
                tokenColors = [
                    .plain: resolveCGColor(MinkPalette.vscForeground.color),
                    .keyword: resolveCGColor(MinkPalette.vscKeyword.color),
                    .activeKeyword: resolveCGColor(MinkPalette.vscKeyword.color),
                    .flow: resolveCGColor(MinkPalette.vscControl.color),
                    .type: resolveCGColor(MinkPalette.vscType.color),
                    .interface: resolveCGColor(MinkPalette.vscType.color),
                    .method: resolveCGColor(MinkPalette.vscFunction.color),
                    .symbol: resolveCGColor(MinkPalette.vscVariable.color),
                    .constant: resolveCGColor(MinkPalette.vscConstant.color),
                    .number: resolveCGColor(MinkPalette.vscNumber.color),
                    .string: resolveCGColor(MinkPalette.vscString.color),
                    .comment: resolveCGColor(MinkPalette.vscComment.color),
                    .tag: resolveCGColor(MinkPalette.vscTag.color),
                    .attribute: resolveCGColor(MinkPalette.vscAttribute.color),
                    .punctuation: resolveCGColor(MinkPalette.vscPunct.color),
                    .diffAdded: resolveCGColor(MinkPalette.vscAdded.color),
                    .diffRemoved: resolveCGColor(MinkPalette.vscRemoved.color),
                    .diffHeader: resolveCGColor(MinkPalette.vscComment.color),
                ]
            } else {
                tokenColors = [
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
                    .tag: resolveCGColor(MinkPalette.vscTag.color),
                    .attribute: resolveCGColor(MinkPalette.vscAttribute.color),
                    .punctuation: resolveCGColor(MinkPalette.vscPunct.color),
                    .constant: resolveCGColor(MinkPalette.vscConstant.color),
                    .diffAdded: resolveCGColor(MinkPalette.vscAdded.color),
                    .diffRemoved: resolveCGColor(MinkPalette.vscRemoved.color),
                    .diffHeader: resolveCGColor(MinkPalette.vscComment.color),
                ]
            }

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

                        if line.highlightKind != .none {
                            cgContext.setFillColor(
                                line.highlightKind == .diffAdded ? diffAddBgCG : diffDelBgCG
                            )
                            cgContext.fill(
                                CGRect(
                                    x: originX,
                                    y: size.height - top - metrics.lineHeight,
                                    width: size.width,
                                    height: metrics.lineHeight
                                )
                            )
                        }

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
                            let selectionWidth = CGFloat(endColumn - startColumn) * metrics.characterAdvance
                            if selectionWidth > 0 {
                                let selectionX = metrics.codeLeading
                                    + CGFloat(startColumn - 1) * metrics.characterAdvance
                                cgContext.setFillColor(selectionCG)
                                cgContext.fill(
                                    CGRect(
                                        x: selectionX,
                                        y: size.height - top - metrics.lineHeight,
                                        width: selectionWidth,
                                        height: metrics.lineHeight
                                    )
                                )
                            }
                        }

                        drawText(
                            "\(line.number)",
                            font: isPaused ? gutterSemibold : gutterFont,
                            ascent: isPaused ? gutterSemiAscent : gutterAscent,
                            color: isPaused ? pausedCG : gutterCG,
                            x: metrics.gutterRightX,
                            topY: top + metrics.scale,
                            rightAlign: true
                        )

                        var column = 0
                        for token in line.tokens {
                            let x = metrics.codeLeading + CGFloat(column) * metrics.characterAdvance
                            if x > originX + size.width { break }
                            column += token.characterCount
                            let endX = metrics.codeLeading + CGFloat(column) * metrics.characterAdvance
                            if !token.text.isEmpty && endX >= originX {
                                let color = tokenColors[token.kind] ?? gutterCG
                                drawText(
                                    token.text,
                                    font: codeFont,
                                    ascent: codeAscent,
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
                                    font: hintFont,
                                    ascent: hintAscent,
                                    color: hintCG,
                                    x: hint.xOffset * metrics.scale,
                                    topY: top + metrics.scale
                                )
                            }
                        }

                        if showsCaret, selection.head.line == line.number {
                            let caretRect = EditorViewportGeometry.caretRect(
                                lineTop: top,
                                column: selection.head.column,
                                codeLeading: metrics.codeLeading,
                                characterAdvance: metrics.characterAdvance,
                                caretHeight: metrics.caretHeight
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
    private func foldChevronView(line: CodeLine, top: CGFloat, metrics: Metrics) -> some View {
        if line.isFoldable {
            let side = ceil(12 * metrics.scale)
            WorkbenchIcon(
                .chevronDown,
                x: metrics.foldChevronX,
                y: top + ceil(4 * metrics.scale),
                width: side,
                height: side,
                tint: MinkPalette.sub.color
            )
        }
    }

    @ViewBuilder
    private func breakpointView(line: CodeLine, top: CGFloat, metrics: Metrics) -> some View {
        if document.breakpointLine == line.number {
            let side = ceil(11 * metrics.scale)
            ZStack(alignment: .topLeading) {
                Circle()
                    .fill(MinkPalette.breakpointFill.color)
                Circle()
                    .strokeBorder(MinkPalette.breakpointStroke.color, lineWidth: 1)
            }
            .frame(width: side, height: side)
            .offset(x: metrics.breakpointX, y: top + 4.5 * metrics.scale)
        }
    }

    @ViewBuilder
    private func nextStatementView(line: CodeLine, top: CGFloat, metrics: Metrics) -> some View {
        if document.pausedLine == line.number {
            WorkbenchIcon(
                .nextStatementPointer,
                x: metrics.nextStatementX,
                y: top + ceil(3 * metrics.scale),
                width: ceil(17 * metrics.scale),
                height: ceil(14 * metrics.scale),
                tint: MinkPalette.paused.color
            )
        }
    }

    // MARK: - CodeLens

    @ViewBuilder
    private func codeLensView(lens: CodeLensLine, tops: [Int: CGFloat], metrics: Metrics) -> some View {
        let anchorTop = lineTop(lens.anchorAfterLine, in: tops)
        let y = anchorTop + (lens.testsPassedText == nil ? metrics.lensTopOffset : metrics.lensTopOffsetWithTests)
        let xBase = metrics.codeLeading + CGFloat(lens.indentColumns) * metrics.characterAdvance
        let font = MinkTypography.nsFont(for: .meta, scale: metrics.scale)
        let scale = metrics.scale

        if let testsPassed = lens.testsPassedText {
            WorkbenchLabel(
                text: lens.leadingText,
                x: xBase,
                y: y,
                font: font,
                color: WorkbenchColors.codeLensRefs
            )
            WorkbenchIcon(
                .circleCheck,
                x: xBase + 100 * scale,
                y: y + 1 * scale,
                width: ceil(14 * scale),
                height: ceil(14 * scale),
                tint: WorkbenchColors.codeLensTestsIcon
            )
            WorkbenchLabel(
                text: testsPassed,
                x: xBase + 120 * scale,
                y: y,
                font: font,
                color: WorkbenchColors.codeLensPass
            )
            if let actions = lens.actionsText {
                WorkbenchLabel(
                    text: actions,
                    x: xBase + 229 * scale,
                    y: y,
                    font: font,
                    color: WorkbenchColors.codeLensActions
                )
            }
        } else {
            WorkbenchLabel(
                text: lens.leadingText,
                x: xBase,
                y: y,
                font: font,
                color: WorkbenchColors.codeLensMuted
            )
        }
    }
}
