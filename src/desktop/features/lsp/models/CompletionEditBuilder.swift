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
        let ns = text as NSString
        let length = ns.length
        // A server range may predate further typing. Always replace the current prefix in full.
        guard prefixRange.end <= length else { return nil }
        let expanded = expandSnippet(item.resolvedInsertText)
        var replacementRange = prefixRange
        if let serverLspRange = item.replacementRange {
            let serverRange = LspTextIndex.utf16Range(for: serverLspRange, in: text)
            if serverRange.location < prefixRange.location,
               prefixRange.location - serverRange.location <= 4,
               serverRange.end <= prefixRange.end,
               serverRange.end <= length {
                let leading = ns.substring(
                    with: NSRange(
                        location: serverRange.location,
                        length: prefixRange.location - serverRange.location
                    )
                )
                if !leading.isEmpty,
                   expanded.text.lowercased().hasPrefix(leading.lowercased()) {
                    replacementRange = UTF16Range(
                        location: serverRange.location,
                        length: prefixRange.end - serverRange.location
                    )
                }
            }
        }
        let insertText = expanded.text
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
        let caretBase = replacementRange.location
            + (expanded.caretOffsetUTF16 ?? (insertText as NSString).length)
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

    private static func containsSnippetTabstop(_ raw: String) -> Bool {
        let units = Array(raw.utf16)
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == 0x5C {
                index += 2
                continue
            }
            if unit == 0x24, index + 1 < units.count {
                let next = units[index + 1]
                if next >= 0x30, next <= 0x39 {
                    return true
                }
                if next == 0x7B, index + 2 < units.count {
                    let digit = units[index + 2]
                    if digit >= 0x30, digit <= 0x39 {
                        return true
                    }
                }
            }
            index += 1
        }
        return false
    }

    private static func expandSnippet(_ raw: String) -> (text: String, caretOffsetUTF16: Int?) {
        guard containsSnippetTabstop(raw) else {
            return (raw, nil)
        }
        let units = Array(raw.utf16)
        var output: [unichar] = []
        var bestPositive: (index: Int, offset: Int)?
        var zeroOffset: Int?

        func recordTabstop(_ number: Int, offset: Int) {
            if number == 0 {
                if zeroOffset == nil { zeroOffset = offset }
            } else if let current = bestPositive {
                if number < current.index { bestPositive = (number, offset) }
            } else {
                bestPositive = (number, offset)
            }
        }

        func appendExpanded(_ slice: ArraySlice<unichar>) {
            var i = slice.startIndex
            while i < slice.endIndex {
                let unit = slice[i]
                if unit == 0x5C, i + 1 < slice.endIndex {
                    let escaped = slice[i + 1]
                    if escaped == 0x24 || escaped == 0x7D || escaped == 0x5C {
                        output.append(escaped)
                        i += 2
                        continue
                    }
                }
                if unit == 0x24, i + 1 < slice.endIndex {
                    let next = slice[i + 1]
                    if next >= 0x30, next <= 0x39 {
                        var j = i + 1
                        var number = 0
                        while j < slice.endIndex, slice[j] >= 0x30, slice[j] <= 0x39 {
                            number = number * 10 + Int(slice[j] - 0x30)
                            j += 1
                        }
                        recordTabstop(number, offset: output.count)
                        i = j
                        continue
                    }
                    if next == 0x7B, i + 2 < slice.endIndex, slice[i + 2] >= 0x30, slice[i + 2] <= 0x39 {
                        var j = i + 2
                        var number = 0
                        while j < slice.endIndex, slice[j] >= 0x30, slice[j] <= 0x39 {
                            number = number * 10 + Int(slice[j] - 0x30)
                            j += 1
                        }
                        if j < slice.endIndex, slice[j] == 0x7D {
                            recordTabstop(number, offset: output.count)
                            i = j + 1
                            continue
                        }
                        if j < slice.endIndex, slice[j] == 0x3A || slice[j] == 0x7C {
                            let sep = slice[j]
                            var depth = 1
                            var k = j + 1
                            while k < slice.endIndex, depth > 0 {
                                if slice[k] == 0x5C, k + 1 < slice.endIndex {
                                    k += 2
                                    continue
                                }
                                if slice[k] == 0x7B { depth += 1 }
                                else if slice[k] == 0x7D { depth -= 1 }
                                if depth > 0 { k += 1 }
                            }
                            if depth == 0 {
                                recordTabstop(number, offset: output.count)
                                let body = slice[(j + 1)..<k]
                                if sep == 0x3A {
                                    appendExpanded(body)
                                } else {
                                    // `${n|a,b|}`: pick the first choice up to `,` or `|`.
                                    var choiceEnd = body.startIndex
                                    while choiceEnd < body.endIndex,
                                          body[choiceEnd] != 0x2C,
                                          body[choiceEnd] != 0x7C {
                                        choiceEnd += 1
                                    }
                                    output.append(contentsOf: body[body.startIndex..<choiceEnd])
                                }
                                i = k + 1
                                continue
                            }
                        }
                    }
                }
                output.append(unit)
                i += 1
            }
        }

        appendExpanded(units[...])
        let text = String(utf16CodeUnits: output, count: output.count)
        return (text, bestPositive?.offset ?? zeroOffset)
    }
}
