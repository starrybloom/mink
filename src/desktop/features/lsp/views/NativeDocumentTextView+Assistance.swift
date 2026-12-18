import AppKit
import Foundation

@MainActor
extension NativeDocumentTextView {
    /// Applies a completion acceptance as one undoable edit. Additional edits
    /// (imports) are applied bottom-up so every UTF-16 range stays valid, then
    /// the caret lands after the inserted member.
    func applyEditorEdits(_ acceptance: CompletionAcceptance) {
        applyEditorEdits(acceptance.edits, selection: acceptance.selection.nsRange)
    }

    func applyEditorEdits(_ edits: [EditorTextEdit], selection: NSRange) {
        guard isEditable, !hasMarkedText(), !edits.isEmpty else { return }
        let textLength = (string as NSString).length
        let validEdits = edits.compactMap { edit -> EditorTextEdit? in
            let location = min(max(0, edit.range.location), textLength)
            let length = min(max(0, edit.range.length), textLength - location)
            if length == 0, edit.range.location > textLength { return nil }
            return EditorTextEdit(
                range: UTF16Range(location: location, length: length),
                replacement: edit.replacement
            )
        }.sorted { lhs, rhs in
            if lhs.range.location != rhs.range.location {
                return lhs.range.location > rhs.range.location
            }
            return lhs.range.end > rhs.range.end
        }
        guard !validEdits.isEmpty else { return }

        breakUndoCoalescing()
        let undoManager = sessionUndoManager
        undoManager.beginUndoGrouping()
        defer {
            undoManager.endUndoGrouping()
            breakUndoCoalescing()
        }
        for edit in validEdits {
            guard shouldChangeText(
                in: edit.range.nsRange,
                replacementString: edit.replacement
            ) else {
                continue
            }
            textStorage?.replaceCharacters(
                in: edit.range.nsRange,
                with: edit.replacement
            )
        }
        setSelectedRange(DocumentEditorText.clampedSelection(selection, in: string))
        didChangeText()
    }
}
