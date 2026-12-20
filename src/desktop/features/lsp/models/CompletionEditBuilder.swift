import Foundation

/// Builds the single acceptance result for a completion item: the trailing
/// prefix replacement, all additional edits (such as imports), the resulting
/// text, and the caret position after the inserted member.
public enum CompletionEditBuilder {
    public static func acceptance(
        for item: CompletionItem,
        text: String,
        prefixRange: UTF16Range
    ) -> CompletionAcceptance? {
        let length = (text as NSString).length
        // A server range may predate further typing. Always replace the current prefix in full.
        guard prefixRange.end <= length else { return nil }
        let replacementRange = prefixRange
        let insertText = item.resolvedInsertText
        let completionEdit = EditorTextEdit(
            range: replacementRange,
            replacement: insertText
        )

        var edits: [EditorTextEdit] = [completionEdit]
        for additional in item.additionalTextEdits {
            let range = LspTextIndex.utf16Range(for: additional.range, in: text)
            guard LspTextIndex.lspRange(for: range, in: text) == additional.range,
                  Range(range.nsRange, in: text) != nil else { return nil }
            edits.append(EditorTextEdit(range: range, replacement: additional.newText))
        }
        edits.sort { $0.range.location < $1.range.location }
        for (left, right) in zip(edits, edits.dropFirst()) {
            guard left.range.end <= right.range.location,
                  left.range.location != right.range.location else { return nil }
        }

        let resultingText = apply(edits: edits, to: text)
        let caretBase = replacementRange.location + (insertText as NSString).length
        let shift = edits.reduce(0) { total, edit in
            guard edit != completionEdit,
                  edit.range.end <= replacementRange.location
            else {
                return total
            }
            return total + (edit.replacement as NSString).length - edit.range.length
        }
        let resultingLength = (resultingText as NSString).length
        return CompletionAcceptance(
            itemID: item.id,
            edits: edits,
            resultingText: resultingText,
            caretUTF16Location: min(max(0, caretBase + shift), resultingLength)
        )
    }

    private static func apply(edits: [EditorTextEdit], to text: String) -> String {
        let mutable = NSMutableString(string: text)
        for edit in edits.reversed() {
            mutable.replaceCharacters(in: edit.range.nsRange, with: edit.replacement)
        }
        return mutable as String
    }
}
