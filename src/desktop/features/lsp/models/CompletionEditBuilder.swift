import Foundation

/// Builds the single acceptance result for a completion item: the trailing
/// prefix replacement, all additional edits (such as imports), the resulting
/// text, and the caret position after the inserted member.
public enum CompletionEditBuilder {
    public static func acceptance(
        for item: CompletionItem,
        text: String,
        prefixRange: UTF16Range
    ) -> CompletionAcceptance {
        let ns = text as NSString
        let length = ns.length
        let clampedPrefix = clamp(prefixRange, to: length)
        let replacementRange = resolvedReplacementRange(
            for: item,
            text: text,
            prefixRange: clampedPrefix,
            textLength: length
        )
        let insertText = item.resolvedInsertText
        let completionEdit = EditorTextEdit(
            range: replacementRange,
            replacement: insertText
        )

        var edits: [EditorTextEdit] = [completionEdit]
        for additional in item.additionalTextEdits {
            let range = clamp(
                LspTextIndex.utf16Range(for: additional.range, in: text),
                to: length
            )
            edits.append(EditorTextEdit(range: range, replacement: additional.newText))
        }
        // Completion first among identical locations keeps test output stable.
        edits.sort { lhs, rhs in
            if lhs.range.location != rhs.range.location {
                return lhs.range.location < rhs.range.location
            }
            return false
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

    /// The completion always replaces at most the trailing prefix so the
    /// receiver before the separator can never be overwritten (#68).
    private static func resolvedReplacementRange(
        for item: CompletionItem,
        text: String,
        prefixRange: UTF16Range,
        textLength: Int
    ) -> UTF16Range {
        guard let serverRange = item.replacementRange else {
            return prefixRange
        }
        let converted = clamp(
            LspTextIndex.utf16Range(for: serverRange, in: text),
            to: textLength
        )
        let start = max(prefixRange.location, min(converted.location, prefixRange.end))
        let end = min(prefixRange.end, max(converted.end, start))
        guard end > start else { return prefixRange }
        return UTF16Range(location: start, length: end - start)
    }

    private static func clamp(_ range: UTF16Range, to length: Int) -> UTF16Range {
        let location = min(max(0, range.location), length)
        let maxLength = length - location
        return UTF16Range(location: location, length: min(max(0, range.length), maxLength))
    }

    private static func apply(edits: [EditorTextEdit], to text: String) -> String {
        let mutable = NSMutableString(string: text)
        let descending = edits.enumerated().sorted { lhs, rhs in
            if lhs.element.range.location != rhs.element.range.location {
                return lhs.element.range.location > rhs.element.range.location
            }
            return lhs.offset > rhs.offset
        }
        for (_, edit) in descending {
            mutable.replaceCharacters(in: edit.range.nsRange, with: edit.replacement)
        }
        return mutable as String
    }
}
