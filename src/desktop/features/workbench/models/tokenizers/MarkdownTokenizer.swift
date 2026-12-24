import Foundation

// MARK: - Markdown (#87)

extension SourceSyntaxTokenizer {
    static func tokenizeMarkdown(
        _ line: String,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        while index < count && bytes[index] == 0x20 {
            index += 1
        }
        let indent = index

        if state.inMarkdownFence {
            if indent <= 3, index < count, bytes[index] == state.markdownFenceChar {
                var run = 0
                var cursor = index
                while cursor < count && bytes[cursor] == state.markdownFenceChar {
                    run += 1
                    cursor += 1
                }
                var trailingWhitespace = true
                while cursor < count {
                    if bytes[cursor] != 0x20 && bytes[cursor] != 0x09 {
                        trailingWhitespace = false
                        break
                    }
                    cursor += 1
                }
                if run >= state.markdownFenceLength, trailingWhitespace {
                    state.inMarkdownFence = false
                    state.markdownFenceChar = 0
                    state.markdownFenceLength = 0
                    return [SyntaxToken(line, .comment)]
                }
            }
            return [SyntaxToken(line, .plain)]
        }

        // Opening fence
        if indent <= 3, index < count, bytes[index] == 0x60 || bytes[index] == 0x7E {
            let character = bytes[index]
            var run = 0
            var cursor = index
            while cursor < count && bytes[cursor] == character {
                run += 1
                cursor += 1
            }
            if run >= 3 {
                state.inMarkdownFence = true
                state.markdownFenceChar = character
                state.markdownFenceLength = run
                return [SyntaxToken(line, .comment)]
            }
        }

        // ATX heading
        if indent <= 3, index < count, bytes[index] == 0x23 {
            var level = 0
            var cursor = index
            while cursor < count && bytes[cursor] == 0x23 && level < 7 {
                level += 1
                cursor += 1
            }
            if level > 0, level <= 6,
               cursor >= count || TokenScan.isHorizontalWhitespace(bytes[cursor]) {
                return [SyntaxToken(line, .method)]
            }
        }

        // Blockquote
        if index < count, bytes[index] == 0x3E {
            return [SyntaxToken(line, .comment)]
        }

        // Horizontal rule
        if indent <= 3, isMarkdownRule(bytes, index: index, end: count) {
            return [SyntaxToken(line, .comment)]
        }

        var builder = TokenBuilder()

        if indent > 0 {
            builder.append(bytes: bytes, from: 0, to: indent, .plain)
        }

        // List markers
        if index < count {
            let byte = bytes[index]
            if byte == 0x2D || byte == 0x2A || byte == 0x2B,
               index + 1 >= count || TokenScan.isHorizontalWhitespace(bytes[index + 1]) {
                builder.append(byte, .punctuation)
                index += 1
                scanMarkdownInline(bytes: bytes, from: index, to: count, builder: &builder)
                return builder.tokens
            }
            if TokenScan.isDigit(byte) {
                var cursor = index
                while cursor < count && TokenScan.isDigit(bytes[cursor]) {
                    cursor += 1
                }
                if cursor < count,
                   bytes[cursor] == 0x2E || bytes[cursor] == 0x29,
                   cursor + 1 >= count || TokenScan.isHorizontalWhitespace(bytes[cursor + 1]) {
                    let markerEnd = cursor + 1
                    builder.append(bytes: bytes, from: index, to: markerEnd, .punctuation)
                    index = markerEnd
                    scanMarkdownInline(bytes: bytes, from: index, to: count, builder: &builder)
                    return builder.tokens
                }
            }
        }

        scanMarkdownInline(bytes: bytes, from: index, to: count, builder: &builder)
        return builder.tokens
    }

    private static func isMarkdownRule(
        _ bytes: [UInt8],
        index: Int,
        end: Int
    ) -> Bool {
        guard index < end else { return false }
        let marker = bytes[index]
        guard marker == 0x2D || marker == 0x2A || marker == 0x5F else { return false }
        var count = 0
        var cursor = index
        while cursor < end {
            let byte = bytes[cursor]
            if byte == marker {
                count += 1
            } else if byte != 0x20 && byte != 0x09 {
                return false
            }
            cursor += 1
        }
        return count >= 3
    }

    private static func scanMarkdownInline(
        bytes: [UInt8],
        from start: Int,
        to end: Int,
        builder: inout TokenBuilder
    ) {
        var index = start
        while index < end {
            let byte = bytes[index]

            // Escaped character
            if byte == 0x5C, index + 1 < end {
                builder.append(bytes: bytes, from: index, to: index + 2, .plain)
                index += 2
                continue
            }

            // Inline code
            if byte == 0x60 {
                var tickCount = 0
                var cursor = index
                while cursor < end && bytes[cursor] == 0x60 {
                    tickCount += 1
                    cursor += 1
                }
                var closeIndex: Int?
                var probe = cursor
                while probe < end {
                    if bytes[probe] == 0x60 {
                        var run = 0
                        var runCursor = probe
                        while runCursor < end && bytes[runCursor] == 0x60 {
                            run += 1
                            runCursor += 1
                        }
                        if run == tickCount {
                            closeIndex = runCursor
                            break
                        }
                        probe = runCursor
                        continue
                    }
                    probe += 1
                }
                let spanEnd = closeIndex ?? end
                builder.append(bytes: bytes, from: index, to: spanEnd, .string)
                index = spanEnd
                continue
            }

            // Image / link
            if byte == 0x21, index + 1 < end, bytes[index + 1] == 0x5B {
                builder.append(0x21, .punctuation)
                index += 1
                continue
            }
            if byte == 0x5B {
                if let close = markdownLink(bytes, at: index, end: end) {
                    builder.append(0x5B, .punctuation)
                    builder.append(bytes: bytes, from: index + 1, to: close.labelEnd, .string)
                    builder.append(0x5D, .punctuation)
                    builder.append(0x28, .punctuation)
                    builder.append(bytes: bytes, from: close.urlStart, to: close.urlEnd, .symbol)
                    builder.append(0x29, .punctuation)
                    index = close.end
                    continue
                }
            }

            // Bold
            if (byte == 0x2A || byte == 0x5F), index + 1 < end, bytes[index + 1] == byte {
                if let close = markdownClosingDelimiter(
                    bytes,
                    delimiterStart: index,
                    delimiterLength: 2,
                    end: end
                ) {
                    builder.append(bytes: bytes, from: index, to: close + 2, .keyword)
                    index = close + 2
                    continue
                }
                builder.append(bytes: bytes, from: index, to: index + 2, .plain)
                index += 2
                continue
            }

            // Italic
            if byte == 0x2A || byte == 0x5F {
                let previousIsIdentifier = index > start && TokenScan.isIdentifierPart(bytes[index - 1])
                let nextIsWhitespace = index + 1 >= end || TokenScan.isHorizontalWhitespace(bytes[index + 1])
                if !previousIsIdentifier, !nextIsWhitespace,
                   let close = markdownClosingDelimiter(
                       bytes,
                       delimiterStart: index,
                       delimiterLength: 1,
                       end: end
                   ) {
                    builder.append(bytes: bytes, from: index, to: close + 1, .type)
                    index = close + 1
                    continue
                }
                builder.append(byte, .plain)
                index += 1
                continue
            }

            // Plain run until the next inline construct.
            let runStart = index
            index += 1
            while index < end {
                let next = bytes[index]
                if next == 0x5C || next == 0x60 || next == 0x5B
                    || next == 0x2A || next == 0x5F
                    || (next == 0x21 && index + 1 < end && bytes[index + 1] == 0x5B) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: runStart, to: index, .plain)
        }
    }

    private struct MarkdownLink {
        let labelEnd: Int
        let urlStart: Int
        let urlEnd: Int
        let end: Int
    }

    private static func markdownLink(
        _ bytes: [UInt8],
        at start: Int,
        end: Int
    ) -> MarkdownLink? {
        var cursor = start + 1
        var labelEnd: Int?
        while cursor < end {
            if bytes[cursor] == 0x5D {
                labelEnd = cursor
                break
            }
            cursor += 1
        }
        guard let labelEnd,
              labelEnd + 1 < end,
              bytes[labelEnd + 1] == 0x28 else {
            return nil
        }
        var urlEndCursor = labelEnd + 2
        while urlEndCursor < end {
            if bytes[urlEndCursor] == 0x29 {
                return MarkdownLink(
                    labelEnd: labelEnd,
                    urlStart: labelEnd + 2,
                    urlEnd: urlEndCursor,
                    end: urlEndCursor + 1
                )
            }
            urlEndCursor += 1
        }
        return nil
    }

    /// Returns the start index of the closing delimiter run matching an
    /// emphasis opener, or `nil` when unmatched.
    private static func markdownClosingDelimiter(
        _ bytes: [UInt8],
        delimiterStart: Int,
        delimiterLength: Int,
        end: Int
    ) -> Int? {
        let delimiter = bytes[delimiterStart]
        guard delimiterStart + delimiterLength < end else { return nil }
        let contentStart = delimiterStart + delimiterLength
        guard !TokenScan.isHorizontalWhitespace(bytes[contentStart]) else { return nil }
        var cursor = contentStart + 1
        while cursor + delimiterLength <= end {
            if bytes[cursor] == delimiter {
                var run = 0
                var runCursor = cursor
                while runCursor < end && bytes[runCursor] == delimiter {
                    run += 1
                    runCursor += 1
                }
                if run >= delimiterLength {
                    // Bold requires a double run; italic matches a single delimiter.
                    if delimiterLength == 1, run >= 2 {
                        // Skip bold markers when looking for an italic close.
                        cursor = runCursor
                        continue
                    }
                    let closingStart = cursor
                    if closingStart > contentStart,
                       !TokenScan.isHorizontalWhitespace(bytes[closingStart - 1]) {
                        return closingStart
                    }
                }
                cursor = runCursor
                continue
            }
            cursor += 1
        }
        return nil
    }
}
