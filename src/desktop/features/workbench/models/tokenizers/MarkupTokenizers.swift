import Foundation

enum MarkupTagTerminator {
    case angle
    case questionAngle
}

enum MarkupTagCloseKind {
    case none
    case angle
    case selfClosing
    case questionAngle
}

private let razorDirectives: Set<String> = [
    "addtaghelper", "attribute", "await", "case", "catch", "code", "default",
    "do", "else", "finally", "for", "foreach", "functions", "if",
    "implements", "inherits", "inject", "layout", "lock", "model",
    "namespace", "page", "removetaghelper", "section", "switch",
    "taghelperprefix", "try", "typeparam", "using", "while",
]

// MARK: - XML / MSBuild (#84)

extension SourceSyntaxTokenizer {
    static func tokenizeXML(
        _ line: String,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if state.inXMLComment {
                let start = index
                var closed = false
                while index < count {
                    if index + 2 < count,
                       bytes[index] == 0x2D,
                       bytes[index + 1] == 0x2D,
                       bytes[index + 2] == 0x3E {
                        index += 3
                        state.inXMLComment = false
                        closed = true
                        break
                    }
                    index += 1
                }
                _ = closed
                builder.append(bytes: bytes, from: start, to: index, .comment)
                continue
            }

            if state.inCDATA {
                let start = index
                var closed = false
                while index < count {
                    if index + 2 < count,
                       bytes[index] == 0x5D,
                       bytes[index + 1] == 0x5D,
                       bytes[index + 2] == 0x3E {
                        builder.append(bytes: bytes, from: start, to: index, .string)
                        builder.append(bytes: bytes, from: index, to: index + 3, .punctuation)
                        index += 3
                        state.inCDATA = false
                        closed = true
                        break
                    }
                    index += 1
                }
                if !closed {
                    builder.append(bytes: bytes, from: start, to: index, .string)
                }
                continue
            }

            if bytes[index] == 0x3C {
                // Comment
                if TokenScan.matches(bytes, at: index, end: count, "<!--") {
                    let start = index
                    index += 4
                    var closed = false
                    while index < count {
                        if index + 2 < count,
                           bytes[index] == 0x2D,
                           bytes[index + 1] == 0x2D,
                           bytes[index + 2] == 0x3E {
                            index += 3
                            closed = true
                            break
                        }
                        index += 1
                    }
                    if !closed { state.inXMLComment = true }
                    builder.append(bytes: bytes, from: start, to: index, .comment)
                    continue
                }
                // CDATA
                if TokenScan.matches(bytes, at: index, end: count, "<![CDATA[") {
                    builder.append(bytes: bytes, from: index, to: index + 9, .punctuation)
                    index += 9
                    let contentStart = index
                    var closed = false
                    while index < count {
                        if index + 2 < count,
                           bytes[index] == 0x5D,
                           bytes[index + 1] == 0x5D,
                           bytes[index + 2] == 0x3E {
                            builder.append(bytes: bytes, from: contentStart, to: index, .string)
                            builder.append(bytes: bytes, from: index, to: index + 3, .punctuation)
                            index += 3
                            closed = true
                            break
                        }
                        index += 1
                    }
                    if !closed {
                        builder.append(bytes: bytes, from: contentStart, to: index, .string)
                        state.inCDATA = true
                    }
                    continue
                }
                // Processing instruction
                if TokenScan.matches(bytes, at: index, end: count, "<?") {
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    _ = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .questionAngle,
                        razorExpressions: false
                    )
                    continue
                }
                // Declaration (e.g. DOCTYPE)
                if TokenScan.matches(bytes, at: index, end: count, "<!") {
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    _ = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .angle,
                        razorExpressions: false
                    )
                    continue
                }
                // Closing or opening tag
                if index + 1 < count,
                   bytes[index + 1] == 0x2F || isMarkupNameStart(bytes[index + 1]) {
                    builder.append(bytes: bytes, from: index, to: index + 1, .punctuation)
                    index += 1
                    if index < count && bytes[index] == 0x2F {
                        builder.append(bytes: bytes, from: index, to: index + 1, .punctuation)
                        index += 1
                    }
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    _ = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .angle,
                        razorExpressions: false
                    )
                    continue
                }
                // Stray '<' falls through to the plain text run.
            }

            let start = index
            index += 1
            while index < count {
                if bytes[index] == 0x3C,
                   index + 1 < count,
                   bytes[index + 1] == 0x2F
                    || bytes[index + 1] == 0x21
                    || bytes[index + 1] == 0x3F
                    || isMarkupNameStart(bytes[index + 1]) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }
}

// MARK: - Razor (#84)

extension SourceSyntaxTokenizer {
    static func tokenizeRazor(
        _ line: String,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if state.inRazorComment {
                let start = index
                while index < count {
                    if index + 1 < count,
                       bytes[index] == 0x2A,
                       bytes[index + 1] == 0x40 {
                        index += 2
                        state.inRazorComment = false
                        break
                    }
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .comment)
                continue
            }

            if state.inXMLComment {
                let start = index
                while index < count {
                    if index + 2 < count,
                       bytes[index] == 0x2D,
                       bytes[index + 1] == 0x2D,
                       bytes[index + 2] == 0x3E {
                        index += 3
                        state.inXMLComment = false
                        break
                    }
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .comment)
                continue
            }

            let byte = bytes[index]

            if byte == 0x40 { // '@'
                if TokenScan.matches(bytes, at: index, end: count, "@*") {
                    let start = index
                    state.inRazorComment = true
                    index += 2
                    while index < count {
                        if index + 1 < count,
                           bytes[index] == 0x2A,
                           bytes[index + 1] == 0x40 {
                            index += 2
                            state.inRazorComment = false
                            break
                        }
                        index += 1
                    }
                    builder.append(bytes: bytes, from: start, to: index, .comment)
                    continue
                }
                if index + 1 < count, bytes[index + 1] == 0x28 { // @(
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    consumeRazorExpression(bytes, count: count, index: &index, builder: &builder)
                    continue
                }
                if index + 1 < count, TokenScan.isIdentifierStart(bytes[index + 1]) {
                    let start = index
                    var end = index + 2
                    while end < count && TokenScan.isIdentifierPart(bytes[end]) {
                        end += 1
                    }
                    let word = String(decoding: bytes[(start + 1)..<end], as: UTF8.self).lowercased()
                    if razorDirectives.contains(word) {
                        builder.append(bytes: bytes, from: start, to: end, .flow)
                    } else {
                        builder.append(bytes: bytes, from: start, to: end, .symbol)
                    }
                    index = end
                    continue
                }
                builder.append(0x40, .punctuation)
                index += 1
                continue
            }

            if byte == 0x3C { // '<'
                if TokenScan.matches(bytes, at: index, end: count, "<!--") {
                    let start = index
                    index += 4
                    var closed = false
                    while index < count {
                        if index + 2 < count,
                           bytes[index] == 0x2D,
                           bytes[index + 1] == 0x2D,
                           bytes[index + 2] == 0x3E {
                            index += 3
                            closed = true
                            break
                        }
                        index += 1
                    }
                    if !closed { state.inXMLComment = true }
                    builder.append(bytes: bytes, from: start, to: index, .comment)
                    continue
                }
                if TokenScan.matches(bytes, at: index, end: count, "<![CDATA[") {
                    builder.append(bytes: bytes, from: index, to: index + 9, .punctuation)
                    index += 9
                    let contentStart = index
                    var closed = false
                    while index < count {
                        if index + 2 < count,
                           bytes[index] == 0x5D,
                           bytes[index + 1] == 0x5D,
                           bytes[index + 2] == 0x3E {
                            builder.append(bytes: bytes, from: contentStart, to: index, .string)
                            builder.append(bytes: bytes, from: index, to: index + 3, .punctuation)
                            index += 3
                            closed = true
                            break
                        }
                        index += 1
                    }
                    if !closed {
                        builder.append(bytes: bytes, from: contentStart, to: index, .string)
                        state.inCDATA = true
                    }
                    continue
                }
                if TokenScan.matches(bytes, at: index, end: count, "<?") {
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    _ = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .questionAngle,
                        razorExpressions: true
                    )
                    continue
                }
                if TokenScan.matches(bytes, at: index, end: count, "<!") {
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    _ = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .angle,
                        razorExpressions: true
                    )
                    continue
                }
                if index + 1 < count,
                   bytes[index + 1] == 0x2F || isMarkupNameStart(bytes[index + 1]) {
                    builder.append(bytes: bytes, from: index, to: index + 1, .punctuation)
                    index += 1
                    if index < count && bytes[index] == 0x2F {
                        builder.append(bytes: bytes, from: index, to: index + 1, .punctuation)
                        index += 1
                    }
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    _ = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .angle,
                        razorExpressions: true
                    )
                    continue
                }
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

            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if next == 0x40 || next == 0x3C || next == 0x22 || next == 0x27 {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }

    private static func consumeRazorExpression(
        _ bytes: [UInt8],
        count: Int,
        index: inout Int,
        builder: inout TokenBuilder
    ) {
        var parenDepth = 1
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
            if TokenScan.isIdentifierStart(byte) {
                let start = index
                let end = TokenScan.identifierEnd(bytes, from: start, end: count)
                index = end
                let word = TokenScan.word(in: bytes, from: start, to: end)
                if word == "true" || word == "false" || word == "null" {
                    builder.append(word, .keyword)
                } else {
                    builder.append(word, .symbol)
                }
                continue
            }
            if TokenScan.isDigit(byte) {
                let start = index
                index += 1
                while index < count && (TokenScan.isDigit(bytes[index]) || bytes[index] == 0x2E) {
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .number)
                continue
            }
            if byte == 0x28 {
                parenDepth += 1
                builder.append(0x28, .punctuation)
                index += 1
                continue
            }
            if byte == 0x29 {
                parenDepth -= 1
                builder.append(0x29, .punctuation)
                index += 1
                if parenDepth == 0 { break }
                continue
            }
            builder.append(byte, .punctuation)
            index += 1
        }
    }
}

// MARK: - HTML (#86)

extension SourceSyntaxTokenizer {
    static func tokenizeHTML(
        _ line: String,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if state.inHtmlStyle {
                let stop = tokenizeCSSFragment(
                    bytes: bytes,
                    from: index,
                    to: count,
                    state: &state,
                    builder: &builder
                )
                if stop < count {
                    index = stop
                    emitHTMLClosingTag(bytes: bytes, count: count, index: &index, builder: &builder)
                    state.inHtmlStyle = false
                    state.cssBraceDepth = 0
                    state.blockCommentDepth = 0
                    continue
                }
                index = count
                break
            }

            if state.inHtmlScript {
                let stop = tokenizeScriptFragment(
                    bytes: bytes,
                    from: index,
                    to: count,
                    state: &state,
                    builder: &builder
                )
                if stop < count {
                    index = stop
                    emitHTMLClosingTag(bytes: bytes, count: count, index: &index, builder: &builder)
                    state.inHtmlScript = false
                    state.blockCommentDepth = 0
                    state.inTemplateString = false
                    state.jsxDepth = 0
                    state.inJSXTag = false
                    state.inJSXClosingTag = false
                    state.jsxExpressionDepth = 0
                    continue
                }
                index = count
                break
            }

            if state.inXMLComment {
                let start = index
                while index < count {
                    if index + 2 < count,
                       bytes[index] == 0x2D,
                       bytes[index + 1] == 0x2D,
                       bytes[index + 2] == 0x3E {
                        index += 3
                        state.inXMLComment = false
                        break
                    }
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .comment)
                continue
            }

            if state.inCDATA {
                let start = index
                var closed = false
                while index < count {
                    if index + 2 < count,
                       bytes[index] == 0x5D,
                       bytes[index + 1] == 0x5D,
                       bytes[index + 2] == 0x3E {
                        builder.append(bytes: bytes, from: start, to: index, .string)
                        builder.append(bytes: bytes, from: index, to: index + 3, .punctuation)
                        index += 3
                        state.inCDATA = false
                        closed = true
                        break
                    }
                    index += 1
                }
                if !closed {
                    builder.append(bytes: bytes, from: start, to: index, .string)
                }
                continue
            }

            let byte = bytes[index]

            if byte == 0x3C {
                if TokenScan.matches(bytes, at: index, end: count, "<!--") {
                    let start = index
                    index += 4
                    var closed = false
                    while index < count {
                        if index + 2 < count,
                           bytes[index] == 0x2D,
                           bytes[index + 1] == 0x2D,
                           bytes[index + 2] == 0x3E {
                            index += 3
                            closed = true
                            break
                        }
                        index += 1
                    }
                    if !closed { state.inXMLComment = true }
                    builder.append(bytes: bytes, from: start, to: index, .comment)
                    continue
                }
                if TokenScan.matches(
                    bytes,
                    at: index,
                    end: count,
                    "<!",
                    caseInsensitive: false
                ) {
                    if index + 2 + 7 <= count,
                       TokenScan.matches(
                           bytes,
                           at: index + 2,
                           end: count,
                           "DOCTYPE",
                           caseInsensitive: true
                       ) {
                        builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                        builder.append(bytes: bytes, from: index + 2, to: index + 9, .keyword)
                        index += 9
                        consumeHTMLDoctypeRest(
                            bytes,
                            count: count,
                            index: &index,
                            builder: &builder
                        )
                        continue
                    }
                }
                if TokenScan.matches(bytes, at: index, end: count, "<![CDATA[") {
                    builder.append(bytes: bytes, from: index, to: index + 9, .punctuation)
                    index += 9
                    let contentStart = index
                    var closed = false
                    while index < count {
                        if index + 2 < count,
                           bytes[index] == 0x5D,
                           bytes[index + 1] == 0x5D,
                           bytes[index + 2] == 0x3E {
                            builder.append(bytes: bytes, from: contentStart, to: index, .string)
                            builder.append(bytes: bytes, from: index, to: index + 3, .punctuation)
                            index += 3
                            closed = true
                            break
                        }
                        index += 1
                    }
                    if !closed {
                        builder.append(bytes: bytes, from: contentStart, to: index, .string)
                        state.inCDATA = true
                    }
                    continue
                }
                if TokenScan.matches(bytes, at: index, end: count, "<?") {
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    _ = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .questionAngle,
                        razorExpressions: false
                    )
                    continue
                }
                if TokenScan.matches(bytes, at: index, end: count, "<!") {
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    _ = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .angle,
                        razorExpressions: false
                    )
                    continue
                }
                if index + 1 < count,
                   bytes[index + 1] == 0x2F || isMarkupNameStart(bytes[index + 1]) {
                    let isClosing = bytes[index + 1] == 0x2F
                    builder.append(bytes: bytes, from: index, to: index + 1, .punctuation)
                    index += 1
                    if index < count && bytes[index] == 0x2F {
                        builder.append(bytes: bytes, from: index, to: index + 1, .punctuation)
                        index += 1
                    }
                    var tagName = ""
                    if index < count && isMarkupNameStart(bytes[index]) {
                        let start = index
                        index = markupNameEnd(bytes, from: index, end: count)
                        tagName = String(decoding: bytes[start..<index], as: UTF8.self).lowercased()
                        builder.append(bytes: bytes, from: start, to: index, .tag)
                    }
                    let closeKind = consumeMarkupTagAttributes(
                        bytes,
                        count: count,
                        index: &index,
                        builder: &builder,
                        terminator: .angle,
                        razorExpressions: false
                    )
                    if !isClosing, closeKind == .angle {
                        if tagName == "style" {
                            state.inHtmlStyle = true
                            state.cssBraceDepth = 0
                            state.blockCommentDepth = 0
                        } else if tagName == "script" {
                            state.inHtmlScript = true
                            state.blockCommentDepth = 0
                            state.inTemplateString = false
                            state.jsxDepth = 0
                            state.inJSXTag = false
                            state.inJSXClosingTag = false
                            state.jsxExpressionDepth = 0
                        }
                    }
                    continue
                }
                // Stray '<' falls through to the plain text run.
            }

            if byte == 0x26 { // '&'
                if let entityEnd = htmlEntityEnd(bytes, from: index, end: count) {
                    builder.append(bytes: bytes, from: index, to: entityEnd, .constant)
                    index = entityEnd
                    continue
                }
                builder.append(0x26, .plain)
                index += 1
                continue
            }

            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if next == 0x26 { break }
                if next == 0x3C,
                   index + 1 < count,
                   bytes[index + 1] == 0x2F
                    || bytes[index + 1] == 0x21
                    || bytes[index + 1] == 0x3F
                    || isMarkupNameStart(bytes[index + 1]) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }

    private static func consumeHTMLDoctypeRest(
        _ bytes: [UInt8],
        count: Int,
        index: inout Int,
        builder: inout TokenBuilder
    ) {
        while index < count {
            let byte = bytes[index]
            if byte == 0x3E {
                builder.append(0x3E, .punctuation)
                index += 1
                return
            }
            if TokenScan.isHorizontalWhitespace(byte) {
                let start = index
                while index < count && TokenScan.isHorizontalWhitespace(bytes[index]) {
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .plain)
                continue
            }
            if byte == 0x22 || byte == 0x27 {
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: count,
                    quote: byte,
                    escapes: false
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                continue
            }
            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if next == 0x3E
                    || TokenScan.isHorizontalWhitespace(next)
                    || next == 0x22
                    || next == 0x27 {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }
    }

    private static func emitHTMLClosingTag(
        bytes: [UInt8],
        count: Int,
        index: inout Int,
        builder: inout TokenBuilder
    ) {
        if index < count, bytes[index] == 0x3C {
            builder.append(0x3C, .punctuation)
            index += 1
        }
        if index < count, bytes[index] == 0x2F {
            builder.append(0x2F, .punctuation)
            index += 1
        }
        while index < count, TokenScan.isHorizontalWhitespace(bytes[index]) {
            builder.append(bytes: bytes, from: index, to: index + 1, .plain)
            index += 1
        }
        if index < count, isMarkupNameStart(bytes[index]) {
            let start = index
            index = markupNameEnd(bytes, from: index, end: count)
            builder.append(bytes: bytes, from: start, to: index, .tag)
        }
        _ = consumeMarkupTagAttributes(
            bytes,
            count: count,
            index: &index,
            builder: &builder,
            terminator: .angle,
            razorExpressions: false
        )
    }

    private static func htmlEntityEnd(
        _ bytes: [UInt8],
        from start: Int,
        end: Int
    ) -> Int? {
        var index = start + 1
        guard index < end else { return nil }
        if bytes[index] == 0x23 { // '#'
            index += 1
            guard index < end else { return nil }
            if bytes[index] == 0x78 || bytes[index] == 0x58 { // x / X
                index += 1
                let digitsStart = index
                while index < end && TokenScan.isHexDigit(bytes[index]) {
                    index += 1
                }
                guard index > digitsStart else { return nil }
            } else {
                let digitsStart = index
                while index < end && TokenScan.isDigit(bytes[index]) {
                    index += 1
                }
                guard index > digitsStart else { return nil }
            }
        } else {
            let nameStart = index
            while index < end && TokenScan.isIdentifierPart(bytes[index]) {
                index += 1
            }
            guard index > nameStart else { return nil }
        }
        guard index < end, bytes[index] == 0x3B else { return nil }
        return index + 1
    }
}

// MARK: - Shared markup scanning

extension SourceSyntaxTokenizer {
    static func isMarkupNameStart(_ byte: UInt8) -> Bool {
        TokenScan.isIdentifierStart(byte) || byte == 0x3A
    }

    static func markupNameEnd(_ bytes: [UInt8], from start: Int, end: Int) -> Int {
        var index = start
        while index < end && TokenScan.isXMLNamePart(bytes[index]) {
            index += 1
        }
        return index
    }

    static func consumeMarkupTagAttributes(
        _ bytes: [UInt8],
        count: Int,
        index: inout Int,
        builder: inout TokenBuilder,
        terminator: MarkupTagTerminator,
        razorExpressions: Bool
    ) -> MarkupTagCloseKind {
        var expectValue = false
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

            switch terminator {
            case .angle:
                if byte == 0x3E {
                    builder.append(bytes: bytes, from: index, to: index + 1, .punctuation)
                    index += 1
                    return .angle
                }
                if byte == 0x2F, index + 1 < count, bytes[index + 1] == 0x3E {
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    return .selfClosing
                }
            case .questionAngle:
                if byte == 0x3F, index + 1 < count, bytes[index + 1] == 0x3E {
                    builder.append(bytes: bytes, from: index, to: index + 2, .punctuation)
                    index += 2
                    return .questionAngle
                }
                if byte == 0x3E {
                    builder.append(bytes: bytes, from: index, to: index + 1, .punctuation)
                    index += 1
                    return .angle
                }
            }

            if byte == 0x22 || byte == 0x27 {
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: count,
                    quote: byte,
                    escapes: false
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                expectValue = false
                continue
            }

            if byte == 0x3D {
                builder.append(0x3D, .punctuation)
                index += 1
                expectValue = true
                continue
            }

            if razorExpressions, byte == 0x40 {
                let start = index
                index += 1
                if index < count, TokenScan.isIdentifierStart(bytes[index]) {
                    index = TokenScan.identifierEnd(bytes, from: index, end: count)
                }
                builder.append(bytes: bytes, from: start, to: index, .symbol)
                expectValue = false
                continue
            }

            if expectValue {
                let start = index
                index += 1
                while index < count {
                    let next = bytes[index]
                    if TokenScan.isHorizontalWhitespace(next) || next == 0x3E { break }
                    if next == 0x2F, index + 1 < count, bytes[index + 1] == 0x3E { break }
                    if next == 0x3F, index + 1 < count, bytes[index + 1] == 0x3E { break }
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .string)
                expectValue = false
                continue
            }

            if TokenScan.isIdentifierStart(byte) || byte == 0x3A {
                let start = index
                index += 1
                while index < count && TokenScan.isXMLNamePart(bytes[index]) {
                    index += 1
                }
                builder.append(bytes: bytes, from: start, to: index, .attribute)
                continue
            }

            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if TokenScan.isHorizontalWhitespace(next)
                    || next == 0x3E
                    || next == 0x22
                    || next == 0x27
                    || next == 0x3D
                    || TokenScan.isIdentifierStart(next)
                    || next == 0x3A
                    || (razorExpressions && next == 0x40)
                    || (next == 0x2F && index + 1 < count && bytes[index + 1] == 0x3E)
                    || (next == 0x3F && index + 1 < count && bytes[index + 1] == 0x3E) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .punctuation)
        }
        return .none
    }

    static func matchesClosingTag(
        _ bytes: [UInt8],
        at index: Int,
        end: Int,
        _ tag: StaticString
    ) -> Bool {
        guard index + 2 <= end,
              bytes[index] == 0x3C,
              index + 1 < end,
              bytes[index + 1] == 0x2F else {
            return false
        }
        let nameStart = index + 2
        guard TokenScan.matches(
            bytes,
            at: nameStart,
            end: end,
            tag,
            caseInsensitive: true
        ) else {
            return false
        }
        let after = nameStart + tag.utf8CodeUnitCount
        if after < end && TokenScan.isXMLNamePart(bytes[after]) {
            return false
        }
        return true
    }
}
