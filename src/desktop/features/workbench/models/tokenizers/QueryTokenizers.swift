import Foundation

// MARK: - SQL (#88)

private let sqlKeywords: Set<String> = [
    "add", "all", "alter", "and", "as", "asc", "begin", "between", "by",
    "case", "check", "column", "commit", "conflict", "constraint", "create",
    "cross", "database", "default", "delete", "desc", "distinct", "do",
    "drop", "else", "end", "exists", "false", "foreign", "from", "full",
    "grant", "group", "having", "if", "ilike", "in", "index", "inner",
    "insert", "into", "is", "join", "key", "left", "like", "limit",
    "nothing", "not", "null", "offset", "on", "or", "order", "outer",
    "over", "partition", "primary", "references", "rename", "replace",
    "returning", "revoke", "right", "rollback", "schema", "select", "set",
    "table", "then", "to", "transaction", "true", "truncate", "union",
    "unique", "update", "using", "values", "view", "when", "where",
    "window", "with",
]

private let sqlTypes: Set<String> = [
    "bigint", "bigserial", "bit", "blob", "bool", "boolean", "bytea", "char",
    "date", "decimal", "double", "float", "int", "integer", "json", "jsonb",
    "money", "numeric", "precision", "real", "serial", "smallint", "text",
    "time", "timestamp", "timestamptz", "tinyint", "uuid", "varbit",
    "varchar",
]

private let sqlFunctions: Set<String> = [
    "abs", "array_agg", "avg", "cast", "ceil", "coalesce", "concat", "count",
    "floor", "greatest", "json_agg", "least", "length", "lower", "max", "min",
    "now", "nullif", "rank", "round", "row_number", "substring", "sum", "upper",
]

extension SourceSyntaxTokenizer {
    static func tokenizeSQL(
        _ line: String,
        blockCommentDepth: inout Int
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if blockCommentDepth > 0 {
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

            if byte == 0x2D, index + 1 < count, bytes[index + 1] == 0x2D {
                builder.append(bytes: bytes, from: index, to: count, .comment)
                break
            }

            if byte == 0x2F, index + 1 < count, bytes[index + 1] == 0x2A {
                let start = index
                blockCommentDepth = 1
                index += 2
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

            if byte == 0x27 { // SQL single-quoted string with '' escapes
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: count,
                    quote: 0x27,
                    escapes: false,
                    doubledQuoteEscape: true
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                continue
            }

            if byte == 0x22 || byte == 0x60 { // quoted identifier
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: count,
                    quote: byte,
                    escapes: false,
                    doubledQuoteEscape: byte == 0x22
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .symbol)
                continue
            }

            if TokenScan.isDigit(byte) {
                let start = index
                index += 1
                while index < count {
                    let next = bytes[index]
                    if TokenScan.isDigit(next) || next == 0x2E || next == 0x5F {
                        index += 1
                    } else {
                        break
                    }
                }
                if index < count, bytes[index] == 0x65 || bytes[index] == 0x45 {
                    var probe = index + 1
                    if probe < count, bytes[probe] == 0x2B || bytes[probe] == 0x2D {
                        probe += 1
                    }
                    if probe < count, TokenScan.isDigit(bytes[probe]) {
                        index = probe + 1
                        while index < count && TokenScan.isDigit(bytes[index]) {
                            index += 1
                        }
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
                let lower = word.lowercased()
                let nextByte: UInt8? = index < count ? bytes[index] : nil

                if sqlKeywords.contains(lower) {
                    builder.append(word, .keyword)
                } else if sqlTypes.contains(lower) {
                    builder.append(word, .type)
                } else if sqlFunctions.contains(lower) || nextByte == 0x28 {
                    builder.append(word, .method)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if next == 0x27 || next == 0x22 || next == 0x60
                    || TokenScan.isDigit(next)
                    || TokenScan.isIdentifierStart(next)
                    || (next == 0x2D && index + 1 < count && bytes[index + 1] == 0x2D)
                    || (next == 0x2F && index + 1 < count && bytes[index + 1] == 0x2A) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }
}

// MARK: - GraphQL (#88)

private let graphqlKeywords: Set<String> = [
    "directive", "enum", "extend", "false", "fragment", "implements",
    "input", "interface", "mutation", "null", "on", "query", "repeatable",
    "scalar", "schema", "subscription", "true", "type", "union",
]

private let graphqlBuiltInTypes: Set<String> = [
    "Boolean", "Float", "ID", "Int", "String",
]

extension SourceSyntaxTokenizer {
    static func tokenizeGraphQL(
        _ line: String,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if state.inBlockString {
                let start = index
                var scan = index
                var closed = false
                while scan < count {
                    if bytes[scan] == 0x5C, scan + 1 < count {
                        scan += 2
                        continue
                    }
                    if scan + 2 < count,
                       bytes[scan] == 0x22,
                       bytes[scan + 1] == 0x22,
                       bytes[scan + 2] == 0x22 {
                        scan += 3
                        closed = true
                        break
                    }
                    scan += 1
                }
                builder.append(bytes: bytes, from: start, to: scan, .string)
                index = scan
                if closed {
                    state.inBlockString = false
                    state.blockStringQuote = 0
                    continue
                }
                index = count
                break
            }

            let byte = bytes[index]

            if byte == 0x23 { // '#'
                builder.append(bytes: bytes, from: index, to: count, .comment)
                break
            }

            if byte == 0x22 { // '"' or '"""'
                if index + 2 < count,
                   bytes[index + 1] == 0x22,
                   bytes[index + 2] == 0x22 {
                    let start = index
                    var scan = index + 3
                    var closed = false
                    while scan < count {
                        if bytes[scan] == 0x5C, scan + 1 < count {
                            scan += 2
                            continue
                        }
                        if scan + 2 < count,
                           bytes[scan] == 0x22,
                           bytes[scan + 1] == 0x22,
                           bytes[scan + 2] == 0x22 {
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
                        state.blockStringQuote = 0x22
                        break
                    }
                    continue
                }
                let start = index
                let consumed = TokenScan.stringEnd(
                    bytes,
                    from: index,
                    end: count,
                    quote: 0x22,
                    escapes: true
                )
                index = consumed.end
                builder.append(bytes: bytes, from: start, to: index, .string)
                continue
            }

            if byte == 0x24 { // '$variable'
                let start = index
                index += 1
                if index < count, TokenScan.isIdentifierStart(bytes[index]) {
                    index = TokenScan.identifierEnd(bytes, from: index, end: count)
                    builder.append(bytes: bytes, from: start, to: index, .symbol)
                } else {
                    builder.append(0x24, .plain)
                }
                continue
            }

            if byte == 0x40 { // '@directive'
                let start = index
                index += 1
                if index < count, TokenScan.isIdentifierStart(bytes[index]) {
                    index = TokenScan.identifierEnd(bytes, from: index, end: count)
                    builder.append(bytes: bytes, from: start, to: index, .constant)
                } else {
                    builder.append(0x40, .plain)
                }
                continue
            }

            if TokenScan.isDigit(byte)
                || (byte == 0x2D
                    && index + 1 < count
                    && TokenScan.isDigit(bytes[index + 1])) {
                let start = index
                index += 1
                while index < count {
                    let next = bytes[index]
                    if TokenScan.isDigit(next) || next == 0x2E {
                        index += 1
                    } else {
                        break
                    }
                }
                if index < count, bytes[index] == 0x65 || bytes[index] == 0x45 {
                    var probe = index + 1
                    if probe < count, bytes[probe] == 0x2B || bytes[probe] == 0x2D {
                        probe += 1
                    }
                    if probe < count, TokenScan.isDigit(bytes[probe]) {
                        index = probe + 1
                        while index < count && TokenScan.isDigit(bytes[index]) {
                            index += 1
                        }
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
                if graphqlKeywords.contains(word) {
                    builder.append(word, .keyword)
                } else if graphqlBuiltInTypes.contains(word) || TokenScan.isPascalCase(word) {
                    builder.append(word, .type)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if next == 0x23 || next == 0x22 || next == 0x24 || next == 0x40
                    || TokenScan.isDigit(next)
                    || TokenScan.isIdentifierStart(next)
                    || (next == 0x2D && index + 1 < count && TokenScan.isDigit(bytes[index + 1])) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }
}

// MARK: - Protocol Buffers (#88)

private let protobufKeywords: Set<String> = [
    "edition", "editions", "enum", "extend", "extensions", "false", "group",
    "import", "map", "max", "message", "oneof", "option", "optional",
    "package", "public", "repeated", "required", "reserved", "returns",
    "rpc", "service", "stream", "syntax", "to", "true", "weak",
]

private let protobufScalarTypes: Set<String> = [
    "bool", "bytes", "double", "fixed32", "fixed64", "float", "int32",
    "int64", "sfixed32", "sfixed64", "sint32", "sint64", "string", "uint32",
    "uint64",
]

extension SourceSyntaxTokenizer {
    static func tokenizeProtobuf(
        _ line: String,
        blockCommentDepth: inout Int
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let bytes = Array(line.utf8)
        let count = bytes.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if blockCommentDepth > 0 {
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

            if byte == 0x2F, index + 1 < count, bytes[index + 1] == 0x2F {
                builder.append(bytes: bytes, from: index, to: count, .comment)
                break
            }

            if byte == 0x2F, index + 1 < count, bytes[index + 1] == 0x2A {
                let start = index
                blockCommentDepth = 1
                index += 2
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

            if TokenScan.isDigit(byte)
                || (byte == 0x2D
                    && index + 1 < count
                    && TokenScan.isDigit(bytes[index + 1])) {
                let start = index
                index += 1
                while index < count {
                    let next = bytes[index]
                    if TokenScan.isDigit(next) || next == 0x2E {
                        index += 1
                    } else {
                        break
                    }
                }
                if index < count, bytes[index] == 0x65 || bytes[index] == 0x45 {
                    var probe = index + 1
                    if probe < count, bytes[probe] == 0x2B || bytes[probe] == 0x2D {
                        probe += 1
                    }
                    if probe < count, TokenScan.isDigit(bytes[probe]) {
                        index = probe + 1
                        while index < count && TokenScan.isDigit(bytes[index]) {
                            index += 1
                        }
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
                let nextByte: UInt8? = index < count ? bytes[index] : nil

                if protobufKeywords.contains(word) {
                    builder.append(word, .keyword)
                } else if protobufScalarTypes.contains(word) {
                    builder.append(word, .type)
                } else if nextByte == 0x28 {
                    builder.append(word, .method)
                } else if TokenScan.isPascalCase(word) {
                    builder.append(word, .type)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            let start = index
            index += 1
            while index < count {
                let next = bytes[index]
                if next == 0x22 || next == 0x27
                    || TokenScan.isDigit(next)
                    || TokenScan.isIdentifierStart(next)
                    || (next == 0x2F && index + 1 < count
                        && (bytes[index + 1] == 0x2F || bytes[index + 1] == 0x2A)) {
                    break
                }
                index += 1
            }
            builder.append(bytes: bytes, from: start, to: index, .plain)
        }

        return builder.tokens
    }
}
