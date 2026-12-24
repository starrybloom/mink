import Foundation

// MARK: - CSS / SCSS / LESS (#86)

extension SourceSyntaxTokenizer {
    static func tokenizeCSS(
        _ line: String,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        var builder = TokenBuilder()
        _ = tokenizeCSSFragment(
            bytes: bytes,
            from: 0,
            to: bytes.count,
            state: &state,
            builder: &builder
        )
        return builder.tokens
    }

    /// Scans CSS bytes in `from..<to`, updating cross-line comment and block
    /// state. When embedded in an HTML `<style>` element (`state.inHtmlStyle`),
    /// returns the index of the closing `</style` tag; otherwise returns `to`.
    static func tokenizeCSSFragment(
        bytes: [UInt8],
        from: Int,
        to: Int,
        state: inout TokenizerState,
        builder: inout TokenBuilder
    ) -> Int {
        var index = from
        var inValue = false

        while index < to {
            if state.blockCommentDepth > 0 {
                let start = index
                while index < to {
                    if index + 1 < to,
                       bytes[index] == 0x2A,
                       bytes[index + 1] == 0x2F {
                        index += 2
                        state.blockCommentDepth = 0
                        break
                    }
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .comment)
                continue
            }

            let byte = bytes[index]

            if state.inHtmlStyle,
               byte == 0x3C,
               matchesClosingTag(bytes, at: index, end: to, "style") {
                return index
            }

            if byte == 0x2F, index + 1 < to {
                if bytes[index + 1] == 0x2A {
                    let start = index
                    state.blockCommentDepth = 1
                    index += 2
                    while index < to {
                        if index + 1 < to,
                           bytes[index] == 0x2A,
                           bytes[index + 1] == 0x2F {
                            index += 2
                            state.blockCommentDepth = 0
                            break
                        }
                        index += 1
                    }
                    builder.append(bytes: bytes, from: start, to: index, .comment)
                    continue
                }
                if bytes[index + 1] == 0x2F,
                   index == 0 || isCSSLineCommentBoundary(bytes[index - 1]) {
                    builder.append(bytes: bytes, from: index, to: to, .comment)
                    return to
                }
            }

            if byte == 0x22 || byte == 0x27 {
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: to,
                    quote: byte,
                    escapes: true
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                continue
            }

            if byte == 0x40 { // '@' at-rule
                let start = index
                index += 1
                while index < to
                    && (TokenScan.isIdentifierPart(bytes[index]) || bytes[index] == 0x2D) {
                    index += 1
                }
                if index > start + 1 {
                    builder.append(bytes: bytes, from: start, to: index, .flow)
                } else {
                    builder.append(0x40, .punctuation)
                }
                continue
            }

            if byte == 0x23 { // '#' hex color or id selector
                if inValue, index + 1 < to, TokenScan.isHexDigit(bytes[index + 1]) {
                    let start = index
                    index += 1
                    while index < to && TokenScan.isHexDigit(bytes[index]) {
                        index += 1
                    }
                    builder.append(bytes: bytes, from: start, to: index, .string)
                    continue
                }
                builder.append(0x23, .punctuation)
                index += 1
                if index < to && TokenScan.isIdentifierStart(bytes[index]) {
                    let start = index
                    index = cssIdentifierEnd(bytes, from: index, end: to)
                    builder.append(bytes: bytes, from: start, to: index, .tag)
                }
                continue
            }

            if byte == 0x2E, index + 1 < to, TokenScan.isIdentifierStart(bytes[index + 1]) {
                builder.append(0x2E, .punctuation)
                index += 1
                let start = index
                index = cssIdentifierEnd(bytes, from: index, end: to)
                builder.append(bytes: bytes, from: start, to: index, .tag)
                continue
            }

            if byte == 0x24, index + 1 < to, TokenScan.isIdentifierStart(bytes[index + 1]) {
                let start = index
                index = cssIdentifierEnd(bytes, from: index + 1, end: to)
                builder.append(bytes: bytes, from: start, to: index, .constant)
                continue
            }

            if TokenScan.isDigit(byte)
                || (byte == 0x2E
                    && index + 1 < to
                    && TokenScan.isDigit(bytes[index + 1])) {
                let start = index
                index += 1
                while index < to {
                    let next = bytes[index]
                    if TokenScan.isDigit(next) || next == 0x2E {
                        index += 1
                    } else if TokenScan.isASCIIAlpha(next)
                        || next == 0x25
                        || next == 0x5F
                        || next == 0x2D {
                        index += 1
                    } else {
                        break
                    }
                }
                builder.append(bytes: bytes, from: start, to: index, .number)
                continue
            }

            if TokenScan.isIdentifierStart(byte)
                || (byte == 0x2D
                    && index + 1 < to
                    && (TokenScan.isIdentifierStart(bytes[index + 1])
                        || bytes[index + 1] == 0x2D)) {
                let start = index
                index = cssIdentifierEnd(bytes, from: index, end: to)
                let word = TokenScan.word(in: bytes, from: start, to: index)
                var lookahead = index
                while lookahead < to && TokenScan.isHorizontalWhitespace(bytes[lookahead]) {
                    lookahead += 1
                }
                let nextIsColon = lookahead < to && bytes[lookahead] == 0x3A
                let nextIsOpenBrace = lookahead < to && bytes[lookahead] == 0x7B
                let nextIsParen = lookahead < to && bytes[lookahead] == 0x28

                if nextIsColon,
                   state.cssBraceDepth > 0,
                   !cssColonStartsSelector(bytes, colonIndex: lookahead, end: to) {
                    builder.append(word, .symbol)
                    if index < lookahead {
                        builder.append(bytes: bytes, from: index, to: lookahead, .plain)
                    }
                    builder.append(0x3A, .punctuation)
                    index = lookahead + 1
                    inValue = true
                    continue
                }

                if nextIsParen {
                    builder.append(word, .method)
                } else if inValue {
                    builder.append(word, .plain)
                } else if state.cssBraceDepth > 0 && !nextIsOpenBrace && !nextIsColon {
                    builder.append(word, .plain)
                } else {
                    builder.append(word, .type)
                }
                continue
            }

            if TokenScan.isHorizontalWhitespace(byte) {
                let start = index
                while index < to && TokenScan.isHorizontalWhitespace(bytes[index]) {
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .plain)
                continue
            }

            switch byte {
            case 0x7B: // '{'
                builder.append(0x7B, .punctuation)
                index += 1
                state.cssBraceDepth += 1
                inValue = false
                continue
            case 0x7D: // '}'
                builder.append(0x7D, .punctuation)
                index += 1
                if state.cssBraceDepth > 0 { state.cssBraceDepth -= 1 }
                inValue = false
                continue
            case 0x3B: // ';'
                builder.append(0x3B, .punctuation)
                index += 1
                inValue = false
                continue
            case 0x3A: // ':'
                builder.append(0x3A, .punctuation)
                index += 1
                continue
            default:
                break
            }

            if byte == 0x3C { // stray '<' not starting a closing style tag
                builder.append(byte, .plain)
                index += 1
                continue
            }

            builder.append(byte, .punctuation)
            index += 1
        }

        return to
    }

    private static func cssIdentifierEnd(
        _ bytes: [UInt8],
        from start: Int,
        end: Int
    ) -> Int {
        var index = start
        while index < end
            && (TokenScan.isIdentifierPart(bytes[index]) || bytes[index] == 0x2D) {
            index += 1
        }
        return index
    }

    private static func isCSSLineCommentBoundary(_ byte: UInt8) -> Bool {
        TokenScan.isHorizontalWhitespace(byte)
            || byte == 0x3B
            || byte == 0x7B
            || byte == 0x7D
            || byte == 0x29
            || byte == 0x2C
    }

    private static func cssColonStartsSelector(
        _ bytes: [UInt8],
        colonIndex: Int,
        end: Int
    ) -> Bool {
        let after = colonIndex + 1
        guard after < end, TokenScan.isIdentifierStart(bytes[after]) else {
            return false
        }
        var cursor = cssIdentifierEnd(bytes, from: after, end: end)
        while cursor < end && TokenScan.isHorizontalWhitespace(bytes[cursor]) {
            cursor += 1
        }
        guard cursor < end else { return false }
        return bytes[cursor] == 0x7B || bytes[cursor] == 0x2C || bytes[cursor] == 0x3A
    }
}
