import MinkDesignSystem
import SwiftUI

/// Bounded inline preview of a declaration anchored below the caller (#77),
/// matching the Pencil `Peek Definition · Single` component (548×140).
@MainActor
struct PeekDefinitionView: View {
    let model: WorkbenchViewModel
    let peek: PeekPresentation
    let availableWidth: CGFloat

    @FocusState private var focused: Bool

    static let panelWidth: CGFloat = 548
    static let panelHeight: CGFloat = 140
    static let headerHeight: CGFloat = 29
    static let bodyHeight: CGFloat = 89
    static let footerHeight: CGFloat = 22
    static let lineHeight: CGFloat = 20
    static let visibleLineCount = 4
    static var characterAdvance: CGFloat {
        max(7, MinkTypography.measuredTextWidth("0", font: WorkbenchNSFonts.mono15Regular))
    }

    private var panelWidth: CGFloat {
        max(280, min(Self.panelWidth, availableWidth - 16))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(width: panelWidth, height: Self.headerHeight)
            bodyContent
                .frame(width: panelWidth, height: Self.bodyHeight, alignment: .topLeading)
            Text("Esc  Close preview")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .padding(.leading, 54)
                .frame(width: panelWidth, height: Self.footerHeight, alignment: .leading)
        }
        .frame(width: panelWidth, height: Self.panelHeight, alignment: .topLeading)
        .background(MinkPalette.rail.color)
        .overlay(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 1, height: Self.panelHeight - Self.headerHeight)
                .offset(x: 41, y: Self.headerHeight)
                .accessibilityHidden(true)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(MinkPalette.link.color, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.escape) {
            model.dismissNavigationPeek()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Peek Definition, \(peek.target.fileName), line \(peek.target.displayLine)")
        .accessibilityIdentifier("navigation.peek")
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("C#")
                .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.pass.color)
            Text(peek.title)
                .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .padding(.leading, 7)
            Text(peek.headerContext)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, 10)
            Spacer(minLength: 8)
            Button {
                Task { await model.openPeekInEditor() }
            } label: {
                HStack(spacing: 6) {
                    MinkIcon(.externalLink, size: 14, tint: MinkPalette.link.color)
                    Text("Open in Editor")
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.link.color)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open in Editor")
            .accessibilityIdentifier("navigation.peek.openInEditor")
            Button {
                model.dismissNavigationPeek()
            } label: {
                MinkIcon(.x, size: 15, tint: MinkPalette.sub.color)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 10)
            .accessibilityLabel("Close preview")
            .accessibilityIdentifier("navigation.peek.close")
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(width: panelWidth, height: Self.headerHeight)
        .background(MinkPalette.bar.color)
    }

    private var bodyContent: some View {
        let lines = peek.lines
        let tokens = PeekSyntax.tokenLines(for: lines, startLine: peek.startLine)
        let targetLineIndex = peek.target.line - peek.startLine
        let overflow = lines.count > Self.visibleLineCount
        return ZStack(alignment: .topLeading) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, _ in
                        lineRow(
                            index: index,
                            tokens: tokens[index],
                            highlighted: index == targetLineIndex
                        )
                        .frame(width: panelWidth, height: Self.lineHeight, alignment: .topLeading)
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 3)
            }
            .frame(width: panelWidth, height: Self.bodyHeight, alignment: .topLeading)

            if overflow {
                let ratio = CGFloat(Self.visibleLineCount) / CGFloat(max(1, lines.count))
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(MinkPalette.line.color)
                    .frame(width: 4, height: max(28, Self.bodyHeight * ratio))
                    .offset(x: panelWidth - 8, y: 9)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Lines \(peek.startLine + 1) to \(peek.startLine + max(1, lines.count)), \(peek.target.fileName)"
        )
    }

    private func lineRow(index: Int, tokens: [SyntaxToken], highlighted: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            if highlighted {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: panelWidth, height: Self.lineHeight)
            }
            if let range = peek.highlightRange(forLineIndex: index) {
                Rectangle()
                    .fill(MinkPalette.selection.color)
                    .frame(
                        width: CGFloat(range.length) * Self.characterAdvance,
                        height: Self.lineHeight
                    )
                    .offset(x: 54 + CGFloat(range.start) * Self.characterAdvance, y: 0)
            }
            WorkbenchLabel(
                text: "\(peek.startLine + index + 1)",
                x: 13,
                y: 2,
                font: WorkbenchNSFonts.mono13Regular,
                color: MinkPalette.gutter.color,
                width: 24,
                lineLimit: 1,
                accessibilityHidden: true
            )
            ForEach(Array(tokens.enumerated()), id: \.offset) { tokenIndex, token in
                if !token.text.trimmingCharacters(in: .whitespaces).isEmpty {
                    WorkbenchLabel(
                        text: token.text,
                        x: 54 + CGFloat(PeekSyntax.column(of: tokenIndex, in: tokens)) * Self.characterAdvance,
                        y: 0,
                        font: WorkbenchNSFonts.mono15Regular,
                        color: PeekSyntax.color(for: token.kind),
                        width: nil,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
            }
        }
        .clipped()
    }
}

@MainActor
enum PeekSyntax {
    static func tokenLines(for lines: [String], startLine: Int) -> [[SyntaxToken]] {
        let joined = lines.joined(separator: "\n")
        let tokenized = SourceSyntaxTokenizer.tokenize(text: joined, documentLanguage: .csharp)
        return lines.enumerated().map { index, line in
            if index < tokenized.count {
                let tokens = tokenized[index].tokens
                if tokens.map(\.text).joined() == line {
                    return tokens
                }
            }
            return line.isEmpty ? [] : [SyntaxToken(line, .plain)]
        }
    }

    static func column(of tokenIndex: Int, in tokens: [SyntaxToken]) -> Int {
        guard tokenIndex > 0 else { return 0 }
        return tokens[0..<min(tokenIndex, tokens.count)]
            .reduce(0) { $0 + $1.text.utf16.count }
    }

    static func color(for kind: SyntaxToken.Kind) -> Color {
        switch kind {
        case .plain: return MinkPalette.code.color
        case .keyword: return MinkPalette.keyword.color
        case .activeKeyword: return WorkbenchColors.activeKeyword
        case .type: return MinkPalette.type.color
        case .symbol: return MinkPalette.symbol.color
        case .interface: return MinkPalette.interface.color
        case .method: return MinkPalette.method.color
        case .flow: return MinkPalette.flow.color
        case .number: return MinkPalette.number.color
        case .string: return MinkPalette.string.color
        case .comment: return MinkPalette.comment.color
        case .tag: return MinkPalette.keyword.color
        case .attribute: return MinkPalette.symbol.color
        case .punctuation: return MinkPalette.code.color
        case .constant: return MinkPalette.number.color
        case .diffAdded: return MinkPalette.string.color
        case .diffRemoved: return MinkPalette.keyword.color
        case .diffHeader: return MinkPalette.comment.color
        }
    }
}
