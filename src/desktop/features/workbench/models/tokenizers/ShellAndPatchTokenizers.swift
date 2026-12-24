import Foundation

// MARK: - Shell (#89)

private let shellFlowKeywords: Set<String> = [
    "break", "case", "continue", "do", "done", "elif", "else", "esac",
    "exit", "fi", "for", "function", "if", "in", "return", "select",
    "then", "until", "while",
]

private let shellKeywords: Set<String> = [
    "alias", "cd", "declare", "echo", "eval", "exec", "export", "false",
    "local", "printf", "pwd", "read", "readonly", "set", "shift", "source",
    "test", "trap", "true", "typeset", "ulimit", "umask", "unalias", "unset",
    "wait",
]

extension SourceSyntaxTokenizer {
    static func tokenizeShell(_ line: String) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            let byte = bytes[index]

            if byte == 0x23,
               index == 0 || isShellCommentBoundary(bytes[index - 1]) {
                builder.append(bytes: bytes, from: index, to: count, .comment)
                break
            }

            if byte == 0x27 || byte == 0x22 {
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

            if byte == 0x24 { // '$'
                let start = index
                index += 1
                if index < count, bytes[index] == 0x7B { // '${'
                    index += 1
                    while index < count && bytes[index] != 0x7D {
                        index += 1
                    }
                    if index < count { index += 1 }
                    builder.append(bytes: bytes, from: start, to: index, .symbol)
                    continue
                }
                if index < count,
                   TokenScan.isIdentifierStart(bytes[index]) || TokenScan.isDigit(bytes[index]) {
                    if TokenScan.isDigit(bytes[index]) {
                        index += 1
                    } else {
                        index = TokenScan.identifierEnd(bytes, from: index, end: count)
                    }
                    builder.append(bytes: bytes, from: start, to: index, .symbol)
                    continue
                }
                if index < count, isShellSpecialParameter(bytes[index]) {
                    index += 1
                    builder.append(bytes: bytes, from: start, to: index, .symbol)
                    continue
                }
                builder.append(0x24, .plain)
                continue
            }

            if byte == 0x2D,
               index + 1 < count,
               TokenScan.isASCIIAlpha(bytes[index + 1])
                || (bytes[index + 1] == 0x2D
                    && index + 2 < count
                    && TokenScan.isASCIIAlpha(bytes[index + 2])) {
                let start = index
                index += 1
                while index < count {
                    let next = bytes[index]
                    if TokenScan.isASCIIAlpha(next)
                        || TokenScan.isDigit(next)
                        || next == 0x2D
                        || next == 0x5F {
                        index += 1
                    } else {
                        break
                    }
                }
                builder.append(bytes: bytes, from: start, to: index, .constant)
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

            if TokenScan.isIdentifierStart(byte) {
                let start = index
                let end = TokenScan.identifierEnd(bytes, from: start, end: count)
                index = end
                let word = TokenScan.word(in: bytes, from: start, to: end)
                if shellFlowKeywords.contains(word) {
                    builder.append(word, .flow)
                } else if shellKeywords.contains(word) {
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
                if next == 0x23
                    || next == 0x27
                    || next == 0x22
                    || next == 0x24
                    || next == 0x2D
                    || TokenScan.isDigit(next)
                    || TokenScan.isIdentifierStart(next) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }

    private static func isShellCommentBoundary(_ byte: UInt8) -> Bool {
        TokenScan.isHorizontalWhitespace(byte)
            || byte == 0x3B
            || byte == 0x26
            || byte == 0x7C
            || byte == 0x28
            || byte == 0x29
            || byte == 0x7B
            || byte == 0x7D
    }

    private static func isShellSpecialParameter(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x23, 0x3F, 0x40, 0x2A, 0x24, 0x21, 0x2D: // # ? @ * $ ! -
            return true
        default:
            return false
        }
    }
}

// MARK: - Dockerfile (#89)

private let dockerfileInstructions: Set<String> = [
    "ADD", "ARG", "AS", "CMD", "COPY", "ENTRYPOINT", "ENV", "EXPOSE",
    "FROM", "HEALTHCHECK", "LABEL", "MAINTAINER", "ONBUILD", "RUN", "SHELL",
    "STOPSIGNAL", "USER", "VOLUME", "WORKDIR",
]

extension SourceSyntaxTokenizer {
    static func tokenizeDockerfile(_ line: String) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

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

        var leadingInstruction = ""
        if TokenScan.isASCIIAlpha(bytes[index]) {
            let start = index
            var cursor = index + 1
            while cursor < count && TokenScan.isASCIIAlpha(bytes[cursor]) {
                cursor += 1
            }
            let word = String(decoding: bytes[start..<cursor], as: UTF8.self)
            let upper = word.uppercased()
            if dockerfileInstructions.contains(upper) {
                builder.append(word, .keyword)
                leadingInstruction = upper
                index = cursor
            }
        }

        let isFromLine = leadingInstruction == "FROM"

        while index < count {
            let byte = bytes[index]

            if byte == 0x23,
               index == 0 || TokenScan.isHorizontalWhitespace(bytes[index - 1]) {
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
                    escapes: true
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                continue
            }

            if byte == 0x24 {
                let start = index
                index += 1
                if index < count, bytes[index] == 0x7B {
                    index += 1
                    var depth = 1
                    while index < count && depth > 0 {
                        if bytes[index] == 0x7B {
                            depth += 1
                        } else if bytes[index] == 0x7D {
                            depth -= 1
                        }
                        index += 1
                    }
                    builder.append(bytes: bytes, from: start, to: index, .symbol)
                    continue
                }
                if index < count,
                   TokenScan.isIdentifierStart(bytes[index]) || TokenScan.isDigit(bytes[index]) {
                    if TokenScan.isDigit(bytes[index]) {
                        index += 1
                    } else {
                        index = TokenScan.identifierEnd(bytes, from: index, end: count)
                    }
                    builder.append(bytes: bytes, from: start, to: index, .symbol)
                    continue
                }
                builder.append(0x24, .plain)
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

            if TokenScan.isIdentifierStart(byte) {
                let start = index
                let end = TokenScan.identifierEnd(bytes, from: start, end: count)
                index = end
                let word = TokenScan.word(in: bytes, from: start, to: end)
                if isFromLine && word.uppercased() == "AS" {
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
                if next == 0x23
                    || next == 0x22
                    || next == 0x27
                    || next == 0x24
                    || TokenScan.isDigit(next)
                    || TokenScan.isIdentifierStart(next) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }
}

// MARK: - Patch / Diff (#89)

extension SourceSyntaxTokenizer {
    static func tokenizePatch(_ line: String) -> LineTokenization {
        guard !line.isEmpty else { return LineTokenization([]) }
        let bytes = Array(line.utf8)
        let count = bytes.count

        if isPatchHeader(bytes, count: count) {
            return LineTokenization(
                [SyntaxToken(line, .diffHeader)],
                highlightKind: .none
            )
        }
        if bytes[0] == 0x2B { // '+'
            return LineTokenization(
                [SyntaxToken(line, .diffAdded)],
                highlightKind: .diffAdded
            )
        }
        if bytes[0] == 0x2D { // '-'
            return LineTokenization(
                [SyntaxToken(line, .diffRemoved)],
                highlightKind: .diffRemoved
            )
        }
        return LineTokenization([SyntaxToken(line, .plain)], highlightKind: .none)
    }

    private static func isPatchHeader(_ bytes: [UInt8], count: Int) -> Bool {
        if TokenScan.matches(bytes, at: 0, end: count, "diff ") {
            return true
        }
        if TokenScan.matches(bytes, at: 0, end: count, "index ") {
            return true
        }
        if TokenScan.matches(bytes, at: 0, end: count, "@@") {
            return true
        }
        if TokenScan.matches(bytes, at: 0, end: count, "---") {
            if count == 3 || TokenScan.isHorizontalWhitespace(bytes[3]) {
                return true
            }
        }
        if TokenScan.matches(bytes, at: 0, end: count, "+++") {
            if count == 3 || TokenScan.isHorizontalWhitespace(bytes[3]) {
                return true
            }
        }
        let metadataPrefixes: [StaticString] = [
            "new file mode ", "deleted file mode ", "old mode ", "new mode ",
            "similarity index ", "dissimilarity index ", "rename from ",
            "rename to ", "copy from ", "copy to ", "Binary files ",
        ]
        for prefix in metadataPrefixes where TokenScan.matches(bytes, at: 0, end: count, prefix) {
            return true
        }
        return false
    }
}
