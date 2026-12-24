import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import SwiftUI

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

/// NSTextView subclass that owns its per-session undo manager, inserts the
/// document's exact line ending on Return, and gives undo/redo shortcuts a
/// direct responder target without depending on the window's shared manager.
@MainActor
final class NativeDocumentTextView: NSTextView {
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
        guard onAssistanceHoverPoint != nil, !hasMarkedText() else { return }
        lastHoverWindowPoint = event.locationInWindow
        let point = convert(event.locationInWindow, from: nil)
        onAssistanceHoverPoint?(point, event.modifierFlags.contains(.command))
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard onAssistanceHoverPoint != nil, !hasMarkedText() else { return }
        let commandPressed = event.modifierFlags.contains(.command)
        guard let windowPoint = lastHoverWindowPoint else {
            if !commandPressed { setCommandLinkRange(nil) }
            return
        }
        let point = convert(windowPoint, from: nil)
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
        onAssistanceHoverPoint?(nil, false)
    }

    override func mouseDown(with event: NSEvent) {
        setCommandLinkRange(nil)
        onAssistanceHoverPoint?(nil, false)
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
        guard selection.length == 0,
              let lineRect = activeCaretLineRect(for: selection.location),
              lineRect.intersects(rect) else {
            return
        }
        MinkPalette.rail.dynamicNSColor.setFill()
        lineRect.intersection(rect).fill()
    }

    private func activeCaretLineRect(for utf16Location: Int) -> NSRect? {
        guard let layoutManager else { return nil }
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
                lineRect = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            }
        } else {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: max(0, utf16Location))
            guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
            lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        }
        guard lineRect.height > 0 else { return nil }
        return NSRect(
            x: 0,
            y: origin.y + lineRect.minY,
            width: max(bounds.width, visibleRect.maxX),
            height: lineRect.height
        )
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
    private var cachedCharacterLength = 0
    private var hasCachedCharacterLength = false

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

    func refreshLineStarts(for text: String) {
        lineStarts = DocumentEditorText.lineStarts(in: text)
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
        let length = (text as NSString).length
        if !hasCachedCharacterLength || cachedCharacterLength != length {
            refreshLineStarts(for: text)
        }
        return lineStarts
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
            ceil(48 * scale),
            ceil(measured + ceil(29 * scale))
        )
        if abs(ruleThickness - width) > 0.5 {
            ruleThickness = width
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let textView = clientView as? NSTextView, let window = textView.window {
            window.makeFirstResponder(textView)
        }
        super.mouseDown(with: event)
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
        if !hasCachedCharacterLength || cachedCharacterLength != characterLength {
            lineStarts = DocumentEditorText.lineStarts(in: text)
            cachedCharacterLength = characterLength
            hasCachedCharacterLength = true
            updateRuleThickness()
        }

        let relativePoint = convert(NSPoint.zero, from: textView)
        let containerOrigin = textView.textContainerOrigin
        let baseY = relativePoint.y + containerOrigin.y
        let normalColor = MinkPalette.gutter.dynamicNSColor
        let currentColor = MinkPalette.code.dynamicNSColor
        let rightPadding = ceil(12 * scale)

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
            if let severity = (textView as? NativeDocumentTextView)?.lineSeverities[number] {
                let iconName: MinkIconName = switch severity {
                case .error: .circleX
                case .warning: .triangleAlert
                case .info: .info
                }
                let side = ceil(15 * scale)
                let iconRect = CGRect(
                    x: ceil(4 * scale),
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

        let needsAttach = session !== newSession
            || scrollView.documentView !== textView
            || rulerView == nil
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
            if visibleSize.width > 0 || visibleSize.height > 0 {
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
        session = newSession
        let textView = newSession.textView
        textView.userInterfaceLayoutDirection = .leftToRight
        if textView.superview != nil {
            textView.removeFromSuperview()
        }
        textView.delegate = self
        textView.onFocusGained = { [weak self] in
            self?.textViewDidBecomeFirstResponder()
        }
        textView.onAssistanceKey = { [weak self] key in
            self?.handleAssistanceKey(key) ?? false
        }
        textView.onAssistanceHoverPoint = { [weak self] point, commandPressed in
            self?.handleAssistanceHover(point, commandPressed: commandPressed)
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
        scrollView.documentView = textView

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
        ruler.clientView = textView
        ruler.updateScale(newSession.scale)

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
        oldTextView.onFocusGained = nil
        oldTextView.onAssistanceKey = nil
        oldTextView.onAssistanceHoverPoint = nil
        oldTextView.onCommandClickAtViewPoint = nil
        if scrollView.documentView === oldTextView {
            scrollView.documentView = nil
        }
        if oldTextView.superview != nil {
            oldTextView.removeFromSuperview()
        }
        needsScrollRestore = false
        pendingSelectionReveal = false
        isReady = false
    }

    func dismantle(scrollView: NativeEditorScrollView) {
        saveViewState()
        isReady = false
        NotificationCenter.default.removeObserver(self)
        scrollView.contentView.postsBoundsChangedNotifications = false
        if let session {
            let textView = session.textView
            textView.removeDiagnosticToolTip()
            if textView.delegate === self {
                textView.delegate = nil
            }
            textView.onFocusGained = nil
            textView.onAssistanceKey = nil
            textView.onAssistanceHoverPoint = nil
            textView.onCommandClickAtViewPoint = nil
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

    private func handleAssistanceHover(_ point: CGPoint?, commandPressed: Bool) {
        guard let session, let documentId = currentDocumentId else { return }
        let textView = session.textView
        guard assistanceLanguageEnabled(session.language), let quickInfoController else {
            textView.setCommandLinkRange(nil)
            quickInfoController?.dismiss()
            return
        }
        let document = lspDocument(for: documentId, text: textView.string)
        guard let point,
              let offset = characterOffset(atViewPoint: point, in: textView) else {
            textView.setCommandLinkRange(nil)
            quickInfoController.pointerDidHover(
                characterOffset: nil,
                document: document,
                commandPressed: false
            )
            return
        }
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
        let clipView = scrollView.contentView
        let visibleSize = Self.visibleViewportSize(of: clipView)
        guard visibleSize.width > 0 || visibleSize.height > 0 else { return }
        let textView = session.textView
        let documentSize = textView.frame.size
        let target = session.hasSavedScrollOffset
            ? session.savedScrollOffset
            : NSPoint(x: 0, y: 0)
        let maxX = max(0, documentSize.width - visibleSize.width)
        let maxY = max(0, documentSize.height - visibleSize.height)
        let clamped = NSPoint(
            x: min(max(0, target.x), maxX),
            y: min(max(0, target.y), maxY)
        )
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
        isReady = true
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
            lineStarts: DocumentEditorText.lineStarts(in: text)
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

// MARK: - SwiftUI wrapper

@MainActor
public struct NativeDocumentEditor: View {
    private let viewModel: WorkbenchViewModel
    private let document: WorkbenchDocument
    private let session: DocumentEditorSession

    public init(
        viewModel: WorkbenchViewModel,
        document: WorkbenchDocument,
        session: DocumentEditorSession
    ) {
        self.viewModel = viewModel
        self.document = document
        self.session = session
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
                scrollRestoreToken: scrollRestoreToken
            )
            if language == .csharp, viewModel.isLanguagePluginEnabled(.csharp) {
                CodeLensOverlayView(model: viewModel, document: document)
            }
            EditorAssistanceOverlay(
                completionController: viewModel.completionController,
                quickInfoController: viewModel.quickInfoController,
                onAcceptCompletion: { index in
                    viewModel.completionController.select(index: index)
                    _ = viewModel.acceptCompletionInActiveEditor()
                },
                onGoToDefinition: { viewModel.goToDefinitionFromQuickInfo() }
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
    }
}
