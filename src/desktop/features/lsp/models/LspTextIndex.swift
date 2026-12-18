import Foundation

/// Converts between UTF-16 document offsets and zero-based LSP line/character
/// positions. Line breaks follow the editor's CRLF/CR/LF rules.
public enum LspTextIndex {
    public static func lineStarts(in text: String) -> [Int] {
        let ns = text as NSString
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

    public static func position(
        forUTF16Offset offset: Int,
        in text: String
    ) -> LspPosition {
        let starts = lineStarts(in: text)
        let length = (text as NSString).length
        let clamped = min(max(0, offset), length)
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
        let line = max(0, min(starts.count - 1, low - 1))
        return LspPosition(line: line, character: clamped - starts[line])
    }

    public static func utf16Offset(
        for position: LspPosition,
        in text: String
    ) -> Int {
        let ns = text as NSString
        let starts = lineStarts(in: text)
        guard !starts.isEmpty else { return 0 }
        let lineIndex = min(max(position.line, 0), starts.count - 1)
        let lineStart = starts[lineIndex]
        let nextStart = lineIndex + 1 < starts.count ? starts[lineIndex + 1] : ns.length
        let contentEnd = lineContentEnd(
            lineStart: lineStart,
            nextLineStart: nextStart,
            in: ns
        )
        return min(contentEnd, lineStart + max(0, position.character))
    }

    public static func utf16Range(
        for range: LspRange,
        in text: String
    ) -> UTF16Range {
        let start = utf16Offset(for: range.start, in: text)
        let end = utf16Offset(for: range.end, in: text)
        return UTF16Range(location: min(start, end), length: abs(end - start))
    }

    public static func lspRange(
        for range: UTF16Range,
        in text: String
    ) -> LspRange {
        LspRange(
            start: position(forUTF16Offset: range.location, in: text),
            end: position(forUTF16Offset: range.end, in: text)
        )
    }

    private static func lineContentEnd(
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
