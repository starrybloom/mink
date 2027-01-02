import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import Observation
import SwiftUI

/// True when the key window's first responder is a text-entry field editor
/// rather than the code editor, so Option-key text shortcuts reach the text system (#856).
@MainActor
public func isTextEntryFieldResponder(_ responder: Any?) -> Bool {
    if let textView = responder as? NSTextView {
        return !(textView is NativeDocumentTextView)
    }
    return responder is NSTextField
}

// MARK: - Text mapping helpers

/// Pure text/line-ending helpers shared by the native editor and its tests.
/// All offsets are UTF-16 offsets so they map directly onto TextKit ranges.
enum DocumentEditorText {
    /// Resolves the line ending used for new Return presses. A recognized
    /// document line-ending name wins; otherwise the first line break in the
    /// text is used, falling back to LF for empty/unknown documents.
    static func resolveLineEnding(named name: String, text: String) -> String {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "CRLF", "CR+LF":
            return "\r\n"
        case "CR":
            return "\r"
        case "LF", "UNIX":
            return "\n"
        default:
            return detectedLineEnding(in: text)
        }
    }

    static func detectedLineEnding(in text: String) -> String {
        let ns = text as NSString
        var index = 0
        while index < ns.length {
            let unit = ns.character(at: index)
            if unit == 0x000D {
                if index + 1 < ns.length, ns.character(at: index + 1) == 0x000A {
                    return "\r\n"
                }
                return "\r"
            }
            if unit == 0x000A {
                return "\n"
            }
            index += 1
        }
        return "\n"
    }

    static func fallbackText(for document: WorkbenchDocument) -> String {
        let ending = resolveLineEnding(named: document.lineEnding, text: "")
        return document.codeLines.map(\.text).joined(separator: ending)
    }

    /// Resolves the text the native editor should show. Documents with a
    /// non-nil `editableText` are editable; otherwise the display-only source
    /// lines are reconstructed from the document model.
    static func resolvedText(for document: WorkbenchDocument) -> (text: String, isEditable: Bool) {
        if let editableText = document.editableText {
            return (editableText, true)
        }
        return (fallbackText(for: document), false)
    }

    /// UTF-16 start offset of every logical line. CRLF counts as one break,
    /// standalone CR and LF each count as one break, and a trailing break
    /// yields a final empty line.
    static func lineStarts(in text: String) -> [Int] {
        lineStarts(in: text as NSString)
    }

    /// UTF-16 start offset of every logical line in an `NSString` without
    /// bridging/copying the caller's text storage.
    static func lineStarts(in ns: NSString) -> [Int] {
        let length = ns.length
        var starts = [0]
        var index = 0
        while index < length {
            let unit = ns.character(at: index)
            if unit == 0x000D {
                index += 1
                if index < length, ns.character(at: index) == 0x000A {
                    index += 1
                }
                starts.append(index)
            } else if unit == 0x000A {
                index += 1
                starts.append(index)
            } else {
                index += 1
            }
        }
        return starts
    }

    static func lineIndex(forUTF16Location location: Int, lineStarts: [Int]) -> Int {
        guard !lineStarts.isEmpty else { return 0 }
        let clamped = max(0, location)
        var low = 0
        var high = lineStarts.count
        while low < high {
            let mid = low + (high - low) / 2
            if lineStarts[mid] <= clamped {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return max(0, min(lineStarts.count - 1, low - 1))
    }

    static func lineNumber(forUTF16Location location: Int, lineStarts: [Int]) -> Int {
        lineIndex(forUTF16Location: location, lineStarts: lineStarts) + 1
    }

    /// 1-based line and grapheme-based column for a UTF-16 location.
    static func lineColumn(
        forUTF16Location location: Int,
        in text: String, cachedStarts: [Int]? = nil
    ) -> (line: Int, column: Int) {
        let ns = text as NSString
        let starts = cachedStarts ?? lineStarts(in: text)
        let index = lineIndex(forUTF16Location: location, lineStarts: starts)
        let lineStart = starts[index]
        let nextStart = index + 1 < starts.count ? starts[index + 1] : ns.length
        let contentEnd = lineContentEnd(
            lineStart: lineStart,
            nextLineStart: nextStart,
            in: ns
        )
        let clampedLocation = min(max(location, lineStart), contentEnd)
        let prefixLength = max(0, clampedLocation - lineStart)
        let prefix = prefixLength > 0
            ? ns.substring(with: NSRange(location: lineStart, length: prefixLength))
            : ""
        return (index + 1, prefix.count + 1)
    }

    /// UTF-16 location for a 1-based line and grapheme-based column, clamped
    /// to the line's content (before its line ending).
    static func utf16Location(line: Int, column: Int, in text: String) -> Int {
        let ns = text as NSString
        let starts = lineStarts(in: text)
        guard !starts.isEmpty else { return 0 }
        let index = min(max(line - 1, 0), starts.count - 1)
        let lineStart = starts[index]
        let nextStart = index + 1 < starts.count ? starts[index + 1] : ns.length
        let contentEnd = lineContentEnd(
            lineStart: lineStart,
            nextLineStart: nextStart,
            in: ns
        )
        let contentLength = max(0, contentEnd - lineStart)
        let content = contentLength > 0
            ? ns.substring(with: NSRange(location: lineStart, length: contentLength))
            : ""
        let targetColumn = min(max(column - 1, 0), content.count)
        guard targetColumn > 0 else { return lineStart }
        let boundary = content.index(content.startIndex, offsetBy: targetColumn)
        return lineStart + content[..<boundary].utf16.count
    }

    static func clampedSelection(_ range: NSRange, in text: String) -> NSRange {
        let length = (text as NSString).length
        if range.location == NSNotFound {
            return NSRange(location: length, length: 0)
        }
        let location = min(max(0, range.location), length)
        let maxLength = length - location
        let selectionLength = min(max(0, range.length), maxLength)
        return NSRange(location: location, length: selectionLength)
    }

    static func utf16Selection(line: Int, column: Int, in text: String) -> NSRange {
        NSRange(
            location: utf16Location(line: line, column: column, in: text),
            length: 0
        )
    }

    /// Minimal UTF-16 replacement that turns `old` into `new` (`#79`).
    /// Review proposals carry complete before/after text; replacing only the
    /// differing span keeps large documents cheap while preserving exact text.
    static func reviewReplacement(
        from old: String,
        to new: String
    ) -> (range: NSRange, replacement: String)? {
        let oldNS = old as NSString
        let newNS = new as NSString
        let oldLength = oldNS.length
        let newLength = newNS.length
        var prefix = 0
        while prefix < oldLength, prefix < newLength,
              oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }
        if prefix == oldLength, prefix == newLength { return nil }
        func splitsPair(_ text: NSString, at offset: Int) -> Bool {
            guard offset > 0, offset < text.length else { return false }
            let previous = text.character(at: offset - 1)
            return UTF16.isLeadSurrogate(previous) || (previous == 13 && text.character(at: offset) == 10)
        }
        if splitsPair(oldNS, at: prefix) || splitsPair(newNS, at: prefix) { prefix -= 1 }
        var oldEnd = oldLength
        var newEnd = newLength
        while oldEnd > prefix, newEnd > prefix,
              oldNS.character(at: oldEnd - 1) == newNS.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }
        if splitsPair(oldNS, at: oldEnd) || splitsPair(newNS, at: newEnd) {
            oldEnd += 1
            newEnd += 1
        }
        let range = NSRange(location: prefix, length: oldEnd - prefix)
        let replacement = newNS.substring(
            with: NSRange(location: prefix, length: newEnd - prefix)
        )
        return (range, replacement)
    }

    static func lineContentEnd(
        lineStart: Int,
        nextLineStart: Int,
        in ns: NSString
    ) -> Int {
        guard nextLineStart > lineStart else { return nextLineStart }
        var end = nextLineStart
        if end - 2 >= lineStart,
           ns.character(at: end - 2) == 0x000D,
           ns.character(at: end - 1) == 0x000A {
            end -= 2
        } else if end - 1 >= lineStart {
            let last = ns.character(at: end - 1)
            if last == 0x000A || last == 0x000D {
                end -= 1
            }
        }
        return end
    }

    // MARK: - Debug expression helpers (#822, #823)

    struct DebugHoverTarget: Equatable {
        let expression: String
        let tokenRange: NSRange
        let expressionRange: NSRange
    }

    private static let csharpHoverKeywords: Set<String> = [
        "abstract", "as", "async", "await", "bool", "break", "byte", "case",
        "catch", "char", "checked", "class", "const", "continue", "decimal",
        "default", "delegate", "do", "double", "dynamic", "else", "enum",
        "event", "explicit", "extern", "false", "finally", "fixed", "float",
        "for", "foreach", "get", "goto", "if", "implicit", "in", "int",
        "interface", "internal", "is", "lock", "long", "namespace", "new",
        "null", "object", "operator", "out", "override", "params", "private",
        "protected", "public", "readonly", "record", "ref", "return", "sbyte",
        "sealed", "set", "short", "sizeof", "stackalloc", "static", "string",
        "struct", "switch", "throw", "true", "try", "typeof", "uint", "ulong",
        "unchecked", "unsafe", "ushort", "using", "var", "virtual", "void",
        "volatile", "while", "yield",
    ]

    /// Extracts a token-accurate C# identifier or partial member chain ending
    /// at the hovered identifier (`order` in `order.Items.Count`, `order.Items`
    /// when hovering `Items`, `order.Items.Count` when hovering `Count`),
    /// suppressing method calls, keywords, and numeric literals.
    static func debugHoverTarget(in text: String, utf16Offset: Int) -> DebugHoverTarget? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        func isIdentChar(_ ch: unichar) -> Bool {
            (ch >= 48 && ch <= 57) // 0-9
                || (ch >= 65 && ch <= 90) // A-Z
                || (ch >= 97 && ch <= 122) // a-z
                || ch == 95 // _
        }
        func isWhitespace(_ ch: unichar) -> Bool {
            ch == 32 || ch == 9 || ch == 10 || ch == 13
        }
        var index = min(max(utf16Offset, 0), ns.length - 1)
        if !isIdentChar(ns.character(at: index)) {
            if index > 0, isIdentChar(ns.character(at: index - 1)) {
                index -= 1
            } else {
                return nil
            }
        }
        var tokenStart = index
        while tokenStart > 0, isIdentChar(ns.character(at: tokenStart - 1)) {
            tokenStart -= 1
        }
        var tokenEnd = index + 1
        while tokenEnd < ns.length, isIdentChar(ns.character(at: tokenEnd)) {
            tokenEnd += 1
        }
        let tokenRange = NSRange(location: tokenStart, length: tokenEnd - tokenStart)
        let token = ns.substring(with: tokenRange)
        guard !token.isEmpty else { return nil }
        let firstUnit = ns.character(at: tokenStart)
        if firstUnit >= 48 && firstUnit <= 57 {
            return nil
        }
        if csharpHoverKeywords.contains(token) {
            return nil
        }
        // Visual Studio never auto-invokes methods on hover.
        var after = tokenEnd
        while after < ns.length, isWhitespace(ns.character(at: after)) {
            after += 1
        }
        if after < ns.length, ns.character(at: after) == 40 { // '('
            return nil
        }
        // Scan left across `.` and `?.` member chains.
        var exprStart = tokenStart
        var cursor = tokenStart
        var parts = [token]
        while cursor > 0 {
            var sepEnd = cursor
            if sepEnd > 0, ns.character(at: sepEnd - 1) == 46 { // '.'
                sepEnd -= 1
                if sepEnd > 0, ns.character(at: sepEnd - 1) == 63 { // '?.'
                    sepEnd -= 1
                }
            } else {
                break
            }
            let prevEnd = sepEnd
            guard prevEnd > 0, isIdentChar(ns.character(at: prevEnd - 1)) else {
                break
            }
            var prevStart = prevEnd
            while prevStart > 0, isIdentChar(ns.character(at: prevStart - 1)) {
                prevStart -= 1
            }
            let prevToken = ns.substring(with: NSRange(location: prevStart, length: prevEnd - prevStart))
            if prevToken.isEmpty || (ns.character(at: prevStart) >= 48 && ns.character(at: prevStart) <= 57) {
                break
            }
            if csharpHoverKeywords.contains(prevToken) {
                break
            }
            parts.append(prevToken)
            exprStart = prevStart
            cursor = prevStart
        }
        parts.reverse()
        let expression = parts.joined(separator: ".")
        guard !expression.isEmpty else { return nil }
        return DebugHoverTarget(
            expression: expression,
            tokenRange: tokenRange,
            expressionRange: NSRange(location: exprStart, length: tokenEnd - exprStart)
        )
    }

    /// Extracts a C# identifier or dotted member expression around a UTF-16
    /// offset for debugger hover DataTips, context-menu watches, and QuickWatch.
    static func debugExpression(in text: String, utf16Offset: Int) -> String? {
        debugHoverTarget(in: text, utf16Offset: utf16Offset)?.expression
    }

    /// Returns a single-line non-empty selection suitable for debugger evaluation.
    static func debugExpression(in text: String, selectionRange: NSRange) -> String? {
        guard selectionRange.length > 0 else { return nil }
        let ns = text as NSString
        let location = min(max(0, selectionRange.location), ns.length)
        let length = min(max(0, selectionRange.length), ns.length - location)
        let raw = ns.substring(with: NSRange(location: location, length: length))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains("\n"), !raw.contains("\r") else { return nil }
        return raw
    }
}

// MARK: - Session

/// A prepared review replacement in UTF-16 editor coordinates (`#79`). It is
/// validated against the live text view before any document is committed and
/// then applied as one undoable edit.
struct EditorReviewTextViewEdit: Equatable {
    let range: NSRange
    let replacement: String
}

/// Per-tab editor state. The workbench retains one session per open tab so
/// undo history, selection, scroll position, and the persistent native text
/// view survive tab switches and SwiftUI remounts. Dropping the session
/// resets the document's edit history (for example after an external reload).
@MainActor
public final class DocumentEditorSession {
    let textView: NativeDocumentTextView
    var boundDocumentId: String?
    var lineEnding: String = "\n"
    // Active document language used for line-comment conventions (`#50`) and
    // syntax highlighting (`#47`/`#48`).
    var language: DocumentLanguage = .plainText
    private(set) var scale: CGFloat = 1
    private(set) var currentFont: NSFont = MinkTypography.nsFont(for: .source)
    var zoomPercent: Int = 100
    var isEditable: Bool = true
    var savedSelection: NSRange?
    var savedScrollOffset: NSPoint = .zero
    var hasSavedScrollOffset: Bool = false
    // #53: Display-only editor options. Toggling these reconfigures drawing or
    // layout but never edits text storage, undo history, or the model.
    private(set) var softWrap: Bool = false
    private(set) var showsWhitespace: Bool = false

    /// Horizontal text inset reserving a clean left lane for the quick-action
    /// lightbulb so it never collides with column-1 source text.
    static let horizontalTextInset: CGFloat = 26

    /// Incremental syntax highlighter owned by this session (`#48`).
    let syntaxHighlighter = NativeEditorSyntaxHighlighter()

    public init() {
        let view = NativeDocumentTextView(frame: .zero)
        self.textView = view
        configureBaseTextView()
        applyFont(scale: 1, force: true)
        syntaxHighlighter.attach(to: view)
    }

    var undoManager: UndoManager { textView.sessionUndoManager }

    /// Loads or synchronizes the session with a document snapshot.
    /// Returns true when the displayed text was replaced (initial bind or an
    /// external reload), which leaves undo history cleared.
    @discardableResult
    func loadIfNeeded(
        documentId: String,
        text: String,
        lineEnding rawLineEnding: String,
        initialLine: Int,
        initialColumn: Int,
        initialScrollOffset: CGFloat,
        isEditable: Bool,
        zoomPercent: Int,
        initialSelection: NSRange? = nil,
        language: DocumentLanguage = .plainText
    ) -> Bool {
        let resolvedEnding = DocumentEditorText.resolveLineEnding(
            named: rawLineEnding,
            text: text
        )
        let newScale = Self.scale(forZoomPercent: zoomPercent)
        let previousScale = scale
        self.lineEnding = resolvedEnding
        textView.lineEnding = resolvedEnding
        self.language = language
        textView.language = language
        self.zoomPercent = Self.clampedZoomPercent(zoomPercent)
        applyFont(scale: newScale, force: abs(newScale - previousScale) > 0.0001)
        applyEditable(isEditable)

        if boundDocumentId != documentId {
            boundDocumentId = documentId
            undoManager.removeAllActions()
            replaceStoredText(text)
            // #47 / #48: derive the tokenizer language from the document's
            // resolved language whenever a document is opened or rebound.
            syntaxHighlighter.reset(text: text, language: language)
            let selection = DocumentEditorText.clampedSelection(
                initialSelection
                    ?? DocumentEditorText.utf16Selection(
                        line: initialLine,
                        column: initialColumn,
                        in: text
                    ),
                in: text
            )
            textView.setSelectedRange(selection)
            savedSelection = selection
            savedScrollOffset = NSPoint(x: 0, y: max(0, initialScrollOffset))
            hasSavedScrollOffset = true
            return true
        }

        if textView.string != text {
            undoManager.removeAllActions()
            let previousSelection = savedSelection ?? textView.selectedRange()
            replaceStoredText(text)
            // #48: external reloads re-tokenize from scratch.
            syntaxHighlighter.reset(text: text, language: language)
            let selection = DocumentEditorText.clampedSelection(previousSelection, in: text)
            textView.setSelectedRange(selection)
            savedSelection = selection
            return true
        }

        if !syntaxHighlighter.hasHighlighted || syntaxHighlighter.language != language {
            // #47: a rename / Save As changed the language without changing
            // the text; retire the previous language's colors and commands.
            syntaxHighlighter.reset(text: text, language: language)
        }

        if savedSelection == nil {
            let selection = DocumentEditorText.clampedSelection(
                initialSelection
                    ?? DocumentEditorText.utf16Selection(
                        line: initialLine,
                        column: initialColumn,
                        in: text
                    ),
                in: text
            )
            textView.setSelectedRange(selection)
            savedSelection = selection
            if !hasSavedScrollOffset {
                savedScrollOffset = NSPoint(x: 0, y: max(0, initialScrollOffset))
                hasSavedScrollOffset = true
            }
        }
        return false
    }

    // MARK: - Review edit application (#79)

    /// Binds an unmounted session to a document's pre-change review text so a
    /// proposed change can be applied as one undoable edit. Undo history starts
    /// empty; the review edit itself becomes the single undoable action.
    func bindForReview(
        documentId: String,
        text: String,
        lineEnding rawLineEnding: String,
        selection: NSRange?,
        language: DocumentLanguage,
        zoomPercent: Int
    ) {
        let resolvedEnding = DocumentEditorText.resolveLineEnding(
            named: rawLineEnding,
            text: text
        )
        lineEnding = resolvedEnding
        textView.lineEnding = resolvedEnding
        self.language = language
        textView.language = language
        self.zoomPercent = Self.clampedZoomPercent(zoomPercent)
        applyFont(scale: Self.scale(forZoomPercent: zoomPercent), force: true)
        applyEditable(true)
        boundDocumentId = documentId
        undoManager.removeAllActions()
        replaceStoredText(text)
        if syntaxHighlighter.hasHighlighted {
            syntaxHighlighter.reset(text: text, language: language)
        }
        let initial = DocumentEditorText.clampedSelection(
            selection ?? NSRange(location: 0, length: 0),
            in: text
        )
        textView.setSelectedRange(initial)
        savedSelection = initial
        savedScrollOffset = .zero
        hasSavedScrollOffset = true
    }

    /// Computes the minimal replacement that turns the reviewed `current` text
    /// into `next`, or `nil` when the text view no longer matches `current`.
    func reviewEdit(from current: String, to next: String) -> EditorReviewTextViewEdit? {
        guard textView.string.utf8.elementsEqual(current.utf8),
              let replacement = DocumentEditorText.reviewReplacement(
                  from: current,
                  to: next
              ) else {
            return nil
        }
        return EditorReviewTextViewEdit(
            range: replacement.range,
            replacement: replacement.replacement
        )
    }

    /// Asks the text view (and its delegate) to permit the prepared review
    /// edit before any workbench state is mutated.
    func preflightReviewEdit(_ edit: EditorReviewTextViewEdit) -> Bool {
        guard textView.isEditable, !textView.hasMarkedText() else { return false }
        // Close any in-progress typing coalescing before the review edit is
        // registered so its undo action stays distinct from prior edits.
        textView.breakUndoCoalescing()
        return textView.shouldChangeText(
            inRanges: [NSValue(range: edit.range)],
            replacementStrings: [edit.replacement]
        )
    }

    /// Applies a prepared review replacement as exactly one undoable edit.
    /// Callers preflight every affected session before committing so this
    /// method cannot partially apply a multi-document proposal.
    @discardableResult
    func applyReviewEdit(
        _ edit: EditorReviewTextViewEdit,
        preflighted: Bool
    ) -> Bool {
        guard textView.isEditable, !textView.hasMarkedText(),
              let storage = textView.textStorage,
              NSMaxRange(edit.range) <= storage.length else {
            return false
        }
        if !preflighted, !preflightReviewEdit(edit) { return false }
        var previousSelection = textView.selectedRange()
        if previousSelection.length > 0, previousSelection.location <= edit.range.location,
           NSMaxRange(edit.range) <= NSMaxRange(previousSelection) {
            previousSelection.length += edit.replacement.utf16.count - edit.range.length
        }
        storage.replaceCharacters(in: edit.range, with: edit.replacement)
        let clamped = DocumentEditorText.clampedSelection(
            previousSelection,
            in: textView.string
        )
        textView.setSelectedRange(clamped)
        savedSelection = clamped
        textView.didChangeText()
        textView.breakUndoCoalescing()
        if textView.delegate == nil, syntaxHighlighter.hasHighlighted {
            syntaxHighlighter.highlightAfterEdit(in: textView)
        }
        return true
    }

    // MARK: Private configuration

    private static func clampedZoomPercent(_ percent: Int) -> Int {
        min(max(percent, 50), 200)
    }

    private static func scale(forZoomPercent percent: Int) -> CGFloat {
        CGFloat(clampedZoomPercent(percent)) / 100
    }

    private func configureBaseTextView() {
        let canvas = MinkPalette.canvas.dynamicNSColor
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = canvas
        textView.textColor = MinkPalette.code.dynamicNSColor
        textView.insertionPointColor = MinkPalette.link.dynamicNSColor
        textView.selectedTextAttributes = [
            .backgroundColor: MinkPalette.selection.dynamicNSColor,
        ]
        textView.focusRingType = .none
        textView.smartInsertDeleteEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        // Source code is always left-to-right, whatever the app's layout
        // direction: never mirror text or start the horizontal scroll at the
        // right edge.
        textView.baseWritingDirection = .leftToRight
        textView.textContainerInset = NSSize(width: Self.horizontalTextInset, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.autoresizingMask = []
        if let container = textView.textContainer {
            container.widthTracksTextView = false
            container.containerSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            container.lineFragmentPadding = 0
        }
        // #53: Install the display-options layout manager for visual-only
        // whitespace markers before any text is loaded.
        let layoutManager = DocumentEditorLayoutManager()
        textView.textContainer?.replaceLayoutManager(layoutManager)
        textView.layoutManager?.usesFontLeading = true
        textView.layoutManager?.allowsNonContiguousLayout = false
    }

    private func baseTextAttributes(font: NSFont) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: MinkPalette.code.dynamicNSColor,
        ]
    }

    private func applyFont(scale newScale: CGFloat, force: Bool) {
        let clamped = min(max(newScale, 0.5), 3.0)
        if !force, abs(clamped - scale) < 0.0001 {
            return
        }
        scale = clamped
        let font = MinkTypography.nsFont(for: .source, scale: clamped)
        currentFont = font
        let attributes = baseTextAttributes(font: font)
        textView.font = font
        if let storage = textView.textStorage, storage.length > 0 {
            storage.beginEditing()
            // #48: only update the font so syntax token colors survive zoom.
            storage.addAttribute(
                .font,
                value: font,
                range: NSRange(location: 0, length: storage.length)
            )
            storage.endEditing()
        }
        textView.typingAttributes = attributes
        // #48: `textColor` recolors the entire storage, so only use it for an
        // empty view; token colors must survive font/zoom updates.
        if textView.string.isEmpty {
            textView.textColor = MinkPalette.code.dynamicNSColor
        }
        textView.insertionPointColor = MinkPalette.link.dynamicNSColor
        (textView.layoutManager as? DocumentEditorLayoutManager)?.setEditorScale(clamped)
        textView.textContainerInset = NSSize(
            width: ceil(Self.horizontalTextInset * clamped),
            height: ceil(8 * clamped)
        )
    }

    private func applyEditable(_ editable: Bool) {
        isEditable = editable
        textView.isEditable = editable
        textView.isSelectable = true
    }

    // MARK: Display options (#53)

    /// Switches between horizontal scrolling (`false`) and wrapping at the text
    /// view's width (`true`). Only the container/scroll configuration changes;
    /// text storage, selection, and undo history are untouched. Returns true
    /// when the setting actually changed so the coordinator can re-measure.
    @discardableResult
    func applySoftWrap(_ enabled: Bool) -> Bool {
        guard softWrap != enabled else { return false }
        softWrap = enabled
        guard let container = textView.textContainer else { return true }
        // #53: Toggle AppKit wrapping via container width tracking.
        if enabled {
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            container.widthTracksTextView = true
            container.containerSize = NSSize(
                width: max(textView.frame.width, 1),
                height: CGFloat.greatestFiniteMagnitude
            )
        } else {
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            container.widthTracksTextView = false
            container.containerSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
        }
        if let layoutManager = textView.layoutManager {
            // Changing wrap width necessarily reflows glyphs; this invalidates
            // layout fragments only, not the text storage or undo stack.
            let length = (textView.string as NSString).length
            if length > 0 {
                let range = NSRange(location: 0, length: length)
                layoutManager.invalidateLayout(
                    forCharacterRange: range,
                    actualCharacterRange: nil
                )
                layoutManager.invalidateDisplay(forCharacterRange: range)
            }
        }
        textView.needsDisplay = true
        return true
    }

    /// Shows or hides visual whitespace markers. This flips a layout-manager
    /// drawing flag and invalidates only the visible display; there is no text
    /// mutation, layout change, undo registration, or dirty flag.
    @discardableResult
    func applyShowWhitespace(_ enabled: Bool) -> Bool {
        guard showsWhitespace != enabled else { return false }
        showsWhitespace = enabled
        guard let layoutManager = textView.layoutManager as? DocumentEditorLayoutManager else {
            return true
        }
        layoutManager.showsWhitespaceMarkers = enabled
        if let container = textView.textContainer {
            let visibleRect = textView.visibleRect
            let containerRect = visibleRect.offsetBy(
                dx: -textView.textContainerOrigin.x,
                dy: -textView.textContainerOrigin.y
            )
            let glyphRange = layoutManager.glyphRange(
                forBoundingRect: containerRect,
                in: container
            )
            if glyphRange.length > 0 {
                layoutManager.invalidateDisplay(forGlyphRange: glyphRange)
            }
        }
        textView.needsDisplay = true
        return true
    }

    private func replaceStoredText(_ text: String) {
        let attributes = baseTextAttributes(font: currentFont)
        textView.breakUndoCoalescing()
        if let storage = textView.textStorage {
            storage.beginEditing()
            storage.setAttributedString(
                NSAttributedString(string: text, attributes: attributes)
            )
            storage.endEditing()
        } else {
            textView.string = text
        }
        textView.font = currentFont
        textView.typingAttributes = attributes
    }
}

// MARK: - Native text view

/// One line-start index per text view, rebuilt only after the characters change (#859).
@MainActor
final class DocumentLineIndex: NSObject {
    private(set) var revision = 0
    private(set) var buildCount = 0
    private var starts: [Int]?

    func observe(_ storage: NSTextStorage) {
        NotificationCenter.default.addObserver(
            self, selector: #selector(textDidProcessEditing(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: storage
        )
    }

    func lineStarts(in text: NSString) -> [Int] {
        if let starts { return starts }
        let built = DocumentEditorText.lineStarts(in: text)
        starts = built
        buildCount += 1
        return built
    }

    @objc private func textDidProcessEditing(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        starts = nil
        revision &+= 1
    }
}

/// NSTextView subclass that owns its per-session undo manager, inserts the
/// document's exact line ending on Return, and gives undo/redo shortcuts a
/// direct responder target without depending on the window's shared manager.
@MainActor
final class NativeDocumentTextView: NSTextView {
    private var observedLineIndex: DocumentLineIndex?
    var lineIndex: DocumentLineIndex {
        if let observedLineIndex { return observedLineIndex }
        let index = DocumentLineIndex()
        if let textStorage { index.observe(textStorage) }
        observedLineIndex = index
        return index
    }
    func cachedLineStarts() -> [Int] {
        lineIndex.lineStarts(in: textStorage?.mutableString ?? "")
    }

    let sessionUndoManager = UndoManager()
    var lineEnding: String = "\n"
    // Display language for line-comment toggling (`#50`).
    var language: DocumentLanguage = .plainText
    var onFocusGained: (() -> Void)?
    /// Mirrors text changes (including undo/redo on an unmounted session) back
    /// to the owning workbench document (`#79`).
    var onSessionTextChange: ((String) -> Void)?
    // #67–#69, #71: editor-assistance key routing and pointer tracking.
    private var formatPrefix: (timestamp: TimeInterval, selection: NSRange)?
    var onAssistanceKey: ((EditorAssistanceKey) -> Bool)?
    var onAssistanceHoverPoint: ((CGPoint?, Bool) -> Void)?
    var onAssistancePointerExited: (() -> Void)?
    var onCommandClickAtViewPoint: ((CGPoint) -> Bool)?
    private var assistanceTrackingArea: NSTrackingArea?
    private var lastHoverWindowPoint: CGPoint?
    private var commandLinkRange: NSRange?
    private var lastActiveLineRect: NSRect = .zero
    // #49: transient bracket highlight state (never stored in text storage).
    private(set) var bracketMatch: DocumentBracketMatch?
    private(set) var bracketHighlightRanges: [NSRange] = []
    // #58: Inline diagnostic markers (temporary attributes only).
    var diagnosticMarkerState = DocumentDiagnosticMarkerState()
    private(set) var lineSeverities: [Int: WorkbenchDiagnosticSeverity] = [:]
    var diagnosticMarkers: [WorkbenchDiagnosticMarker] = [] {
        didSet {
            lineSeverities.removeAll(keepingCapacity: true)
            for marker in diagnosticMarkers {
                let line = marker.diagnostic.line
                if lineSeverities[line] == .error || (lineSeverities[line] == .warning && marker.severity == .info) { continue }
                lineSeverities[line] = marker.severity
            }
            enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
    }
    var appliedDiagnosticRanges: [NSRange] = []
    var diagnosticToolTipTag: NSView.ToolTipTag?
    var diagnosticToolTipBounds: NSRect = .zero

    // Milestone 19 debugger editor integration (#118, #119, #122, #819, #822, #823)
    weak var debugController: DebugController?
    var debugFilePath: String = ""
    var debugHoveredLine: UInt32?
    var debugHighlights: [UInt32: DebugLineHighlightKind] = [:]
    var onDebugHoverTargetPresented: ((CGRect?) -> Void)?
    var onDebugHoveredEditorLineChange: ((UInt32?) -> Void)?
    var onDebugControlModifierChange: ((Bool) -> Void)?
    var onSuppressQuickInfo: (() -> Void)?
    var onAssistanceImmediateDismiss: (() -> Void)?
    var shouldProtectDebugHoverAtCurrentPointer: (() -> Bool)?
    var onDebugHoverMonitorNeedsUpdate: (() -> Void)?
    var activeDataTipTokenRect: CGRect?
    var activeDataTipPopoverFrame: CGRect = .zero
    private var debugRenderSignature: DebugEditorRenderSignature?
    private var debugHoverTask: Task<Void, Never>?
    private var debugDismissTask: Task<Void, Never>?
    private var debugContextMenuLine: UInt32 = 1
    private var debugContextMenuExpression: String = ""
    private var debugContextMenuVisualizerNode: DebugVariableNode?
    private var debugHoveredEditorLine: UInt32?
    var isPointerInDebugPopover: Bool = false
    var isDebugHoverDismissScheduled: Bool { debugDismissTask != nil }
    var currentDebugHoveredEditorLine: UInt32? { debugHoveredEditorLine }

    var isLivePausedDebugging: Bool {
        debugController?.activeSession?.stage == .paused
            && !(debugController?.isHistoricalMode ?? false)
    }

    override var undoManager: UndoManager? { sessionUndoManager }

    private static let formatSelectionLanguages: Set<String> = [
        "csharp", "typescript", "typescriptreact", "javascript", "javascriptreact",
        "html", "css", "scss", "less", "sql",
    ]

    private static func supportsFormatSelection(_ language: DocumentLanguage) -> Bool {
        formatSelectionLanguages.contains(language.lspLanguageIdentifier.lowercased())
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onFocusGained?()
        }
        return became
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDiagnosticToolTipBoundsIfNeeded()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let assistanceTrackingArea {
            removeTrackingArea(assistanceTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        assistanceTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !hasMarkedText() else { return }
        lastHoverWindowPoint = event.locationInWindow
        let point = convert(event.locationInWindow, from: nil)
        let commandPressed = event.modifierFlags.contains(.command)
        if isLivePausedDebugging {
            if commandPressed {
                cancelDebugHover()
                debugController?.dismissHoverDataTip()
                onDebugHoverTargetPresented?(nil)
                if debugHoveredEditorLine != nil {
                    debugHoveredEditorLine = nil
                    onDebugHoveredEditorLineChange?(nil)
                }
                onAssistanceHoverPoint?(point, true)
            } else {
                onSuppressQuickInfo?()
                handleDebugPointerMoved(at: point)
            }
            return
        }
        handleDebugPointerMoved(at: point)
        guard onAssistanceHoverPoint != nil else { return }
        onAssistanceHoverPoint?(point, commandPressed)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        let controlPressed = event.modifierFlags.contains(.control)
        onDebugControlModifierChange?(controlPressed)
        guard !hasMarkedText() else { return }
        let commandPressed = event.modifierFlags.contains(.command)
        guard let windowPoint = lastHoverWindowPoint else {
            if !commandPressed { setCommandLinkRange(nil) }
            return
        }
        let point = convert(windowPoint, from: nil)
        if isLivePausedDebugging {
            if commandPressed && bounds.contains(point) {
                cancelDebugHover()
                debugController?.dismissHoverDataTip()
                onDebugHoverTargetPresented?(nil)
                onAssistanceHoverPoint?(point, true)
            } else if !commandPressed {
                setCommandLinkRange(nil)
                onSuppressQuickInfo?()
            }
            return
        }
        guard onAssistanceHoverPoint != nil else { return }
        if bounds.contains(point) {
            onAssistanceHoverPoint?(point, commandPressed)
        } else if !commandPressed {
            setCommandLinkRange(nil)
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        lastHoverWindowPoint = nil
        setCommandLinkRange(nil)
        if let onAssistancePointerExited {
            onAssistancePointerExited()
        } else {
            onAssistanceHoverPoint?(nil, false)
        }
        handleDebugPointerExited()
    }

    override func mouseDown(with event: NSEvent) {
        setCommandLinkRange(nil)
        onAssistanceImmediateDismiss?()
        onAssistanceHoverPoint?(nil, false)
        cancelDebugHover()
        if debugController?.activeHoverDataTip != nil {
            debugController?.dismissHoverDataTip()
            onDebugHoverTargetPresented?(nil)
        }
        if event.modifierFlags.contains(.command), !hasMarkedText(),
           let onCommandClickAtViewPoint,
           onCommandClickAtViewPoint(convert(event.locationInWindow, from: nil)) {
            return
        }
        super.mouseDown(with: event)
    }

    /// Highlights the hovered identifier in `MinkPalette.link` with a crisp
    /// straight underline and pointing-hand cursor while ⌘ is held (`yoJCC`/`u2JzuI`),
    /// using temporary layout attributes so text storage is never mutated.
    func setCommandLinkRange(_ range: NSRange?) {
        guard commandLinkRange != range else { return }
        if let previous = commandLinkRange, let layoutManager {
            let length = textStorage?.length ?? 0
            let clamped = NSIntersectionRange(previous, NSRange(location: 0, length: length))
            if clamped.length > 0 {
                layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: clamped)
                layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: clamped)
                layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: clamped)
            }
        }
        commandLinkRange = range
        let editorLayout = layoutManager as? DocumentEditorLayoutManager
        if let range, range.length > 0, let layoutManager {
            let length = textStorage?.length ?? 0
            let clamped = NSIntersectionRange(range, NSRange(location: 0, length: length))
            if clamped.length > 0 {
                editorLayout?.straightUnderlineRange = clamped
                let linkColor = MinkPalette.link.dynamicNSColor
                layoutManager.addTemporaryAttributes([
                    .foregroundColor: linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: linkColor,
                ], forCharacterRange: clamped)
                NSCursor.pointingHand.set()
                return
            }
        }
        editorLayout?.straightUnderlineRange = nil
        if !diagnosticMarkers.isEmpty {
            applyDiagnosticMarkerUnderlines()
        }
        NSCursor.iBeam.set()
    }

    /// Highlights the symbol being renamed behind text (`GXwdU`/`AWNMv`).
    func setRenameHighlightRange(_ range: NSRange?) {
        guard let editorLayout = layoutManager as? DocumentEditorLayoutManager else { return }
        guard editorLayout.renameHighlightRange != range else { return }
        editorLayout.renameHighlightRange = range
        needsDisplay = true
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        let selection = selectedRange()
        if selection.length == 0,
           let lineRect = activeCaretLineRect(for: selection.location),
           lineRect.intersects(rect) {
            MinkPalette.rail.dynamicNSColor.setFill()
            lineRect.intersection(rect).fill()
        }
        drawDebugLineHighlights(in: rect)
    }

    private func activeCaretLineRect(for utf16Location: Int) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        let length = textStorage?.length ?? 0
        guard length > 0 else { return nil }
        let origin = textContainerOrigin
        let lineRect: NSRect
        if utf16Location >= length {
            let extra = layoutManager.extraLineFragmentRect
            if extra.height > 0 {
                lineRect = extra
            } else {
                let lastGlyph = layoutManager.numberOfGlyphs - 1
                guard lastGlyph >= 0 else { return nil }
                let fragmentRect = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
                let glyphRect = layoutManager.boundingRect(
                    forGlyphRange: NSRange(location: lastGlyph, length: 1),
                    in: textContainer
                )
                lineRect = glyphRect.isEmpty ? fragmentRect : glyphRect
            }
        } else {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: max(0, utf16Location))
            guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
            let fragmentRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            let glyphRect = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: glyphIndex, length: 1),
                in: textContainer
            )
            lineRect = glyphRect.isEmpty ? fragmentRect : glyphRect
        }
        guard lineRect.height > 0 else { return nil }
        return NSRect(
            x: 0,
            y: origin.y + lineRect.minY,
            width: max(bounds.width, visibleRect.maxX),
            height: lineRect.height
        )
    }

    // MARK: - Debugger editor integration (#118–#123, #819, #822, #823)

    func updateDebugConfiguration(
        controller: DebugController,
        filePath: String,
        hoveredLine: UInt32?,
        highlights: [UInt32: DebugLineHighlightKind],
        renderSignature: DebugEditorRenderSignature? = nil
    ) {
        let stateChanged = debugController !== controller
            || debugFilePath != filePath
            || debugHoveredLine != hoveredLine
            || debugRenderSignature != renderSignature
            || debugHighlights != highlights
        debugController = controller
        debugFilePath = filePath
        debugHoveredLine = hoveredLine
        debugHighlights = highlights
        debugRenderSignature = renderSignature
        if stateChanged {
            needsDisplay = true
        }
    }

    func cancelDebugHover() {
        debugHoverTask?.cancel()
        debugHoverTask = nil
        debugDismissTask?.cancel()
        debugDismissTask = nil
    }

    func cancelDebugHoverDismiss() {
        debugDismissTask?.cancel()
        debugDismissTask = nil
    }

    func scheduleDebugHoverDismissFromMonitor(delayMs: UInt64 = 320) {
        guard debugDismissTask == nil else { return }
        scheduleDebugHoverDismissIfNeeded(delayMs: delayMs)
    }

    func debugPopoverHoverChanged(_ inside: Bool) {
        isPointerInDebugPopover = inside
        if inside {
            debugDismissTask?.cancel()
            debugDismissTask = nil
        } else {
            scheduleDebugHoverDismissIfNeeded(delayMs: 380)
        }
    }

    private func handleDebugPointerMoved(at point: CGPoint) {
        guard let controller = debugController,
              !debugFilePath.isEmpty,
              !controller.isHistoricalMode,
              controller.activeSession?.stage == .paused else {
            debugHoverTask?.cancel()
            debugHoverTask = nil
            if debugHoveredEditorLine != nil {
                debugHoveredEditorLine = nil
                onDebugHoveredEditorLineChange?(nil)
            }
            return
        }

        let text = string
        let starts = cachedLineStarts()

        // Update Visual Studio editor-line-hover Run to Click target (#822).
        let eligibleEditorLine = eligibleRunToClickLine(atViewY: point.y, text: text, lineStarts: starts, controller: controller)
        if eligibleEditorLine != debugHoveredEditorLine {
            debugHoveredEditorLine = eligibleEditorLine
            onDebugHoveredEditorLineChange?(eligibleEditorLine)
        }

        // Suppress hover DataTips while modal/peek debug UI is active.
        if controller.editingBreakpointLocation != nil
            || controller.activeAIContextPreview != nil
            || controller.isQuickWatchOpen {
            debugHoverTask?.cancel()
            debugHoverTask = nil
            return
        }

        let viewportPoint = enclosingScrollView.map { convert(point, to: $0) } ?? point

        var resolvedExpression: String?
        var resolvedTokenRange: NSRange?
        let selection = selectedRange()
        if selection.length > 0,
           let selectedRect = debugViewRect(forCharacterRange: selection),
           selectedRect.contains(point),
           let selectedExpr = DocumentEditorText.debugExpression(in: text, selectionRange: selection) {
            resolvedExpression = selectedExpr
            resolvedTokenRange = selection
        }
        if resolvedExpression == nil,
           let offset = debugCharacterOffset(atViewPoint: point),
           let target = DocumentEditorText.debugHoverTarget(in: text, utf16Offset: offset) {
            resolvedExpression = target.expression
            resolvedTokenRange = target.tokenRange
        }

        let targetLine: UInt32? = resolvedTokenRange.map {
            UInt32(DocumentEditorText.lineNumber(forUTF16Location: $0.location, lineStarts: starts))
        }

        // Protect active DataTip when hovering inside popover, anchor, or corridor.
        if let activeTip = controller.activeHoverDataTip {
            if isPointerInDebugPopover {
                debugHoverTask?.cancel()
                debugHoverTask = nil
                debugDismissTask?.cancel()
                debugDismissTask = nil
                return
            }
            if let tokenRect = activeDataTipTokenRect,
               EditorHoverCorridor.isPointerProtected(
                   pointer: viewportPoint,
                   anchorRect: tokenRect,
                   popoverRect: activeDataTipPopoverFrame
               ) {
                debugHoverTask?.cancel()
                debugHoverTask = nil
                debugDismissTask?.cancel()
                debugDismissTask = nil
                return
            }
            if let resolvedExpression,
               let targetLine,
               controller.hoverDataTipAnchor?.line == targetLine,
               activeTip.expression == resolvedExpression {
                debugHoverTask?.cancel()
                debugHoverTask = nil
                debugDismissTask?.cancel()
                debugDismissTask = nil
                return
            }
            if let resolvedExpression, let targetLine, let tokenRange = resolvedTokenRange {
                debugDismissTask?.cancel()
                debugDismissTask = nil
                scheduleHoverDataTipRequest(
                    expression: resolvedExpression,
                    filePath: debugFilePath,
                    line: targetLine,
                    tokenRange: tokenRange
                )
            } else {
                debugHoverTask?.cancel()
                debugHoverTask = nil
                scheduleDebugHoverDismissIfNeeded(delayMs: 380)
            }
            return
        }

        debugHoverTask?.cancel()
        debugHoverTask = nil
        guard let resolvedExpression, let targetLine, let tokenRange = resolvedTokenRange else {
            return
        }
        scheduleHoverDataTipRequest(
            expression: resolvedExpression,
            filePath: debugFilePath,
            line: targetLine,
            tokenRange: tokenRange
        )
    }

    private func scheduleHoverDataTipRequest(
        expression: String,
        filePath: String,
        line: UInt32,
        tokenRange: NSRange
    ) {
        debugHoverTask?.cancel()
        debugHoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self,
                  let controller = self.debugController,
                  controller.activeSession?.stage == .paused,
                  !controller.isHistoricalMode else { return }
            let tokenRect = self.debugViewportRect(forCharacterRange: tokenRange)
            controller.requestHoverDataTip(
                expression: expression,
                filePath: filePath,
                line: line,
                suppressErrors: true,
                onPresented: { [weak self] in
                    self?.onDebugHoverTargetPresented?(tokenRect)
                    self?.onDebugHoverMonitorNeedsUpdate?()
                }
            )
        }
    }

    private func handleDebugPointerExited() {
        debugHoverTask?.cancel()
        debugHoverTask = nil
        if debugHoveredEditorLine != nil {
            debugHoveredEditorLine = nil
            onDebugHoveredEditorLineChange?(nil)
        }
        scheduleDebugHoverDismissIfNeeded(delayMs: 380)
    }

    private func scheduleDebugHoverDismissIfNeeded(delayMs: UInt64 = 380) {
        debugDismissTask?.cancel()
        guard debugController?.activeHoverDataTip != nil else { return }
        debugDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.debugDismissTask = nil
            guard !self.isPointerInDebugPopover else { return }
            if self.shouldProtectDebugHoverAtCurrentPointer?() == true {
                return
            }
            self.debugController?.dismissHoverDataTip()
            self.onDebugHoverTargetPresented?(nil)
            self.onDebugHoverMonitorNeedsUpdate?()
        }
    }

    private func eligibleRunToClickLine(
        atViewY y: CGFloat,
        text: String,
        lineStarts starts: [Int],
        controller: DebugController
    ) -> UInt32? {
        guard let line = debugEditorLine(atViewY: y, lineStarts: starts) else { return nil }
        if DebugEditorOverlayHostLayout.isRunToClickSuppressed(
            line: line,
            filePath: debugFilePath,
            controller: controller
        ) {
            return nil
        }
        let index = Int(line) - 1
        guard index >= 0, index < starts.count else { return nil }
        let ns = text as NSString
        let nextStart = index + 1 < starts.count ? starts[index + 1] : ns.length
        let contentEnd = DocumentEditorText.lineContentEnd(
            lineStart: starts[index],
            nextLineStart: nextStart,
            in: ns
        )
        let lineLength = max(0, contentEnd - starts[index])
        let trimmed = ns.substring(with: NSRange(location: starts[index], length: lineLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("//"),
              trimmed != "{",
              trimmed != "}" else {
            return nil
        }
        return line
    }

    private func debugEditorLine(atViewY y: CGFloat, lineStarts starts: [Int]) -> UInt32? {
        guard let layoutManager, let textContainer else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let origin = textContainerOrigin
        let containerY = y - origin.y
        let usedRect = layoutManager.usedRect(for: textContainer)
        guard containerY >= -2, containerY <= max(usedRect.maxY, layoutManager.extraLineFragmentRect.maxY) + 4 else {
            return nil
        }
        guard layoutManager.numberOfGlyphs > 0 else { return nil }
        let glyphIndex = layoutManager.glyphIndex(
            for: CGPoint(x: 0, y: max(0, containerY)),
            in: textContainer,
            fractionOfDistanceThroughGlyph: nil
        )
        let clampedGlyph = min(max(0, glyphIndex), layoutManager.numberOfGlyphs - 1)
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: clampedGlyph, effectiveRange: nil)
        guard containerY >= lineRect.minY - 2, containerY <= lineRect.maxY + 2 else { return nil }
        let charIndex = layoutManager.characterIndexForGlyph(at: clampedGlyph)
        return UInt32(DocumentEditorText.lineNumber(forUTF16Location: charIndex, lineStarts: starts))
    }

    func debugViewportRect(forCharacterRange range: NSRange) -> CGRect? {
        guard let viewRect = debugViewRect(forCharacterRange: range),
              let scrollView = enclosingScrollView else {
            return nil
        }
        return convert(viewRect, to: scrollView)
    }

    private func drawDebugLineHighlights(in rect: NSRect) {
        guard !debugHighlights.isEmpty,
              let layoutManager,
              let textContainer,
              let textStorage else { return }
        let characterLength = textStorage.length
        guard characterLength > 0 else { return }
        layoutManager.ensureLayout(for: textContainer)
        let origin = textContainerOrigin
        let containerRect = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        guard glyphRange.length > 0 else { return }
        let starts = cachedLineStarts()
        var glyphIndex = glyphRange.location
        let glyphEnd = NSMaxRange(glyphRange)
        while glyphIndex < glyphEnd {
            var effectiveRange = NSRange(location: 0, length: 0)
            let lineRect = layoutManager.lineFragmentRect(
                forGlyphAt: glyphIndex,
                effectiveRange: &effectiveRange
            )
            guard effectiveRange.length > 0 else { break }
            let characterRange = layoutManager.characterRange(
                forGlyphRange: effectiveRange,
                actualGlyphRange: nil
            )
            let lineNumber = DocumentEditorText.lineNumber(
                forUTF16Location: characterRange.location,
                lineStarts: starts
            )
            if let highlight = debugHighlights[UInt32(lineNumber)] {
                let glyphRect = layoutManager.boundingRect(
                    forGlyphRange: NSRange(location: effectiveRange.location, length: 1),
                    in: textContainer
                )
                let highlightRect = glyphRect.isEmpty ? lineRect : glyphRect
                let washRect = NSRect(
                    x: 0,
                    y: origin.y + highlightRect.minY,
                    width: max(bounds.width, visibleRect.maxX),
                    height: highlightRect.height
                )
                // Drawn whole: the edge bar sits at the rect's left, so a rect
                // cut to a partial repaint puts a second bar mid-line (#1024).
                if washRect.intersects(rect) {
                    DebugGutterAppKitDrawing.drawLineHighlight(highlight, in: washRect)
                }
            }
            let nextIndex = NSMaxRange(effectiveRange)
            guard nextIndex > glyphIndex else { break }
            glyphIndex = nextIndex
        }
    }

    private func debugCharacterOffset(atViewPoint point: CGPoint) -> Int? {
        guard let layoutManager, let textContainer else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let origin = textContainerOrigin
        let containerPoint = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let usedRect = layoutManager.usedRect(for: textContainer)
        guard usedRect.contains(containerPoint) else { return nil }
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: nil
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        let lineRect = layoutManager.lineFragmentRect(
            forGlyphAt: glyphIndex,
            effectiveRange: nil
        )
        guard containerPoint.x >= glyphRect.minX,
              containerPoint.x <= glyphRect.maxX,
              containerPoint.y >= lineRect.minY,
              containerPoint.y <= lineRect.maxY else {
            return nil
        }
        return layoutManager.characterIndexForGlyph(at: glyphIndex)
    }

    private func debugViewRect(forCharacterRange range: NSRange) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        let length = (string as NSString).length
        let clamped = NSRange(
            location: min(max(0, range.location), length),
            length: min(max(0, range.length), max(0, length - max(0, range.location)))
        )
        guard clamped.length > 0 else { return nil }
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: clamped,
            actualCharacterRange: nil
        )
        guard glyphRange.length > 0 else { return nil }
        let bounding = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        let lineRect = layoutManager.lineFragmentRect(
            forGlyphAt: glyphRange.location,
            effectiveRange: nil
        )
        let origin = textContainerOrigin
        return NSRect(
            x: origin.x + bounding.minX,
            y: origin.y + lineRect.minY,
            width: max(bounding.width, 1),
            height: lineRect.height
        )
    }

    // MARK: - Editor debug context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let controller = debugController,
              !debugFilePath.isEmpty else {
            return menu
        }
        let point = convert(event.locationInWindow, from: nil)
        let text = string
        let starts = cachedLineStarts()
        let offset = debugCharacterOffset(atViewPoint: point) ?? selectedRange().location
        debugContextMenuLine = UInt32(
            DocumentEditorText.lineNumber(forUTF16Location: offset, lineStarts: starts)
        )
        debugContextMenuExpression = DocumentEditorText.debugExpression(
            in: text,
            selectionRange: selectedRange()
        ) ?? DocumentEditorText.debugExpression(in: text, utf16Offset: offset) ?? ""

        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        let hasBreakpoint = controller.breakpointsForFile(debugFilePath).contains {
            $0.requestedLine == debugContextMenuLine || $0.boundLine == debugContextMenuLine
        }
        let toggleBreakpoint = NSMenuItem(
            title: hasBreakpoint ? "Remove Breakpoint" : "Toggle Breakpoint",
            action: #selector(debugToggleBreakpointMenuAction(_:)),
            keyEquivalent: ""
        )
        toggleBreakpoint.target = self
        toggleBreakpoint.isEnabled = controller.canToggleBreakpoint
        menu.addItem(toggleBreakpoint)

        let breakpointConditions = NSMenuItem(
            title: "Breakpoint Conditions…",
            action: #selector(debugBreakpointConditionsMenuAction(_:)),
            keyEquivalent: ""
        )
        breakpointConditions.target = self
        breakpointConditions.isEnabled = controller.canEditBreakpointConditions
        menu.addItem(breakpointConditions)

        menu.addItem(.separator())

        let runToCursor = NSMenuItem(
            title: "Run to Cursor",
            action: #selector(debugRunToCursorMenuAction(_:)),
            keyEquivalent: ""
        )
        runToCursor.target = self
        runToCursor.isEnabled = controller.canRunToCursor
        menu.addItem(runToCursor)

        let hasExpression = !debugContextMenuExpression.isEmpty

        let addWatch = NSMenuItem(
            title: "Add Watch",
            action: #selector(debugAddWatchMenuAction(_:)),
            keyEquivalent: ""
        )
        addWatch.target = self
        addWatch.isEnabled = controller.canAddWatch && hasExpression
        menu.addItem(addWatch)

        let quickWatch = NSMenuItem(
            title: "QuickWatch…",
            action: #selector(debugQuickWatchMenuAction(_:)),
            keyEquivalent: ""
        )
        quickWatch.target = self
        quickWatch.isEnabled = controller.canUseQuickWatch
        menu.addItem(quickWatch)

        let pinDataTip = NSMenuItem(
            title: "Pin DataTip",
            action: #selector(debugPinDataTipMenuAction(_:)),
            keyEquivalent: ""
        )
        pinDataTip.target = self
        pinDataTip.isEnabled = controller.canPinDataTip && hasExpression
        menu.addItem(pinDataTip)

        debugContextMenuVisualizerNode = nil
        if hasExpression {
            let matchingNode = (controller.locals + controller.autos).first { node in
                node.name == debugContextMenuExpression || node.evaluateName == debugContextMenuExpression
            }
            if let matchingNode,
               let kind = DebugVisualizerSupport.kind(
                   forValue: matchingNode.value,
                   typeName: matchingNode.typeName,
                   variablesReference: matchingNode.variablesReference,
                   hasChildren: matchingNode.hasChildren
               ) {
                debugContextMenuVisualizerNode = matchingNode
                let inspectItem = NSMenuItem(
                    title: kind.actionLabel,
                    action: #selector(debugInspectVisualizerMenuAction(_:)),
                    keyEquivalent: ""
                )
                inspectItem.target = self
                menu.addItem(inspectItem)
            }
        }

        menu.addItem(.separator())

        let askAI = NSMenuItem(
            title: "Ask AI about Frame",
            action: #selector(debugAskAIMenuAction(_:)),
            keyEquivalent: ""
        )
        askAI.target = self
        askAI.isEnabled = controller.canAskAIAboutFrame
        menu.addItem(askAI)
        // The menu re-enables any item with an action as it opens, so an unavailable one has none (#848).
        for item in [toggleBreakpoint, breakpointConditions, runToCursor, addWatch, quickWatch, pinDataTip, askAI]
        where !item.isEnabled {
            item.action = nil
        }
        return menu
    }

    @objc private func debugToggleBreakpointMenuAction(_ sender: Any?) {
        guard !debugFilePath.isEmpty else { return }
        debugController?.toggleSourceBreakpoint(filePath: debugFilePath, line: debugContextMenuLine)
    }

    @objc private func debugBreakpointConditionsMenuAction(_ sender: Any?) {
        guard !debugFilePath.isEmpty else { return }
        debugController?.openBreakpointSettingsPeek(filePath: debugFilePath, line: debugContextMenuLine)
    }

    @objc private func debugRunToCursorMenuAction(_ sender: Any?) {
        guard let controller = debugController, !debugFilePath.isEmpty else { return }
        controller.runToCursor(filePath: debugFilePath, line: debugContextMenuLine)
    }

    @objc private func debugAddWatchMenuAction(_ sender: Any?) {
        guard !debugContextMenuExpression.isEmpty else { return }
        debugController?.addWatch(debugContextMenuExpression)
    }

    @objc private func debugQuickWatchMenuAction(_ sender: Any?) {
        debugController?.openQuickWatch(expression: debugContextMenuExpression)
    }

    @objc private func debugPinDataTipMenuAction(_ sender: Any?) {
        guard !debugFilePath.isEmpty, !debugContextMenuExpression.isEmpty else { return }
        debugController?.pinDataTip(
            filePath: debugFilePath,
            line: debugContextMenuLine,
            expression: debugContextMenuExpression
        )
    }

    @objc private func debugInspectVisualizerMenuAction(_ sender: Any?) {
        guard let node = debugContextMenuVisualizerNode else { return }
        debugController?.openVisualizer(for: node)
    }

    @objc private func debugAskAIMenuAction(_ sender: Any?) {
        debugController?.prepareAIContextForFrame()
    }

    override func setSelectedRange(
        _ charRange: NSRange,
        affinity: NSSelectionAffinity,
        stillSelecting stillSelectingFlag: Bool
    ) {
        let previousLineRect = lastActiveLineRect
        super.setSelectedRange(
            charRange,
            affinity: affinity,
            stillSelecting: stillSelectingFlag
        )
        let nextLineRect = charRange.length == 0 ? (activeCaretLineRect(for: charRange.location) ?? .zero) : .zero
        if previousLineRect != nextLineRect {
            if !previousLineRect.isEmpty { setNeedsDisplay(previousLineRect) }
            if !nextLineRect.isEmpty { setNeedsDisplay(nextLineRect) }
            lastActiveLineRect = nextLineRect
        }
        if !hasMarkedText() {
            refreshBracketHighlight()
        }
    }

    override func didChangeText() {
        super.didChangeText()
        if !hasMarkedText() {
            // #58: Retire diagnostic marks before any new text is drawn with
            // the previous revision's underlines.
            invalidateDiagnosticTextRevision()
            setCommandLinkRange(nil)
            refreshBracketHighlight()
            if delegate == nil { onSessionTextChange?(string) }
        }
    }

    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }
        insertDocumentNewline()
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.insertNewlineIgnoringFieldEditor(sender)
            return
        }
        insertDocumentNewline()
    }

    override func insertParagraphSeparator(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.insertParagraphSeparator(sender)
            return
        }
        insertDocumentNewline()
    }

    private func insertDocumentNewline() {
        guard isEditable else { return }
        if lineEnding == "\n" {
            super.insertNewline(nil)
            return
        }
        breakUndoCoalescing()
        insertText(lineEnding, replacementRange: selectedRange())
    }

    @objc func undo(_ sender: Any?) {
        guard sessionUndoManager.canUndo else { return }
        sessionUndoManager.undo()
    }

    @objc func redo(_ sender: Any?) {
        guard sessionUndoManager.canRedo else { return }
        sessionUndoManager.redo()
    }

    // MARK: - #49 Bracket highlight

    /// Recomputes the transient bracket highlight from the current caret
    /// position. Uses layout-manager temporary attributes only, so selection,
    /// text storage and undo history stay untouched. Reads the storage's
    /// mutable string without copying the document and skips work entirely
    /// unless the caret is adjacent to a delimiter.
    func refreshBracketHighlight() {
        let selection = selectedRange()
        guard selection.length == 0, let storageText = textStorage else {
            applyBracketHighlight(nil, textLength: textStorage?.length ?? 0)
            return
        }
        let ns: NSString = storageText.mutableString
        let match = DocumentBracketMatcher.match(
            in: ns,
            caretUTF16Location: selection.location
        )
        applyBracketHighlight(match, textLength: storageText.length)
    }

    func clearBracketHighlight() {
        applyBracketHighlight(nil, textLength: textStorage?.length ?? 0)
    }

    private func applyBracketHighlight(
        _ match: DocumentBracketMatch?,
        textLength length: Int
    ) {
        guard let layoutManager else {
            bracketMatch = nil
            bracketHighlightRanges = []
            return
        }
        for range in bracketHighlightRanges {
            guard range.location < length else { continue }
            let clampedLength = min(range.length, length - range.location)
            guard clampedLength > 0 else { continue }
            let clamped = NSRange(location: range.location, length: clampedLength)
            layoutManager.removeTemporaryAttribute(
                .backgroundColor,
                forCharacterRange: clamped
            )
        }
        guard let match else {
            bracketMatch = nil
            bracketHighlightRanges = []
            return
        }
        let ranges = [match.openingRange, match.closingRange]
        let highlight = MinkPalette.link.dynamicNSColor
        let background = highlight.withAlphaComponent(0.20)
        for range in ranges where range.location >= 0 && range.location < length {
            layoutManager.addTemporaryAttribute(
                .backgroundColor,
                value: background,
                forCharacterRange: range
            )
        }
        bracketMatch = match
        bracketHighlightRanges = ranges
    }

    // MARK: - #50 Toggle line comment

    @objc func toggleLineComment(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return }
        guard let edit = DocumentLineEditing.toggleLineComment(
            in: string,
            selection: selectedRange(),
            language: language.rawValue
        ) else {
            return
        }
        applyLineEdit(edit)
    }

    // MARK: - #51 Move selected lines

    @objc func moveLineUp(_ sender: Any?) {
        moveSelectedLines(.up)
    }

    @objc func moveLineDown(_ sender: Any?) {
        moveSelectedLines(.down)
    }

    private func moveSelectedLines(_ direction: DocumentLineMoveDirection) {
        guard isEditable, !hasMarkedText() else { return }
        guard let edit = DocumentLineEditing.moveLines(
            in: string,
            selection: selectedRange(),
            direction: direction
        ) else {
            return
        }
        applyLineEdit(edit)
    }

    // MARK: - #52 Duplicate line or block

    @objc func duplicateLine(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return }
        guard let edit = DocumentLineEditing.duplicateLines(
            in: string,
            selection: selectedRange(),
            lineEnding: lineEnding
        ) else {
            return
        }
        applyLineEdit(edit)
    }

    /// Applies a line transformation as exactly one undoable text edit. Only
    /// the affected region is replaced so edits stay cheap for large files.
    private func applyLineEdit(_ edit: DocumentLineEdit) {
        let current = string
        if edit.text == current {
            let clamped = DocumentEditorText.clampedSelection(
                edit.selection,
                in: current
            )
            if selectedRange() != clamped {
                setSelectedRange(clamped)
            }
            return
        }
        breakUndoCoalescing()
        guard let replacementRange = edit.replacementRange,
              let replacementString = edit.replacementString else {
            let oldRange = NSRange(location: 0, length: (current as NSString).length)
            guard shouldChangeText(in: oldRange, replacementString: edit.text) else {
                return
            }
            textStorage?.replaceCharacters(in: oldRange, with: edit.text)
            setSelectedRange(DocumentEditorText.clampedSelection(
                edit.selection,
                in: string
            ))
            didChangeText()
            breakUndoCoalescing()
            return
        }
        guard shouldChangeText(
            in: replacementRange,
            replacementString: replacementString
        ) else {
            return
        }
        textStorage?.replaceCharacters(
            in: replacementRange,
            with: replacementString
        )
        setSelectedRange(DocumentEditorText.clampedSelection(
            edit.selection,
            in: string
        ))
        didChangeText()
        breakUndoCoalescing()
    }

    // MARK: - Editor shortcuts

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           !hasMarkedText(),
           event.type == .keyDown {
            let flags = event.modifierFlags.intersection([
                .command, .option, .control, .shift,
            ])
            let key = event.charactersIgnoringModifiers?.lowercased()
            if flags.contains(.command),
               !flags.contains(.option),
               !flags.contains(.control),
               key == "z" {
                if flags.contains(.shift) {
                    if sessionUndoManager.canRedo {
                        sessionUndoManager.redo()
                        return true
                    }
                } else if sessionUndoManager.canUndo {
                    sessionUndoManager.undo()
                    return true
                }
            }
            if handleEditorShortcut(event) {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if handleAssistanceKey(event) {
            return
        }
        if handleEditorShortcut(event) {
            return
        }
        super.keyDown(with: event)
    }

    private func handleAssistanceKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !hasMarkedText(), let onAssistanceKey else {
            return false
        }
        let flags = event.modifierFlags.intersection([
            .command, .option, .control, .shift,
        ])
        if flags == [.control], event.keyCode == 49 { return onAssistanceKey(.showCompletion) }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 125: return onAssistanceKey(.moveDown)
        case 126: return onAssistanceKey(.moveUp)
        case 36, 76: return onAssistanceKey(.accept)
        case 53: return onAssistanceKey(.dismiss)
        default: return false
        }
    }

    override func resignFirstResponder() -> Bool {
        formatPrefix = nil
        return super.resignFirstResponder()
    }

    func handleEditorShortcut(_ event: NSEvent) -> Bool {
        let prefix = formatPrefix
        formatPrefix = nil
        guard event.type == .keyDown, !hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([
            .command, .option, .control, .shift,
        ])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let keyCode = event.keyCode
        if flags.isEmpty, keyCode == 120 || key == "\u{f705}" {
            return onAssistanceKey?(.renameSymbol) == true
        }
        if flags == [.command] {
            if keyCode == 36 || keyCode == 76 {
                if onAssistanceKey?(.quickActions) == true {
                    return true
                }
            }
            if Self.supportsFormatSelection(language), isEditable, selectedRange().length > 0 {
                if key == "k" {
                    formatPrefix = (event.timestamp, selectedRange())
                    return true
                }
                if key == "f", let prefix, prefix.selection == selectedRange(),
                   (0...2).contains(event.timestamp - prefix.timestamp) {
                    return onAssistanceKey?(.formatSelection) == true
                }
            }
            if key == "i" || keyCode == 34 {
                if onAssistanceKey?(.showQuickInfo) == true {
                    return true
                }
            }
            if key == "/" || keyCode == 44 {
                toggleLineComment(nil)
                return true
            }
        } else if flags == [.command, .shift] {
            if key == "7" || keyCode == 26 {
                toggleLineComment(nil)
                return true
            }
            if key == "d" || keyCode == 2 {
                duplicateLine(nil)
                return true
            }
        } else if flags == [.option] {
            if keyCode == 36 || keyCode == 76 {
                if onAssistanceKey?(.quickActions) == true {
                    return true
                }
            }
            if keyCode == 126 {
                moveLineUp(nil)
                return true
            }
            if keyCode == 125 {
                moveLineDown(nil)
                return true
            }
        }
        return false
    }
}

// MARK: - Scroll view and ruler

@MainActor
final class NativeEditorScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    var onTile: (() -> Void)?
    var onWindowChange: (() -> Void)?

    override func tile() {
        super.tile()
        onTile?()
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
}

/// Gutter line numbers drawn in the scroll view's vertical ruler. The ruler
/// paints the canvas background, a hairline separator, and right-aligned
/// monospaced numbers aligned to each line fragment.
@MainActor
final class LineNumberRulerView: NSRulerView {
    private(set) var font: NSFont
    private(set) var scale: CGFloat
    private(set) var lineStarts: [Int] = [0]
    private var syncedRevision = -1
    private var cachedCharacterLength = 0
    private var hasCachedCharacterLength = false

    // Milestone 19 debugger gutter overlays (#118, #119, #122, #822)
    weak var debugController: DebugController?
    var debugFilePath: String = ""
    var debugStateProvider: (@MainActor (UInt32) -> DebugGutterLineState?)?
    var debugHoveredLine: UInt32?
    var onDebugHoverLineChange: ((UInt32?) -> Void)?
    private var debugTrackingArea: NSTrackingArea?
    private var debugContextMenuLine: UInt32 = 1

    var currentLine: Int? {
        didSet {
            if currentLine != oldValue {
                needsDisplay = true
            }
        }
    }

    init(scrollView: NSScrollView?, scale: CGFloat) {
        let clamped = min(max(scale, 0.5), 3.0)
        self.scale = clamped
        self.font = MinkTypography.nsFont(for: .gutter, scale: clamped)
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        focusRingType = .none
        updateRuleThickness()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { true }

    // Keep top-down ruler coordinates even before the document view is attached (#862).
    override var isFlipped: Bool { true }

    override var acceptsFirstResponder: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func updateScale(_ newScale: CGFloat) {
        let clamped = min(max(newScale, 0.5), 3.0)
        guard abs(clamped - scale) > 0.0001 else { return }
        scale = clamped
        font = MinkTypography.nsFont(for: .gutter, scale: clamped)
        updateRuleThickness()
        needsDisplay = true
    }

    private func startsFromClient(or text: String) -> [Int] {
        if let textView = clientView as? NativeDocumentTextView, textView.string.utf16.count == text.utf16.count {
            return textView.cachedLineStarts()
        }
        return DocumentEditorText.lineStarts(in: text)
    }

    func refreshLineStarts(for text: String) {
        lineStarts = startsFromClient(or: text)
        cachedCharacterLength = (text as NSString).length
        hasCachedCharacterLength = true
        updateRuleThickness()
        needsDisplay = true
    }

    /// Returns line starts that are guaranteed valid for `text`'s length.
    /// Undo/redo can post a selection notification before the text-change
    /// notification refreshes the ruler, so this guards cursor mapping from
    /// using stale offsets from a longer document.
    func lineStarts(matching text: String) -> [Int] {
        if let textView = clientView as? NativeDocumentTextView {
            syncLineStarts(with: textView)
            return lineStarts
        }
        let length = (text as NSString).length
        if !hasCachedCharacterLength || cachedCharacterLength != length {
            refreshLineStarts(for: text)
        }
        return lineStarts
    }

    /// Keyed by the edit revision, so a same-length edit that moves a newline is seen.
    private func syncLineStarts(with textView: NativeDocumentTextView) {
        let starts = textView.cachedLineStarts()
        guard syncedRevision != textView.lineIndex.revision || !hasCachedCharacterLength else { return }
        syncedRevision = textView.lineIndex.revision
        lineStarts = starts
        cachedCharacterLength = textView.textStorage?.length ?? 0
        hasCachedCharacterLength = true
        updateRuleThickness()
    }

    func lineNumber(atUTF16Location location: Int) -> Int {
        DocumentEditorText.lineNumber(
            forUTF16Location: location,
            lineStarts: lineStarts
        )
    }

    private func updateRuleThickness() {
        let lineCount = max(1, lineStarts.count)
        let digits = max(2, String(lineCount).count)
        let sample = String(repeating: "8", count: digits)
        let measured = MinkTypography.measuredTextWidth(sample, font: font)
        let width = max(
            ceil(54 * scale),
            ceil(measured + ceil(36 * scale))
        )
        if abs(ruleThickness - width) > 0.5 {
            ruleThickness = width
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let debugTrackingArea {
            removeTrackingArea(debugTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        debugTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard let line = debugLine(atRulerPoint: convert(event.locationInWindow, from: nil)) else {
            toolTip = nil
            if debugHoveredLine != nil {
                debugHoveredLine = nil
                onDebugHoverLineChange?(nil)
                needsDisplay = true
            }
            return
        }
        toolTip = debugStateProvider?(line)?.tooltip
        if debugHoveredLine != line {
            debugHoveredLine = line
            onDebugHoverLineChange?(line)
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        toolTip = nil
        if debugHoveredLine != nil {
            debugHoveredLine = nil
            onDebugHoverLineChange?(nil)
            needsDisplay = true
        }
    }

    private func debugLine(atRulerPoint point: NSPoint) -> UInt32? {
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return nil }
        let origin = textView.textContainerOrigin
        let relativePoint = convert(NSPoint.zero, from: textView)
        let baseY = relativePoint.y + origin.y
        let containerY = point.y - baseY
        let usedRect = layoutManager.usedRect(for: textContainer)
        let extraRect = layoutManager.extraLineFragmentRect
        let maxContentY = max(usedRect.maxY, extraRect.maxY)
        guard containerY >= -1, containerY <= maxContentY + 200 else { return nil }
        let text = textView.string
        let starts = lineStarts(matching: text)
        if text.isEmpty { return 1 }
        layoutManager.ensureLayout(for: textContainer)
        if extraRect.height > 0, containerY >= extraRect.minY, containerY <= extraRect.maxY {
            return UInt32(max(1, starts.count))
        }
        let containerPoint = CGPoint(x: 0, y: max(0, containerY))
        var glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: nil
        )
        let numberOfGlyphs = layoutManager.numberOfGlyphs
        guard numberOfGlyphs > 0 else { return 1 }
        glyphIndex = min(max(0, glyphIndex), numberOfGlyphs - 1)
        let lineRect = layoutManager.lineFragmentRect(
            forGlyphAt: glyphIndex,
            effectiveRange: nil
        )
        let lineTop = baseY + lineRect.minY
        if point.y < lineTop, glyphIndex > 0 {
            let previous = layoutManager.lineFragmentRect(
                forGlyphAt: glyphIndex - 1,
                effectiveRange: nil
            )
            let previousTop = baseY + previous.minY
            if point.y < lineTop, point.y >= previousTop {
                let characterIndex = layoutManager.characterIndexForGlyph(at: max(0, glyphIndex - 1))
                return UInt32(DocumentEditorText.lineNumber(
                    forUTF16Location: characterIndex,
                    lineStarts: starts
                ))
            }
        }
        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return UInt32(DocumentEditorText.lineNumber(
            forUTF16Location: characterIndex,
            lineStarts: starts
        ))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if point.x >= 0, point.x <= bounds.width,
           let line = debugLine(atRulerPoint: point),
           let controller = debugController,
           !debugFilePath.isEmpty {
            controller.toggleSourceBreakpoint(filePath: debugFilePath, line: line)
            needsDisplay = true
            return
        }
        if let textView = clientView as? NSTextView, let window = textView.window {
            window.makeFirstResponder(textView)
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller = debugController,
              !debugFilePath.isEmpty,
              let line = debugLine(atRulerPoint: convert(event.locationInWindow, from: nil)) else {
            return super.menu(for: event)
        }
        debugContextMenuLine = line
        let matchingRecord = controller.breakpointsForFile(debugFilePath).first {
            $0.requestedLine == line || $0.boundLine == line
        }
        let menu = NSMenu()
        let toggleItem = NSMenuItem(
            title: matchingRecord == nil ? "Toggle Breakpoint" : "Delete Breakpoint",
            action: #selector(debugGutterMenuToggle(_:)),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        if let record = matchingRecord {
            let enableItem = NSMenuItem(
                title: record.enabled ? "Disable Breakpoint" : "Enable Breakpoint",
                action: #selector(debugGutterMenuToggleEnabled(_:)),
                keyEquivalent: ""
            )
            enableItem.target = self
            menu.addItem(enableItem)
        }
        let conditionsItem = NSMenuItem(
            title: "Conditions…",
            action: #selector(debugGutterMenuConditions(_:)),
            keyEquivalent: ""
        )
        conditionsItem.target = self
        menu.addItem(conditionsItem)
        menu.addItem(.separator())

        let runToCursor = NSMenuItem(
            title: "Run to Cursor",
            action: #selector(debugGutterMenuRunToCursor(_:)),
            keyEquivalent: ""
        )
        runToCursor.target = self
        menu.addItem(runToCursor)

        let newFunction = NSMenuItem(
            title: "New Function Breakpoint…",
            action: #selector(debugGutterMenuNewFunction(_:)),
            keyEquivalent: ""
        )
        newFunction.target = self
        menu.addItem(newFunction)
        return menu
    }

    @objc private func debugGutterMenuToggle(_ sender: Any?) {
        guard let controller = debugController, !debugFilePath.isEmpty else { return }
        if let record = controller.breakpointsForFile(debugFilePath).first(where: {
            $0.requestedLine == debugContextMenuLine || $0.boundLine == debugContextMenuLine
        }) {
            controller.deleteBreakpoint(id: record.id)
        } else {
            controller.toggleSourceBreakpoint(filePath: debugFilePath, line: debugContextMenuLine)
        }
        needsDisplay = true
    }

    @objc private func debugGutterMenuToggleEnabled(_ sender: Any?) {
        guard let controller = debugController, !debugFilePath.isEmpty,
              let record = controller.breakpointsForFile(debugFilePath).first(where: {
                  $0.requestedLine == debugContextMenuLine || $0.boundLine == debugContextMenuLine
              }) else { return }
        controller.setBreakpointEnabled(id: record.id, enabled: !record.enabled)
        needsDisplay = true
    }

    @objc private func debugGutterMenuConditions(_ sender: Any?) {
        guard let controller = debugController, !debugFilePath.isEmpty else { return }
        controller.openBreakpointSettingsPeek(filePath: debugFilePath, line: debugContextMenuLine)
    }

    @objc private func debugGutterMenuRunToCursor(_ sender: Any?) {
        guard let controller = debugController, !debugFilePath.isEmpty else { return }
        controller.runToCursor(filePath: debugFilePath, line: debugContextMenuLine)
    }

    @objc private func debugGutterMenuNewFunction(_ sender: Any?) {
        debugController?.openNewFunctionBreakpointSheet()
    }

    private func drawDebugGutterMarker(
        state: DebugGutterLineState,
        lineTop: CGFloat,
        lineHeight: CGFloat
    ) {
        let side = ceil(11 * scale)
        let baseX = ceil(4.5 * scale)
        let y = lineTop + max(0, (lineHeight - side) / 2)
        let glyphRect = NSRect(x: baseX, y: y, width: side, height: side)
        if let glyph = state.breakpointGlyph {
            let conditional = state.breakpointRecord.map(DebugGutterOverlayHelpers.hasConditionOrHitCount) ?? glyph.isConditional
            DebugGutterAppKitDrawing.drawBreakpointGlyph(glyph, in: glyphRect, isConditional: conditional)
        }
        let hasMarker = state.showExceptionBadge
            || state.showNextStatementArrow
            || state.showCallerArrow
        guard hasMarker else { return }
        let markerRect: NSRect
        if state.breakpointGlyph != nil {
            let inset = ceil(side * 0.20)
            markerRect = glyphRect.insetBy(dx: inset, dy: inset)
        } else {
            markerRect = glyphRect
        }
        if state.showExceptionBadge {
            DebugGutterAppKitDrawing.drawExceptionBadge(in: markerRect)
        } else if state.showNextStatementArrow {
            DebugGutterAppKitDrawing.drawNextStatementArrow(in: markerRect)
        } else if state.showCallerArrow {
            DebugGutterAppKitDrawing.drawCallerFrameArrow(in: markerRect)
        }
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        let background = MinkPalette.canvas.dynamicNSColor
        background.setFill()
        NSBezierPath(rect: bounds).fill()

        let separator = MinkPalette.line.dynamicNSColor
        separator.setFill()
        NSBezierPath(
            rect: NSRect(
                x: bounds.maxX - 1,
                y: bounds.minY,
                width: 1,
                height: bounds.height
            )
        ).fill()

        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              let textStorage = textView.textStorage else {
            return
        }

        let text = textStorage.string
        let characterLength = (text as NSString).length
        _ = lineStarts(matching: text)

        let relativePoint = convert(NSPoint.zero, from: textView)
        let containerOrigin = textView.textContainerOrigin
        let baseY = relativePoint.y + containerOrigin.y
        let normalColor = MinkPalette.gutter.dynamicNSColor
        let currentColor = MinkPalette.code.dynamicNSColor
        let rightPadding = ceil(10 * scale)

        func drawNumber(_ number: Int, lineRect: NSRect) {
            let color = currentLine == number ? currentColor : normalColor
            let attributed = NSAttributedString(
                string: "\(number)",
                attributes: [.font: font, .foregroundColor: color]
            )
            let size = attributed.size()
            let x = max(4, bounds.width - rightPadding - size.width)
            let y = baseY + lineRect.minY
                + max(0, (lineRect.height - size.height) / 2)
            guard y + size.height >= bounds.minY - 1,
                  y <= bounds.maxY + 1 else { return }
            attributed.draw(at: NSPoint(x: x, y: y))
            let debugState = debugStateProvider?(UInt32(number))
            let hasDebugMarker = debugState.map {
                $0.breakpointGlyph != nil
                    || $0.showExceptionBadge
                    || $0.showNextStatementArrow
                    || $0.showCallerArrow
                    || $0.showRunToClickGlyph
            } ?? false
            if let severity = (textView as? NativeDocumentTextView)?.lineSeverities[number] {
                let iconName: MinkIconName = switch severity {
                case .error: .circleX
                case .warning: .triangleAlert
                case .info: .info
                }
                let side = hasDebugMarker ? ceil(10 * scale) : ceil(14 * scale)
                let iconX = hasDebugMarker ? ceil(17.5 * scale) : ceil(4 * scale)
                let iconRect = CGRect(
                    x: iconX,
                    y: y + (size.height - side) / 2,
                    width: side,
                    height: side
                )
                if let cgContext = NSGraphicsContext.current?.cgContext,
                   let path = MinkIcon.definition(for: iconName).path(in: iconRect) {
                    cgContext.saveGState()
                    cgContext.setFillColor(severity.markerUnderlineColor.cgColor)
                    cgContext.addPath(path.cgPath)
                    cgContext.fillPath()
                    cgContext.restoreGState()
                }
            }
            if let debugState {
                drawDebugGutterMarker(
                    state: debugState,
                    lineTop: baseY + lineRect.minY,
                    lineHeight: lineRect.height
                )
            }
        }

        if characterLength == 0 {
            let lineHeight = ceil(
                font.ascender - font.descender + font.leading
            )
            drawNumber(
                1,
                lineRect: NSRect(x: 0, y: 0, width: 0, height: lineHeight)
            )
            return
        }

        let visibleRect = scrollView?.contentView.bounds ?? textView.visibleRect
        let containerRect = visibleRect.offsetBy(
            dx: -containerOrigin.x,
            dy: -containerOrigin.y
        )
        let glyphRange = layoutManager.glyphRange(
            forBoundingRect: containerRect,
            in: textContainer
        )
        if glyphRange.length > 0 {
            var glyphIndex = glyphRange.location
            let glyphEnd = NSMaxRange(glyphRange)
            while glyphIndex < glyphEnd {
                var effectiveRange = NSRange(location: 0, length: 0)
                let lineRect = layoutManager.lineFragmentRect(
                    forGlyphAt: glyphIndex,
                    effectiveRange: &effectiveRange
                )
                guard effectiveRange.length > 0 else { break }
                let characterRange = layoutManager.characterRange(
                    forGlyphRange: effectiveRange,
                    actualGlyphRange: nil
                )
                // #53: With soft wrap, only the first visual fragment of each
                // logical line draws a number; continuation rows stay blank.
                if let number = DocumentEditorText.rulerLineNumber(
                    forVisualFragmentAtUTF16Location: characterRange.location,
                    lineStarts: lineStarts
                ) {
                    let glyphRect = layoutManager.boundingRect(
                        forGlyphRange: NSRange(location: effectiveRange.location, length: 1),
                        in: textContainer
                    )
                    drawNumber(number, lineRect: glyphRect.isEmpty ? lineRect : glyphRect)
                }
                let nextIndex = NSMaxRange(effectiveRange)
                guard nextIndex > glyphIndex else { break }
                glyphIndex = nextIndex
            }
        }

        let extraLineRect = layoutManager.extraLineFragmentRect
        if extraLineRect.height > 0 {
            drawNumber(max(1, lineStarts.count), lineRect: extraLineRect)
        }
    }
}

// MARK: - Debug editor render signature & geometry bridge

/// Value-typed snapshot of all debug state affecting an editor's gutter,
/// line highlights, and hover controls so SwiftUI `updateNSView` and AppKit
/// `needsDisplay` invalidate whenever breakpoints or execution state change.
struct DebugEditorRenderSignature: Equatable {
    let filePath: String
    let fileBreakpoints: [SessionBreakpoint]
    let activeSessionID: UInt64?
    let activeSessionStage: DebugSessionStage?
    let stopGeneration: UInt64?
    let selectedFrameID: Int64?
    let activeExecutionFile: String?
    let activeExecutionLine: UInt32?
    let selectedCallerFile: String?
    let selectedCallerLine: UInt32?
    let activeExceptionFile: String?
    let activeExceptionLine: UInt32?
    let activeExceptionType: String?
    let isHistoricalMode: Bool
    let hoveredGutterLine: UInt32?

    @MainActor
    static func make(
        controller: DebugController,
        filePath: String,
        hoveredGutterLine: UInt32?,
        prefilteredBreakpoints: [SessionBreakpoint]? = nil
    ) -> DebugEditorRenderSignature {
        let breakpoints = prefilteredBreakpoints ?? (filePath.isEmpty ? [] : controller.breakpointsForFile(filePath))
        let activeSession = controller.activeSession
        let executionFrame = controller.shownExecutionFrame
        let callerFrame = controller.shownCallerFrame
        let exception = controller.shownExceptionHelper
        return DebugEditorRenderSignature(
            filePath: filePath,
            fileBreakpoints: breakpoints,
            activeSessionID: controller.activeSessionID,
            activeSessionStage: activeSession?.stage,
            stopGeneration: activeSession?.stopGeneration,
            selectedFrameID: controller.selectedFrameID,
            activeExecutionFile: executionFrame?.sourceFile,
            activeExecutionLine: executionFrame?.sourceLine,
            selectedCallerFile: callerFrame?.sourceFile,
            selectedCallerLine: callerFrame?.sourceLine,
            activeExceptionFile: exception?.sourceFile,
            activeExceptionLine: exception?.sourceLine,
            activeExceptionType: exception?.exceptionType,
            isHistoricalMode: controller.isHistoricalMode,
            hoveredGutterLine: hoveredGutterLine
        )
    }
}

/// Connects the live AppKit text view geometry to the SwiftUI debug overlay
/// host without changing source line numbering or layering.
@MainActor
@Observable
final class DebugEditorGeometryModel {
    @ObservationIgnored weak var coordinator: DocumentEditorCoordinator?
    var revision: Int = 0
    @ObservationIgnored var isOverlayShown = false
    @ObservationIgnored let inlineValues = DebugInlineValuesCache()

    var hoveredGutterLine: UInt32?
    var hoveredEditorLine: UInt32?
    var hoverDataTipTokenRect: CGRect?
    var hoverDataTipPopoverFrame: CGRect = .zero
    var gutterHoverBarFrame: CGRect = .zero
    var runToClickFrame: CGRect = .zero
    var isControlKeyHeld: Bool = false

    func lineYPosition(_ line: UInt32) -> CGFloat? {
        coordinator?.debugLineYPosition(line)
    }

    func lineEndX(_ line: UInt32) -> CGFloat? {
        coordinator?.debugLineEndX(line)
    }

    var lineHeight: CGFloat {
        coordinator?.debugLineHeight ?? 21
    }

    var gutterWidth: CGFloat {
        coordinator?.debugGutterWidth ?? 56
    }

    func setPointerInDebugPopover(_ inside: Bool) {
        coordinator?.setPointerInDebugPopover(inside)
    }

    func setPointerInDebugGutterHoverBar(_ inside: Bool) {
        coordinator?.setPointerInDebugGutterHoverBar(inside)
    }

    func setPointerInRunToClick(_ inside: Bool) {
        coordinator?.setPointerInRunToClick(inside)
    }

    func setHoverDataTipPopoverFrame(_ frame: CGRect) {
        hoverDataTipPopoverFrame = frame
        coordinator?.setHoverDataTipPopoverFrame(frame)
    }

    func setGutterHoverBarFrame(_ frame: CGRect) {
        gutterHoverBarFrame = frame
        coordinator?.setGutterHoverBarFrame(frame)
    }

    func setRunToClickFrame(_ frame: CGRect) {
        runToClickFrame = frame
        coordinator?.setRunToClickFrame(frame)
    }

    func setDataTipInteractionLocked(_ locked: Bool) {
        coordinator?.setDataTipInteractionLocked(locked)
    }
}

// MARK: - Coordinator

/// Bridges the persistent text view in a `DocumentEditorSession` to a
/// scroll view, ruler, and the workbench callbacks. Holds no strong reference
/// back to the view model, session owner, or SwiftUI view.
@MainActor
final class DocumentEditorCoordinator: NSObject, NSTextViewDelegate {
    var scrollView: NativeEditorScrollView?
    private(set) var rulerView: LineNumberRulerView?
    private(set) var session: DocumentEditorSession?
    private(set) var currentDocumentId: String?

    var onTextChange: ((String, String) -> Void)?
    var onCursorChange: ((String, Int, Int) -> Void)?
    var onSelectionChange: ((String, NSRange) -> Void)?
    var onScrollChange: ((String, CGFloat) -> Void)?
    var onFocus: (() -> Void)?
    var completionController: CompletionController?
    var quickInfoController: QuickInfoController?

    private weak var configuredViewModel: WorkbenchViewModel?
    private var lastAssistanceDocumentId: String?
    private var lastAssistanceText: String?
    private var lastAssistanceCaret: Int?
    private var isApplyingState = false
    private var isApplyingScroll = false
    private var needsScrollRestore = false
    private var isReady = false
    private var isSynchronizingFocus = false
    private var isHandlingLayout = false
    private var isSizingDocumentView = false
    private var isEditorFocused = false
    private var rulerNeedsLineStarts = true
    private var lastSeenDocumentId: String?
    private var lastSeenDocumentCursor: (line: Int, column: Int)?
    private var lastSeenDocumentScrollOffset: CGFloat?
    private var lastReportedCursor: (line: Int, column: Int)?
    private var lastReportedSelection: NSRange?
    private var lastReportedScrollY: CGFloat?
    private var lastIssueNavigationRevealToken: Int = 0
    private var lastScrollRestoreToken: Int = 0
    private var lastClipContentInsets = NSEdgeInsetsZero
    private var pendingSelectionReveal = false
    private var pendingDocumentViewSession: DocumentEditorSession?
    private var documentViewAttachGeneration: UInt64 = 0

    // Milestone 19 debugger overlay geometry & hover coordination.
    private weak var debugGeometry: DebugEditorGeometryModel?
    private weak var activeDebugController: DebugController?
    private var debugHoveredGutterLine: UInt32?
    private var lastDebugStopSignature: String?
    private var lastDebugRenderSignature: DebugEditorRenderSignature?
    private var debugGeometryNotifyScheduled = false
    private var debugGutterHoverDismissTask: Task<Void, Never>?
    private var isPointerInDebugGutterHoverBar = false
    private var gutterHoverBarFrame: CGRect = .zero
    private var debugRunToClickDismissTask: Task<Void, Never>?
    private var isPointerInRunToClick = false
    private var runToClickFrame: CGRect = .zero
    private var isDataTipInteractionLocked = false
    private var isPointerInQuickInfoPopover = false
    private var quickInfoPopoverFrame: CGRect = .zero
    private var quickInfoDismissTask: Task<Void, Never>?
    private var hoverPopupEventMonitor: Any?

    private static func visibleViewportSize(of clipView: NSClipView) -> NSSize {
        let boundsSize = clipView.bounds.size
        let insets = clipView.contentInsets
        return NSSize(
            width: max(0, boundsSize.width - insets.left - insets.right),
            height: max(0, boundsSize.height - insets.top - insets.bottom)
        )
    }

    private static func logicalScrollOffset(from clipView: NSClipView) -> NSPoint {
        let origin = clipView.bounds.origin
        let insets = clipView.contentInsets
        return NSPoint(
            x: max(0, origin.x + insets.left),
            y: max(0, origin.y + insets.top)
        )
    }

    private static func clipOrigin(
        forLogicalOffset offset: NSPoint,
        in clipView: NSClipView
    ) -> NSPoint {
        let insets = clipView.contentInsets
        return NSPoint(
            x: max(0, offset.x) - insets.left,
            y: max(0, offset.y) - insets.top
        )
    }

    private static func contentInsetsDiffer(
        _ lhs: NSEdgeInsets,
        _ rhs: NSEdgeInsets
    ) -> Bool {
        abs(lhs.left - rhs.left) > 0.5
            || abs(lhs.top - rhs.top) > 0.5
            || abs(lhs.right - rhs.right) > 0.5
            || abs(lhs.bottom - rhs.bottom) > 0.5
    }

    override init() {
        super.init()
    }

    func configureCallbacks(for viewModel: WorkbenchViewModel) {
        let model = viewModel
        configuredViewModel = model
        completionController = model.completionController
        quickInfoController = model.quickInfoController
        onTextChange = { [weak model] documentId, text in
            model?.editDocument(documentId, text: text)
        }
        onCursorChange = { [weak model] documentId, line, column in
            model?.updateCursor(line: line, column: column, for: documentId)
        }
        onSelectionChange = { [weak model] documentId, range in
            model?.updateSelection(range, cursorAlreadyReported: true, for: documentId)
        }
        onScrollChange = { [weak model] documentId, offset in
            model?.updateScrollOffset(offset, for: documentId)
        }
        onFocus = { [weak model] in
            model?.focusRegion(.editor)
        }
    }

    func makeScrollView() -> NativeEditorScrollView {
        let scrollView = NativeEditorScrollView(frame: .zero)
        install(scrollView: scrollView)
        return scrollView
    }

    private func install(scrollView: NativeEditorScrollView) {
        self.scrollView = scrollView
        // Pin the code editor to left-to-right: in RTL environments AppKit
        // mirrors NSScrollView, which would open documents at the right edge.
        scrollView.userInterfaceLayoutDirection = .leftToRight
        scrollView.contentView.userInterfaceLayoutDirection = .leftToRight
        let canvas = MinkPalette.canvas.dynamicNSColor
        scrollView.drawsBackground = true
        scrollView.backgroundColor = canvas
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.focusRingType = .none
        scrollView.contentView.focusRingType = .none
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.scrollerInsets = NSEdgeInsetsZero
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewBoundsDidChangeSelector),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.onLayout = { [weak self] in
            self?.layoutDidChange()
        }
        scrollView.onTile = { [weak self] in
            self?.scrollViewDidTile()
        }
        scrollView.onWindowChange = { [weak self] in
            self?.windowDidChange()
        }
    }

    func update(
        session newSession: DocumentEditorSession,
        documentId: String,
        text: String,
        isEditable: Bool,
        lineEnding: String,
        cursorLine: Int,
        cursorColumn: Int,
        scrollOffset: CGFloat,
        zoomPercent: Int,
        isFocused: Bool,
        selection: WorkbenchSelection? = nil,
        language: DocumentLanguage? = nil,
        softWrap: Bool = false,
        showsWhitespace: Bool = false,
        diagnostics: [WorkbenchDiagnostic]? = nil,
        documentPath: String? = nil,
        documentFileName: String? = nil,
        issueNavigationRevealToken: Int = 0,
        scrollRestoreToken: Int = 0
    ) {
        guard let scrollView else { return }
        let textView = newSession.textView
        if textView.hasMarkedText() {
            // Keep IME composition untouched until it commits or cancels.
            return
        }
        if let language {
            newSession.language = language
        }

        let pendingForNewSession = pendingDocumentViewSession === newSession
        let needsAttach = session !== newSession
            || (scrollView.documentView !== textView && !pendingForNewSession)
            || (rulerView == nil && session !== newSession)
        if needsAttach {
            if let oldSession = session, oldSession !== newSession {
                detachTextView(from: scrollView)
            }
            attach(session: newSession, to: scrollView)
        }

        let previousDocumentId = currentDocumentId
        currentDocumentId = documentId
        isEditorFocused = isFocused
        let previousScale = newSession.scale
        let restoresScroll = scrollRestoreToken != lastScrollRestoreToken
        lastScrollRestoreToken = scrollRestoreToken

        // #47: resolve the language from the document name via the shared
        // resolver; explicit callers and the view model both feed this path.
        // #60: the view model supplies the plugin-effective language.
        let resolvedLanguage = language
            ?? configuredViewModel?.effectiveLanguage(forDocumentId: documentId)
            ?? DocumentLanguage(fileName: documentId)
        isApplyingState = true
        let textChanged = newSession.loadIfNeeded(
            documentId: documentId,
            text: text,
            lineEnding: lineEnding,
            initialLine: cursorLine,
            initialColumn: cursorColumn,
            initialScrollOffset: scrollOffset,
            isEditable: isEditable,
            zoomPercent: zoomPercent,
            initialSelection: selection?.range,
            language: resolvedLanguage
        )
        let scaleChanged = abs(newSession.scale - previousScale) > 0.0001
        // #53: Apply display-only options after loading text. Neither path
        // touches text storage, selection, undo, or the document model.
        let softWrapChanged = newSession.applySoftWrap(softWrap)
        let whitespaceChanged = newSession.applyShowWhitespace(showsWhitespace)
        scrollView.hasHorizontalScroller = !newSession.softWrap
        scrollView.horizontalScrollElasticity = newSession.softWrap ? .none : .allowed
        if softWrapChanged {
            // Re-wrap at the viewport width and clamp horizontal scroll to 0
            // while preserving the saved vertical offset.
            self.needsScrollRestore = true
            rulerView?.needsDisplay = true
        }
        if whitespaceChanged {
            rulerView?.needsDisplay = true
        }
        if textView.delegate !== self {
            textView.delegate = self
        }
        if let savedSelection = newSession.savedSelection {
            let clamped = DocumentEditorText.clampedSelection(
                savedSelection,
                in: textView.string
            )
            if textView.selectedRange() != clamped {
                textView.setSelectedRange(clamped)
                newSession.savedSelection = clamped
            }
        }
        // #57: Adopt an externally supplied exact UTF-16 selection (for
        // example activating an Issue) without waiting for a caret-only move.
        var adoptedExternalSelection = false
        if let selection {
            let target = DocumentEditorText.clampedSelection(
                selection.range,
                in: textView.string
            )
            if textView.selectedRange() != target {
                textView.setSelectedRange(target)
                newSession.savedSelection = target
                lastReportedSelection = target
                lastReportedCursor = (cursorLine, cursorColumn)
                adoptedExternalSelection = true
            }
        }
        if needsAttach || textChanged {
            rulerNeedsLineStarts = true
        }

        if let ruler = rulerView {
            ruler.updateScale(newSession.scale)
            if rulerNeedsLineStarts {
                ruler.refreshLineStarts(for: textView.string)
                rulerNeedsLineStarts = false
            }
            updateRulerCurrentLine()
        }

        if !restoresScroll {
            adoptExternalCursorIfNeeded(
                previousDocumentId: previousDocumentId,
                documentId: documentId,
                cursorLine: cursorLine,
                cursorColumn: cursorColumn,
                session: newSession,
                scrollView: scrollView
            )
        }

        var needsScrollRestore = self.needsScrollRestore
        if restoresScroll {
            newSession.savedScrollOffset = NSPoint(x: 0, y: max(0, scrollOffset))
            newSession.hasSavedScrollOffset = true
            self.needsScrollRestore = true
            needsScrollRestore = true
            pendingSelectionReveal = false
        }
        if previousDocumentId == documentId,
           let lastSeenScroll = lastSeenDocumentScrollOffset,
           abs(scrollOffset - lastSeenScroll) > 0.5 {
            let originY = Self.logicalScrollOffset(from: scrollView.contentView).y
            if abs(scrollOffset - originY) > 0.5
                || abs(scrollOffset - newSession.savedScrollOffset.y) > 0.5 {
                newSession.savedScrollOffset = NSPoint(
                    x: newSession.savedScrollOffset.x,
                    y: max(0, scrollOffset)
                )
                newSession.hasSavedScrollOffset = true
                needsScrollRestore = true
                self.needsScrollRestore = true
            }
        }
        if isReady,
           Self.contentInsetsDiffer(
               scrollView.contentView.contentInsets,
               lastClipContentInsets
           ) {
            self.needsScrollRestore = true
            needsScrollRestore = true
        }

        if needsScrollRestore || textChanged || scaleChanged || needsAttach || softWrapChanged {
            updateDocumentViewSize()
        }
        if self.needsScrollRestore {
            restoreScrollIfNeeded()
        }
        let revealsNavigationRange = issueNavigationRevealToken != lastIssueNavigationRevealToken
        if revealsNavigationRange {
            lastIssueNavigationRevealToken = issueNavigationRevealToken
        }
        if !restoresScroll, adoptedExternalSelection || revealsNavigationRange {
            let visibleSize = Self.visibleViewportSize(of: scrollView.contentView)
            // A newly opened document is attached on the next main-loop turn;
            // revealing before then does nothing (#1082).
            if pendingDocumentViewSession == nil, visibleSize.width > 0 || visibleSize.height > 0 {
                revealSelectedRange(
                    in: textView,
                    session: newSession,
                    scrollView: scrollView
                )
                pendingSelectionReveal = false
            } else {
                pendingSelectionReveal = true
            }
        }

        updateRulerCurrentLine()
        let currentCursor = cursorPosition(in: textView)
        if lastReportedCursor == nil {
            lastReportedCursor = currentCursor
        }
        if lastReportedSelection == nil {
            lastReportedSelection = textView.selectedRange()
        }
        if lastReportedScrollY == nil {
            lastReportedScrollY = newSession.savedScrollOffset.y
        }

        lastSeenDocumentId = documentId
        lastSeenDocumentCursor = (cursorLine, cursorColumn)
        lastSeenDocumentScrollOffset = scrollOffset
        isApplyingState = false

        // #49: reflect the restored caret/selection in the bracket highlight.
        textView.refreshBracketHighlight()
        // #58: Resolve current Roslyn diagnostics against this exact text
        // revision and present them as temporary underlines. Old reports are
        // rejected after an edit until a fresh report arrives.
        if textChanged {
            textView.invalidateDiagnosticTextRevision()
        }
        let markerFileName = documentFileName
            ?? configuredViewModel?.documents[documentId]?.fileName
            ?? (documentId as NSString).lastPathComponent
        let markerPath = documentPath
            ?? configuredViewModel?.documents[documentId]?.fileURL?.path
        textView.updateDiagnosticMarkers(
            diagnostics: diagnostics ?? configuredViewModel?.issues ?? [],
            documentId: documentId,
            documentPath: markerPath,
            fileName: markerFileName
        )
        synchronizeAssistanceAfterUpdate(
            previousDocumentId: previousDocumentId,
            documentId: documentId,
            language: resolvedLanguage,
            textView: textView
        )
        syncFocusIfNeeded()
    }

    private func attach(
        session newSession: DocumentEditorSession,
        to scrollView: NativeEditorScrollView
    ) {
        let alreadyShowing = scrollView.documentView === newSession.textView
        if alreadyShowing, session === newSession, rulerView != nil,
           rulerView?.clientView === newSession.textView {
            return
        }
        pendingDocumentViewSession = newSession
        documentViewAttachGeneration &+= 1
        let generation = documentViewAttachGeneration
        session = newSession
        let textView = newSession.textView
        textView.userInterfaceLayoutDirection = .leftToRight
        textView.delegate = self
        if let layoutManager = textView.layoutManager as? DocumentEditorLayoutManager {
            layoutManager.onLensSpacingChange = { [weak self] in
                MainActor.assumeIsolated { self?.layoutDidChange() }
            }
        }
        textView.onFocusGained = { [weak self] in
            self?.textViewDidBecomeFirstResponder()
        }
        textView.onAssistanceKey = { [weak self] key in
            self?.handleAssistanceKey(key) ?? false
        }
        textView.onAssistanceHoverPoint = { [weak self] point, commandPressed in
            self?.handleAssistanceHover(point, commandPressed: commandPressed)
        }
        textView.onAssistancePointerExited = { [weak self] in
            self?.handleAssistancePointerExited()
        }
        textView.onAssistanceImmediateDismiss = { [weak self] in
            self?.quickInfoDismissTask?.cancel()
            self?.quickInfoDismissTask = nil
        }
        textView.onSuppressQuickInfo = { [weak self] in
            self?.suppressQuickInfoForDebugging()
        }
        textView.onDebugHoverTargetPresented = { [weak self] rect in
            self?.debugGeometry?.hoverDataTipTokenRect = rect
            self?.session?.textView.activeDataTipTokenRect = rect
            self?.updateHoverPopupEventMonitor()
        }
        textView.shouldProtectDebugHoverAtCurrentPointer = { [weak self] in
            guard let self else { return false }
            if self.isDataTipInteractionLocked { return true }
            guard let pointer = self.currentPointerInViewport() else { return false }
            return self.isPointerProtectingDataTip(pointer)
        }
        textView.onDebugHoverMonitorNeedsUpdate = { [weak self] in
            self?.updateHoverPopupEventMonitor()
        }
        textView.onDebugHoveredEditorLineChange = { [weak self] line in
            self?.handleDebugEditorLineHover(line)
        }
        textView.onDebugControlModifierChange = { [weak self] held in
            if self?.debugGeometry?.isControlKeyHeld != held {
                self?.debugGeometry?.isControlKeyHeld = held
            }
        }
        textView.onCommandClickAtViewPoint = { [weak self] point in
            guard let self, let model = self.configuredViewModel, let session = self.session else {
                return false
            }
            guard let offset = self.characterOffset(atViewPoint: point, in: session.textView) else {
                return false
            }
            model.goToDefinition(atUTF16Offset: offset)
            return true
        }
        let ruler: LineNumberRulerView
        if let existing = rulerView {
            ruler = existing
        } else {
            ruler = LineNumberRulerView(scrollView: scrollView, scale: newSession.scale)
            rulerView = ruler
            scrollView.verticalRulerView = ruler
            scrollView.hasVerticalRuler = true
            scrollView.rulersVisible = true
        }
        ruler.updateScale(newSession.scale)
        if alreadyShowing {
            ruler.clientView = textView
            pendingDocumentViewSession = nil
        } else {
            // Attach the new client view only when the document view swap runs,
            // so the gutter never draws against an unattached/unflipped client (#862).
            ruler.clientView = nil
        }

        needsScrollRestore = true
        isReady = false
        lastClipContentInsets = NSEdgeInsetsZero
        pendingSelectionReveal = false
        rulerNeedsLineStarts = true
        lastSeenDocumentId = nil
        lastSeenDocumentCursor = nil
        lastSeenDocumentScrollOffset = nil
        lastReportedCursor = nil
        lastReportedSelection = nil
        lastReportedScrollY = nil

        if alreadyShowing { return }
        RunLoop.main.perform(inModes: [.common]) { [weak self, weak scrollView] in
            MainActor.assumeIsolated {
                guard let self, let scrollView,
                      self.documentViewAttachGeneration == generation,
                      self.session === newSession else { return }
                self.pendingDocumentViewSession = nil
                let previous = scrollView.documentView
                if let previous, previous !== textView {
                    previous.removeFromSuperview()
                }
                if textView.superview != nil, textView.superview !== scrollView.contentView {
                    textView.removeFromSuperview()
                }
                scrollView.documentView = textView
                scrollView.tile()
                self.rulerView?.clientView = textView
                self.rulerView?.refreshLineStarts(for: textView.string)
                self.rulerView?.needsDisplay = true
                self.isReady = false
                self.needsScrollRestore = true
                self.updateDocumentViewSize()
                self.restoreScrollIfNeeded()
                if self.pendingSelectionReveal, self.isReady {
                    self.pendingSelectionReveal = false
                    self.revealSelectedRange(in: textView, session: newSession, scrollView: scrollView)
                }
                self.syncFocusIfNeeded()
                self.notifyDebugGeometryChanged()
                self.updateAssistanceGeometry()
            }
        }
    }

    private func detachTextView(from scrollView: NativeEditorScrollView) {
        saveViewState()
        isReady = false
        guard let oldSession = session else { return }
        let oldTextView = oldSession.textView
        oldTextView.removeDiagnosticToolTip()
        if oldTextView.delegate === self {
            oldTextView.delegate = nil
        }
        (oldTextView.layoutManager as? DocumentEditorLayoutManager)?.onLensSpacingChange = nil
        oldTextView.onFocusGained = nil
        oldTextView.onAssistanceKey = nil
        oldTextView.onAssistanceHoverPoint = nil
        oldTextView.onAssistancePointerExited = nil
        oldTextView.onCommandClickAtViewPoint = nil
        oldTextView.debugController = nil
        oldTextView.debugHighlights = [:]
        oldTextView.onDebugHoverTargetPresented = nil
        oldTextView.onDebugHoveredEditorLineChange = nil
        oldTextView.onDebugControlModifierChange = nil
        oldTextView.onSuppressQuickInfo = nil
        oldTextView.onAssistanceImmediateDismiss = nil
        oldTextView.shouldProtectDebugHoverAtCurrentPointer = nil
        oldTextView.onDebugHoverMonitorNeedsUpdate = nil
        oldTextView.cancelDebugHover()
        removeHoverPopupEventMonitor()
        // Leave the old document view in place until the next main-loop turn
        // swaps in the new session (#862); mutating documentView during a
        // display/layout pass re-enters NSScrollView constraint updates.
        needsScrollRestore = false
        pendingSelectionReveal = false
        isReady = false
    }

    func dismantle(scrollView: NativeEditorScrollView) {
        saveViewState()
        pendingDocumentViewSession = nil
        documentViewAttachGeneration &+= 1
        isReady = false
        debugGutterHoverDismissTask?.cancel()
        debugGutterHoverDismissTask = nil
        debugRunToClickDismissTask?.cancel()
        debugRunToClickDismissTask = nil
        quickInfoDismissTask?.cancel()
        quickInfoDismissTask = nil
        removeHoverPopupEventMonitor()
        NotificationCenter.default.removeObserver(self)
        scrollView.contentView.postsBoundsChangedNotifications = false
        if let session {
            let textView = session.textView
            textView.removeDiagnosticToolTip()
            if textView.delegate === self {
                textView.delegate = nil
            }
            (textView.layoutManager as? DocumentEditorLayoutManager)?.onLensSpacingChange = nil
            textView.onFocusGained = nil
            textView.onAssistanceKey = nil
            textView.onAssistanceHoverPoint = nil
            textView.onAssistancePointerExited = nil
            textView.onCommandClickAtViewPoint = nil
            textView.debugController = nil
            textView.debugHighlights = [:]
            textView.onDebugHoverTargetPresented = nil
            textView.onDebugHoveredEditorLineChange = nil
            textView.onDebugControlModifierChange = nil
            textView.onSuppressQuickInfo = nil
            textView.onAssistanceImmediateDismiss = nil
            textView.shouldProtectDebugHoverAtCurrentPointer = nil
            textView.onDebugHoverMonitorNeedsUpdate = nil
            textView.cancelDebugHover()
            if scrollView.documentView === textView {
                scrollView.documentView = nil
            }
            if textView.superview != nil {
                textView.removeFromSuperview()
            }
        }
        scrollView.onLayout = nil
        scrollView.onTile = nil
        scrollView.onWindowChange = nil
        rulerView?.debugController = nil
        rulerView?.debugStateProvider = nil
        rulerView?.clientView = nil
        scrollView.verticalRulerView = nil
        scrollView.hasVerticalRuler = false
        scrollView.rulersVisible = false
        rulerView = nil
        self.scrollView = nil
        session = nil
        currentDocumentId = nil
        onTextChange = nil
        onCursorChange = nil
        onSelectionChange = nil
        onScrollChange = nil
        onFocus = nil
        completionController?.dismiss()
        quickInfoController?.dismiss()
        completionController = nil
        quickInfoController = nil
        lastAssistanceDocumentId = nil
        lastAssistanceText = nil
        lastAssistanceCaret = nil
        needsScrollRestore = false
        lastClipContentInsets = NSEdgeInsetsZero
        pendingSelectionReveal = false
        isReady = false
        isApplyingState = false
        isApplyingScroll = false
    }

    func saveViewState() {
        guard let session, let scrollView else { return }
        let textView = session.textView
        if !textView.hasMarkedText() {
            session.savedSelection = textView.selectedRange()
        }
        if !needsScrollRestore,
           !Self.contentInsetsDiffer(
               scrollView.contentView.contentInsets,
               lastClipContentInsets
           ) {
            session.savedScrollOffset = Self.logicalScrollOffset(from: scrollView.contentView)
            session.hasSavedScrollOffset = true
        }
    }

    // MARK: - Editor assistance (#67–#69, #71)

    private func synchronizeAssistanceAfterUpdate(
        previousDocumentId: String?,
        documentId: String,
        language: DocumentLanguage,
        textView: NSTextView
    ) {
        let text = textView.string
        let caret = currentCaretOffset(in: textView)
        let documentChanged = previousDocumentId != documentId
        if documentChanged {
            completionController?.dismiss()
            quickInfoController?.dismiss()
        }
        let textChanged = lastAssistanceText != text
        let caretChanged = lastAssistanceCaret != caret
        guard documentChanged || textChanged || caretChanged
            || lastAssistanceDocumentId != documentId else {
            updateAssistanceGeometry()
            return
        }
        if textChanged, !documentChanged {
            quickInfoController?.textDidChange()
        }
        if assistanceLanguageEnabled(language) {
            let document = lspDocument(for: documentId, text: text)
            completionController?.update(document: document, caretUTF16Location: caret, typing: false)
        } else {
            completionController?.dismiss()
            quickInfoController?.dismiss()
        }
        lastAssistanceDocumentId = documentId
        lastAssistanceText = text
        lastAssistanceCaret = caret
        updateAssistanceGeometry()
    }

    private func synchronizeAssistanceAfterTextChange() {
        guard let session, let documentId = currentDocumentId else { return }
        let textView = session.textView
        let text = textView.string
        let caret = currentCaretOffset(in: textView)
        quickInfoController?.textDidChange()
        if assistanceLanguageEnabled(session.language) {
            let document = lspDocument(for: documentId, text: text)
            completionController?.update(document: document, caretUTF16Location: caret)
        } else {
            completionController?.dismiss()
        }
        lastAssistanceDocumentId = documentId
        lastAssistanceText = text
        lastAssistanceCaret = caret
        updateAssistanceGeometry()
    }

    private func synchronizeAssistanceAfterSelectionChange() {
        guard let session, let documentId = currentDocumentId else { return }
        let textView = session.textView
        let text = textView.string
        let caret = currentCaretOffset(in: textView)
        if lastAssistanceDocumentId == documentId,
           lastAssistanceText == text,
           lastAssistanceCaret == caret {
            updateAssistanceGeometry()
            return
        }
        if assistanceLanguageEnabled(session.language) {
            let document = lspDocument(for: documentId, text: text)
            let textChanged = lastAssistanceText != text
            completionController?.update(document: document, caretUTF16Location: caret, typing: false)
            if textChanged {
                quickInfoController?.textDidChange()
            } else {
                quickInfoController?.caretDidMove(
                    toUTF16Location: caret,
                    document: document
                )
            }
        } else {
            completionController?.dismiss()
            quickInfoController?.dismiss()
        }
        lastAssistanceDocumentId = documentId
        lastAssistanceText = text
        lastAssistanceCaret = caret
        updateAssistanceGeometry()
    }

    private func assistanceLanguageEnabled(_ language: DocumentLanguage) -> Bool {
        configuredViewModel?.supportsLanguageIntelligence(for: language) ?? (language == .csharp)
    }

    private func lspDocument(for documentId: String, text: String) -> LspDocument {
        if let configuredViewModel {
            return configuredViewModel.lspDocument(for: documentId, text: text)
        }
        return LspDocument(
            uri: "untitled:\(documentId)",
            languageId: "csharp",
            version: 0,
            text: text
        )
    }

    private func currentCaretOffset(in textView: NSTextView) -> Int {
        let length = (textView.string as NSString).length
        let range = textView.selectedRange()
        let raw = range.length == 0 ? range.location : range.location + range.length
        return min(max(0, raw), length)
    }

    private func updateAssistanceGeometry() {
        guard let scrollView, let session else { return }
        let textView = session.textView
        let length = (textView.string as NSString).length
        let caret = currentCaretOffset(in: textView)
        if let completionController,
           completionController.hasActiveSession || completionController.signatureHelp.isActive,
           let rect = viewportRect(
               forCharacterRange: NSRange(location: caret, length: 0),
               in: textView,
               scrollView: scrollView
           ) {
            completionController.updateAnchorRect(rect)
        }
        if let quickInfoController,
           let range = quickInfoController.symbolRange {
            let location = min(max(0, range.location), length)
            let clamped = NSRange(
                location: location,
                length: min(max(0, range.length), length - location)
            )
            if let rect = viewportRect(
                forCharacterRange: clamped,
                in: textView,
                scrollView: scrollView
            ) {
                quickInfoController.updateAnchorRect(rect)
            }
        }
    }

    private func viewportRect(
        forCharacterRange range: NSRange,
        in textView: NSTextView,
        scrollView: NSScrollView
    ) -> CGRect? {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer else {
            return nil
        }
        layoutManager.ensureLayout(for: container)
        let length = (textView.string as NSString).length
        let origin = textView.textContainerOrigin
        var rect: CGRect

        if range.length > 0 {
            let location = min(max(0, range.location), length)
            let clampedLength = min(max(0, range.length), length - location)
            let clamped = NSRange(location: location, length: clampedLength)
            let glyphRange = layoutManager.glyphRange(
                forCharacterRange: clamped,
                actualCharacterRange: nil
            )
            guard glyphRange.length > 0 else { return nil }
            let bounding = layoutManager.boundingRect(
                forGlyphRange: glyphRange,
                in: container
            )
            let lineRect = layoutManager.lineFragmentRect(
                forGlyphAt: glyphRange.location,
                effectiveRange: nil
            )
            rect = CGRect(
                x: origin.x + bounding.minX,
                y: origin.y + lineRect.minY,
                width: max(bounding.width, 1),
                height: lineRect.height
            )
        } else {
            let offset = min(max(0, range.location), length)
            let fallbackLineHeight: CGFloat = {
                if let font = textView.font {
                    return ceil(font.ascender - font.descender + font.leading)
                }
                return 18
            }()
            if length == 0 {
                rect = CGRect(x: origin.x, y: origin.y, width: 2, height: fallbackLineHeight)
            } else if offset >= length {
                if layoutManager.extraLineFragmentRect.height > 0 {
                    let line = layoutManager.extraLineFragmentRect
                    rect = CGRect(
                        x: origin.x + line.minX,
                        y: origin.y + line.minY,
                        width: 2,
                        height: line.height
                    )
                } else {
                    let lastGlyph = layoutManager.numberOfGlyphs - 1
                    guard lastGlyph >= 0 else { return nil }
                    let glyphRect = layoutManager.boundingRect(
                        forGlyphRange: NSRange(location: lastGlyph, length: 1),
                        in: container
                    )
                    let lineRect = layoutManager.lineFragmentRect(
                        forGlyphAt: lastGlyph,
                        effectiveRange: nil
                    )
                    rect = CGRect(
                        x: origin.x + glyphRect.maxX,
                        y: origin.y + lineRect.minY,
                        width: 2,
                        height: lineRect.height
                    )
                }
            } else {
                let glyphIndex = layoutManager.glyphIndexForCharacter(at: offset)
                let glyphRect = layoutManager.boundingRect(
                    forGlyphRange: NSRange(location: glyphIndex, length: 1),
                    in: container
                )
                let lineRect = layoutManager.lineFragmentRect(
                    forGlyphAt: glyphIndex,
                    effectiveRange: nil
                )
                rect = CGRect(
                    x: origin.x + glyphRect.minX,
                    y: origin.y + lineRect.minY,
                    width: 2,
                    height: lineRect.height
                )
            }
        }
        return textView.convert(rect, to: scrollView)
    }

    private func characterOffset(atViewPoint point: CGPoint, in textView: NSTextView) -> Int? {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer else {
            return nil
        }
        layoutManager.ensureLayout(for: container)
        let origin = textView.textContainerOrigin
        let containerPoint = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let usedRect = layoutManager.usedRect(for: container)
        guard usedRect.contains(containerPoint) else { return nil }
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: container,
            fractionOfDistanceThroughGlyph: nil
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: container
        )
        let lineRect = layoutManager.lineFragmentRect(
            forGlyphAt: glyphIndex,
            effectiveRange: nil
        )
        guard containerPoint.x >= glyphRect.minX,
              containerPoint.x <= glyphRect.maxX,
              containerPoint.y >= lineRect.minY,
              containerPoint.y <= lineRect.maxY else {
            return nil
        }
        return layoutManager.characterIndexForGlyph(at: glyphIndex)
    }

    private func handleAssistanceKey(_ key: EditorAssistanceKey) -> Bool {
        switch key {
        case .quickActions:
            guard let model = configuredViewModel, model.activeDocumentId == currentDocumentId,
                  model.canUseSourceCommands else { return false }
            model.performSourceCommand(.quickActions)
            return true
        case .formatSelection:
            guard let model = configuredViewModel, model.activeDocumentId == currentDocumentId,
                  model.canUseSourceCommands else { return false }
            model.performSourceCommand(.formatSelection)
            return true
        case .renameSymbol:
            guard let model = configuredViewModel, model.activeDocumentId == currentDocumentId,
                  model.canUseSourceCommands else { return false }
            model.performSourceCommand(.rename)
            return true
        case .moveDown:
            if let model = configuredViewModel, model.navigation.picker != nil {
                model.navigation.movePickerSelection(1, in: model)
                return true
            }
            guard completionController?.isPresented == true else {
                return completionController?.signatureHelp.cycle(1) == true
            }
            completionController?.moveSelectionDown()
            return true
        case .moveUp:
            if let model = configuredViewModel, model.navigation.picker != nil {
                model.navigation.movePickerSelection(-1, in: model)
                return true
            }
            guard completionController?.isPresented == true else {
                return completionController?.signatureHelp.cycle(-1) == true
            }
            completionController?.moveSelectionUp()
            return true
        case .accept:
            if let model = configuredViewModel, model.navigation.picker != nil {
                model.navigation.openPickerSelection(in: model)
                return true
            }
            guard completionController?.isPresented == true else { return false }
            return acceptCompletionFromActiveSession()
        case .dismiss:
            if let model = configuredViewModel {
                if model.navigation.picker != nil {
                    model.navigation.cancelPicker(in: model)
                    return true
                }
                if model.navigation.peek != nil {
                    model.navigation.dismissPeek(in: model)
                    return true
                }
            }
            let completionActive = completionController?.hasActiveSession == true
                || completionController?.signatureHelp.isActive == true
            let quickInfoActive = quickInfoController?.anchor != nil
            if completionActive {
                completionController?.dismiss()
            }
            if quickInfoActive {
                quickInfoController?.dismiss()
            }
            return completionActive || quickInfoActive
        case .showCompletion, .showQuickInfo:
            guard let session, let documentId = currentDocumentId else { return false }
            guard assistanceLanguageEnabled(session.language) else { return false }
            let textView = session.textView
            let text = textView.string
            let caret = currentCaretOffset(in: textView)
            let document = lspDocument(for: documentId, text: text)
            if key == .showCompletion {
                quickInfoController?.dismiss()
                completionController?.update(document: document, caretUTF16Location: caret, explicit: true)
                updateAssistanceGeometry()
                return true
            }
            quickInfoController?.requestAtCaret(
                caretUTF16Location: caret,
                document: document
            )
            updateAssistanceGeometry()
            return true
        }
    }

    @discardableResult
    func acceptCompletionFromActiveSession() -> Bool {
        guard let completionController, let session else { return false }
        return completionController.accept(in: session.textView)
    }

    private func suppressQuickInfoForDebugging() {
        quickInfoDismissTask?.cancel()
        quickInfoDismissTask = nil
        session?.textView.setCommandLinkRange(nil)
        if quickInfoController?.anchor != nil || quickInfoController?.isPresented == true {
            quickInfoController?.dismiss()
        }
    }

    func setPointerInQuickInfoPopover(_ inside: Bool) {
        isPointerInQuickInfoPopover = inside
        if inside {
            quickInfoDismissTask?.cancel()
            quickInfoDismissTask = nil
        } else if quickInfoController?.isPresented == true {
            scheduleQuickInfoDismiss(delayMs: 360)
        }
        updateHoverPopupEventMonitor()
    }

    func setQuickInfoPopoverFrame(_ frame: CGRect?) {
        quickInfoPopoverFrame = frame ?? .zero
        updateHoverPopupEventMonitor()
    }

    private func scheduleQuickInfoDismiss(delayMs: UInt64 = 360) {
        quickInfoDismissTask?.cancel()
        quickInfoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.quickInfoDismissTask = nil
            guard !self.isPointerInQuickInfoPopover else { return }
            if let pointer = self.currentPointerInViewport(),
               self.isPointerProtectingQuickInfo(pointer) {
                return
            }
            self.quickInfoController?.dismiss()
            self.updateHoverPopupEventMonitor()
        }
    }

    private func handleAssistancePointerExited() {
        session?.textView.setCommandLinkRange(nil)
        guard let quickInfoController else { return }
        if quickInfoController.isPresented && !quickInfoController.isCommandHover {
            scheduleQuickInfoDismiss(delayMs: 360)
        } else {
            quickInfoDismissTask?.cancel()
            quickInfoDismissTask = nil
            quickInfoController.dismiss()
        }
    }

    private func handleAssistanceHover(_ point: CGPoint?, commandPressed: Bool) {
        guard let session, let documentId = currentDocumentId else { return }
        let textView = session.textView
        if textView.isLivePausedDebugging && !commandPressed {
            suppressQuickInfoForDebugging()
            return
        }
        guard assistanceLanguageEnabled(session.language), let quickInfoController else {
            textView.setCommandLinkRange(nil)
            quickInfoController?.dismiss()
            return
        }
        let document = lspDocument(for: documentId, text: textView.string)
        guard let point else {
            textView.setCommandLinkRange(nil)
            quickInfoDismissTask?.cancel()
            quickInfoDismissTask = nil
            quickInfoController.pointerDidHover(
                characterOffset: nil,
                document: document,
                commandPressed: false
            )
            return
        }
        if quickInfoController.isPresented && !commandPressed {
            if isPointerInQuickInfoPopover {
                quickInfoDismissTask?.cancel()
                quickInfoDismissTask = nil
                return
            }
            if let scrollView,
               EditorHoverCorridor.isPointerProtected(
                   pointer: textView.convert(point, to: scrollView),
                   anchorRect: quickInfoController.anchorRect,
                   popoverRect: quickInfoPopoverFrame
               ) {
                quickInfoDismissTask?.cancel()
                quickInfoDismissTask = nil
                return
            }
        }
        guard let offset = characterOffset(atViewPoint: point, in: textView) else {
            textView.setCommandLinkRange(nil)
            if quickInfoController.isPresented && !commandPressed {
                scheduleQuickInfoDismiss(delayMs: 360)
            } else {
                quickInfoDismissTask?.cancel()
                quickInfoDismissTask = nil
                quickInfoController.pointerDidHover(
                    characterOffset: nil,
                    document: document,
                    commandPressed: false
                )
            }
            return
        }
        quickInfoDismissTask?.cancel()
        quickInfoDismissTask = nil
        if commandPressed,
           let anchor = SymbolAnchorResolver.anchor(
               containingUTF16Offset: offset,
               in: textView.string,
               languageId: document.languageId
           ) {
            textView.setCommandLinkRange(NSRange(location: anchor.range.location, length: anchor.range.length))
        } else {
            textView.setCommandLinkRange(nil)
        }
        quickInfoController.pointerDidHover(
            characterOffset: offset,
            document: document,
            commandPressed: commandPressed
        )
        updateAssistanceGeometry()
        updateHoverPopupEventMonitor()
    }

    // MARK: Debugger editor integration (#118–#123, #819, #822, #823)

    func updateDebugState(
        controller: DebugController,
        documentPath: String?,
        hoveredGutterLine: UInt32?,
        geometry: DebugEditorGeometryModel,
        renderSignature: DebugEditorRenderSignature? = nil
    ) {
        debugGeometry = geometry
        activeDebugController = controller
        geometry.coordinator = self
        if let hoveredGutterLine {
            debugGutterHoverDismissTask?.cancel()
            debugGutterHoverDismissTask = nil
            debugHoveredGutterLine = hoveredGutterLine
        } else if debugHoveredGutterLine != nil, !isPointerInDebugGutterHoverBar {
            debugHoveredGutterLine = nil
        }
        let filePath = documentPath ?? ""
        let isDebugActive = controller.activeSession != nil || controller.isHistoricalMode
        // An ended session stays selected for review; it no longer binds breakpoints.
        let isSessionLive = controller.activeSession.map { !$0.stage.isTerminal } ?? false
        let fileBreakpoints = renderSignature?.fileBreakpoints
            ?? (filePath.isEmpty ? [] : controller.breakpointsForFile(filePath))
        var breakpointsByLine: [UInt32: SessionBreakpoint] = [:]
        breakpointsByLine.reserveCapacity(fileBreakpoints.count * 2)
        for record in fileBreakpoints {
            if let requested = record.requestedLine, breakpointsByLine[requested] == nil {
                breakpointsByLine[requested] = record
            }
            if let bound = record.boundLine {
                breakpointsByLine[bound] = record
            }
        }
        let resolvedSignature = renderSignature ?? DebugEditorRenderSignature.make(
            controller: controller,
            filePath: filePath,
            hoveredGutterLine: debugHoveredGutterLine,
            prefilteredBreakpoints: fileBreakpoints
        )
        let provider: @MainActor (UInt32) -> DebugGutterLineState? = { [weak self] line in
            guard let self, !filePath.isEmpty else { return nil }
            let matchingBreakpoint = breakpointsByLine[line]
            if matchingBreakpoint == nil && !isDebugActive {
                return nil
            }
            let isPaused = controller.activeSession?.stage == .paused && !controller.isHistoricalMode
            return DebugGutterOverlayHelpers.lineState(
                for: filePath,
                line: line,
                breakpoints: matchingBreakpoint.map { [$0] } ?? [],
                activeExecutionFrame: isDebugActive ? controller.shownExecutionFrame : nil,
                selectedCallerFrame: isDebugActive ? controller.shownCallerFrame : nil,
                activeException: isDebugActive ? controller.shownExceptionHelper : nil,
                isPaused: isPaused,
                hoveredLine: self.debugHoveredGutterLine,
                isSessionActive: isSessionLive
            )
        }
        if let textView = session?.textView {
            textView.activeDataTipTokenRect = geometry.hoverDataTipTokenRect
            textView.activeDataTipPopoverFrame = geometry.hoverDataTipPopoverFrame
            textView.updateDebugConfiguration(
                controller: controller,
                filePath: filePath,
                hoveredLine: debugHoveredGutterLine,
                highlights: isDebugActive ? Self.debugHighlights(controller: controller, filePath: filePath) : [:],
                renderSignature: resolvedSignature
            )
        }
        if let rulerView {
            rulerView.debugController = controller
            rulerView.debugFilePath = filePath
            rulerView.debugStateProvider = provider
            rulerView.debugHoveredLine = debugHoveredGutterLine
            rulerView.onDebugHoverLineChange = { [weak self] line in
                self?.handleDebugGutterHover(line)
            }
            rulerView.needsDisplay = true
        }
        lastDebugRenderSignature = resolvedSignature
        let signature = "\(controller.activeSessionID ?? 0):\(controller.activeSession?.stage.displayName ?? ""):\(controller.activeSession?.stopGeneration ?? 0):\(controller.selectedFrameID ?? -1):\(controller.isHistoricalMode)"
        if signature != lastDebugStopSignature {
            lastDebugStopSignature = signature
            session?.textView.cancelDebugHover()
            geometry.hoverDataTipTokenRect = nil
            geometry.hoverDataTipPopoverFrame = .zero
            session?.textView.activeDataTipTokenRect = nil
            session?.textView.activeDataTipPopoverFrame = .zero
            if controller.activeSession?.stage == .paused && !controller.isHistoricalMode {
                suppressQuickInfoForDebugging()
            }
            if controller.activeHoverDataTip != nil {
                Task { @MainActor [weak controller] in
                    controller?.dismissHoverDataTip()
                }
            }
        }
        updateHoverPopupEventMonitor()
    }

    private func handleDebugGutterHover(_ line: UInt32?) {
        debugGutterHoverDismissTask?.cancel()
        debugGutterHoverDismissTask = nil
        if let line {
            debugHoveredGutterLine = line
            debugGeometry?.hoveredGutterLine = line
            rulerView?.debugHoveredLine = line
            rulerView?.needsDisplay = true
            session?.textView.needsDisplay = true
            updateHoverPopupEventMonitor()
            return
        }
        guard !isPointerInDebugGutterHoverBar else { return }
        scheduleDebugGutterHoverDismiss()
        updateHoverPopupEventMonitor()
    }

    private func scheduleDebugGutterHoverDismiss() {
        debugGutterHoverDismissTask?.cancel()
        debugGutterHoverDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, let self else { return }
            self.debugGutterHoverDismissTask = nil
            guard !self.isPointerInDebugGutterHoverBar,
                  self.rulerView?.debugHoveredLine == nil else {
                return
            }
            if let pointer = self.currentPointerInViewport(),
               !self.gutterHoverBarFrame.isEmpty,
               self.gutterHoverBarFrame.insetBy(dx: -8, dy: -8).contains(pointer) {
                return
            }
            self.debugHoveredGutterLine = nil
            self.debugGeometry?.hoveredGutterLine = nil
            self.rulerView?.needsDisplay = true
            self.session?.textView.needsDisplay = true
            self.updateHoverPopupEventMonitor()
        }
    }

    private func handleDebugEditorLineHover(_ line: UInt32?) {
        debugRunToClickDismissTask?.cancel()
        debugRunToClickDismissTask = nil
        if let line {
            debugGeometry?.hoveredEditorLine = line
            updateHoverPopupEventMonitor()
            return
        }
        guard !isPointerInRunToClick else { return }
        scheduleDebugRunToClickDismiss()
        updateHoverPopupEventMonitor()
    }

    private func scheduleDebugRunToClickDismiss() {
        debugRunToClickDismissTask?.cancel()
        debugRunToClickDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, let self else { return }
            self.debugRunToClickDismissTask = nil
            guard !self.isPointerInRunToClick else { return }
            if let pointer = self.currentPointerInViewport(),
               !self.runToClickFrame.isEmpty,
               self.runToClickFrame.insetBy(dx: -8, dy: -8).contains(pointer) {
                return
            }
            self.debugGeometry?.hoveredEditorLine = nil
            self.updateHoverPopupEventMonitor()
        }
    }

    func setPointerInRunToClick(_ inside: Bool) {
        isPointerInRunToClick = inside
        if inside {
            debugRunToClickDismissTask?.cancel()
            debugRunToClickDismissTask = nil
        } else {
            handleDebugEditorLineHover(nil)
        }
        updateHoverPopupEventMonitor()
    }

    func setHoverDataTipPopoverFrame(_ frame: CGRect) {
        session?.textView.activeDataTipPopoverFrame = frame
        updateHoverPopupEventMonitor()
    }

    func setGutterHoverBarFrame(_ frame: CGRect) {
        gutterHoverBarFrame = frame
        updateHoverPopupEventMonitor()
    }

    func setRunToClickFrame(_ frame: CGRect) {
        runToClickFrame = frame
        updateHoverPopupEventMonitor()
    }

    func setDataTipInteractionLocked(_ locked: Bool) {
        isDataTipInteractionLocked = locked
        updateHoverPopupEventMonitor()
    }

    func setPointerInDebugPopover(_ inside: Bool) {
        session?.textView.debugPopoverHoverChanged(inside)
        updateHoverPopupEventMonitor()
    }

    func setPointerInDebugGutterHoverBar(_ inside: Bool) {
        isPointerInDebugGutterHoverBar = inside
        if inside {
            debugGutterHoverDismissTask?.cancel()
            debugGutterHoverDismissTask = nil
        } else if rulerView?.debugHoveredLine == nil {
            scheduleDebugGutterHoverDismiss()
        }
        updateHoverPopupEventMonitor()
    }

    func currentPointerInViewport() -> CGPoint? {
        guard let scrollView, let window = scrollView.window else { return nil }
        return scrollView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    }

    private func isPointerProtectingDataTip(_ pointer: CGPoint) -> Bool {
        if isDataTipInteractionLocked { return true }
        let popoverRect = debugGeometry?.hoverDataTipPopoverFrame ?? session?.textView.activeDataTipPopoverFrame ?? .zero
        let anchorRect = debugGeometry?.hoverDataTipTokenRect ?? session?.textView.activeDataTipTokenRect ?? .zero
        return EditorHoverCorridor.isPointerProtected(
            pointer: pointer,
            anchorRect: anchorRect,
            popoverRect: popoverRect,
            anchorPadding: 6,
            popoverPadding: 14
        )
    }

    private func isPointerProtectingQuickInfo(_ pointer: CGPoint) -> Bool {
        guard let quickInfoController, quickInfoController.isPresented else { return false }
        return EditorHoverCorridor.isPointerProtected(
            pointer: pointer,
            anchorRect: quickInfoController.anchorRect,
            popoverRect: quickInfoPopoverFrame,
            anchorPadding: 6,
            popoverPadding: 14
        )
    }

    private func shouldMonitorHoverPopups() -> Bool {
        if activeDebugController?.activeHoverDataTip != nil { return true }
        if quickInfoController?.isPresented == true { return true }
        if debugHoveredGutterLine != nil { return true }
        if debugGeometry?.hoveredEditorLine != nil { return true }
        return false
    }

    private func removeHoverPopupEventMonitor() {
        if let monitor = hoverPopupEventMonitor {
            NSEvent.removeMonitor(monitor)
            hoverPopupEventMonitor = nil
        }
    }

    private func updateHoverPopupEventMonitor() {
        guard shouldMonitorHoverPopups() else {
            removeHoverPopupEventMonitor()
            return
        }
        guard hoverPopupEventMonitor == nil else { return }
        hoverPopupEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            self?.handleHoverPopupMonitorEvent(event)
            return event
        }
    }

    private func handleHoverPopupMonitorEvent(_ event: NSEvent) {
        guard let scrollView, let window = scrollView.window, event.window === window else {
            return
        }
        let pointer = scrollView.convert(event.locationInWindow, from: nil)
        switch event.type {
        case .mouseMoved:
            if activeDebugController?.activeHoverDataTip != nil {
                if isPointerProtectingDataTip(pointer) {
                    session?.textView.cancelDebugHoverDismiss()
                } else if session?.textView.isDebugHoverDismissScheduled == false {
                    session?.textView.scheduleDebugHoverDismissFromMonitor(delayMs: 320)
                }
            }
            if let quickInfoController,
               quickInfoController.isPresented,
               !quickInfoController.isCommandHover {
                if isPointerProtectingQuickInfo(pointer) {
                    quickInfoDismissTask?.cancel()
                    quickInfoDismissTask = nil
                } else if quickInfoDismissTask == nil {
                    scheduleQuickInfoDismiss(delayMs: 320)
                }
            }
            if debugHoveredGutterLine != nil {
                if isPointerInDebugGutterHoverBar
                    || (!gutterHoverBarFrame.isEmpty && gutterHoverBarFrame.insetBy(dx: -8, dy: -8).contains(pointer))
                    || rulerView?.debugHoveredLine != nil {
                    debugGutterHoverDismissTask?.cancel()
                    debugGutterHoverDismissTask = nil
                } else if debugGutterHoverDismissTask == nil {
                    scheduleDebugGutterHoverDismiss()
                }
            }
            if debugGeometry?.hoveredEditorLine != nil {
                if isPointerInRunToClick
                    || (!runToClickFrame.isEmpty && runToClickFrame.insetBy(dx: -8, dy: -8).contains(pointer))
                    || session?.textView.currentDebugHoveredEditorLine != nil {
                    debugRunToClickDismissTask?.cancel()
                    debugRunToClickDismissTask = nil
                } else if debugRunToClickDismissTask == nil {
                    scheduleDebugRunToClickDismiss()
                }
            }
        case .leftMouseDown, .rightMouseDown:
            if let controller = activeDebugController,
               controller.activeHoverDataTip != nil,
               !isDataTipInteractionLocked {
                let frame = debugGeometry?.hoverDataTipPopoverFrame ?? .zero
                if !frame.isEmpty && !frame.insetBy(dx: -4, dy: -4).contains(pointer) {
                    session?.textView.cancelDebugHover()
                    controller.dismissHoverDataTip()
                    debugGeometry?.hoverDataTipTokenRect = nil
                    session?.textView.activeDataTipTokenRect = nil
                    updateHoverPopupEventMonitor()
                }
            }
            if let quickInfoController, quickInfoController.isPresented {
                if !quickInfoPopoverFrame.isEmpty && !quickInfoPopoverFrame.insetBy(dx: -4, dy: -4).contains(pointer) {
                    quickInfoDismissTask?.cancel()
                    quickInfoDismissTask = nil
                    quickInfoController.dismiss()
                    updateHoverPopupEventMonitor()
                }
            }
        default:
            break
        }
    }

    /// Only the paused, caller and exception lines are ever washed.
    private static func debugHighlights(
        controller: DebugController, filePath: String
    ) -> [UInt32: DebugLineHighlightKind] {
        guard !filePath.isEmpty else { return [:] }
        let frame = controller.shownExecutionFrame
        let caller = controller.shownCallerFrame
        let exception = controller.shownExceptionHelper
        var result: [UInt32: DebugLineHighlightKind] = [:]
        for line in [frame?.sourceLine, caller?.sourceLine, exception?.sourceLine].compactMap({ $0 }) {
            let kind = DebugGutterOverlayHelpers.lineHighlight(
                for: filePath, line: line, activeExecutionFrame: frame,
                selectedCallerFrame: caller, activeException: exception
            )
            if kind != .none { result[line] = kind }
        }
        return result
    }

    var debugTextRevision: Int { session?.textView.lineIndex.revision ?? 0 }
    var debugLineStarts: [Int]? { session?.textView.cachedLineStarts() }

    private func notifyDebugGeometryChanged() {
        guard debugGeometry?.isOverlayShown == true, !debugGeometryNotifyScheduled else { return }
        debugGeometryNotifyScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.debugGeometryNotifyScheduled = false
            self.debugGeometry?.revision &+= 1
        }
    }

    private func debugLineMetrics(for line: UInt32) -> (y: CGFloat, height: CGFloat, maxX: CGFloat)? {
        guard let scrollView, let session else { return nil }
        let textView = session.textView
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return nil }
        let text = textView.string
        let ns = text as NSString
        let starts = textView.cachedLineStarts()
        let index = Int(line) - 1
        guard index >= 0, index < starts.count else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let length = ns.length
        let location = min(starts[index], length)
        let origin = textView.textContainerOrigin
        let lineRect: NSRect
        if length == 0 || location >= length {
            if layoutManager.extraLineFragmentRect.height > 0 {
                lineRect = layoutManager.extraLineFragmentRect
            } else {
                let lastGlyph = layoutManager.numberOfGlyphs - 1
                guard lastGlyph >= 0 else { return nil }
                lineRect = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            }
        } else {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: location)
            guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
            let fragmentRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            let glyphRect = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: glyphIndex, length: 1),
                in: textContainer
            )
            lineRect = glyphRect.isEmpty ? fragmentRect : glyphRect
        }
        let nextStart = index + 1 < starts.count ? starts[index + 1] : length
        let contentEnd = DocumentEditorText.lineContentEnd(
            lineStart: starts[index],
            nextLineStart: nextStart,
            in: ns
        )
        let contentRange = NSRange(
            location: starts[index],
            length: max(0, contentEnd - starts[index])
        )
        let maxXInView: CGFloat
        if contentRange.length > 0 {
            let glyphRange = layoutManager.glyphRange(
                forCharacterRange: contentRange,
                actualCharacterRange: nil
            )
            let bounding = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            maxXInView = origin.x + bounding.maxX
        } else {
            maxXInView = origin.x
        }
        let viewRect = CGRect(
            x: 0,
            y: origin.y + lineRect.minY,
            width: max(1, maxXInView),
            height: max(1, lineRect.height)
        )
        let viewportRect = textView.convert(viewRect, to: scrollView)
        return (viewportRect.minY, viewportRect.height, viewportRect.maxX)
    }

    func debugLineYPosition(_ line: UInt32) -> CGFloat? {
        debugLineMetrics(for: line)?.y
    }

    func debugLineEndX(_ line: UInt32) -> CGFloat? {
        debugLineMetrics(for: line)?.maxX
    }

    var debugLineHeight: CGFloat {
        if let rulerView {
            let lineHeight = ceil(rulerView.font.ascender - rulerView.font.descender + rulerView.font.leading)
            if lineHeight > 0 { return lineHeight }
        }
        return 21
    }

    var debugGutterWidth: CGFloat {
        rulerView?.ruleThickness ?? 56
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        guard !isApplyingState, let session else { return }
        let textView = session.textView
        guard !textView.hasMarkedText(), let documentId = currentDocumentId else {
            return
        }
        let text = textView.string
        session.savedSelection = textView.selectedRange()
        rulerView?.refreshLineStarts(for: text)
        updateRulerCurrentLine()
        // #48: incremental syntax coloring. Only foreground attributes change;
        // the text, caret and document dirty state are left untouched.
        session.syntaxHighlighter.highlightAfterEdit(in: textView)
        // #58: Any edit retires markers resolved for the previous revision;
        // an unchanged old diagnostic report will not be re-applied.
        textView.invalidateDiagnosticTextRevision()
        // #49: text changes can create or remove a matching bracket.
        textView.refreshBracketHighlight()
        onTextChange?(documentId, text)
        reportCursorIfNeeded()
        reportSelectionIfNeeded()
        synchronizeAssistanceAfterTextChange()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !isApplyingState, !isApplyingScroll, let session else { return }
        let textView = session.textView
        guard !textView.hasMarkedText() else { return }
        session.savedSelection = textView.selectedRange()
        updateRulerCurrentLine()
        // #49: recompute the transient highlight without touching selection.
        textView.refreshBracketHighlight()
        reportCursorIfNeeded()
        reportSelectionIfNeeded()
        synchronizeAssistanceAfterSelectionChange()
    }

    // MARK: Scroll/layout

    @objc private func clipViewBoundsDidChangeSelector() {
        clipViewBoundsDidChange()
    }

    func clipViewBoundsDidChange() {
        guard !isApplyingState, !isApplyingScroll, isReady,
              let scrollView, let session else {
            return
        }
        let clipView = scrollView.contentView
        if Self.contentInsetsDiffer(clipView.contentInsets, lastClipContentInsets) {
            needsScrollRestore = true
            return
        }
        let origin = Self.logicalScrollOffset(from: clipView)
        session.savedScrollOffset = origin
        session.hasSavedScrollOffset = true
        if let lastReportedScrollY,
           abs(lastReportedScrollY - origin.y) < 0.5 {
            return
        }
        lastReportedScrollY = origin.y
        if let documentId = currentDocumentId {
            onScrollChange?(documentId, origin.y)
        }
        if let controller = session.textView.debugController,
           controller.activeHoverDataTip != nil {
            session.textView.cancelDebugHover()
            controller.dismissHoverDataTip()
        }
        notifyDebugGeometryChanged()
        updateAssistanceGeometry()
    }

    func scrollViewDidTile() {
        guard !isApplyingState, !isHandlingLayout, !isApplyingScroll,
              isReady, let scrollView else {
            return
        }
        guard Self.contentInsetsDiffer(
            scrollView.contentView.contentInsets,
            lastClipContentInsets
        ) else {
            return
        }
        needsScrollRestore = true
        layoutDidChange()
    }

    func layoutDidChange() {
        guard !isHandlingLayout, let scrollView else { return }
        isHandlingLayout = true
        defer { isHandlingLayout = false }
        if isReady,
           Self.contentInsetsDiffer(
               scrollView.contentView.contentInsets,
               lastClipContentInsets
           ) {
            needsScrollRestore = true
        }
        updateDocumentViewSize()
        restoreScrollIfNeeded()
        if pendingSelectionReveal, isReady, let session {
            let visibleSize = Self.visibleViewportSize(of: scrollView.contentView)
            if visibleSize.width > 0 || visibleSize.height > 0 {
                pendingSelectionReveal = false
                revealSelectedRange(
                    in: session.textView,
                    session: session,
                    scrollView: scrollView
                )
            }
        }
        rulerView?.needsDisplay = true
        notifyDebugGeometryChanged()
        updateAssistanceGeometry()
    }

    func windowDidChange() {
        guard let scrollView else { return }
        if scrollView.window != nil {
            layoutDidChange()
            syncFocusIfNeeded()
        }
    }

    private func revealSelectedRange(
        in textView: NSTextView,
        session: DocumentEditorSession,
        scrollView: NativeEditorScrollView
    ) {
        isApplyingScroll = true
        textView.scrollRangeToVisible(textView.selectedRange())
        scrollView.reflectScrolledClipView(scrollView.contentView)
        isApplyingScroll = false
        let revealedLogical = Self.logicalScrollOffset(from: scrollView.contentView)
        session.savedScrollOffset = revealedLogical
        session.hasSavedScrollOffset = true
        lastReportedScrollY = revealedLogical.y
        // The bounds observer is muted above, and overlays such as CodeLens
        // redraw from the model's offset (#1111). Reported on the next turn
        // because a reveal can run inside a SwiftUI view update.
        guard let documentId = currentDocumentId else { return }
        RunLoop.main.perform(inModes: [.common]) { [weak self, weak session] in
            MainActor.assumeIsolated {
                guard let self, let session, self.session === session else { return }
                self.onScrollChange?(documentId, session.savedScrollOffset.y)
            }
        }
    }

    private func updateDocumentViewSize() {
        guard !isSizingDocumentView, let scrollView, let session else { return }
        let textView = session.textView
        guard scrollView.documentView === textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return
        }
        isSizingDocumentView = true
        defer { isSizingDocumentView = false }
        let inset = textView.textContainerInset
        let visibleSize = Self.visibleViewportSize(of: scrollView.contentView)
        if session.softWrap {
            // #53: Wrapped text tracks the viewport width so lines reflow
            // instead of widening the document view horizontally.
            let width = max(visibleSize.width, 1)
            if abs(textView.frame.width - width) > 0.5 {
                textView.setFrameSize(
                    NSSize(width: width, height: max(textView.frame.height, visibleSize.height, 1))
                )
            }
            layoutManager.ensureLayout(for: textContainer)
            let usedRect = layoutManager.usedRect(for: textContainer)
            let contentHeight = ceil(usedRect.maxY + inset.height * 2)
            let height = max(visibleSize.height, contentHeight, 1)
            if abs(textView.frame.width - width) > 0.5
                || abs(textView.frame.height - height) > 0.5 {
                textView.setFrameSize(NSSize(width: width, height: height))
            }
        } else {
            layoutManager.ensureLayout(for: textContainer)
            let usedRect = layoutManager.usedRect(for: textContainer)
            let contentWidth = ceil(usedRect.maxX + inset.width * 2)
            let contentHeight = ceil(usedRect.maxY + inset.height * 2)
            let width = max(visibleSize.width, contentWidth, 1)
            let height = max(visibleSize.height, contentHeight, 1)
            if abs(textView.frame.width - width) > 0.5
                || abs(textView.frame.height - height) > 0.5 {
                textView.setFrameSize(NSSize(width: width, height: height))
            }
        }
    }

    private func restoreScrollIfNeeded() {
        guard needsScrollRestore, let scrollView, let session else { return }
        let textView = session.textView
        let isAttached = scrollView.documentView === textView
        // Keep the previous document in place until the deferred swap (#862).
        // Before the first attach the clip view can still take the saved
        // logical origin; the deferred attach re-clamps it against layout.
        if !isAttached, scrollView.documentView != nil { return }
        let clipView = scrollView.contentView
        let visibleSize = Self.visibleViewportSize(of: clipView)
        guard visibleSize.width > 0 || visibleSize.height > 0 else { return }
        let documentSize = textView.frame.size
        let target = session.hasSavedScrollOffset
            ? session.savedScrollOffset
            : NSPoint(x: 0, y: 0)
        let clamped: NSPoint
        if isAttached {
            let maxX = max(0, documentSize.width - visibleSize.width)
            let maxY = max(0, documentSize.height - visibleSize.height)
            clamped = NSPoint(
                x: min(max(0, target.x), maxX),
                y: min(max(0, target.y), maxY)
            )
        } else {
            clamped = NSPoint(x: max(0, target.x), y: max(0, target.y))
        }
        let targetOrigin = Self.clipOrigin(forLogicalOffset: clamped, in: clipView)
        isApplyingScroll = true
        clipView.scroll(to: targetOrigin)
        scrollView.reflectScrolledClipView(clipView)
        isApplyingScroll = false
        lastClipContentInsets = clipView.contentInsets
        session.savedScrollOffset = clamped
        session.hasSavedScrollOffset = true
        lastReportedScrollY = clamped.y
        needsScrollRestore = false
        if isAttached {
            isReady = true
        }
    }

    // MARK: Cursor/ruler

    private func adoptExternalCursorIfNeeded(
        previousDocumentId: String?,
        documentId: String,
        cursorLine: Int,
        cursorColumn: Int,
        session: DocumentEditorSession,
        scrollView: NativeEditorScrollView
    ) {
        if let lastReportedCursor, lastReportedCursor.line == cursorLine, lastReportedCursor.column == cursorColumn { return }
        guard previousDocumentId == documentId,
              let lastSeenCursor = lastSeenDocumentCursor,
              lastSeenCursor.line != cursorLine
                || lastSeenCursor.column != cursorColumn else {
            return
        }
        let textView = session.textView
        let text = textView.string
        let targetLocation = DocumentEditorText.utf16Location(
            line: cursorLine,
            column: cursorColumn,
            in: text
        )
        let targetRange = DocumentEditorText.clampedSelection(
            NSRange(location: targetLocation, length: 0),
            in: text
        )
        guard textView.selectedRange() != targetRange else {
            lastReportedCursor = (cursorLine, cursorColumn)
            return
        }
        textView.setSelectedRange(targetRange)
        session.savedSelection = targetRange
        lastReportedSelection = targetRange
        rulerView?.currentLine = DocumentEditorText.lineNumber(
            forUTF16Location: targetLocation,
            lineStarts: textView.cachedLineStarts()
        )
        lastReportedCursor = (cursorLine, cursorColumn)
        let visibleSize = Self.visibleViewportSize(of: scrollView.contentView)
        if visibleSize.width > 0 || visibleSize.height > 0 {
            revealSelectedRange(
                in: textView,
                session: session,
                scrollView: scrollView
            )
            pendingSelectionReveal = false
        } else {
            pendingSelectionReveal = true
        }
    }

    private func cursorPosition(
        in textView: NSTextView
    ) -> (line: Int, column: Int) {
        let text = textView.string
        let length = (text as NSString).length
        let range = textView.selectedRange()
        let location = min(max(0, range.location + range.length), length)
        let starts = rulerView?.lineStarts(matching: text)
        return DocumentEditorText.lineColumn(forUTF16Location: location, in: text, cachedStarts: starts)
    }

    private func reportCursorIfNeeded() {
        guard let session, let documentId = currentDocumentId else { return }
        let position = cursorPosition(in: session.textView)
        if let lastReportedCursor,
           lastReportedCursor.line == position.line,
           lastReportedCursor.column == position.column {
            return
        }
        lastReportedCursor = (position.line, position.column)
        onCursorChange?(documentId, position.line, position.column)
    }

    private func reportSelectionIfNeeded() {
        guard let session, let documentId = currentDocumentId else { return }
        let range = session.textView.selectedRange()
        if let lastReportedSelection, NSEqualRanges(lastReportedSelection, range) {
            return
        }
        lastReportedSelection = range
        onSelectionChange?(documentId, range)
    }

    private func updateRulerCurrentLine() {
        guard let rulerView, let session else { return }
        let textView = session.textView
        let text = textView.string
        _ = rulerView.lineStarts(matching: text)
        let length = (text as NSString).length
        let range = textView.selectedRange()
        let location = min(max(0, range.location + range.length), length)
        rulerView.currentLine = rulerView.lineNumber(atUTF16Location: location)
    }

    private func textViewDidBecomeFirstResponder() {
        guard !isSynchronizingFocus else { return }
        onFocus?()
    }

    // MARK: Focus

    private func syncFocusIfNeeded() {
        guard let scrollView, let session else { return }
        let textView = session.textView
        guard let window = scrollView.window else { return }
        isSynchronizingFocus = true
        defer { isSynchronizingFocus = false }
        if isEditorFocused {
            if window.firstResponder !== textView {
                window.makeFirstResponder(textView)
            }
        } else if window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
    }
}

/// Re-evaluates its content, and nothing above it, when editor geometry moves.
private struct DebugGeometryReadingView<Content: View>: View {
    let geometry: DebugEditorGeometryModel
    @ViewBuilder let content: () -> Content

    var body: some View {
        let _ = geometry.revision
        content()
            .onAppear { Task { @MainActor in geometry.revision &+= 1 } }
    }
}

// MARK: - SwiftUI wrapper

@MainActor
public struct NativeDocumentEditor: View {
    private let viewModel: WorkbenchViewModel
    private let document: WorkbenchDocument
    private let session: DocumentEditorSession
    @State private var debugGeometry = DebugEditorGeometryModel()

    public init(
        viewModel: WorkbenchViewModel,
        document: WorkbenchDocument,
        session: DocumentEditorSession
    ) {
        self.viewModel = viewModel
        self.document = document
        self.session = session
    }

    static func shouldShowDebugOverlay(
        controller: DebugController,
        filePath: String,
        fileBreakpoints: [SessionBreakpoint],
        filePinnedDataTips: [PinnedDataTipRecord],
        hoveredGutterLine: UInt32?
    ) -> Bool {
        guard !filePath.isEmpty else { return false }
        if controller.activeSession != nil
            || controller.isHistoricalMode
            || controller.editingBreakpointLocation != nil
            || controller.activeAIContextPreview != nil
            || !filePinnedDataTips.isEmpty {
            return true
        }
        return hoveredGutterLine != nil && !fileBreakpoints.isEmpty
    }

    public var body: some View {
        let language = viewModel.effectiveLanguage(for: document)
        // #58: Reading issues here makes SwiftUI update the representable
        // whenever current diagnostics change.
        let diagnostics = viewModel.issues
        let issueNavigationRevealToken = viewModel.issueNavigationRevealToken
        let scrollRestoreToken = viewModel.navigationScrollRestoreToken
        // Reading the transient overlay flag re-evaluates the representable so
        // opening/closing pickers and Peek releases and restores editor focus.
        let _ = viewModel.navigation.isTransientOverlayPresented
        let debugController = viewModel.debugController
        let documentPath = document.fileURL?.path ?? ""
        let _ = debugController.breakpoints
        let _ = debugController.activeSessionID
        let _ = debugController.activeSession?.stage
        let _ = debugController.activeSession?.stopGeneration
        let _ = debugController.selectedFrameID
        let _ = debugController.selectedCallerFrame?.frameID
        let _ = debugController.activeExecutionFrame?.frameID
        let _ = debugController.activeExceptionHelper?.exceptionType
        let _ = debugController.activeHoverDataTip?.expression
        let _ = debugController.activeHoverDataTip?.value
        let _ = debugController.hoverDataTipAnchor?.line
        let _ = debugController.activePerfTipElapsedMs
        let _ = debugController.pinnedDataTips
        let _ = debugController.locals
        let _ = debugController.autos
        let _ = debugController.activeAIContextPreview?.id
        let _ = debugController.editingBreakpointLocation?.line
        let _ = debugController.isHistoricalMode
        let _ = debugController.isNewFunctionBreakpointOpen
        let hoveredGutterLine = debugGeometry.hoveredGutterLine
        let hoveredEditorLine = debugGeometry.hoveredEditorLine
        let sourceText = DocumentEditorText.resolvedText(for: document).text
        let fileBreakpoints = documentPath.isEmpty ? [] : debugController.breakpointsForFile(documentPath)
        let filePinnedDataTips = documentPath.isEmpty ? [] : debugController.pinnedDataTipsForFile(documentPath)
        let debugRenderSignature = DebugEditorRenderSignature.make(
            controller: debugController,
            filePath: documentPath,
            hoveredGutterLine: hoveredGutterLine,
            prefilteredBreakpoints: fileBreakpoints
        )
        let showsDebugOverlay = Self.shouldShowDebugOverlay(
            controller: debugController,
            filePath: documentPath,
            fileBreakpoints: fileBreakpoints,
            filePinnedDataTips: filePinnedDataTips,
            hoveredGutterLine: hoveredGutterLine
        )
        let _ = (debugGeometry.isOverlayShown = showsDebugOverlay)
        ZStack(alignment: .topLeading) {
            NativeDocumentEditorRepresentable(
                viewModel: viewModel,
                document: document,
                session: session,
                language: language,
                zoomPercent: viewModel.editorZoomPercent,
                focusedRegion: viewModel.focusedRegion,
                softWrap: viewModel.editorSoftWrap, // #53
                showsWhitespace: viewModel.editorShowWhitespace, // #53
                diagnostics: diagnostics, // #58
                issueNavigationRevealToken: issueNavigationRevealToken, // #57
                scrollRestoreToken: scrollRestoreToken,
                hoveredGutterLine: hoveredGutterLine,
                debugGeometry: debugGeometry,
                debugRenderSignature: debugRenderSignature
            )
            // Below the debug overlay, so a lens never covers its cards (#993).
            if language == .csharp, viewModel.isLanguagePluginEnabled(.csharp) {
                CodeLensOverlayView(model: viewModel, document: document)
            }
            if showsDebugOverlay {
                // Geometry changes on every scroll frame, so only this subtree reads it.
                DebugGeometryReadingView(geometry: debugGeometry) {
                    DebugEditorOverlayHostView(
                        controller: debugController,
                        filePath: documentPath,
                        lineYPosition: { line in debugGeometry.lineYPosition(line) },
                        lineHeight: debugGeometry.lineHeight,
                        lineEndX: { line in debugGeometry.lineEndX(line) },
                        gutterWidth: debugGeometry.gutterWidth,
                        hoveredGutterLine: hoveredGutterLine,
                        hoveredEditorLine: hoveredEditorLine,
                        hoverDataTipTokenRect: debugGeometry.hoverDataTipTokenRect,
                        isControlTransparent: debugGeometry.isControlKeyHeld,
                        sourceText: sourceText,
                        showModalSheets: false,
                        inlineValues: debugGeometry.inlineValues,
                        textRevision: debugGeometry.coordinator?.debugTextRevision ?? 0,
                        lineStarts: { debugGeometry.coordinator?.debugLineStarts },
                        onDataTipHoverChange: { inside in
                            debugGeometry.setPointerInDebugPopover(inside)
                        },
                        onDataTipFrameChange: { frame in
                            debugGeometry.setHoverDataTipPopoverFrame(frame)
                        },
                        onDataTipInteractionLockChange: { locked in
                            debugGeometry.setDataTipInteractionLocked(locked)
                        },
                        onGutterHoverBarHoverChange: { inside in
                            debugGeometry.setPointerInDebugGutterHoverBar(inside)
                        },
                        onGutterHoverBarFrameChange: { frame in
                            debugGeometry.setGutterHoverBarFrame(frame)
                        },
                        onRunToClickHoverChange: { inside in
                            debugGeometry.setPointerInRunToClick(inside)
                        },
                        onRunToClickFrameChange: { frame in
                            debugGeometry.setRunToClickFrame(frame)
                        },
                        onInspectInlineValue: { expr, line, pillRect in
                            debugController.requestHoverDataTip(
                                expression: expr,
                                filePath: documentPath,
                                line: line,
                                suppressErrors: true,
                                onPresented: {
                                    debugGeometry.hoverDataTipTokenRect = pillRect
                                    debugGeometry.coordinator?.session?.textView.activeDataTipTokenRect = pillRect
                                }
                            )
                        }
                    )
                
                }
            }
            EditorAssistanceOverlay(
                completionController: viewModel.completionController,
                quickInfoController: viewModel.quickInfoController,
                onAcceptCompletion: { index in
                    viewModel.completionController.select(index: index)
                    _ = viewModel.acceptCompletionInActiveEditor()
                },
                onGoToDefinition: { viewModel.goToDefinitionFromQuickInfo() },
                onQuickInfoHoverChange: { inside in
                    debugGeometry.coordinator?.setPointerInQuickInfoPopover(inside)
                },
                onQuickInfoFrameChange: { frame in
                    debugGeometry.coordinator?.setQuickInfoPopoverFrame(frame)
                }
            )
            NavigationOverlayView(model: viewModel, document: document)
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

@MainActor
struct NativeDocumentEditorRepresentable: NSViewRepresentable {
    typealias Coordinator = DocumentEditorCoordinator

    let viewModel: WorkbenchViewModel
    let document: WorkbenchDocument
    let session: DocumentEditorSession
    let language: DocumentLanguage
    let zoomPercent: Int
    let focusedRegion: WorkbenchRegionFocus
    // #53: Display-only editor options.
    let softWrap: Bool
    let showsWhitespace: Bool
    // #58: Current inline diagnostic candidates (filtered per document).
    let diagnostics: [WorkbenchDiagnostic]
    // #57: Incremented when a problem activation should reveal its selection.
    let issueNavigationRevealToken: Int
    // #73: Incremented when Back/Forward should restore an exact scroll offset.
    let scrollRestoreToken: Int
    let hoveredGutterLine: UInt32?
    let debugGeometry: DebugEditorGeometryModel
    let debugRenderSignature: DebugEditorRenderSignature
    func makeCoordinator() -> Coordinator {
        DocumentEditorCoordinator()
    }

    func makeNSView(context: Context) -> NativeEditorScrollView {
        let scrollView = context.coordinator.makeScrollView()
        context.coordinator.configureCallbacks(for: viewModel)
        apply(to: context.coordinator)
        return scrollView
    }

    func updateNSView(_ nsView: NativeEditorScrollView, context: Context) {
        context.coordinator.configureCallbacks(for: viewModel)
        apply(to: context.coordinator)
    }

    static func dismantleNSView(
        _ nsView: NativeEditorScrollView,
        coordinator: Coordinator
    ) {
        coordinator.dismantle(scrollView: nsView)
    }

    private func apply(to coordinator: Coordinator) {
        let resolved = DocumentEditorText.resolvedText(for: document)
        coordinator.update(
            session: session,
            documentId: document.id,
            text: resolved.text,
            isEditable: resolved.isEditable,
            lineEnding: document.lineEnding,
            cursorLine: document.cursorLine,
            cursorColumn: document.cursorColumn,
            scrollOffset: document.scrollOffset,
            zoomPercent: zoomPercent,
            isFocused: focusedRegion == .editor
                && viewModel.languageWorkspace?.sourceActions.showsPanel != true
                && !viewModel.navigation.isTransientOverlayPresented,
            selection: document.selection,
            language: language,
            softWrap: softWrap, // #53
            showsWhitespace: showsWhitespace, // #53
            diagnostics: diagnostics, // #58
            documentPath: document.fileURL?.path,
            documentFileName: document.fileName,
            issueNavigationRevealToken: issueNavigationRevealToken, // #57
            scrollRestoreToken: scrollRestoreToken
        )
        coordinator.updateDebugState(
            controller: viewModel.debugController,
            documentPath: document.fileURL?.path,
            hoveredGutterLine: hoveredGutterLine,
            geometry: debugGeometry,
            renderSignature: debugRenderSignature
        )
    }
}
