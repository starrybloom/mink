import Foundation

// MARK: - JSON / JSONC (#85)

extension SourceSyntaxTokenizer {
    static func tokenizeJSON(
        _ line: String,
        allowComments: Bool,
        blockCommentDepth: inout Int
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if allowComments, blockCommentDepth > 0 {
                let start = index
                while index < count {
                    if index + 1 < count,
                       bytes[index] == 0x2A,
                       bytes[index + 1] == 0x2F {
                        index += 2
                        blockCommentDepth = 0
                        break
                    }
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .comment)
                continue
            }

            let byte = bytes[index]

            if allowComments, byte == 0x2F, index + 1 < count {
                if bytes[index + 1] == 0x2F {
                    builder.append(bytes: bytes, from: index, to: count, .comment)
                    index = count
                    break
                }
                if bytes[index + 1] == 0x2A {
                    blockCommentDepth = 1
                    let start = index
                    index += 2
                    while index < count, blockCommentDepth > 0 {
                        if index + 1 < count,
                           bytes[index] == 0x2A,
                           bytes[index + 1] == 0x2F {
                            index += 2
                            blockCommentDepth = 0
                            break
                        }
                        index += 1
                    }
                    builder.append(bytes: bytes, from: start, to: index, .comment)
                    continue
                }
            }

            if byte == 0x22 {
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes, from: index, end: count, quote: 0x22, escapes: true
                )
                index = consumed.end
                var lookahead = index
                while lookahead < count,
                      TokenScan.isHorizontalWhitespace(bytes[lookahead]) {
                    lookahead += 1
                }
                let isKey = lookahead < count && bytes[lookahead] == 0x3A
                builder.append(
                    bytes: bytes,
                    from: start,
                    to: index,
                    isKey ? .symbol : .string
                )
                continue
            }

            if TokenScan.isDigit(byte)
                || (byte == 0x2D && index + 1 < count && TokenScan.isDigit(bytes[index + 1])) {
                let start = index
                index += 1
                while index < count {
                    let next = bytes[index]
                    if TokenScan.isDigit(next)
                        || next == 0x2E
                        || next == 0x65
                        || next == 0x45
                        || next == 0x2B
                        || next == 0x2D {
                        index += 1
                    } else {
                        break
                    }
                }
                builder.append(bytes: bytes, from: start, to: index, .number)
                continue
            }

            if TokenScan.isIdentifierStart(byte) {
                let start = index
                let end = TokenScan.identifierEnd(bytes, from: start, end: count)
                index = end
                let word = TokenScan.word(in: bytes, from: start, to: end)
                if word == "true" || word == "false" || word == "null" {
                    builder.append(word, .keyword)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if next == 0x22
                    || TokenScan.isDigit(next)
                    || TokenScan.isIdentifierStart(next)
                    || (allowComments && next == 0x2F)
                    || (next == 0x2D
                        && index + 1 < count
                        && TokenScan.isDigit(bytes[index + 1])) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }
}

// MARK: - YAML (#85)

extension SourceSyntaxTokenizer {
    static func tokenizeYAML(_ line: String) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        // Leading whitespace
        while index < count && TokenScan.isHorizontalWhitespace(bytes[index]) {
            index += 1
        }
        if index > 0 {
            builder.append(bytes: bytes, from: 0, to: index, .plain)
        }
        guard index < count else { return builder.tokens }

        if bytes[index] == 0x23 {
            builder.append(bytes: bytes, from: index, to: count, .comment)
            return builder.tokens
        }

        // Document markers (`---` / `...`) on their own.
        if TokenScan.matches(bytes, at: index, end: count, "---")
            || TokenScan.matches(bytes, at: index, end: count, "...") {
            let after = index + 3
            if after == count
                || TokenScan.isHorizontalWhitespace(bytes[after])
                || bytes[after] == 0x23 {
                builder.append(bytes: bytes, from: index, to: after, .punctuation)
                index = after
            }
        }

        // Optional list dash prefix ("- ")
        if index + 1 < count,
           bytes[index] == 0x2D,
           TokenScan.isHorizontalWhitespace(bytes[index + 1]) {
            builder.append(bytes: bytes, from: index, to: index + 2, .plain)
            index += 2
        }

        // Mapping key before ':'
        if index < count, bytes[index] != 0x22, bytes[index] != 0x27 {
            var probe = index
            var colonIndex: Int?
            while probe < count {
                if bytes[probe] == 0x23
                    && (probe == index || TokenScan.isHorizontalWhitespace(bytes[probe - 1])) {
                    break
                }
                if bytes[probe] == 0x3A
                    && (probe + 1 == count || TokenScan.isHorizontalWhitespace(bytes[probe + 1])) {
                    colonIndex = probe
                    break
                }
                probe += 1
            }
            if let colon = colonIndex, colon > index {
                var keyEnd = colon
                while keyEnd > index && TokenScan.isHorizontalWhitespace(bytes[keyEnd - 1]) {
                    keyEnd -= 1
                }
                builder.append(bytes: bytes, from: index, to: keyEnd, .symbol)
                if keyEnd < colon {
                    builder.append(bytes: bytes, from: keyEnd, to: colon, .plain)
                }
                builder.append(0x3A, .plain)
                index = colon + 1
            }
        } else if index < count, bytes[index] == 0x22 || bytes[index] == 0x27 {
            // Quoted mapping key (`"key": value`).
            let quote = bytes[index]
            let consumed = TokenScan.stringEnd(
                bytes,
                from: index,
                end: count,
                quote: quote,
                escapes: quote == 0x22,
                doubledQuoteEscape: quote == 0x27
            )
            var lookahead = consumed.end
            while lookahead < count && TokenScan.isHorizontalWhitespace(bytes[lookahead]) {
                lookahead += 1
            }
            if consumed.closed, lookahead < count, bytes[lookahead] == 0x3A {
                builder.append(bytes: bytes, from: index, to: consumed.end, .symbol)
                if consumed.end < lookahead {
                    builder.append(bytes: bytes, from: consumed.end, to: lookahead, .plain)
                }
                builder.append(0x3A, .plain)
                index = lookahead + 1
            }
        }

        // Remainder: values, anchors, strings, numbers, inline comments.
        while index < count {
            let byte = bytes[index]

            if byte == 0x23
                && (index == 0 || TokenScan.isHorizontalWhitespace(bytes[index - 1])) {
                builder.append(bytes: bytes, from: index, to: count, .comment)
                break
            }

            if byte == 0x22 || byte == 0x27 {
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: count,
                    quote: byte,
                    escapes: byte == 0x22,
                    doubledQuoteEscape: byte == 0x27
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                continue
            }

            if byte == 0x26 || byte == 0x2A {
                // Anchor (&name) or alias (*name).
                var end = index + 1
                while end < count
                    && (TokenScan.isIdentifierPart(bytes[end])
                        || bytes[end] == 0x2D) {
                    end += 1
                }
                if end > index + 1 {
                    builder.append(bytes: bytes, from: index, to: end, .constant)
                    index = end
                    continue
                }
            }

            if TokenScan.isDigit(byte)
                || ((byte == 0x2D || byte == 0x2B)
                    && index + 1 < count
                    && TokenScan.isDigit(bytes[index + 1])) {
                let start = index
                index += 1
                while index < count
                    && (TokenScan.isDigit(bytes[index])
                        || bytes[index] == 0x2E
                        || bytes[index] == 0x5F) {
                    index += 1
                }
                let boundary = index == count
                    || TokenScan.isHorizontalWhitespace(bytes[index])
                    || bytes[index] == 0x2C
                    || bytes[index] == 0x5D
                    || bytes[index] == 0x7D
                    || bytes[index] == 0x23
                if boundary {
                    builder.append(bytes: bytes, from: start, to: index, .number)
                } else {
                    builder.append(bytes: bytes, from: start, to: index, .plain)
                }
                continue
            }

            if TokenScan.isIdentifierStart(byte) {
                let start = index
                let end = TokenScan.identifierEnd(bytes, from: start, end: count)
                index = end
                let word = TokenScan.word(in: bytes, from: start, to: end)
                let lower = word.lowercased()
                if lower == "true" || lower == "false" || lower == "null"
                    || lower == "yes" || lower == "no"
                    || lower == "on" || lower == "off" {
                    builder.append(word, .keyword)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            // Plain punctuation/whitespace run.
            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if next == 0x22 || next == 0x27 || next == 0x26 || next == 0x2A
                    || TokenScan.isIdentifierStart(next)
                    || TokenScan.isDigit(next)
                    || (next == 0x23
                        && TokenScan.isHorizontalWhitespace(bytes[index - 1]))
                    || ((next == 0x2D || next == 0x2B)
                        && index + 1 < count
                        && TokenScan.isDigit(bytes[index + 1])) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }
}

// MARK: - TOML (#85)

extension SourceSyntaxTokenizer {
    static func tokenizeTOML(
        _ line: String,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        if state.inBlockString {
            consumeTOMLBlockStringContinuation(
                bytes,
                count: count,
                index: &index,
                state: &state,
                builder: &builder
            )
        }

        // Leading whitespace
        let leadingStart = index
        while index < count && TokenScan.isHorizontalWhitespace(bytes[index]) {
            index += 1
        }
        if index > leadingStart {
            builder.append(bytes: bytes, from: leadingStart, to: index, .plain)
        }
        guard index < count else { return builder.tokens }

        if bytes[index] == 0x23 {
            builder.append(bytes: bytes, from: index, to: count, .comment)
            return builder.tokens
        }

        // `[table]` / `[[array]]` headers.
        if bytes[index] == 0x5B {
            let start = index
            if index + 1 < count, bytes[index + 1] == 0x5B {
                var scan = index + 2
                while scan + 1 < count {
                    if bytes[scan] == 0x5D && bytes[scan + 1] == 0x5D { break }
                    scan += 1
                }
                index = scan + 1 < count ? scan + 2 : count
            } else {
                var scan = index + 1
                while scan < count && bytes[scan] != 0x5D {
                    scan += 1
                }
                index = scan < count ? scan + 1 : count
            }
            builder.append(bytes: bytes, from: start, to: index, .type)
            consumeTOMLRemainder(
                bytes,
                count: count,
                index: &index,
                state: &state,
                builder: &builder
            )
            return builder.tokens
        }

        // Key before '='.
        if let equals = tomlEqualsIndex(bytes, from: index, end: count) {
            var keyEnd = equals
            while keyEnd > index && TokenScan.isHorizontalWhitespace(bytes[keyEnd - 1]) {
                keyEnd -= 1
            }
            if keyEnd > index {
                builder.append(bytes: bytes, from: index, to: keyEnd, .symbol)
                if keyEnd < equals {
                    builder.append(bytes: bytes, from: keyEnd, to: equals, .plain)
                }
            }
            builder.append(0x3D, .punctuation)
            index = equals + 1
        }

        consumeTOMLRemainder(
            bytes,
            count: count,
            index: &index,
            state: &state,
            builder: &builder
        )
        return builder.tokens
    }

    private static func tomlEqualsIndex(
        _ bytes: [UInt8],
        from start: Int,
        end: Int
    ) -> Int? {
        var index = start
        while index < end {
            let byte = bytes[index]
            if byte == 0x23 { return nil }
            if byte == 0x22 || byte == 0x27 {
                if index + 2 < end,
                   bytes[index + 1] == byte,
                   bytes[index + 2] == byte {
                    var scan = index + 3
                    var closed = false
                    while scan < end {
                        if bytes[scan] == byte,
                           scan + 2 < end,
                           bytes[scan + 1] == byte,
                           bytes[scan + 2] == byte {
                            scan += 3
                            closed = true
                            break
                        }
                        scan += 1
                    }
                    guard closed else { return nil }
                    index = scan
                    continue
                }
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: end,
                    quote: byte,
                    escapes: byte == 0x22
                )
                guard consumed.closed else { return nil }
                index = consumed.end
                continue
            }
            if byte == 0x3D {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func consumeTOMLBlockStringContinuation(
        _ bytes: [UInt8],
        count: Int,
        index: inout Int,
        state: inout TokenizerState,
        builder: inout TokenBuilder
    ) {
        let quote = state.blockStringQuote == 0 ? 0x22 : state.blockStringQuote
        let start = index
        var scan = index
        var closed = false
        while scan < count {
            if quote == 0x22, bytes[scan] == 0x5C, scan + 1 < count {
                scan += 2
                continue
            }
            if bytes[scan] == quote,
               scan + 2 < count,
               bytes[scan + 1] == quote,
               bytes[scan + 2] == quote {
                scan += 3
                closed = true
                break
            }
            scan += 1
        }
        index = scan
        builder.append(bytes: bytes, from: start, to: index, .string)
        if closed {
            state.inBlockString = false
            state.blockStringQuote = 0
        }
    }

    private static func consumeTOMLRemainder(
        _ bytes: [UInt8],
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

            if byte == 0x23 {
                builder.append(bytes: bytes, from: index, to: count, .comment)
                index = count
                break
            }

            if byte == 0x22 || byte == 0x27 {
                let isTriple = index + 2 < count
                    && bytes[index + 1] == byte
                    && bytes[index + 2] == byte
                if isTriple {
                    let start = index
                    var scan = index + 3
                    var closed = false
                    while scan < count {
                        if byte == 0x22, bytes[scan] == 0x5C, scan + 1 < count {
                            scan += 2
                            continue
                        }
                        if bytes[scan] == byte,
                           scan + 2 < count,
                           bytes[scan + 1] == byte,
                           bytes[scan + 2] == byte {
                            scan += 3
                            closed = true
                            break
                        }
                        scan += 1
                    }
                    index = scan
                    builder.append(bytes: bytes, from: start, to: index, .string)
                    if !closed {
                        state.inBlockString = true
                        state.blockStringQuote = byte
                        break
                    }
                    continue
                }
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: count,
                    quote: byte,
                    escapes: byte == 0x22
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                continue
            }

            if TokenScan.isDigit(byte)
                || ((byte == 0x2B || byte == 0x2D)
                    && index + 1 < count
                    && TokenScan.isDigit(bytes[index + 1])) {
                let start = index
                index += 1
                while index < count {
                    let next = bytes[index]
                    if TokenScan.isIdentifierPart(next)
                        || next == 0x2D
                        || next == 0x2B
                        || next == 0x3A
                        || next == 0x2E {
                        index += 1
                    } else {
                        break
                    }
                }
                builder.append(bytes: bytes, from: start, to: index, .number)
                continue
            }

            if TokenScan.isIdentifierStart(byte) {
                let start = index
                let end = TokenScan.identifierEnd(bytes, from: start, end: count)
                index = end
                let word = TokenScan.word(in: bytes, from: start, to: end)
                var lookahead = end
                while lookahead < count && TokenScan.isHorizontalWhitespace(bytes[lookahead]) {
                    lookahead += 1
                }
                if lookahead < count && bytes[lookahead] == 0x3D {
                    // Inline-table key such as `{ version = "1" }`.
                    builder.append(word, .symbol)
                } else if word == "true" || word == "false" {
                    builder.append(word, .keyword)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            if byte == 0x3D || byte == 0x2C || byte == 0x7B || byte == 0x7D
                || byte == 0x5B || byte == 0x5D {
                builder.append(byte, .punctuation)
                index += 1
                continue
            }

            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if TokenScan.isHorizontalWhitespace(next)
                    || next == 0x23
                    || next == 0x22
                    || next == 0x27
                    || TokenScan.isIdentifierStart(next)
                    || TokenScan.isDigit(next)
                    || next == 0x3D || next == 0x2C || next == 0x7B || next == 0x7D
                    || next == 0x5B || next == 0x5D {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }
    }
}
