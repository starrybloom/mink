import Foundation
import MinkFeatures

/// Lightweight pure-Swift syntax tokenizer that converts UTF-8 source text into
/// numbered `CodeLine` values for the Workbench editor.
enum SourceSyntaxTokenizer {
    enum Language: Sendable {
        case csharp
        case swift
        case rust
        case json
        case yaml
        case markdown
        case plain

        init(fileExtension: String) {
            switch fileExtension.lowercased() {
            case "cs":
                self = .csharp
            case "swift":
                self = .swift
            case "rs":
                self = .rust
            case "json":
                self = .json
            case "yml", "yaml":
                self = .yaml
            case "md", "markdown":
                self = .markdown
            default:
                self = .plain
            }
        }
    }

    static func tokenize(text: String, fileExtension: String) -> [CodeLine] {
        guard !text.isEmpty else { return [] }
        let language = Language(fileExtension: fileExtension)
        let lines = splitLines(text)

        var result: [CodeLine] = []
        result.reserveCapacity(lines.count)
        var blockCommentDepth = 0
        var inMarkdownFence = false

        for (index, rawLine) in lines.enumerated() {
            let expanded = rawLine.replacingOccurrences(of: "\t", with: "    ")
            let tokens: [SyntaxToken]
            switch language {
            case .csharp:
                tokens = tokenizeCLike(
                    expanded,
                    keywords: csharpKeywords,
                    flowKeywords: csharpFlowKeywords,
                    supportsNestedBlockComments: false,
                    supportsCharLiterals: true,
                    supportsAtAttributes: false,
                    supportsVerbatimStrings: true,
                    supportsMacros: false,
                    blockCommentDepth: &blockCommentDepth
                )
            case .swift:
                tokens = tokenizeCLike(
                    expanded,
                    keywords: swiftKeywords,
                    flowKeywords: swiftFlowKeywords,
                    supportsNestedBlockComments: true,
                    supportsCharLiterals: false,
                    supportsAtAttributes: true,
                    supportsVerbatimStrings: false,
                    supportsMacros: false,
                    blockCommentDepth: &blockCommentDepth
                )
            case .rust:
                tokens = tokenizeCLike(
                    expanded,
                    keywords: rustKeywords,
                    flowKeywords: rustFlowKeywords,
                    supportsNestedBlockComments: true,
                    supportsCharLiterals: false,
                    supportsAtAttributes: false,
                    supportsVerbatimStrings: false,
                    supportsMacros: true,
                    blockCommentDepth: &blockCommentDepth
                )
            case .json:
                tokens = tokenizeJSON(expanded)
            case .yaml:
                tokens = tokenizeYAML(expanded)
            case .markdown:
                tokens = tokenizeMarkdown(expanded, inFence: &inMarkdownFence)
            case .plain:
                tokens = expanded.isEmpty ? [] : [SyntaxToken(expanded, .plain)]
            }
            result.append(CodeLine(number: index + 1, tokens: tokens))
        }

        return result
    }

    // MARK: - Line splitting

    private static func splitLines(_ text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if normalized.hasSuffix("\n"), !lines.isEmpty {
            lines.removeLast()
        }
        return lines
    }

    // MARK: - Token builder

    private struct TokenBuilder {
        private(set) var tokens: [SyntaxToken] = []

        mutating func append(_ text: String, _ kind: SyntaxToken.Kind) {
            guard !text.isEmpty else { return }
            if let last = tokens.last, last.kind == kind {
                tokens[tokens.count - 1] = SyntaxToken(last.text + text, kind)
            } else {
                tokens.append(SyntaxToken(text, kind))
            }
        }
    }

    // MARK: - C-family (C#, Swift, Rust)

    private static func tokenizeCLike(
        _ line: String,
        keywords: Set<String>,
        flowKeywords: Set<String>,
        supportsNestedBlockComments: Bool,
        supportsCharLiterals: Bool,
        supportsAtAttributes: Bool,
        supportsVerbatimStrings: Bool,
        supportsMacros: Bool,
        blockCommentDepth: inout Int
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if blockCommentDepth > 0 {
                let start = index
                while index < count && blockCommentDepth > 0 {
                    if supportsNestedBlockComments,
                       index + 1 < count,
                       chars[index] == "/",
                       chars[index + 1] == "*" {
                        blockCommentDepth += 1
                        index += 2
                    } else if index + 1 < count,
                              chars[index] == "*",
                              chars[index + 1] == "/" {
                        blockCommentDepth -= 1
                        index += 2
                    } else {
                        index += 1
                    }
                }
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            let ch = chars[index]

            // Line comment
            if ch == "/", index + 1 < count, chars[index + 1] == "/" {
                builder.append(String(chars[index..<count]), .comment)
                break
            }

            // Block comment start
            if ch == "/", index + 1 < count, chars[index + 1] == "*" {
                let start = index
                blockCommentDepth = 1
                index += 2
                while index < count && blockCommentDepth > 0 {
                    if supportsNestedBlockComments,
                       index + 1 < count,
                       chars[index] == "/",
                       chars[index + 1] == "*" {
                        blockCommentDepth += 1
                        index += 2
                    } else if index + 1 < count,
                              chars[index] == "*",
                              chars[index + 1] == "/" {
                        blockCommentDepth -= 1
                        index += 2
                    } else {
                        index += 1
                    }
                }
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            // C# verbatim / interpolated strings (@"...", $"...", $@"...", @$"...")
            if supportsVerbatimStrings,
               (ch == "@" || ch == "$") {
                var probe = index
                var isVerbatim = false
                while probe < count && (chars[probe] == "@" || chars[probe] == "$") {
                    if chars[probe] == "@" { isVerbatim = true }
                    probe += 1
                }
                if probe < count && chars[probe] == "\"" {
                    let start = index
                    index = probe + 1
                    while index < count {
                        if isVerbatim {
                            if chars[index] == "\"" {
                                if index + 1 < count && chars[index + 1] == "\"" {
                                    index += 2
                                    continue
                                }
                                index += 1
                                break
                            }
                            index += 1
                        } else {
                            if chars[index] == "\\", index + 1 < count {
                                index += 2
                                continue
                            }
                            if chars[index] == "\"" {
                                index += 1
                                break
                            }
                            index += 1
                        }
                    }
                    builder.append(String(chars[start..<index]), .string)
                    continue
                }
            }

            // Standard double-quoted string
            if ch == "\"" {
                let start = index
                index += 1
                while index < count {
                    if chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == "\"" {
                        index += 1
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
                continue
            }

            // Single-quoted char literal (C#)
            if supportsCharLiterals, ch == "'" {
                let start = index
                index += 1
                while index < count {
                    if chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == "'" {
                        index += 1
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
                continue
            }

            // Swift @Attribute
            if supportsAtAttributes,
               ch == "@",
               index + 1 < count,
               isIdentifierStart(chars[index + 1]) {
                let start = index
                index += 2
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                builder.append(String(chars[start..<index]), .keyword)
                continue
            }

            // C# preprocessor directive at leading non-whitespace
            if supportsVerbatimStrings,
               ch == "#",
               chars[0..<index].allSatisfy({ $0 == " " || $0 == "\t" }) {
                let start = index
                index += 1
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                builder.append(String(chars[start..<index]), .flow)
                continue
            }

            // Number literal
            if isDigit(ch) {
                let start = index
                index += 1
                if ch == "0", index < count,
                   chars[index] == "x" || chars[index] == "X"
                    || chars[index] == "b" || chars[index] == "B"
                    || chars[index] == "o" || chars[index] == "O" {
                    index += 1
                    while index < count && (isHexOrUnderscore(chars[index])) {
                        index += 1
                    }
                } else {
                    while index < count && (isDigit(chars[index]) || chars[index] == "_") {
                        index += 1
                    }
                    if index + 1 < count && chars[index] == "." && isDigit(chars[index + 1]) {
                        index += 1
                        while index < count && (isDigit(chars[index]) || chars[index] == "_") {
                            index += 1
                        }
                    }
                    // Optional numeric suffix (e.g., m, f, d, u32, f64, UL)
                    while index < count && isAsciiLetterOrDigit(chars[index]) {
                        index += 1
                    }
                }
                builder.append(String(chars[start..<index]), .number)
                continue
            }

            // Identifier / keyword / type / method
            if isIdentifierStart(ch) {
                let start = index
                index += 1
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                let word = String(chars[start..<index])
                let nextChar: Character? = index < count ? chars[index] : nil

                if flowKeywords.contains(word) {
                    builder.append(word, .flow)
                } else if keywords.contains(word) {
                    builder.append(word, .keyword)
                } else if supportsMacros && nextChar == "!" {
                    index += 1
                    builder.append(word + "!", .method)
                } else if nextChar == "(" {
                    builder.append(word, .method)
                } else if isInterfaceName(word, supportsInterfaceConvention: supportsVerbatimStrings) {
                    builder.append(word, .interface)
                } else if isPascalCaseType(word) {
                    builder.append(word, .type)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            builder.append(String(ch), .plain)
            index += 1
        }

        return builder.tokens
    }

    // MARK: - JSON

    private static func tokenizeJSON(_ line: String) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            let ch = chars[index]

            if ch == "\"" {
                let start = index
                index += 1
                while index < count {
                    if chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == "\"" {
                        index += 1
                        break
                    }
                    index += 1
                }
                var lookahead = index
                while lookahead < count && (chars[lookahead] == " " || chars[lookahead] == "\t") {
                    lookahead += 1
                }
                let isKey = lookahead < count && chars[lookahead] == ":"
                builder.append(String(chars[start..<index]), isKey ? .symbol : .string)
                continue
            }

            if isDigit(ch) || (ch == "-" && index + 1 < count && isDigit(chars[index + 1])) {
                let start = index
                index += 1
                while index < count && (isDigit(chars[index]) || chars[index] == "."
                    || chars[index] == "e" || chars[index] == "E"
                    || chars[index] == "+" || chars[index] == "-") {
                    index += 1
                }
                builder.append(String(chars[start..<index]), .number)
                continue
            }

            if isIdentifierStart(ch) {
                let start = index
                index += 1
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                let word = String(chars[start..<index])
                if word == "true" || word == "false" || word == "null" {
                    builder.append(word, .keyword)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            builder.append(String(ch), .plain)
            index += 1
        }

        return builder.tokens
    }

    // MARK: - YAML

    private static func tokenizeYAML(_ line: String) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        // Leading whitespace
        while index < count && chars[index] == " " {
            builder.append(" ", .plain)
            index += 1
        }

        if index < count && chars[index] == "#" {
            builder.append(String(chars[index..<count]), .comment)
            return builder.tokens
        }

        // Optional list dash prefix ("- ")
        if index + 1 < count && chars[index] == "-" && chars[index + 1] == " " {
            builder.append("- ", .plain)
            index += 2
        }

        // Check for mapping key before ':'
        if index < count, chars[index] != "\"", chars[index] != "'" {
            var colonIndex: Int?
            var probe = index
            while probe < count {
                if chars[probe] == "#" && (probe == 0 || chars[probe - 1] == " ") {
                    break
                }
                if chars[probe] == ":" && (probe + 1 == count || chars[probe + 1] == " ") {
                    colonIndex = probe
                    break
                }
                probe += 1
            }
            if let colon = colonIndex, colon > index {
                builder.append(String(chars[index..<colon]), .symbol)
                builder.append(":", .plain)
                index = colon + 1
            }
        }

        // Tokenize remainder (values, strings, numbers, booleans, inline comments)
        while index < count {
            let ch = chars[index]

            if ch == "#" && (index == 0 || chars[index - 1] == " ") {
                builder.append(String(chars[index..<count]), .comment)
                break
            }

            if ch == "\"" || ch == "'" {
                let quote = ch
                let start = index
                index += 1
                while index < count {
                    if quote == "\"", chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == quote {
                        index += 1
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
                continue
            }

            if isDigit(ch) || (ch == "-" && index + 1 < count && isDigit(chars[index + 1])) {
                let start = index
                index += 1
                while index < count && (isDigit(chars[index]) || chars[index] == ".") {
                    index += 1
                }
                if index == count || chars[index] == " " || chars[index] == "," || chars[index] == "]" {
                    builder.append(String(chars[start..<index]), .number)
                } else {
                    builder.append(String(chars[start..<index]), .plain)
                }
                continue
            }

            if isIdentifierStart(ch) {
                let start = index
                index += 1
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                let word = String(chars[start..<index])
                let lower = word.lowercased()
                if lower == "true" || lower == "false" || lower == "null" || lower == "yes" || lower == "no" {
                    builder.append(word, .keyword)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            builder.append(String(ch), .plain)
            index += 1
        }

        return builder.tokens
    }

    // MARK: - Markdown

    private static func tokenizeMarkdown(_ line: String, inFence: inout Bool) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let trimmed = line.drop(while: { $0 == " " })

        if trimmed.hasPrefix("```") {
            inFence.toggle()
            return [SyntaxToken(line, .comment)]
        }

        if inFence {
            return [SyntaxToken(line, .plain)]
        }

        if trimmed.hasPrefix("#") {
            return [SyntaxToken(line, .keyword)]
        }

        if trimmed.hasPrefix(">") {
            return [SyntaxToken(line, .comment)]
        }

        // Inline code spans (`...`)
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if chars[index] == "`" {
                let start = index
                index += 1
                while index < count && chars[index] != "`" {
                    index += 1
                }
                if index < count {
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
            } else {
                builder.append(String(chars[index]), .plain)
                index += 1
            }
        }

        return builder.tokens
    }

    // MARK: - Character & identifier helpers

    private static func isDigit(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return scalar.value >= 48 && scalar.value <= 57
    }

    private static func isAsciiLetterOrDigit(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95
    }

    private static func isHexOrUnderscore(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102) || v == 95
    }

    private static func isIdentifierStart(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95
    }

    private static func isIdentifierPart(_ ch: Character) -> Bool {
        isAsciiLetterOrDigit(ch)
    }

    private static func isPascalCaseType(_ word: String) -> Bool {
        guard let first = word.first,
              let firstScalar = first.unicodeScalars.first,
              first.unicodeScalars.count == 1,
              firstScalar.value >= 65 && firstScalar.value <= 90,
              word.count >= 2
        else {
            return false
        }
        return word.contains { ch in
            guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
            return scalar.value >= 97 && scalar.value <= 122
        }
    }

    private static func isInterfaceName(_ word: String, supportsInterfaceConvention: Bool) -> Bool {
        guard supportsInterfaceConvention, word.count >= 3, word.hasPrefix("I") else { return false }
        let chars = Array(word)
        guard let secondScalar = chars[1].unicodeScalars.first,
              chars[1].unicodeScalars.count == 1,
              secondScalar.value >= 65 && secondScalar.value <= 90
        else {
            return false
        }
        return isPascalCaseType(word)
    }

    // MARK: - Keyword tables

    private static let csharpFlowKeywords: Set<String> = [
        "await", "break", "case", "catch", "continue", "default", "do",
        "else", "finally", "for", "foreach", "goto", "if", "return",
        "switch", "throw", "try", "when", "while", "yield",
    ]

    private static let csharpKeywords: Set<String> = [
        "abstract", "as", "async", "base", "bool", "byte", "char", "checked",
        "class", "const", "decimal", "delegate", "double", "dynamic", "enum",
        "event", "explicit", "extern", "false", "file", "fixed", "float",
        "get", "implicit", "in", "init", "int", "interface", "internal", "is",
        "lock", "long", "nameof", "namespace", "new", "nint", "null", "nuint",
        "object", "operator", "out", "override", "params", "partial", "private",
        "protected", "public", "readonly", "record", "ref", "required", "sbyte",
        "scoped", "sealed", "set", "short", "sizeof", "static", "string",
        "struct", "this", "true", "typeof", "uint", "ulong", "unchecked",
        "unsafe", "ushort", "using", "var", "virtual", "void", "volatile",
        "where",
    ]

    private static let swiftFlowKeywords: Set<String> = [
        "async", "await", "break", "case", "catch", "continue", "default",
        "defer", "do", "else", "fallthrough", "for", "guard", "if", "repeat",
        "rethrows", "return", "switch", "throw", "throws", "try", "where",
        "while",
    ]

    private static let swiftKeywords: Set<String> = [
        "actor", "any", "as", "associatedtype", "borrowing", "class",
        "consuming", "convenience", "deinit", "didSet", "enum", "extension",
        "false", "fileprivate", "final", "func", "get", "import", "in",
        "indirect", "infix", "init", "inout", "internal", "is", "isolated",
        "lazy", "let", "mutating", "nil", "nonisolated", "nonmutating", "open",
        "operator", "override", "package", "postfix", "prefix", "private",
        "protocol", "public", "required", "Self", "self", "sending", "set",
        "some", "static", "struct", "subscript", "super", "true", "typealias",
        "unowned", "var", "weak", "willSet",
    ]

    private static let rustFlowKeywords: Set<String> = [
        "async", "await", "break", "continue", "else", "for", "if", "loop",
        "match", "return", "while", "yield",
    ]

    private static let rustKeywords: Set<String> = [
        "as", "bool", "char", "const", "crate", "dyn", "enum", "extern",
        "f32", "f64", "false", "fn", "i128", "i16", "i32", "i64", "i8", "impl",
        "in", "isize", "let", "mod", "move", "mut", "pub", "ref", "Self",
        "self", "static", "str", "struct", "super", "trait", "true", "type",
        "u128", "u16", "u32", "u64", "u8", "unsafe", "use", "usize", "where",
    ]
}
