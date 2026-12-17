import CoreGraphics
import Foundation
@testable import MinkFeatures
import MinkDesignSystem
import Testing

@Suite("Live editor viewport state (#789)")
@MainActor
struct WorkbenchEditorViewportTests {
    @Test("Cursor changes reuse geometry and edits invalidate it")
    func reusesLayout() {
        let cache = WorkbenchCodeEditorView.LayoutCache()
        var document = WorkbenchDocument(id: "a", fileName: "a", codeLines: [
            CodeLine(number: 1, tokens: [SyntaxToken("abc", .plain)])
        ])
        let first = cache.layout(for: document)
        document.cursorColumn = 2
        document.scrollOffset = 16
        #expect(cache.layout(for: document) === first)
        document.codeLines[0] = CodeLine(number: 1, tokens: [SyntaxToken("test", .plain)])
        #expect(cache.layout(for: document).longest == 4)
    }

    @Test("Long lines keep a bounded canvas across tile boundaries")
    func horizontalCanvas() {
        for x in [0, 255, 256, 91_500, 99_800] {
            let strip = EditorViewportGeometry.canvasRange(textWidth: 100_000, scrollX: CGFloat(x), viewportWidth: 801)
            #expect(strip.lowerBound <= CGFloat(x))
            #expect(strip.upperBound >= min(100_000, CGFloat(x + 801)))
            #expect(strip.upperBound - strip.lowerBound <= 801 + 512)
        }
    }

    @Test("Text baselines land on physical pixels at fractional zoom")
    func baselineAlignment() throws {
        let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for scale: CGFloat in [1, 1.25, 2, 2.5] {
            context.saveGState()
            context.translateBy(x: 0, y: 31.25)
            context.scaleBy(x: scale, y: -scale)
            let y = context.alignedBaseline(10.3)
            let deviceY = context.convertToDeviceSpace(CGPoint(x: 0, y: y)).y
            #expect(abs(deviceY.rounded() - deviceY) < 0.0001)
            #expect(abs(y - 10.3) <= 0.5 / scale + 0.0001)
            context.rotate(by: .pi / 2)
            let rotated = context.alignedBaseline(10.3)
            let deviceX = context.convertToDeviceSpace(CGPoint(x: 0, y: rotated)).x
            #expect(abs(deviceX.rounded() - deviceX) < 0.0001)
            context.restoreGState()
        }
    }

    // MARK: - Viewport culling

    @Test("Large source files only render lines intersecting the scrolled viewport")
    func visibleLineRangeCullsLargeFiles() {
        let lineCount = 20_000
        let lineHeight: CGFloat = 20
        let tops = (0..<lineCount).map { 7 + CGFloat($0) * lineHeight }

        let range = EditorViewportGeometry.visibleLineIndices(
            lineTops: tops,
            lineHeight: lineHeight,
            scrollY: 100_000,
            viewportHeight: 600
        )
        #expect(range.lowerBound == 4_999)
        #expect(range.upperBound == 5_030)
        #expect(range.count == 31)
        #expect(!range.contains(0))
        #expect(!range.contains(lineCount - 1))

        // Overscan extends the drawn window without rendering the whole file.
        let overscanned = EditorViewportGeometry.visibleLineIndices(
            lineTops: tops,
            lineHeight: lineHeight,
            scrollY: 100_000,
            viewportHeight: 600,
            overscan: 80
        )
        #expect(overscanned.contains(range.lowerBound - 4))
        #expect(overscanned.contains(range.upperBound + 3))
        #expect(overscanned.count < 50)

        // A viewport taller than the content renders every line.
        let all = EditorViewportGeometry.visibleLineIndices(
            lineTops: tops,
            lineHeight: lineHeight,
            scrollY: 0,
            viewportHeight: 1_000_000
        )
        #expect(all == 0..<lineCount)
    }

    @Test("Culling handles empty content, zero viewports, and CodeLens gaps")
    func visibleLineRangeEdgeCases() {
        #expect(
            EditorViewportGeometry.visibleLineIndices(
                lineTops: [],
                lineHeight: 20,
                scrollY: 0,
                viewportHeight: 600
            ) == 0..<0
        )
        #expect(
            EditorViewportGeometry.visibleLineIndices(
                lineTops: [7, 27, 47],
                lineHeight: 20,
                scrollY: 0,
                viewportHeight: 0
            ) == 0..<0
        )

        // Tops include a CodeLens gap between lines 2 and 3.
        let gappedTops: [CGFloat] = [7, 27, 77, 97]
        let firstScreen = EditorViewportGeometry.visibleLineIndices(
            lineTops: gappedTops,
            lineHeight: 20,
            scrollY: 0,
            viewportHeight: 20
        )
        #expect(firstScreen == 0..<1)

        let acrossGap = EditorViewportGeometry.visibleLineIndices(
            lineTops: gappedTops,
            lineHeight: 20,
            scrollY: 15,
            viewportHeight: 20
        )
        #expect(acrossGap == 0..<2)

        let afterGap = EditorViewportGeometry.visibleLineIndices(
            lineTops: gappedTops,
            lineHeight: 20,
            scrollY: 70,
            viewportHeight: 30
        )
        #expect(afterGap == 2..<4)
    }

    // MARK: - Scroll restoration and resize

    @Test("Scroll offsets clamp to content bounds and keep the active location visible")
    func scrollOffsetClampingAndCaretReveal() {
        let contentSize = CGSize(width: 1_000, height: 5_000)
        let viewportSize = CGSize(width: 400, height: 600)

        #expect(
            EditorViewportGeometry.clampedScrollOffset(
                CGPoint(x: 2_000, y: 9_000),
                contentSize: contentSize,
                viewportSize: viewportSize
            ) == CGPoint(x: 600, y: 4_400)
        )
        #expect(
            EditorViewportGeometry.clampedScrollOffset(
                CGPoint(x: -40, y: -80),
                contentSize: contentSize,
                viewportSize: viewportSize
            ) == .zero
        )
        #expect(
            EditorViewportGeometry.clampedScrollOffset(
                CGPoint(x: 120, y: 240),
                contentSize: CGSize(width: 200, height: 300),
                viewportSize: viewportSize
            ) == .zero
        )

        // Caret already inside the viewport leaves the offset unchanged.
        let visibleCaret = CGRect(x: 100, y: 100, width: 2, height: 18)
        #expect(
            EditorViewportGeometry.adjustedScrollOffset(
                current: .zero,
                viewportSize: viewportSize,
                contentSize: contentSize,
                caretRect: visibleCaret
            ) == .zero
        )

        // Caret below a shrunken viewport scrolls down just enough to show it.
        let lowerCaret = CGRect(x: 100, y: 1_200, width: 2, height: 18)
        let scrolledDown = EditorViewportGeometry.adjustedScrollOffset(
            current: .zero,
            viewportSize: viewportSize,
            contentSize: contentSize,
            caretRect: lowerCaret
        )
        #expect(scrolledDown == CGPoint(x: 0, y: 626))
        let downViewport = CGRect(origin: scrolledDown, size: viewportSize).insetBy(dx: 8, dy: 8)
        #expect(downViewport.contains(lowerCaret))

        // Caret above the viewport scrolls up to reveal it.
        let upperCaret = CGRect(x: 100, y: 100, width: 2, height: 18)
        let scrolledUp = EditorViewportGeometry.adjustedScrollOffset(
            current: CGPoint(x: 0, y: 1_000),
            viewportSize: viewportSize,
            contentSize: contentSize,
            caretRect: upperCaret
        )
        #expect(scrolledUp == CGPoint(x: 0, y: 92))

        // Horizontal shrink scrolls to keep a long line's caret visible.
        let farRightCaret = CGRect(x: 700, y: 100, width: 2, height: 18)
        let scrolledRight = EditorViewportGeometry.adjustedScrollOffset(
            current: .zero,
            viewportSize: viewportSize,
            contentSize: contentSize,
            caretRect: farRightCaret
        )
        #expect(scrolledRight == CGPoint(x: 310, y: 0))

        // Without a caret rect, a resize only clamps the previous location.
        #expect(
            EditorViewportGeometry.adjustedScrollOffset(
                current: CGPoint(x: 100, y: 500),
                viewportSize: CGSize(width: 400, height: 300),
                contentSize: contentSize
            ) == CGPoint(x: 100, y: 500)
        )
    }

    @Test("Active location stays visible when a neighboring panel shrinks the viewport")
    func neighboringPanelResizeKeepsCaretVisible() {
        let contentSize = CGSize(width: 1_200, height: 4_000)
        let caretRect = CGRect(x: 116, y: 587, width: 2, height: 18)
        let wideViewport = CGSize(width: 900, height: 800)
        let oldViewportRect = CGRect(origin: .zero, size: wideViewport)
        #expect(oldViewportRect.intersects(caretRect))

        let narrowViewport = CGSize(width: 600, height: 300)
        let restored = EditorViewportGeometry.adjustedScrollOffset(
            current: .zero,
            viewportSize: narrowViewport,
            contentSize: contentSize,
            caretRect: caretRect
        )
        #expect(restored.y == 313)
        let visibleRect = CGRect(origin: restored, size: narrowViewport)
        #expect(visibleRect.contains(CGPoint(x: caretRect.midX, y: caretRect.maxY)))
    }

    // MARK: - Per-document selection, caret and scroll state

    @Test("Switching documents restores each stored selection and scroll position")
    func perDocumentStateRestoresOnSwitch() {
        let models = WorkbenchDocument(
            id: "Models/Order.cs",
            fileName: "Order.cs",
            cursorLine: 8,
            cursorColumn: 1,
            scrollOffset: 140
        )
        let contracts = WorkbenchDocument(
            id: "Contracts/Order.cs",
            fileName: "Order.cs",
            cursorLine: 10,
            cursorColumn: 10,
            scrollOffset: 80
        )
        var store = EditorDocumentStateStore()

        var modelsState = store.register(models)
        #expect(
            modelsState.selection
                == EditorSelection(caret: EditorCaret(line: 8, column: 1))
        )
        #expect(modelsState.scrollOffset == CGPoint(x: 0, y: 140))

        var contractsState = store.register(contracts)
        #expect(contractsState.caret == EditorCaret(line: 10, column: 10))
        #expect(contractsState.scrollOffset == CGPoint(x: 0, y: 80))

        // Live scroll and selection changes are saved per document.
        modelsState.scrollOffset = CGPoint(x: 0, y: 240)
        modelsState.selection = EditorSelection(
            anchor: EditorCaret(line: 8, column: 1),
            head: EditorCaret(line: 9, column: 4)
        )
        store.save(modelsState, for: models.id)

        contractsState.scrollOffset = CGPoint(x: 12, y: 60)
        store.save(contractsState, for: contracts.id)

        // Switching away and back returns each document's own state.
        let restoredModels = store.register(models)
        #expect(restoredModels == modelsState)
        #expect(restoredModels.caret == EditorCaret(line: 9, column: 4))
        #expect(restoredModels.scrollOffset == CGPoint(x: 0, y: 240))

        let restoredContracts = store.register(contracts)
        #expect(restoredContracts == contractsState)
        #expect(restoredContracts.caret == EditorCaret(line: 10, column: 10))
        #expect(restoredContracts.scrollOffset == CGPoint(x: 12, y: 60))
    }

    @Test("Removing a document drops its stored presentation state")
    func removingDocumentDropsState() {
        let first = WorkbenchDocument(
            id: "Models/Order.cs",
            fileName: "Order.cs",
            cursorLine: 8,
            cursorColumn: 1,
            scrollOffset: 140
        )
        let second = WorkbenchDocument(
            id: "Contracts/Order.cs",
            fileName: "Order.cs",
            cursorLine: 10,
            cursorColumn: 10,
            scrollOffset: 80
        )
        var store = EditorDocumentStateStore()
        var firstState = store.register(first)
        firstState.scrollOffset = CGPoint(x: 0, y: 300)
        store.save(firstState, for: first.id)
        store.register(second)
        #expect(store.documentIds == [first.id, second.id])

        store.removeState(for: first.id)
        #expect(store.state(for: first.id) == nil)
        #expect(store.documentIds == [second.id])

        // Re-registering a removed document seeds fresh document values.
        let reseeded = store.register(first)
        #expect(reseeded.scrollOffset == CGPoint(x: 0, y: 140))

        store.prune(keeping: [second.id])
        #expect(store.documentIds == [second.id])
        #expect(store.state(for: second.id)?.caret == EditorCaret(line: 10, column: 10))
    }

    // MARK: - Caret geometry and hit testing

    @Test("Caret geometry and hit testing map pointer locations to document carets")
    func caretGeometryAndHitTesting() {
        let leading: CGFloat = 80
        let advance: CGFloat = 9

        let firstColumnCaret = EditorViewportGeometry.caretRect(
            lineTop: 27,
            column: 1,
            codeLeading: leading,
            characterAdvance: advance
        )
        #expect(firstColumnCaret == CGRect(x: 79, y: 27, width: 2, height: 18))

        let fifthColumnCaret = EditorViewportGeometry.caretRect(
            lineTop: 27,
            column: 5,
            codeLeading: leading,
            characterAdvance: advance
        )
        #expect(fifthColumnCaret == CGRect(x: 116, y: 27, width: 2, height: 18))

        let lineNumbers = [1, 2, 3]
        let lineTops: [CGFloat] = [7, 27, 47]
        let lineLengths = [10, 4, 0]

        #expect(
            EditorViewportGeometry.hitTestCaret(
                at: CGPoint(x: leading, y: 10),
                lineNumbers: lineNumbers,
                lineTops: lineTops,
                lineLengths: lineLengths,
                lineHeight: 20,
                codeLeading: leading,
                characterAdvance: advance
            ) == EditorCaret(line: 1, column: 1)
        )
        #expect(
            EditorViewportGeometry.hitTestCaret(
                at: CGPoint(x: leading + 27, y: 10),
                lineNumbers: lineNumbers,
                lineTops: lineTops,
                lineLengths: lineLengths,
                lineHeight: 20,
                codeLeading: leading,
                characterAdvance: advance
            ) == EditorCaret(line: 1, column: 4)
        )
        #expect(
            EditorViewportGeometry.hitTestCaret(
                at: CGPoint(x: 10, y: 30),
                lineNumbers: lineNumbers,
                lineTops: lineTops,
                lineLengths: lineLengths,
                lineHeight: 20,
                codeLeading: leading,
                characterAdvance: advance
            ) == EditorCaret(line: 2, column: 1)
        )
        #expect(
            EditorViewportGeometry.hitTestCaret(
                at: CGPoint(x: 10_000, y: 30),
                lineNumbers: lineNumbers,
                lineTops: lineTops,
                lineLengths: lineLengths,
                lineHeight: 20,
                codeLeading: leading,
                characterAdvance: advance
            ) == EditorCaret(line: 2, column: 5)
        )
        #expect(
            EditorViewportGeometry.hitTestCaret(
                at: CGPoint(x: 10_000, y: 900),
                lineNumbers: lineNumbers,
                lineTops: lineTops,
                lineLengths: lineLengths,
                lineHeight: 20,
                codeLeading: leading,
                characterAdvance: advance
            ) == EditorCaret(line: 3, column: 1)
        )
        #expect(
            EditorViewportGeometry.hitTestCaret(
                at: CGPoint(x: leading, y: 10),
                lineNumbers: [],
                lineTops: [],
                lineLengths: [],
                lineHeight: 20,
                codeLeading: leading,
                characterAdvance: advance
            ) == nil
        )
    }

    @Test("Selections normalize in reading order across lines and columns")
    func selectionNormalization() {
        let forward = EditorSelection(
            anchor: EditorCaret(line: 2, column: 3),
            head: EditorCaret(line: 5, column: 1)
        )
        #expect(forward.normalized.start == EditorCaret(line: 2, column: 3))
        #expect(forward.normalized.end == EditorCaret(line: 5, column: 1))
        #expect(!forward.isCollapsed)

        let reversed = EditorSelection(
            anchor: EditorCaret(line: 5, column: 1),
            head: EditorCaret(line: 2, column: 3)
        )
        #expect(reversed.normalized.start == EditorCaret(line: 2, column: 3))
        #expect(reversed.normalized.end == EditorCaret(line: 5, column: 1))

        let sameLineReversed = EditorSelection(
            anchor: EditorCaret(line: 3, column: 9),
            head: EditorCaret(line: 3, column: 4)
        )
        #expect(sameLineReversed.normalized.start == EditorCaret(line: 3, column: 4))
        #expect(sameLineReversed.normalized.end == EditorCaret(line: 3, column: 9))

        let collapsed = EditorSelection(caret: EditorCaret(line: 1, column: 1))
        #expect(collapsed.isCollapsed)
        #expect(collapsed.normalized.start == collapsed.normalized.end)
    }

    @Test("Editor view keeps existing call sites and opt-in caret rendering intact")
    func editorViewDefaultsPreserveExistingRendering() {
        let document = WorkbenchDocument(
            id: "Program.cs",
            fileName: "Program.cs",
            cursorLine: 12,
            cursorColumn: 3,
            scrollOffset: 42
        )
        let view = WorkbenchCodeEditorView(document: document)
        #expect(!view.showsCaret)
        #expect(view.onCaretChange == nil)
        #expect(view.onScrollChange == nil)
        #expect(view.document == document)

        var reportedCaret: (String, Int, Int)?
        var reportedScroll: (String, CGFloat)?
        let interactive = WorkbenchCodeEditorView(
            document: document,
            showsCaret: true,
            onCaretChange: { reportedCaret = ($0, $1, $2) },
            onScrollChange: { reportedScroll = ($0, $1) }
        )
        #expect(interactive.showsCaret)
        interactive.onCaretChange?("Program.cs", 4, 7)
        interactive.onScrollChange?("Program.cs", 90)
        #expect(reportedCaret != nil)
        #expect(reportedCaret?.0 == "Program.cs")
        #expect(reportedCaret?.1 == 4)
        #expect(reportedCaret?.2 == 7)
        #expect(reportedScroll != nil)
        #expect(reportedScroll?.0 == "Program.cs")
        #expect(reportedScroll?.1 == 90)
    }
}
