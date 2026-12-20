import AppKit

extension CompletionController {
    func accept(in textView: NativeDocumentTextView) -> Bool {
        let text = textView.string
        let selection = textView.selectedRange()
        guard matches(text: text, selection: selection) else { dismiss(); return false }
        return acceptWhenReady { [weak self, weak textView] acceptance in
            guard let textView, textView.string == text, textView.selectedRange() == selection else { return }
            textView.applyEditorEdits(acceptance)
            self?.dismissMenu()
        }
    }
}

@MainActor
extension NativeDocumentTextView {
    func applyEditorEdits(_ acceptance: CompletionAcceptance) {
        let edits = acceptance.edits
        guard isEditable, !hasMarkedText(), !edits.isEmpty, let textStorage else { return }
        breakUndoCoalescing()
        let undoManager = sessionUndoManager
        undoManager.beginUndoGrouping()
        defer {
            undoManager.endUndoGrouping()
            breakUndoCoalescing()
        }
        // Ask TextKit about the entire operation before changing either range.
        guard shouldChangeText(inRanges: edits.map { NSValue(range: $0.range.nsRange) },
                               replacementStrings: edits.map(\.replacement)) else { return }
        for edit in edits.reversed() {
            textStorage.replaceCharacters(in: edit.range.nsRange, with: edit.replacement)
        }
        setSelectedRange(acceptance.selection.nsRange)
        didChangeText()
    }
}
