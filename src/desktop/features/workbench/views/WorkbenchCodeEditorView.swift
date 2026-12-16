import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// Source editor surface: JetBrains Mono syntax tokens, gutters, CodeLens
/// metadata, inline debugger hints, paused statement wash and context pill.
@MainActor
public struct WorkbenchCodeEditorView: View {
    public let document: WorkbenchDocument

    public init(document: WorkbenchDocument) {
        self.document = document
    }

    private static let lineHeight: CGFloat = 20
    private static let codeLensSpacing: CGFloat = 30
    private static let codeLeading: CGFloat = 80
    private static let characterAdvance: CGFloat = 9

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let tops = Self.lineTops(for: document)
            let maxLineBottom = (document.codeLines.last.flatMap { tops[$0.number] } ?? 0)
                + Self.lineHeight + 11
            let maxCodeChars = document.codeLines.map { $0.text.count }.max() ?? 0
            let maxCodeEndX = Self.codeLeading + CGFloat(maxCodeChars) * Self.characterAdvance + 40
            let maxHintEndX = document.inlineDebugHints
                .map { $0.xOffset + CGFloat($0.text.count) * 8.0 + 40 }
                .max() ?? 0
            let pausedPillRight: CGFloat = {
                guard let pausedLine = document.pausedLine else { return 0 }
                let pillX = Self.pausedPillX(for: document, pausedLine: pausedLine, viewportWidth: width)
                return pillX + 230
            }()
            let contentWidth = max(width, max(maxCodeEndX, max(maxHintEndX, pausedPillRight)))
            let contentHeight = max(height, maxLineBottom)
            let showsScrollThumb = !document.codeLines.isEmpty
                && (document.codeLines.count >= 20 || maxLineBottom > height)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                ScrollView([.vertical, .horizontal], showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        // Indentation guides
                        ForEach(document.editorGuides) { guide in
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
                        if let pausedLine = document.pausedLine, let pausedTop = tops[pausedLine] {
                            pausedWash(width: contentWidth, y: pausedTop)
                        }

                        // Lines (gutter, fold chevrons, breakpoints, tokens, hints)
                        editorTextCanvas(
                            tops: tops,
                            contentWidth: contentWidth,
                            contentHeight: contentHeight
                        )

                        ForEach(document.codeLines) { line in
                            let top = tops[line.number] ?? 0
                            foldChevronView(line: line, top: top)
                            breakpointView(line: line, top: top)
                            nextStatementView(line: line, top: top)
                        }

                        // CodeLens rows
                        ForEach(document.codeLensLines) { lens in
                            codeLensView(lens: lens, tops: tops)
                        }

                        // Paused context pill
                        if let pausedLine = document.pausedLine, let pausedTop = tops[pausedLine] {
                            let pillX = Self.pausedPillX(
                                for: document,
                                pausedLine: pausedLine,
                                viewportWidth: width
                            )
                            pausedContextPill(x: pillX, top: pausedTop)
                        }
                    }
                    .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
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

    private func editorTextCanvas(
        tops: [Int: CGFloat],
        contentWidth: CGFloat,
        contentHeight: CGFloat
    ) -> some View {
        let pausedLine = document.pausedLine
        let hintsByLine = Dictionary(grouping: document.inlineDebugHints, by: \.lineNumber)
        let lines = document.codeLines
        let scheme = colorScheme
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
                cgContext.translateBy(x: 0, y: size.height)
                cgContext.scaleBy(x: 1, y: -1)
                cgContext.textMatrix = .identity

                func drawText(
                    _ string: String,
                    font: NSFont,
                    ascent: CGFloat,
                    color: CGColor,
                    x: CGFloat,
                    topY: CGFloat,
                    rightAlign: Bool = false
                ) {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: color,
                    ]
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
                    let drawX: CGFloat
                    if rightAlign {
                        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                        drawX = x - width
                    } else {
                        drawX = x
                    }
                    let baselineY = size.height - (topY + ascent - 0.5)
                    cgContext.textPosition = CGPoint(x: drawX, y: baselineY)
                    CTLineDraw(line, cgContext)
                }

                for line in lines {
                    let top = tops[line.number] ?? 0
                    let isPaused = pausedLine == line.number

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
                        if !token.text.isEmpty {
                            let x = Self.codeLeading + CGFloat(column) * Self.characterAdvance
                            let color = tokenColors[token.kind] ?? gutterCG
                            drawText(
                                token.text,
                                font: mono15,
                                ascent: mono15Ascent,
                                color: color,
                                x: x,
                                topY: top
                            )
                        }
                        column += token.text.count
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
                }

                cgContext.restoreGState()
            }
        }
        .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
        .allowsHitTesting(false)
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
