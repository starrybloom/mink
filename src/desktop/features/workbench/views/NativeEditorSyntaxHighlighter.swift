import AppKit
import Foundation
import MinkDesignSystem

/// Incremental syntax coloring for the native AppKit document editor (`#47`,
/// `#48`).
///
/// The highlighter owns the tokenizer cache and applies only foreground color
/// attributes, so it never changes the document text, invalidates the caret,
/// or triggers the text-change callback that marks a document dirty. On each
/// edit it records the exact character range from the text storage delegate and
/// re-tokenizes only the affected line range (plus lines whose multiline lexer
/// state changed) using `SourceSyntaxTokenizer.tokenizeIncrementally`.
@MainActor
final class NativeEditorSyntaxHighlighter: NSObject, NSTextStorageDelegate {
    private struct PendingEdit {
        let location: Int
        let newLength: Int
        let delta: Int
    }

    private weak var textView: NSTextView?
    private(set) var language: DocumentLanguage = .plainText
    private(set) var hasHighlighted = false
    /// Zero-based range of lines recolored by the most recent incremental
    /// update. Exposed for tests and diagnostics.
    private(set) var lastChangedLineRange: Range<Int>?

    private var tokenization: SourceSyntaxTokenizer.Tokenization?
    private var lineStarts: [Int] = [0]
    private var previousTextLength: Int = 0
    private var pendingEdit: PendingEdit?
    private var sawMultiplePendingEdits = false
    private var isApplyingHighlight = false

    private var syntaxLanguage: SourceSyntaxTokenizer.Language {
        SourceSyntaxTokenizer.Language(documentLanguage: language)
    }

    private var isPlain: Bool {
        syntaxLanguage == .plain
    }

    func attach(to textView: NSTextView) {
        self.textView = textView
        textView.textStorage?.delegate = self
    }

    // MARK: - NSTextStorageDelegate

    nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            guard !isApplyingHighlight else { return }
            if pendingEdit != nil {
                sawMultiplePendingEdits = true
            } else {
                pendingEdit = PendingEdit(
                    location: editedRange.location,
                    newLength: editedRange.length,
                    delta: delta
                )
            }
        }
    }

    // MARK: - Full (re)highlight

    /// Fully tokenizes and colors `text` for `language`, retiring any previous
    /// language's cached tokenization and colors.
    func reset(text: String, language: DocumentLanguage) {
        self.language = language
        pendingEdit = nil
        sawMultiplePendingEdits = false
        let ns = text as NSString
        previousTextLength = ns.length
        lineStarts = SourceSyntaxTokenizer.lineStarts(in: text)
        hasHighlighted = true

        guard let textView, let storage = textView.textStorage else {
            tokenization = nil
            lastChangedLineRange = nil
            return
        }

        if isPlain {
            tokenization = nil
            let range = NSRange(location: 0, length: storage.length)
            lastChangedLineRange = 0..<max(0, lineStarts.count)
            applyBaseColor(range: range, storage: storage, textView: textView)
            applyDiffLineHighlights(tokenization: nil, lineStarts: lineStarts, textView: textView)
            return
        }

        let tokenized = SourceSyntaxTokenizer.tokenizeDocument(
            text: text,
            language: syntaxLanguage
        )
        tokenization = tokenized
        lastChangedLineRange = 0..<tokenized.lines.count
        applyTokenColors(
            lineRange: 0..<tokenized.lines.count,
            tokenization: tokenized,
            text: ns,
            lineStarts: lineStarts,
            storage: storage
        )
        applyDiffLineHighlights(tokenization: tokenized, lineStarts: lineStarts, textView: textView)
        textView.typingAttributes = [
            .font: textView.font ?? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
            .foregroundColor: Self.color(for: .plain, language: language),
        ]
    }

    // MARK: - Incremental edit

    /// Called from the coordinator after a user edit. Uses the recorded
    /// character edit to re-tokenize and recolor only the changed line range.
    func highlightAfterEdit(in textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        let text = textView.string
        let ns = text as NSString
        let newLength = ns.length

        guard hasHighlighted else {
            reset(text: text, language: language)
            return
        }

        if isPlain {
            highlightPlainEdit(text: ns, newLength: newLength, textView: textView, storage: storage)
            return
        }

        guard let pending = pendingEdit,
              !sawMultiplePendingEdits,
              let prepared = prepareIncrementalLineStarts(
                  pending: pending,
                  newText: ns,
                  newLength: newLength
              ),
              let previous = tokenization else {
            // Missing or coalesced edit metadata: rebuild safely.
            let existingLanguage = language
            reset(text: text, language: existingLanguage)
            return
        }

        let editedLineRange = editedTokenLineRange(
            for: pending,
            lineStarts: prepared.starts,
            tokenLineCount: prepared.tokenLineCount
        )
        let result = SourceSyntaxTokenizer.tokenizeIncrementally(
            previous: previous,
            text: text,
            language: syntaxLanguage,
            editedLineRange: editedLineRange,
            lineStarts: prepared.starts
        )

        lineStarts = prepared.starts
        previousTextLength = newLength
        pendingEdit = nil
        sawMultiplePendingEdits = false
        tokenization = result.tokenization
        lastChangedLineRange = result.changedLines

        applyTokenColors(
            lineRange: result.changedLines,
            tokenization: result.tokenization,
            text: ns,
            lineStarts: prepared.starts,
            storage: storage
        )
        applyDiffLineHighlights(
            tokenization: result.tokenization,
            lineStarts: prepared.starts,
            textView: textView
        )
    }

    private func highlightPlainEdit(
        text ns: NSString,
        newLength: Int,
        textView: NSTextView,
        storage: NSTextStorage
    ) {
        let pending = sawMultiplePendingEdits ? nil : pendingEdit
        if let pending,
           let prepared = prepareIncrementalLineStarts(
               pending: pending,
               newText: ns,
               newLength: newLength
           ) {
            let editedRange = editedTokenLineRange(
                for: pending,
                lineStarts: prepared.starts,
                tokenLineCount: prepared.tokenLineCount
            )
            lineStarts = prepared.starts
            previousTextLength = newLength
            pendingEdit = nil
            sawMultiplePendingEdits = false
            let characterRange = contentRange(
                forLines: editedRange,
                lineStarts: prepared.starts,
                textLength: newLength,
                in: ns
            )
            lastChangedLineRange = editedRange
            applyBaseColor(range: characterRange, storage: storage, textView: textView)
        } else {
            previousTextLength = newLength
            lineStarts = SourceSyntaxTokenizer.lineStarts(in: ns as String)
            pendingEdit = nil
            sawMultiplePendingEdits = false
            lastChangedLineRange = 0..<max(0, lineStarts.count)
            applyBaseColor(
                range: NSRange(location: 0, length: storage.length),
                storage: storage,
                textView: textView
            )
        }
    }

    // MARK: - Line starts and edited range

    private func prepareIncrementalLineStarts(
        pending: PendingEdit,
        newText ns: NSString,
        newLength: Int
    ) -> (starts: [Int], tokenLineCount: Int)? {
        let oldLength = pending.newLength - pending.delta
        guard oldLength >= 0,
              pending.location >= 0,
              pending.newLength >= 0,
              pending.location + oldLength <= previousTextLength,
              pending.location + pending.newLength <= newLength,
              previousTextLength + pending.delta == newLength,
              !lineStarts.isEmpty else {
            return nil
        }
        let oldRangeEnd = pending.location + oldLength
        let oldStartLine = lineIndex(forUTF16Location: pending.location, starts: lineStarts)
        let oldEndLine = lineIndex(forUTF16Location: oldRangeEnd, starts: lineStarts)
        let startIndex = min(max(oldStartLine, 0), lineStarts.count - 1)
        let endIndex = min(max(oldEndLine, startIndex), lineStarts.count - 1)

        var newStarts: [Int] = []
        newStarts.reserveCapacity(lineStarts.count + 2)
        newStarts.append(contentsOf: lineStarts[0...startIndex])

        let regionStart = lineStarts[startIndex]
        let hasTrailingOldLine = endIndex + 1 < lineStarts.count
        let nextUnchangedOldStart = hasTrailingOldLine ? lineStarts[endIndex + 1] : previousTextLength
        let shiftedNext = nextUnchangedOldStart + pending.delta
        guard shiftedNext >= regionStart, shiftedNext <= newLength else {
            return nil
        }

        var index = regionStart
        while index < shiftedNext {
            let unit = ns.character(at: index)
            if unit == 0x000D {
                index += 1
                if index < shiftedNext, ns.character(at: index) == 0x000A {
                    index += 1
                }
                if index < shiftedNext || !hasTrailingOldLine {
                    if index <= shiftedNext, index > newStarts[newStarts.count - 1] {
                        newStarts.append(index)
                    }
                }
            } else if unit == 0x000A {
                index += 1
                if index < shiftedNext || !hasTrailingOldLine {
                    if index <= shiftedNext, index > newStarts[newStarts.count - 1] {
                        newStarts.append(index)
                    }
                }
            } else {
                index += 1
            }
        }

        if hasTrailingOldLine {
            for oldStart in lineStarts[(endIndex + 1)...] {
                let shifted = oldStart + pending.delta
                if shifted > newStarts[newStarts.count - 1] {
                    newStarts.append(shifted)
                }
            }
        }

        return (
            starts: newStarts,
            tokenLineCount: Self.tokenLineCount(newLength: newLength, starts: newStarts, ns: ns)
        )
    }

    private func editedTokenLineRange(
        for pending: PendingEdit,
        lineStarts starts: [Int],
        tokenLineCount: Int
    ) -> Range<Int> {
        let startLine = lineIndex(forUTF16Location: pending.location, starts: starts)
        let endPosition = pending.location + pending.newLength
        let endLine = lineIndex(forUTF16Location: endPosition, starts: starts)
        let lower = min(startLine, tokenLineCount)
        let upper = max(lower, min(endLine + 1, tokenLineCount))
        return lower..<upper
    }

    private static func tokenLineCount(
        newLength: Int,
        starts: [Int],
        ns: NSString
    ) -> Int {
        guard newLength > 0, !starts.isEmpty else { return 0 }
        let last = ns.character(at: newLength - 1)
        let endsWithBreak = last == 0x000A || last == 0x000D
        return max(0, starts.count - (endsWithBreak ? 1 : 0))
    }

    private func lineIndex(forUTF16Location location: Int, starts: [Int]) -> Int {
        guard !starts.isEmpty else { return 0 }
        let clamped = max(0, location)
        var low = 0
        var high = starts.count
        while low < high {
            let mid = low + (high - low) / 2
            if starts[mid] <= clamped {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return max(0, min(starts.count - 1, low - 1))
    }

    // MARK: - Applying colors

    private func applyBaseColor(
        range: NSRange,
        storage: NSTextStorage,
        textView: NSTextView
    ) {
        guard range.length > 0 else { return }
        isApplyingHighlight = true
        defer { isApplyingHighlight = false }
        storage.beginEditing()
        storage.addAttribute(
            .foregroundColor,
            value: MinkPalette.code.dynamicNSColor,
            range: range
        )
        storage.endEditing()
        textView.typingAttributes = [
            .font: textView.font ?? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
            .foregroundColor: MinkPalette.code.dynamicNSColor,
        ]
    }

    private func applyTokenColors(
        lineRange: Range<Int>,
        tokenization: SourceSyntaxTokenizer.Tokenization,
        text ns: NSString,
        lineStarts starts: [Int],
        storage: NSTextStorage
    ) {
        let first = max(0, lineRange.lowerBound)
        let last = min(lineRange.upperBound, tokenization.lines.count)
        guard first < last else { return }

        isApplyingHighlight = true
        defer { isApplyingHighlight = false }
        storage.beginEditing()
        for lineIndex in first..<last {
            let content = contentRange(
                at: lineIndex,
                lineStarts: starts,
                textLength: ns.length,
                in: ns
            )
            guard content.length > 0 else { continue }
            let raw = ns.substring(with: content)
            applyTokens(
                tokenization.lines[lineIndex].tokens,
                rawLine: raw,
                baseLocation: content.location,
                storage: storage
            )
        }
        storage.endEditing()
    }

    private func applyTokens(
        _ tokens: [SyntaxToken],
        rawLine: String,
        baseLocation: Int,
        storage: NSTextStorage
    ) {
        guard !tokens.isEmpty else { return }
        var needsMapping = false
        for scalar in rawLine.unicodeScalars where scalar.value > 0x7F {
            needsMapping = true
            break
        }
        if !needsMapping && rawLine.contains("\t") {
            needsMapping = true
        }

        var boundaries: [Int] = []
        if needsMapping {
            var expandedCount = 0
            for ch in rawLine {
                expandedCount += ch == "\t" ? 4 : 1
            }
            boundaries.reserveCapacity(expandedCount + 1)
            boundaries.append(0)
            var utf16 = 0
            for ch in rawLine {
                let width = ch == "\t" ? 4 : 1
                utf16 += ch.utf16.count
                for _ in 0..<width {
                    boundaries.append(utf16)
                }
            }
        }

        var expandedColumn = 0
        for token in tokens {
            let endColumn = expandedColumn + token.text.count
            let startOffset: Int
            let endOffset: Int
            if needsMapping {
                guard expandedColumn < boundaries.count, endColumn < boundaries.count else {
                    expandedColumn = endColumn
                    continue
                }
                startOffset = boundaries[expandedColumn]
                endOffset = boundaries[endColumn]
            } else {
                startOffset = expandedColumn
                endOffset = endColumn
            }
            if endOffset > startOffset {
                let range = NSRange(
                    location: baseLocation + startOffset,
                    length: endOffset - startOffset
                )
                storage.addAttribute(
                    .foregroundColor,
                    value: Self.color(for: token.kind, language: language),
                    range: range
                )
            }
            expandedColumn = endColumn
        }
    }

    private func contentRange(
        forLines lineRange: Range<Int>,
        lineStarts starts: [Int],
        textLength: Int,
        in ns: NSString
    ) -> NSRange {
        guard !lineRange.isEmpty, !starts.isEmpty else {
            return NSRange(location: 0, length: 0)
        }
        let first = min(max(lineRange.lowerBound, 0), starts.count - 1)
        let lastLine = min(max(lineRange.upperBound - 1, first), starts.count - 1)
        let start = starts[first]
        let end = contentEnd(
            at: lastLine,
            lineStarts: starts,
            textLength: textLength,
            in: ns
        )
        return NSRange(location: start, length: max(0, end - start))
    }

    private func contentRange(
        at lineIndex: Int,
        lineStarts starts: [Int],
        textLength: Int,
        in ns: NSString
    ) -> NSRange {
        guard lineIndex >= 0, lineIndex < starts.count else {
            return NSRange(location: 0, length: 0)
        }
        let start = starts[lineIndex]
        let end = contentEnd(
            at: lineIndex,
            lineStarts: starts,
            textLength: textLength,
            in: ns
        )
        return NSRange(location: start, length: max(0, end - start))
    }

    private func contentEnd(
        at lineIndex: Int,
        lineStarts starts: [Int],
        textLength: Int,
        in ns: NSString
    ) -> Int {
        guard lineIndex >= 0, lineIndex < starts.count else { return textLength }
        let start = starts[lineIndex]
        var end = lineIndex + 1 < starts.count ? starts[lineIndex + 1] : textLength
        guard end > start else { return start }
        if end - 2 >= start,
           ns.character(at: end - 2) == 0x000D,
           ns.character(at: end - 1) == 0x000A {
            end -= 2
        } else if end - 1 >= start {
            let last = ns.character(at: end - 1)
            if last == 0x000A || last == 0x000D {
                end -= 1
            }
        }
        return end
    }

    private func applyDiffLineHighlights(
        tokenization: SourceSyntaxTokenizer.Tokenization?,
        lineStarts: [Int],
        textView: NSTextView
    ) {
        guard let layoutManager = textView.layoutManager as? DocumentEditorLayoutManager else {
            return
        }
        guard syntaxLanguage == .patch, let tokenization else {
            layoutManager.setDiffLineHighlights([:], lineStarts: [])
            return
        }
        var highlights: [Int: CodeLine.LineHighlightKind] = [:]
        for (index, line) in tokenization.lines.enumerated() where line.highlightKind != .none {
            highlights[index] = line.highlightKind
        }
        layoutManager.setDiffLineHighlights(highlights, lineStarts: lineStarts)
    }

    // MARK: - Palette mapping (matches WorkbenchCodeEditorView)

    /// Companion languages use the Pencil VS Code Dark/Light Modern palette
    /// (`PFnjf`/`ccAkP`), while C# keeps Mink's existing syntax palette.
    static func usesCompanionPalette(for language: DocumentLanguage) -> Bool {
        switch language {
        case .xml, .msbuild, .razor, .json, .jsonc, .yaml, .toml,
             .html, .css, .javascript, .jsx, .typescript, .tsx,
             .markdown, .sql, .graphql, .protobuf, .shell, .dockerfile, .patch:
            return true
        default:
            return false
        }
    }

    static func color(for kind: SyntaxToken.Kind) -> NSColor {
        color(for: kind, language: .csharp)
    }

    static func color(for kind: SyntaxToken.Kind, language: DocumentLanguage) -> NSColor {
        if usesCompanionPalette(for: language) {
            return companionColor(for: kind)
        }
        switch kind {
        case .plain:
            return MinkPalette.code.dynamicNSColor
        case .keyword:
            return MinkPalette.keyword.dynamicNSColor
        case .activeKeyword:
            return activeKeywordToken.dynamicNSColor
        case .type:
            return MinkPalette.type.dynamicNSColor
        case .symbol:
            return MinkPalette.symbol.dynamicNSColor
        case .interface:
            return MinkPalette.interface.dynamicNSColor
        case .method:
            return MinkPalette.method.dynamicNSColor
        case .flow:
            return MinkPalette.flow.dynamicNSColor
        case .number:
            return MinkPalette.number.dynamicNSColor
        case .string:
            return MinkPalette.string.dynamicNSColor
        case .comment:
            return MinkPalette.comment.dynamicNSColor
        case .tag:
            return MinkPalette.vscTag.dynamicNSColor
        case .attribute:
            return MinkPalette.vscAttribute.dynamicNSColor
        case .punctuation:
            return MinkPalette.vscPunct.dynamicNSColor
        case .constant:
            return MinkPalette.vscConstant.dynamicNSColor
        case .diffAdded:
            return MinkPalette.vscAdded.dynamicNSColor
        case .diffRemoved:
            return MinkPalette.vscRemoved.dynamicNSColor
        case .diffHeader:
            return MinkPalette.vscComment.dynamicNSColor
        }
    }

    private static func companionColor(for kind: SyntaxToken.Kind) -> NSColor {
        switch kind {
        case .plain:
            return MinkPalette.vscForeground.dynamicNSColor
        case .keyword, .activeKeyword:
            return MinkPalette.vscKeyword.dynamicNSColor
        case .flow:
            return MinkPalette.vscControl.dynamicNSColor
        case .type, .interface:
            return MinkPalette.vscType.dynamicNSColor
        case .method:
            return MinkPalette.vscFunction.dynamicNSColor
        case .symbol:
            return MinkPalette.vscVariable.dynamicNSColor
        case .constant:
            return MinkPalette.vscConstant.dynamicNSColor
        case .number:
            return MinkPalette.vscNumber.dynamicNSColor
        case .string:
            return MinkPalette.vscString.dynamicNSColor
        case .comment, .diffHeader:
            return MinkPalette.vscComment.dynamicNSColor
        case .tag:
            return MinkPalette.vscTag.dynamicNSColor
        case .attribute:
            return MinkPalette.vscAttribute.dynamicNSColor
        case .punctuation:
            return MinkPalette.vscPunct.dynamicNSColor
        case .diffAdded:
            return MinkPalette.vscAdded.dynamicNSColor
        case .diffRemoved:
            return MinkPalette.vscRemoved.dynamicNSColor
        }
    }

    /// Matches `WorkbenchColors.activeKeyword` in `WorkbenchCodeEditorView`.
    private static let activeKeywordToken = MinkColorToken(
        lightHex: "#0000C5",
        darkHex: "#85C4F6"
    )
}
