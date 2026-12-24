import Foundation

// MARK: - JavaScript / TypeScript / JSX / TSX (#86)

private let scriptFlowKeywords: Set<String> = [
    "await", "break", "case", "catch", "continue", "default", "do",
    "else", "finally", "for", "if", "return", "switch", "throw", "try",
    "while", "yield",
]

private let scriptKeywords: Set<String> = [
    "abstract", "any", "as", "async", "bigint", "boolean", "class", "const",
    "constructor", "debugger", "declare", "delete", "enum", "export",
    "extends", "false", "from", "function", "get", "implements", "import",
    "in", "infer", "instanceof", "interface", "is", "keyof", "let", "module",
    "namespace", "never", "new", "null", "number", "object", "of",
    "override", "private", "protected", "public", "readonly", "require",
    "satisfies", "set", "static", "string", "super", "symbol", "this",
    "true", "type", "typeof", "undefined", "unknown", "var", "void", "with",
]

private let jsxContextKeywords: Set<String> = [
    "return", "case", "default", "yield", "await", "throw", "else", "do",
    "in", "of", "typeof", "void", "new", "delete", "export",
]

extension SourceSyntaxTokenizer {
    static func tokenizeScript(
        _ line: String,
        language: Language,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let isTypeScript: Bool
        let isJSX: Bool
        switch language {
        case .typescript:
            isTypeScript = true
            isJSX = false
        case .tsx:
            isTypeScript = true
            isJSX = true
        case .javascript:
            isTypeScript = false
            isJSX = false
        case .jsx:
            isTypeScript = false
            isJSX = true
        default:
            isTypeScript = false
            isJSX = false
        }
        if !isJSX {
            // Switching from JSX/TSX to JS/TS must never leak markup state.
            state.jsxDepth = 0
            state.inJSXTag = false
            state.inJSXClosingTag = false
            state.jsxExpressionDepth = 0
        }
        let bytes = Array(line.utf8)
        var builder = TokenBuilder()
        _ = tokenizeScriptRange(
            bytes: bytes,
            from: 0,
            to: bytes.count,
            isTypeScript: isTypeScript,
            isJSX: isJSX,
            state: &state,
            builder: &builder,
            stopAtClosingScript: false
        )
        return builder.tokens
    }

    /// Tokenizes embedded `<script>` content. Returns the index of a top-level
    /// `</script` closing tag, or `to` when the range was fully consumed.
    static func tokenizeScriptFragment(
        bytes: [UInt8],
        from: Int,
        to: Int,
        state: inout TokenizerState,
        builder: inout TokenBuilder
    ) -> Int {
        tokenizeScriptRange(
            bytes: bytes,
            from: from,
            to: to,
            isTypeScript: false,
            isJSX: false,
            state: &state,
            builder: &builder,
            stopAtClosingScript: true
        )
    }

    private static func tokenizeScriptRange(
        bytes: [UInt8],
        from: Int,
        to: Int,
        isTypeScript: Bool,
        isJSX: Bool,
        state: inout TokenizerState,
        builder: inout TokenBuilder,
        stopAtClosingScript: Bool
    ) -> Int {
        var index = from

        while index < to {
            // Cross-line block comments take priority in every mode.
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

            // Continuation of a multiline template literal.
            if state.inTemplateString {
                let start = index
                var closed = false
                while index < to {
                    if bytes[index] == 0x5C, index + 1 < to {
                        index += 2
                        continue
                    }
                    if bytes[index] == 0x60 {
                        index += 1
                        closed = true
                        break
                    }
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .string)
                if closed { state.inTemplateString = false }
                continue
            }

            if stopAtClosingScript,
               bytes[index] == 0x3C,
               matchesClosingTag(bytes, at: index, end: to, "script") {
                return index
            }

            let byte = bytes[index]

            if isJSX {
                if state.inJSXTag, state.jsxExpressionDepth == 0 {
                    consumeJSXTagAttributes(
                        bytes: bytes,
                        count: to,
                        index: &index,
                        state: &state,
                        builder: &builder
                    )
                    continue
                }
                if state.jsxExpressionDepth > 0 {
                    if byte == 0x7B {
                        state.jsxExpressionDepth += 1
                        builder.append(0x7B, .punctuation)
                        index += 1
                        continue
                    }
                    if byte == 0x7D {
                        state.jsxExpressionDepth -= 1
                        builder.append(0x7D, .punctuation)
                        index += 1
                        continue
                    }
                }
                if state.jsxDepth > 0, state.jsxExpressionDepth == 0 {
                    consumeJSXChildren(
                        bytes: bytes,
                        count: to,
                        index: &index,
                        state: &state,
                        builder: &builder
                    )
                    continue
                }
            }

            // Line comment
            if byte == 0x2F, index + 1 < to, bytes[index + 1] == 0x2F {
                builder.append(bytes: bytes, from: index, to: to, .comment)
                index = to
                break
            }

            // Block comment
            if byte == 0x2F, index + 1 < to, bytes[index + 1] == 0x2A {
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

            // Quoted strings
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

            // Template literal
            if byte == 0x60 {
                let start = index
                index += 1
                var closed = false
                while index < to {
                    if bytes[index] == 0x5C, index + 1 < to {
                        index += 2
                        continue
                    }
                    if bytes[index] == 0x60 {
                        index += 1
                        closed = true
                        break
                    }
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .string)
                if !closed { state.inTemplateString = true }
                continue
            }

            // JSX tag start in code mode
            if isJSX,
               state.jsxDepth == 0,
               state.jsxExpressionDepth == 0,
               byte == 0x3C,
               looksLikeJSXTagStart(bytes, at: index, end: to) {
                consumeJSXTagStart(
                    bytes: bytes,
                    count: to,
                    index: &index,
                    state: &state,
                    builder: &builder
                )
                continue
            }

            // Numbers
            if TokenScan.isDigit(byte)
                || (byte == 0x2E
                    && index + 1 < to
                    && TokenScan.isDigit(bytes[index + 1])) {
                let start = index
                index += 1
                if byte == 0x30,
                   index < to,
                   bytes[index] == 0x78 || bytes[index] == 0x58
                    || bytes[index] == 0x62 || bytes[index] == 0x42
                    || bytes[index] == 0x6F || bytes[index] == 0x4F {
                    index += 1
                    while index < to && (TokenScan.isHexDigit(bytes[index]) || bytes[index] == 0x5F) {
                        index += 1
                    }
                } else {
                    while index < to && (TokenScan.isDigit(bytes[index]) || bytes[index] == 0x5F) {
                        index += 1
                    }
                    if index + 1 < to,
                       bytes[index] == 0x2E,
                       TokenScan.isDigit(bytes[index + 1]) {
                        index += 1
                        while index < to && (TokenScan.isDigit(bytes[index]) || bytes[index] == 0x5F) {
                            index += 1
                        }
                    }
                    if index < to, bytes[index] == 0x65 || bytes[index] == 0x45 {
                        var probe = index + 1
                        if probe < to, bytes[probe] == 0x2B || bytes[probe] == 0x2D {
                            probe += 1
                        }
                        if probe < to, TokenScan.isDigit(bytes[probe]) {
                            index = probe + 1
                            while index < to && (TokenScan.isDigit(bytes[index]) || bytes[index] == 0x5F) {
                                index += 1
                            }
                        }
                    }
                    while index < to && TokenScan.isIdentifierPart(bytes[index]) {
                        index += 1
                    }
                }
                builder.append(bytes: bytes, from: start, to: index, .number)
                continue
            }

            // Identifiers, keywords, types and method names
            if TokenScan.isIdentifierStart(byte) {
                let start = index
                let end = TokenScan.identifierEnd(bytes, from: start, end: to)
                index = end
                let word = TokenScan.word(in: bytes, from: start, to: end)
                let nextByte: UInt8? = index < to ? bytes[index] : nil

                if scriptFlowKeywords.contains(word) {
                    builder.append(word, .flow)
                } else if scriptKeywords.contains(word) {
                    builder.append(word, .keyword)
                } else if nextByte == 0x28 {
                    builder.append(word, .method)
                } else if isTypeScript && TokenScan.isPascalCase(word) {
                    builder.append(word, .type)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            if byte == 0x3C {
                builder.append(0x3C, .plain)
                index += 1
                continue
            }

            // Plain punctuation run
            let start = index
            index += 1
            while index < to {
                let next = bytes[index]
                if TokenScan.isHorizontalWhitespace(next)
                    || TokenScan.isDigit(next)
                    || TokenScan.isIdentifierStart(next)
                    || next == 0x22 || next == 0x27 || next == 0x60
                    || next == 0x3C
                    || (next == 0x2F && index + 1 < to
                        && (bytes[index + 1] == 0x2F || bytes[index + 1] == 0x2A))
                    || (isJSX && state.jsxExpressionDepth > 0
                        && (next == 0x7B || next == 0x7D)) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return to
    }

    // MARK: - JSX parsing

    private static func isJSXNameStart(_ byte: UInt8) -> Bool {
        TokenScan.isIdentifierStart(byte)
    }

    private static func isJSXNamePart(_ byte: UInt8) -> Bool {
        TokenScan.isIdentifierPart(byte) || byte == 0x2D || byte == 0x2E || byte == 0x3A
    }

    private static func looksLikeJSXTagStart(
        _ bytes: [UInt8],
        at index: Int,
        end: Int
    ) -> Bool {
        guard index + 1 < end else { return false }
        let next = bytes[index + 1]
        let validStart: Bool
        if next == 0x3E {
            validStart = true
        } else if next == 0x2F {
            validStart = index + 2 < end
                && (isJSXNameStart(bytes[index + 2]) || bytes[index + 2] == 0x3E)
        } else {
            validStart = isJSXNameStart(next)
        }
        guard validStart else { return false }

        var cursor = index - 1
        while cursor >= 0 && TokenScan.isHorizontalWhitespace(bytes[cursor]) {
            cursor -= 1
        }
        if cursor < 0 { return true }
        let previous = bytes[cursor]
        if TokenScan.isIdentifierPart(previous) {
            var wordStart = cursor
            while wordStart > 0 && TokenScan.isIdentifierPart(bytes[wordStart - 1]) {
                wordStart -= 1
            }
            let word = String(decoding: bytes[wordStart...cursor], as: UTF8.self)
            return jsxContextKeywords.contains(word)
        }
        if previous == 0x3E {
            return cursor > 0 && bytes[cursor - 1] == 0x3D // '=>'
        }
        if previous == 0x29
            || previous == 0x5D
            || previous == 0x22
            || previous == 0x27
            || previous == 0x60
            || previous == 0x2E
            || previous == 0x2F
            || TokenScan.isDigit(previous) {
            return false
        }
        return true
    }

    private static func consumeJSXTagStart(
        bytes: [UInt8],
        count: Int,
        index: inout Int,
        state: inout TokenizerState,
        builder: inout TokenBuilder
    ) {
        builder.append(0x3C, .punctuation)
        index += 1
        var closing = false
        if index < count, bytes[index] == 0x2F {
            builder.append(0x2F, .punctuation)
            index += 1
            closing = true
        }
        if index < count, isJSXNameStart(bytes[index]) {
            let start = index
            index += 1
            while index < count && isJSXNamePart(bytes[index]) {
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .tag)
        }
        state.inJSXTag = true
        state.inJSXClosingTag = closing
        consumeJSXTagAttributes(
            bytes: bytes,
            count: count,
            index: &index,
            state: &state,
            builder: &builder
        )
    }

    private static func consumeJSXTagAttributes(
        bytes: [UInt8],
        count: Int,
        index: inout Int,
        state: inout TokenizerState,
        builder: inout TokenBuilder
    ) {
        while index < count {
            let byte = bytes[index]

            if TokenScan.isHorizontalWhitespace(byte) {
                let start = index
                while index < count && TokenScan.isHorizontalWhitespace(bytes[index]) {
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .plain)
                continue
            }

            if byte == 0x3E {
                builder.append(0x3E, .punctuation)
                index += 1
                if state.inJSXClosingTag {
                    if state.jsxDepth > 0 { state.jsxDepth -= 1 }
                } else {
                    state.jsxDepth += 1
                }
                state.inJSXTag = false
                state.inJSXClosingTag = false
                return
            }

            if byte == 0x2F, index + 1 < count, bytes[index + 1] == 0x3E {
                builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                index += 2
                state.inJSXTag = false
                state.inJSXClosingTag = false
                return
            }

            if byte == 0x22 || byte == 0x27 {
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: count,
                    quote: byte,
                    escapes: true
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                continue
            }

            if byte == 0x3D {
                builder.append(0x3D, .punctuation)
                index += 1
                continue
            }

            if byte == 0x7B {
                builder.append(0x7B, .punctuation)
                index += 1
                state.jsxExpressionDepth = 1
                return
            }

            if TokenScan.isIdentifierStart(byte) || byte == 0x2D || byte == 0x3A {
                let start = index
                index += 1
                while index < count && isJSXNamePart(bytes[index]) {
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .attribute)
                continue
            }

            builder.append(byte, .punctuation)
            index += 1
        }
    }

    private static func consumeJSXChildren(
        bytes: [UInt8],
        count: Int,
        index: inout Int,
        state: inout TokenizerState,
        builder: inout TokenBuilder
    ) {
        while index < count {
            let byte = bytes[index]
            if byte == 0x3C {
                if index + 1 < count,
                   bytes[index + 1] == 0x2F
                    || bytes[index + 1] == 0x3E
                    || isJSXNameStart(bytes[index + 1]) {
                    consumeJSXTagStart(
                        bytes: bytes,
                        count: count,
                        index: &index,
                        state: &state,
                        builder: &builder
                    )
                    return
                }
                builder.append(0x3C, .plain)
                index += 1
                continue
            }
            if byte == 0x7B {
                builder.append(0x7B, .punctuation)
                index += 1
                state.jsxExpressionDepth = 1
                return
            }
            let start = index
            index += 1
            while index < count && bytes[index] != 0x3C && bytes[index] != 0x7B {
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }
    }
}
