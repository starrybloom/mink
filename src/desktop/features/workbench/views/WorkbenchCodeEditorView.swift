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

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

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
                    pausedWash(width: width, y: pausedTop)
                }

                // Custom scroll thumb
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(MinkPalette.scrollThumb.color)
                    .frame(width: 6, height: 284)
                    .offset(x: width - 10, y: 83)

                // Lines (gutter, fold chevrons, breakpoints, tokens, hints)
                ForEach(document.codeLines) { line in
                    let top = tops[line.number] ?? 0
                    lineNumberView(line: line, top: top)
                    foldChevronView(line: line, top: top)
                    breakpointView(line: line, top: top)
                    nextStatementView(line: line, top: top)
                    tokensView(line: line, top: top)
                    inlineHintView(line: line, top: top)
                }

                // CodeLens rows
                ForEach(document.codeLensLines) { lens in
                    codeLensView(lens: lens, tops: tops)
                }

                // Paused context pill
                if let pausedLine = document.pausedLine, let pausedTop = tops[pausedLine] {
                    pausedContextPill(width: width, top: pausedTop)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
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
    private func pausedContextPill(width: CGFloat, top: CGFloat) -> some View {
        WorkbenchIcon(
            .pause,
            x: width - 230,
            y: top + 3,
            width: 14,
            height: 14,
            tint: WorkbenchColors.pausedThreadText
        )
        WorkbenchLabel(
            text: "Thread 1",
            x: width - 210,
            y: top + 2,
            font: WorkbenchFonts.ui12Medium,
            color: WorkbenchColors.pausedThreadText
        )
        Rectangle()
            .fill(MinkPalette.contextSeparator.color)
            .frame(width: 1, height: 12)
            .offset(x: width - 146, y: top + 4)
        Circle()
            .fill(MinkPalette.breakpointIndicator.color)
            .frame(width: 6, height: 6)
            .offset(x: width - 130, y: top + 7)
        WorkbenchLabel(
            text: "Breakpoint 1",
            x: width - 115,
            y: top + 2,
            font: WorkbenchFonts.ui12Medium,
            color: WorkbenchColors.breakpointLabel
        )
    }

    // MARK: - Gutter

    @ViewBuilder
    private func lineNumberView(line: CodeLine, top: CGFloat) -> some View {
        let isPaused = document.pausedLine == line.number
        WorkbenchLabel(
            text: "\(line.number)",
            x: 39,
            y: top + 1,
            font: isPaused ? WorkbenchFonts.mono13Semibold : WorkbenchFonts.mono13Regular,
            color: isPaused ? MinkPalette.paused.color : MinkPalette.gutter.color,
            width: 16,
            height: 17,
            alignment: .trailing
        )
    }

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

    // MARK: - Tokens

    @ViewBuilder
    private func tokensView(line: CodeLine, top: CGFloat) -> some View {
        let runs = tokenRuns(for: line)
        ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
            Text(run.text)
                .font(WorkbenchFonts.mono15Regular)
                .foregroundStyle(tokenColor(run.kind))
                .lineLimit(1)
                .fixedSize()
                .drawingGroup()
                .offset(
                    x: Self.codeLeading + CGFloat(run.column) * Self.characterAdvance,
                    y: top
                )
        }
    }

    private struct TokenRun {
        let text: String
        let kind: SyntaxToken.Kind
        let column: Int
    }

    private func tokenRuns(for line: CodeLine) -> [TokenRun] {
        var runs: [TokenRun] = []
        var column = 0
        for token in line.tokens {
            runs.append(TokenRun(text: token.text, kind: token.kind, column: column))
            column += token.text.count
        }
        return runs
    }

    private func tokenColor(_ kind: SyntaxToken.Kind) -> Color {
        switch kind {
        case .plain:
            return MinkPalette.code.color
        case .keyword:
            return MinkPalette.keyword.color
        case .activeKeyword:
            return WorkbenchColors.activeKeyword
        case .type:
            return MinkPalette.type.color
        case .symbol:
            return MinkPalette.symbol.color
        case .interface:
            return MinkPalette.interface.color
        case .method:
            return MinkPalette.method.color
        case .flow:
            return MinkPalette.flow.color
        case .number:
            return MinkPalette.number.color
        case .string:
            return MinkPalette.string.color
        case .comment:
            return MinkPalette.comment.color
        }
    }

    // MARK: - Inline hints and CodeLens

    @ViewBuilder
    private func inlineHintView(line: CodeLine, top: CGFloat) -> some View {
        ForEach(document.inlineDebugHints.filter { $0.lineNumber == line.number }) { hint in
            Text(hint.text)
                .font(WorkbenchFonts.mono13Regular)
                .foregroundStyle(MinkPalette.inlineDebug.color)
                .lineLimit(1)
                .fixedSize()
                .drawingGroup()
                .offset(x: hint.xOffset, y: top + 1)
        }
    }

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
                font: WorkbenchFonts.ui12Regular,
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
                font: WorkbenchFonts.ui12Regular,
                color: WorkbenchColors.codeLensPass
            )
            if let actions = lens.actionsText {
                WorkbenchLabel(
                    text: actions,
                    x: xBase + 229,
                    y: y,
                    font: WorkbenchFonts.ui12Regular,
                    color: WorkbenchColors.codeLensActions
                )
            }
        } else {
            WorkbenchLabel(
                text: lens.leadingText,
                x: xBase,
                y: y,
                font: WorkbenchFonts.ui12Regular,
                color: WorkbenchColors.codeLensMuted
            )
        }
    }
}
